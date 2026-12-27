// LCAppUpdater — constructor, host-UI detection, and lifecycle.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterCore.h"
#import "LCUpdaterService.h"
#import "LCUpdaterUI.h"
#import "LCUpdaterEntry.h"
#import "LCUpdaterNotifications.h"
#import "LCATCommon.h"
#import <objc/message.h>
#import <objc/runtime.h>

static void LCInstallAppBundleRemoveGuard(void);
typedef id (*LCIdImp)(id, SEL);
typedef bool (*LCBoolImp)(id, SEL);

static id LCCallClass(Class cls, SEL sel) {
    if (!cls || !sel || ![cls respondsToSelector:sel]) {
        return nil;
    }
    return ((LCIdImp)objc_msgSend)(cls, sel);
}

BOOL LCUpdaterIsHostUI(void) {
    Class defaults = [NSUserDefaults class];
    SEL liveSel = NSSelectorFromString(@"isLiveProcess");
    if (![defaults respondsToSelector:liveSel]) {
        return NO;
    }
    if (((LCBoolImp)objc_msgSend)(defaults, liveSel)) {
        return NO;
    }
    SEL sideSel = NSSelectorFromString(@"isSideStore");
    if ([defaults respondsToSelector:sideSel] && ((LCBoolImp)objc_msgSend)(defaults, sideSel)) {
        return NO;
    }
    id guest = LCCallClass(defaults, NSSelectorFromString(@"guestAppInfo"));
    if ([guest isKindOfClass:[NSDictionary class]]) {
        for (id key in (NSDictionary *)guest) if (![key isEqual:@"LCTweakFolder"]) return NO;
    }
    // 1.5.4: LCGridLayout's LGHost() gate. lcGuestAppId is set to the
    // guest bundle ID whenever a guest app is loaded in-process
    // (LCBootstrap invokeAppMain), even when guestAppInfo is empty, so
    // it is the reliable guest indicator. The guestAppInfo check above
    // stays as defence in depth.
    id guestId = LCCallClass(defaults, NSSelectorFromString(@"lcGuestAppId"));
    if ([guestId isKindOfClass:[NSString class]] && [(NSString *)guestId length] > 0) {
        return NO;
    }
    id hostBundle = LCCallClass(defaults, NSSelectorFromString(@"lcMainBundle"));
    if (![hostBundle isKindOfClass:[NSBundle class]]) {
        return NO;
    }
    if (![[(NSBundle *)hostBundle bundlePath] isEqualToString:[NSBundle mainBundle].bundlePath]) {
        return NO;
    }
    return YES;
}

UIWindowScene *LCUpdaterActiveScene(void) {
    if (@available(iOS 13.0, *)) {
        UIWindowScene *fallback = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            if (windowScene.activationState == UISceneActivationStateForegroundActive) {
                return windowScene;
            }
            if (!fallback && windowScene.activationState == UISceneActivationStateForegroundInactive) {
                fallback = windowScene;
            }
        }
        return fallback;
    }
    return nil;
}

