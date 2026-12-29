// LCAnimeTheme entry point: strict host-only guard, zero method swizzling,
// Frame-0 pre-commit synchronous mounting + dlopen-time wallpaper prewarm,
// full compatibility with LiveContainer, Live2/3, SideStore, LCFloatingMenu, LCQuickLaunch, and iOS 15-27.
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import "LCATCommon.h"
#import "LCATHostBridge.h"
#import "LCATThemeModel.h"
#import "LCATBackgroundEngine.h"
#import "LCATLauncherViewController.h"
#import "LCATPageBeautifier.h"

static BOOL LCATIsBuiltInHostManaged(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
}

static BOOL LCATIsBuiltInThemeEnabled(void) {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    if ([ud objectForKey:@"LCUltimateBuiltInAnimeThemeEnabled"] == nil) return YES;
    return [ud boolForKey:@"LCUltimateBuiltInAnimeThemeEnabled"];
}

static LCATLauncherViewController *LCATFindExistingLauncher(UIViewController *vc) {
    if (!vc || !vc.isViewLoaded || !vc.view.window || vc.view.hidden) return nil;
    if ([vc isKindOfClass:LCATLauncherViewController.class]) {
        return (LCATLauncherViewController *)vc;
    }
    if ([vc isKindOfClass:UITabBarController.class]) {
        return LCATFindExistingLauncher(((UITabBarController *)vc).selectedViewController);
    }
    if ([vc isKindOfClass:UINavigationController.class]) {
        return LCATFindExistingLauncher(((UINavigationController *)vc).topViewController);
    }
    for (UIViewController *child in vc.childViewControllers) {
        LCATLauncherViewController *found = LCATFindExistingLauncher(child);
        if (found) return found;
    }
    return nil;
}

static const void *kLCATOverlayAssocKey = &kLCATOverlayAssocKey;
static NSHashTable<LCATLauncherViewController *> *LCATActiveLaunchers = nil;
static CFTimeInterval LCATBootTimestamp = 0;
static BOOL LCATMultitaskSuspended = NO;
static CFRunLoopObserverRef LCATPreCommitObserver = NULL;
static __weak UIViewController *LCATLastObservedLeafVC = nil;
static BOOL LCATLastObservedBeautifyState = NO;
static NSTimer *LCATSteadyTimer = nil;
static NSInteger LCATSettleBurstRemaining = 0;

static void LCATStopPreCommitObserverIfNeeded(void) {
    if (LCATPreCommitObserver) {
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), LCATPreCommitObserver, kCFRunLoopCommonModes);
        CFRelease(LCATPreCommitObserver);
        LCATPreCommitObserver = NULL;
    }
}

// LC 3.8.18 起 App 列表改 UIKit 的 LCAppListViewController（旧版是
// SwiftUI HostingController）。类名可能带 Swift 模块前缀，取末段精确比对，
// 防源页/详情页等其它 LC*ViewController 误判。
static BOOL LCATIsNativeAppListController(UIViewController *vc) {
    NSString *clsName = NSStringFromClass(vc.class);
    NSString *leaf = [clsName componentsSeparatedByString:@"."].lastObject;
    return [leaf isEqualToString:@"LCAppListViewController"];
}

