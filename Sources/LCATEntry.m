// LCAnimeTheme entry point: strict host-only guard, zero method swizzling,
// Frame-0 pre-commit synchronous mounting + dlopen-time wallpaper/mascot prewarm,
// full compatibility with LiveContainer, Live2/3, SideStore, LCFloatingMenu, LCQuickLaunch, and iOS 15-27.
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import "LCATCommon.h"
#import "LCATHostBridge.h"
#import "LCATThemeModel.h"
#import "LCATBackgroundEngine.h"
#import "LCATLauncherViewController.h"
#import "LCATAudioAndMascot.h"
#import "LCATPageBeautifier.h"
#import "LCATThemePackManager.h"

static BOOL LCATIsBuiltInHostManaged(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
}

static BOOL LCATIsBuiltInThemeEnabled(void) {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    if ([ud objectForKey:@"LCUltimateBuiltInAnimeThemeEnabled"] == nil) return YES;
    return [ud boolForKey:@"LCUltimateBuiltInAnimeThemeEnabled"];
}

static void LCATAutoInstallBundledDefaultThemeIfNeeded(void) {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    if ([ud boolForKey:@"LCATBundledDefaultThemeInstalled"]) return;
    NSString *packPath = [[NSBundle mainBundle] pathForResource:@"KanameRana_Default" ofType:@"lctheme"];
    if (packPath.length == 0) return;
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (store.portraitBackgroundPath.length > 0 || store.landscapeBackgroundPath.length > 0) {
        [ud setBool:YES forKey:@"LCATBundledDefaultThemeInstalled"];
        return;
    }
    NSURL *packURL = [NSURL fileURLWithPath:packPath];
    NSError *err = nil;
    LCATThemePackInspection *inspection = [LCATThemePackManager inspectThemePackAtURL:packURL error:&err];
    if (inspection && [LCATThemePackManager applyInspectedThemePack:inspection error:&err]) {
        [ud setBool:YES forKey:@"LCATBundledDefaultThemeInstalled"];
        LCATLog(@"Auto-installed bundled default theme pack: %@", inspection.packName);
    }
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
        if (![clsName containsString:@"HostingController"]) return nil;
        NSString *title = top.navigationItem.title ?: nav.navigationBar.topItem.title;
        NSString *expectedTitle = [LCATHostBridge localizedMyAppsTitle];
        BOOL titleOK = (title.length == 0 ||
                        [title isEqualToString:expectedTitle] ||
                        [title isEqualToString:@"App"] ||
                        [title isEqualToString:@"Apps"] ||
                        [title isEqualToString:@"My Apps"] ||
                        [title isEqualToString:@"我的应用"]);
        return titleOK ? top : nil;
    }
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
    BOOL builtInEnabled = LCATIsBuiltInThemeEnabled();

    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (scene.activationState == UISceneActivationStateUnattached || scene.activationState == UISceneActivationStateBackground) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *window in ws.windows) {
            if (window.hidden || window.alpha < 0.01 || window.windowLevel != UIWindowLevelNormal) continue;
            if ([LCATHostBridge isMultitaskGuestVisibleInWindow:window]) {
                multitaskGuestOnScreen = YES;
            }
            UIViewController *host = LCATFindMyAppsHostController(window.rootViewController);
            UIViewController *leaf = LCATActiveLeafController(window.rootViewController);
            if (!multitaskGuestOnScreen && (forceSync || leaf != LCATLastObservedLeafVC || builtInEnabled != LCATLastObservedBeautifyState)) {
                LCATLastObservedLeafVC = leaf;
                LCATLastObservedBeautifyState = builtInEnabled;
                // Beautify secondary pages (Sources, Tweaks, Settings & pushed detail views) only when VC or state changes
                [[LCATPageBeautifier shared] refreshWindow:window skippingViewController:host];
            }

            if (LCATIsBuiltInHostManaged()) {
                // LiveContainer Ultimate-ThemeMod natively embeds LCATLauncherViewController on Frame 0
                // inside LCAppListView (zero vanilla flash). Never mount a duplicate overlay.
                LCATLauncherViewController *nativeLauncher = LCATFindExistingLauncher(window.rootViewController);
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

    // Automatically suspend heavy particles / video / BGM whenever a LiveProcess multitask guest is open!
    if (multitaskGuestOnScreen && !LCATMultitaskSuspended) {
        LCATMultitaskSuspended = YES;
        LCATLog(@"Multitask guest detected; suspending theme effects & BGM for full game performance");
        for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
            [vc suspendForBackgroundOrMultitask:YES];
        }
        [[LCATPageBeautifier shared] suspendAndPurgeTextures:YES];
        LCATPurgePrewarmedImages();
    } else if (!multitaskGuestOnScreen && LCATMultitaskSuspended) {
        LCATMultitaskSuspended = NO;
        [[LCATPageBeautifier shared] resumeIfNeeded];
        for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
            if ([visibleLaunchers containsObject:vc]) [vc resumeForForeground];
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
                if (!LCATMultitaskSuspended) [vc resumeForForeground];
                [vc syncWithHostNavigationGeometry];
            } else {
                [vc syncWithHostNavigationGeometry];
            }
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
            // Transition to low-power 0.5s guard timer with coalescing tolerance; idle ticks skip heavy tree walks
            LCATSteadyTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *idleTimer) {
                LCATDiscoveryTick(NO);
            }];
            LCATSteadyTimer.tolerance = 0.2;
        }
    }];
    LCATSteadyTimer.tolerance = 0.05;
}