UIViewController *LCUpdaterHostTopViewController(void) {
    UIWindowScene *scene = LCUpdaterActiveScene();
    if (!scene) {
        return nil;
    }
    UIWindow *host = nil;
    for (UIWindow *window in scene.windows) {
        if (window.hidden || !window.rootViewController) {
            continue;
        }
        if (window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        host = window;
        if (window.isKeyWindow) {
            break;
        }
    }
    UIViewController *controller = host.rootViewController;
    while (controller.presentedViewController) {
        controller = controller.presentedViewController;
    }
    return controller;
}

NSString *LCUpdaterHostURLScheme(void) {
    id scheme = LCCallClass([NSUserDefaults class], NSSelectorFromString(@"lcAppUrlScheme"));
    if ([scheme isKindOfClass:[NSString class]] && [(NSString *)scheme length] > 0) {
        return (NSString *)scheme;
    }
    return @"livecontainer";
}

NSString *LCUpdaterAppGroupPath(void) {
    id path = LCCallClass([NSUserDefaults class], NSSelectorFromString(@"lcAppGroupPath"));
    if ([path isKindOfClass:[NSString class]] && [(NSString *)path length] > 0) {
        return (NSString *)path;
    }
    Class utils = NSClassFromString(@"LCSharedUtils");
    id url = LCCallClass(utils, NSSelectorFromString(@"appGroupPath"));
    if ([url isKindOfClass:[NSURL class]]) {
        return [(NSURL *)url path];
    }
    return nil;
}

NSString *LCUpdaterHomePath(void) {
    const char *home = getenv("LC_HOME_PATH");
    if (home && home[0]) {
        return [NSString stringWithUTF8String:home];
    }
    NSString *nsHome = NSHomeDirectory();
    return nsHome.length ? nsHome : @"/";
}

@implementation LCUpdaterCore {
    NSMutableArray *_observers;
    BOOL _started;
    NSDate *_lastBackgroundRefresh;
}

+ (instancetype)sharedCore {
    static LCUpdaterCore *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterCore alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _observers = [NSMutableArray array];
    }
    return self;
}

- (void)start {
    NSAssert([NSThread isMainThread], @"LCUpdaterCore must start on the main thread");
    if (_started || !LCUpdaterIsHostUI()) {
        return;
    }
    _started = YES;
    LCInstallAppBundleRemoveGuard();
    // 1.3.0: the pill can no longer be hidden, so a stale OFF can never lock
    // the user out again. Delete the old key on every start (cheap, idempotent).
    LCUpdaterClearLegacyFloatingButtonPreference();
    // The 1.2.4 virtual .app entry is dead without its launch hooks (removed
    // in 1.2.5); keep deleting the leftover so tapping it cannot strand the
    // user on a guest launch that goes nowhere. The always-on pill is the
    // entry now, with long-press on the tab bar as backup.
    LCUpdaterRemoveLegacyEntryApp();
    [[LCUpdaterUI sharedUI] installOverlay];
    // An Update-All batch interrupted by a host restart resumes here.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (LCUpdaterIsHostUI()) { LCUpdaterResumeAutoInstallChainIfNeeded(); }
    });
    // 1.5.17: paint from the shared on-disk source caches first (no network),
    // then let the cache-respecting refresh below update the stale sources.
    [[LCUpdaterService sharedService] loadCachedSnapshotWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        if (snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        }
    }];
    [self refreshInBackground];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    NSArray<NSNotificationName> *names = @[
        UIApplicationDidBecomeActiveNotification,
        UIApplicationWillEnterForegroundNotification,
        UIWindowDidBecomeVisibleNotification,
        UISceneDidActivateNotification,
        UISceneWillEnterForegroundNotification
    ];
    __weak typeof(self) weakSelf = self;
    for (NSNotificationName name in names) {
        id token = [center addObserverForName:name object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *note) {
            LCUpdaterCore *core = weakSelf;
            if (!core || !LCUpdaterIsHostUI()) {
                return;
            }
            [[LCUpdaterUI sharedUI] installOverlay];
            LCUpdaterResumeAutoInstallChainIfNeeded();
            if (![name isEqualToString:UIWindowDidBecomeVisibleNotification]) {
                [core refreshInBackground];
            }
        }];
        if (token) {
            [_observers addObject:token];
        }
    }
}

- (void)refreshInBackground {
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    NSDate *last = _lastBackgroundRefresh;
    if (last && [[NSDate date] timeIntervalSinceDate:last] < 120) {
        return;
    }
    _lastBackgroundRefresh = [NSDate date];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllIfNeededWithCompletion:^(__unused LCUpdaterSnapshot *snapshot) {
        LCUpdaterCore *core = weakSelf;
        if (!core) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        LCUpdaterEvaluateUpdateNotification();
    }];
}

@end