static UIViewController *LCATFindMyAppsHostController(UIViewController *vc) {
    if (!vc || !vc.isViewLoaded || !vc.view.window || vc.view.hidden) return nil;
    if ([vc isKindOfClass:LCATLauncherViewController.class]) return nil;
    if ([vc isKindOfClass:UITabBarController.class]) {
        return LCATFindMyAppsHostController(((UITabBarController *)vc).selectedViewController);
    }
    if ([vc isKindOfClass:UINavigationController.class]) {
        UINavigationController *nav = (UINavigationController *)vc;
        UIViewController *top = nav.topViewController;
        if (!top || nav.viewControllers.count != 1) return nil;
        NSString *clsName = NSStringFromClass(top.class);
        // 旧版 HostingController / 新版 LCAppListViewController 两路；
        // 单页导航守卫（count==1）在上，推入详情页不挂载；标题守卫在下。
        if (![clsName containsString:@"HostingController"] &&
            !LCATIsNativeAppListController(top)) return nil;
        NSString *title = top.navigationItem.title ?: nav.navigationBar.topItem.title;
        NSString *expectedTitle = [LCATHostBridge localizedMyAppsTitle];
        // 精确类名已足够区分源页/详情页，新版标题文案未知时不靠标题卡；
        // HostingController 路仍走原标题守卫（源页同为 HostingController）。
        BOOL titleOK = (LCATIsNativeAppListController(top) ||
                        title.length == 0 ||
                        [title isEqualToString:expectedTitle] ||
                        [title isEqualToString:@"App"] ||
                        [title isEqualToString:@"Apps"] ||
                        [title isEqualToString:@"My Apps"] ||
                        [title isEqualToString:@"我的应用"]);
        return titleOK ? top : nil;
    }
    // 新版若 LCAppListViewController 直接挂 tab/容器（不在导航里）也认；
    // 在导航里时上面已按单页守卫处理，推入详情页走不到这里。
    if (LCATIsNativeAppListController(vc)) return vc;
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *found = LCATFindMyAppsHostController(child);
        if (found) return found;
    }
    return nil;
}

static UIViewController *LCATActiveLeafController(UIViewController *vc) {
    if (!vc) return nil;
    if ([vc isKindOfClass:UITabBarController.class]) {
        return LCATActiveLeafController(((UITabBarController *)vc).selectedViewController);
    }
    if ([vc isKindOfClass:UINavigationController.class]) {
        return LCATActiveLeafController(((UINavigationController *)vc).topViewController);
    }
    if (vc.childViewControllers.count == 1) {
        return LCATActiveLeafController(vc.childViewControllers.firstObject);
    }
    return vc;
}