static void LCATPrewarmColdLaunchMedia(void) {
    // Runs concurrently right at dlopen time (BEFORE UIApplicationMain starts!) so wallpaper & mascot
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
            if (s.mascotEnabled && s.mascotImagePath.length > 0 && LCATIsSafeRelativePath(s.mascotImagePath)) {
                NSString *mFull = [LCATSubdirectory(@"Mascot") stringByAppendingPathComponent:s.mascotImagePath];
                LCATPrewarmImageAtPath(mFull, 900.0);
            }
        }
    });
}

__attribute__((constructor))
static void LCAnimeThemeInitialize(void) {
    @autoreleasepool {
        // CRITICAL HOST GUARD: Immediately exit with ZERO memory / timer / audio overhead inside any Guest game!
        if (![LCATHostBridge isLiveContainerHostUI]) {
            return;
        }
        // Install lightweight weak tracker on LCAppInfo -initWithBundlePath: BEFORE LiveContainerSwiftUIMain()
        // so JIT / TweakFolder / Script toggles update LiveContainer's live in-memory LCAppInfo immediately!
        [LCATHostBridge installLiveAppInfoTrackerIfAvailable];
        LCATBootTimestamp = CFAbsoluteTimeGetCurrent();
        // Auto-install bundled default theme pack on first boot (if present in built-in edition)
        LCATAutoInstallBundledDefaultThemeIfNeeded();
        // Auto-heal stale NativeList layout persisted from older builds in host-managed mode
        if (LCATIsBuiltInHostManaged()) {
            LCATSettingsStore *st = [LCATSettingsStore shared];
            if (st.layoutMode == LCATLayoutModeNativeList) {
                st.layoutMode = LCATLayoutModeDesktopGrid;
                [st saveAndNotify];
            }
        }
        // Start decoding wallpaper & mascot immediately while LiveContainer is booting!
        LCATPrewarmColdLaunchMedia();

        dispatch_async(dispatch_get_main_queue(), ^{
            LCATActiveLaunchers = [NSHashTable weakObjectsHashTable];
            (void)[LCATSettingsStore shared];

            LCATLog(@"Host gate passed: %@ v%@ (%@) on LiveContainer %@; live LCAppInfo tracker ready",
                    LCATLoadedDylibName(), LCAT_VERSION, LCAT_BUILD_COMMIT, [LCATHostBridge detectedLiveContainerVersion]);

            // Pre-commit CFRunLoopObserver (order 0 < CoreAnimation's 2000000 commit order):
            // Intercepts the exact runloop turn SwiftUI creates LCAppListView and mounts LCAnimeTheme
            // BEFORE Frame 0 is ever pushed to the GPU, then self-removes immediately!
            LCATPreCommitObserver = CFRunLoopObserverCreateWithHandler(
                kCFAllocatorDefault,
                kCFRunLoopBeforeWaiting,
                true,
                0,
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
                LCATDiscoveryTick(YES);
                LCATScheduleSettleBurst();
            }];
            [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
                    [vc suspendForBackgroundOrMultitask:NO];
                }
            }];
            [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                // Stop timers & all animations, particles, video, gyro & BGM cleanly on background.
                [LCATSteadyTimer invalidate];
                LCATSteadyTimer = nil;
                for (LCATLauncherViewController *vc in LCATActiveLaunchers) {
                    [vc suspendForBackgroundOrMultitask:NO];
                }
                [[LCATPageBeautifier shared] suspendAndPurgeTextures:NO];
            }];
            [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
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
                [[LCATPageBeautifier shared] suspendAndPurgeTextures:YES];
                LCATPurgePrewarmedImages();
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