// LiveContainer replace path (LCAppListView installIpaFile): when the
// chosen option is replace it does try fm.removeItem(at: outputFolder)
// and any throw aborts the whole install with “未能移除 <bundle>.app”.
// Two real cases throw even though replacing is correct:
//  1. Plugin uninstall deleted the bundle files but LC's in-memory app
//     list still holds the old app, so reinstall picks replace and tries
//     to remove a folder that no longer exists.
//  2. The old bundle is still there but IPA contents are read-only
//     (0555/0444), so plain removeItem cannot unlink children.
// Narrow guard, only for <something>.app directly under an Applications
// folder: already-gone counts as removed; on failure make the tree
// owner-writable and retry the original implementation once.
typedef BOOL (*LCRemoveItemIMP)(id, SEL, id, NSError **);
static LCRemoveItemIMP LCOriginalRemoveItemAtURL = NULL;
static LCRemoveItemIMP LCOriginalRemoveItemAtPath = NULL;

static BOOL LCIsInstalledAppBundlePath(NSString *path) {
    if (![path isKindOfClass:NSString.class] || path.length == 0) return NO;
    if ([path.pathExtension caseInsensitiveCompare:@"app"] != NSOrderedSame) return NO;
    NSString *parent = path.stringByDeletingLastPathComponent.lastPathComponent;
    return [parent caseInsensitiveCompare:@"Applications"] == NSOrderedSame;
}

static BOOL LCRemoveInstalledAppBundle(id fm, SEL sel, id target,
                                       NSString *path, NSError **error,
                                       LCRemoveItemIMP original) {
    if (!LCIsInstalledAppBundlePath(path)) {
        return original(fm, sel, target, error);
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (error) *error = nil;
        return YES;
    }
    NSError *firstError = nil;
    if (original(fm, sel, target, &firstError)) return YES;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (error) *error = nil;
        return YES;
    }
    LCATMakeTreeOwnerWritable(path);
    NSError *retryError = nil;
    if (original(fm, sel, target, &retryError)) return YES;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (error) *error = nil;
        return YES;
    }
    if (error) *error = retryError ?: firstError;
    return NO;
}

static BOOL LCRemoveItemAtURLHook(id fm, SEL sel, NSURL *url, NSError **error) {
    return LCRemoveInstalledAppBundle(fm, sel, url,
                                      [url isKindOfClass:NSURL.class] ? url.path : nil,
                                      error, LCOriginalRemoveItemAtURL);
}
static BOOL LCRemoveItemAtPathHook(id fm, SEL sel, NSString *path, NSError **error) {
    return LCRemoveInstalledAppBundle(fm, sel, path, path,
                                      error, LCOriginalRemoveItemAtPath);
}

static void LCInstallAppBundleRemoveGuard(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = [NSFileManager class];
        Method urlMethod = class_getInstanceMethod(cls, @selector(removeItemAtURL:error:));
        Method pathMethod = class_getInstanceMethod(cls, @selector(removeItemAtPath:error:));
        if (urlMethod) {
            LCOriginalRemoveItemAtURL = (LCRemoveItemIMP)method_getImplementation(urlMethod);
            method_setImplementation(urlMethod, (IMP)LCRemoveItemAtURLHook);
        }
        if (pathMethod) {
            LCOriginalRemoveItemAtPath = (LCRemoveItemIMP)method_getImplementation(pathMethod);
            method_setImplementation(pathMethod, (IMP)LCRemoveItemAtPathHook);
        }
    });
}

// LCStrengthen 合并：旧插件同时加载时，整个 dylib 保持停用，避免重复 Hook 递归。
extern BOOL LCStrengthenConflictDetected(void);

__attribute__((constructor))
static void LCAppUpdaterEntry(void) {
    if (LCStrengthenConflictDetected()) {
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    LCInstallAppBundleRemoveGuard();
    // Remove the old virtual .app before LiveContainer scans Documents/Applications.
    // The always-on floating Apps-page button is the entry now (1.3.0).
    LCUpdaterClearLegacyFloatingButtonPreference();
    LCUpdaterClearStaleEntrySelection();
    LCUpdaterRemoveLegacyEntryApp();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!LCUpdaterIsHostUI()) {
            return;
        }
        [[LCUpdaterCore sharedCore] start];
    });
}