static void LCATDiscoveryTick(BOOL forceSync) {
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;

    NSHashTable<LCATLauncherViewController *> *visibleLaunchers = [NSHashTable weakObjectsHashTable];
    BOOL multitaskGuestOnScreen = NO;
    BOOL builtInManaged = LCATIsBuiltInHostManaged();
    BOOL builtInEnabled = LCATIsBuiltInThemeEnabled();
    // Idle power saving (LCAnimeTheme v1.4.3): with the built-in theme
    // switched back to the vanilla UI and no launcher alive, there is
    // nothing to suspend or resume, so skip the multitask guest scan.
    // A pending suspend/resume transition still scans until it settles.
    BOOL checkMultitask = (!builtInManaged || builtInEnabled ||
                           LCATActiveLaunchers.count > 0 || LCATMultitaskSuspended);

    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (scene.activationState == UISceneActivationStateUnattached || scene.activationState == UISceneActivationStateBackground) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *window in ws.windows) {
            if (window.hidden || window.alpha < 0.01 || window.windowLevel != UIWindowLevelNormal) continue;
            if (checkMultitask && [LCATHostBridge isMultitaskGuestVisibleInWindow:window]) {
                multitaskGuestOnScreen = YES;
            }
            UIViewController *leaf = LCATActiveLeafController(window.rootViewController);
            BOOL needsBeautifyRefresh = (forceSync || leaf != LCATLastObservedLeafVC || builtInEnabled != LCATLastObservedBeautifyState);
            // Skip the redundant host-controller tree search in built-in
            // mode when nothing changed; standalone mode still needs the
            // host every tick to keep the overlay mounted on top.
            UIViewController *host = (!builtInManaged || needsBeautifyRefresh)
                ? LCATFindMyAppsHostController(window.rootViewController)
                : nil;
            if (!multitaskGuestOnScreen && needsBeautifyRefresh) {
                LCATLastObservedLeafVC = leaf;
                LCATLastObservedBeautifyState = builtInEnabled;
                // Beautify secondary pages (Sources, Tweaks, Settings & pushed detail views) only when VC or state changes
                [[LCATPageBeautifier shared] refreshWindow:window skippingViewController:host];
            } else {
                [[LCATPageBeautifier shared] syncBarsIfNeededInWindow:window];
            }

            if (builtInManaged) {
                // LiveContainer Ultimate-ThemeMod natively embeds LCATLauncherViewController on Frame 0
                // inside LCAppListView (zero vanilla flash). Never mount a duplicate overlay.
                // Theme switched back to vanilla: skip the launcher search too.
                LCATLauncherViewController *nativeLauncher = builtInEnabled ? LCATFindExistingLauncher(window.rootViewController) : nil;
                if (nativeLauncher && builtInEnabled) {
                    [LCATActiveLaunchers addObject:nativeLauncher];
                    [visibleLaunchers addObject:nativeLauncher];
                }
                LCATStopPreCommitObserverIfNeeded();
                continue;
            }

            if (!host) continue;

            LCATLauncherViewController *launcher = objc_getAssociatedObject(host, kLCATOverlayAssocKey);
            if (launcher && launcher.view.superview != host.view) {
                objc_setAssociatedObject(host, kLCATOverlayAssocKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                launcher = nil;
            }
            if (launcher) {
                if (host.view.subviews.lastObject != launcher.view) {
                    [host.view bringSubviewToFront:launcher.view];
                }
                [visibleLaunchers addObject:launcher];
                continue;
            }

            launcher = [LCATLauncherViewController new];
            [host addChildViewController:launcher];
            launcher.view.frame = host.view.bounds;
            launcher.view.translatesAutoresizingMaskIntoConstraints = NO;
            [host.view addSubview:launcher.view];
            [NSLayoutConstraint activateConstraints:@[
                [launcher.view.leadingAnchor constraintEqualToAnchor:host.view.leadingAnchor],
                [launcher.view.trailingAnchor constraintEqualToAnchor:host.view.trailingAnchor],
                [launcher.view.topAnchor constraintEqualToAnchor:host.view.topAnchor],
                [launcher.view.bottomAnchor constraintEqualToAnchor:host.view.bottomAnchor]
            ]];
            [launcher didMoveToParentViewController:host];
            // Synchronously flush Frame-0 layout BEFORE Core Animation commits the first frame to display!
            [host.view layoutIfNeeded];
            [launcher.view layoutIfNeeded];

            objc_setAssociatedObject(host, kLCATOverlayAssocKey, launcher, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [LCATActiveLaunchers addObject:launcher];
            [visibleLaunchers addObject:launcher];
            LCATStopPreCommitObserverIfNeeded();
            LCATLog(@"Mounted LCAnimeTheme on LiveContainer host after %.0f ms (LC=%@, secondary=%d)",
                    (CFAbsoluteTimeGetCurrent() - LCATBootTimestamp) * 1000.0,
                    [LCATHostBridge detectedLiveContainerVersion],
                    [LCATHostBridge isSecondaryLiveContainer]);
        }
    }

    // Automatically suspend video whenever a LiveProcess multitask guest is open!
    if (multitaskGuestOnScreen && !LCATMultitaskSuspended) {
        LCATMultitaskSuspended = YES;
        LCATLog(@"Multitask guest detected; suspending theme effects for full game performance");
        for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
            // Suspend effects only -- purging here removed the theme
            // background as soon as any app opened.
            [vc suspendForBackgroundOrMultitask:NO];
        }
        [[LCATPageBeautifier shared] suspendAndPurgeTextures:NO];
    } else if (!multitaskGuestOnScreen && LCATMultitaskSuspended) {
        LCATMultitaskSuspended = NO;
        [[LCATPageBeautifier shared] resumeIfNeeded];
        for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
            // Resume all, not only launchers visible on this exact tick:
            // missing this one transition left the background stripped.
            [vc resumeForForeground];
        }
    }

    // LC三合一: guest multitask on screen -> theme stays fully suspended,
    // skip launcher sync/refresh so it cannot fight the switcher module.
    if (multitaskGuestOnScreen) return;

    for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
        if ([visibleLaunchers containsObject:vc]) {
            if (vc.wasAway) {
                vc.wasAway = NO;
                [vc refreshApps];
            }
            // Resume unconditionally (self-guarding): a multitask guest can
            // cover/leave without the launcher ever disappearing, so wasAway
            // alone never triggered the background restore.
            if (!LCATMultitaskSuspended) [vc resumeForForeground];
            [vc syncWithHostNavigationGeometry];
        } else {
            if (!vc.wasAway) {
                vc.wasAway = YES;
                [vc suspendForBackgroundOrMultitask:NO];
            }
        }
    }
}

static void LCATScheduleSettleBurst(void) {
    LCATSettleBurstRemaining = 4;
    if (LCATSteadyTimer && LCATSteadyTimer.timeInterval <= 0.20) return;
    [LCATSteadyTimer invalidate];
    LCATSteadyTimer = [NSTimer scheduledTimerWithTimeInterval:0.18 repeats:YES block:^(NSTimer *t) {
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
            [t invalidate];
            LCATSteadyTimer = nil;
            return;
        }
        LCATDiscoveryTick(YES);
        LCATSettleBurstRemaining--;
        if (LCATSettleBurstRemaining <= 0) {
            [t invalidate];
            LCATSteadyTimer = nil;
            // Switched back to the vanilla UI with no launcher alive:
            // stop steady polling entirely (LCAnimeTheme v1.4.3). The
            // burst above and the window/scene notifications still run
            // an immediate tick, so re-enabling the theme or switching
            // layout stays same-frame; only the idle guard slows down.
            if (LCATIsBuiltInHostManaged() && !LCATIsBuiltInThemeEnabled() && LCATActiveLaunchers.count == 0) {
                return;
            }
            // Transition to low-power 3.5s guard timer with coalescing tolerance; idle ticks skip heavy tree walks
            LCATSteadyTimer = [NSTimer scheduledTimerWithTimeInterval:3.5 repeats:YES block:^(NSTimer *idleTimer) {
                LCATDiscoveryTick(NO);
            }];
            LCATSteadyTimer.tolerance = 1.0;
        }
    }];
    LCATSteadyTimer.tolerance = 0.05;
}

static void LCATPrewarmColdLaunchMedia(void) {
    // Runs concurrently right at dlopen time (BEFORE UIApplicationMain starts!) so wallpaper
    // finish decoding while LiveContainerSwiftUIApp.init() scans installed apps — ready synchronously on Frame 0!
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            LCATSettingsStore *s = [LCATSettingsStore shared];
            if (LCATIsBuiltInHostManaged()) {
                if (!LCATIsBuiltInThemeEnabled()) return;
            } else if (s.layoutMode == LCATLayoutModeNativeList) {
                return;
            }
            NSString *bgRel = s.portraitBackgroundPath ?: s.landscapeBackgroundPath;
            if (bgRel.length > 0 && LCATIsSafeRelativePath(bgRel)) {
                NSString *bgFull = [LCATSubdirectory(@"Backgrounds") stringByAppendingPathComponent:bgRel];
                LCATPrewarmImageAtPath(bgFull, 1920.0);
            }
        }
    });
}

extern BOOL LCStrengthenConflictDetected(void);
__attribute__((constructor))
static void LCAnimeThemeInitialize(void) {
    if (LCStrengthenConflictDetected()) return;
    @autoreleasepool {
        // CRITICAL HOST GUARD: Immediately exit with ZERO memory / timer / audio overhead inside any Guest game!
        if (![LCATHostBridge isLiveContainerHostUI]) {
            return;
        }
        // Install lightweight weak tracker on LCAppInfo -initWithBundlePath: BEFORE LiveContainerSwiftUIMain()
        // so JIT / TweakFolder / Script toggles update LiveContainer's live in-memory LCAppInfo immediately!
        [LCATHostBridge installLiveAppInfoTrackerIfAvailable];
        LCATBootTimestamp = CFAbsoluteTimeGetCurrent();
        // 宿主原版列表时强制桌面网格只在显示层走 effectiveLayoutMode，
        // 不写回保存的布局值（用户保存的原版列表选择保留）。
        // Start decoding wallpaper immediately while LiveContainer is booting!
        LCATPrewarmColdLaunchMedia();

        dispatch_async(dispatch_get_main_queue(), ^{
            LCATActiveLaunchers = [NSHashTable weakObjectsHashTable];
            (void)[LCATSettingsStore shared];

            LCATLog(@"Host gate passed: %@ v%@ (%@) on LiveContainer %@; live LCAppInfo tracker ready",
                    LCATLoadedDylibName(), LCAT_VERSION, LCAT_BUILD_COMMIT, [LCATHostBridge detectedLiveContainerVersion]);

            // Pre-commit CFRunLoopObserver: order 贴在 CoreAnimation 提交
            // (2000000) 之前一格，本轮 SwiftUI 新建的界面（含原生搜索栏）
            // 先被挂载/摘除再提交上屏，不闪一帧；挂载完成即自摘。
            LCATPreCommitObserver = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault,
                kCFRunLoopBeforeWaiting,
                true,
                1999999,
                ^(CFRunLoopObserverRef observer, CFRunLoopActivity activity) {
                    LCATDiscoveryTick(YES);
                    if (LCATActiveLaunchers.count > 0 || (CFAbsoluteTimeGetCurrent() - LCATBootTimestamp) > 2.5) {
                        LCATStopPreCommitObserverIfNeeded();
                    }
                });
            if (LCATPreCommitObserver) {
                CFRunLoopAddObserver(CFRunLoopGetMain(), LCATPreCommitObserver, kCFRunLoopCommonModes);
            }

            LCATDiscoveryTick(YES);
            LCATScheduleSettleBurst();

            NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
            // Synchronous Frame-0 window visibility hooks
            [nc addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                LCATDiscoveryTick(YES);
                LCATScheduleSettleBurst();
            }];
            [nc addObserverForName:UIWindowDidBecomeKeyNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                LCATDiscoveryTick(YES);
                LCATScheduleSettleBurst();
            }];
            [nc addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                [[LCATSettingsStore shared] refreshAutoDayNightThemeIfNeeded];
                LCATDiscoveryTick(YES);
                LCATScheduleSettleBurst();
            }];
            [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
                    [vc suspendForBackgroundOrMultitask:NO];
                }
            }];
            [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                // Stop timers, video & gyro cleanly on background.
                [LCATSteadyTimer invalidate];
                LCATSteadyTimer = nil;
                for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
                    [vc suspendForBackgroundOrMultitask:NO];
                }
                [[LCATPageBeautifier shared] suspendAndPurgeTextures:NO];
            }];
            [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                // 后台期间可能已跨过日夜时段，回前台补一次自动识别判定。
                [[LCATSettingsStore shared] refreshAutoDayNightThemeIfNeeded];
                LCATDiscoveryTick(YES);
                LCATScheduleSettleBurst();
                if (!LCATMultitaskSuspended) {
                    [[LCATPageBeautifier shared] resumeIfNeeded];
                    for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
                        [vc refreshApps];
                        [vc resumeForForeground];
                    }
                }
            }];
            [nc addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
                    [vc handleMemoryWarningCleanup];
                }
                [[LCATPageBeautifier shared] suspendAndPurgeTextures:YES];
                LCATPurgePrewarmedImages();
            }];
            [nc addObserverForName:LCATPrepareForGameLaunchNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                // Keep decoded wallpaper: purging on launch stripped the
                // theme background (memory-warning purge above still applies).
                [[LCATPageBeautifier shared] suspendAndPurgeTextures:NO];
            }];
            // 点空白/坞房子回列表（showHome 已隐藏全部任务窗口）：
            // 立刻清 suspended 并恢复自定义背景，不等发现轮询判定
            // guest 是否离屏——容器残留误判时背景会一直不回来。
            [nc addObserverForName:@"LCOrbitMultitaskDidShowHome" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                LCATMultitaskSuspended = NO;
                [[LCATPageBeautifier shared] resumeIfNeeded];
                for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
                    [vc resumeForForeground];
                }
                LCATDiscoveryTick(YES);
                LCATScheduleSettleBurst();
            }];
            [nc addObserverForName:NSProcessInfoPowerStateDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:[LCATSettingsStore shared]];
            }];
            [nc addObserverForName:@"LCUltimateBuiltInThemeModeDidChange" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                [[LCATPageBeautifier shared] reloadAllActiveBackdrops];
                LCATDiscoveryTick(YES);
                LCATScheduleSettleBurst();
            }];
        });
    }
}
