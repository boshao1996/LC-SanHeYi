// LCAppUpdater — optional local notification for background update
// checks. Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterNotifications.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterService.h"
#import "LCUpdaterTweaks.h"
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

NSString * const LCUpdaterNotifyUpdatesDefaultsKey =
    @"LCAppUpdaterNotifyUpdates";
/// Transient dedupe state, deliberately not in the config-backup
/// whitelist: restoring a backup must not suppress a notification
/// for updates this device has never announced.
static NSString * const kLastNotifiedFingerprintKey =
    @"LCAppUpdaterLastNotifiedUpdateSet";
static NSString * const kNotificationIdentifier =
    @"LCAppUpdater.updates";

BOOL LCUpdaterNotifyUpdatesEnabled(void) {
    return [[NSUserDefaults standardUserDefaults]
        boolForKey:LCUpdaterNotifyUpdatesDefaultsKey];
}

void LCUpdaterSetNotifyUpdatesEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
        forKey:LCUpdaterNotifyUpdatesDefaultsKey];
}

/// Foreground presentation: without a delegate, iOS suppresses
/// banners while LiveContainer is in the foreground, so an update
/// alert scheduled from a foreground check was invisible. This
/// delegate presents our alert (banner/list/sound) and chains any
/// host delegate instead of clobbering it.
@interface LCUpdaterNotificationDelegate
    : NSObject <UNUserNotificationCenterDelegate>
@property (nonatomic, weak, nullable) id<UNUserNotificationCenterDelegate> hostDelegate;
+ (instancetype)sharedDelegate;
@end

@implementation LCUpdaterNotificationDelegate
+ (instancetype)sharedDelegate {
    static LCUpdaterNotificationDelegate *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterNotificationDelegate alloc] init];
    });
    return instance;
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    BOOL ours = [notification.request.identifier
        isEqualToString:kNotificationIdentifier];
    UNNotificationPresentationOptions oursOptions =
        UNNotificationPresentationOptionBanner |
        UNNotificationPresentationOptionList |
        UNNotificationPresentationOptionSound;
    id<UNUserNotificationCenterDelegate> host = self.hostDelegate;
    if ([host respondsToSelector:
            @selector(userNotificationCenter:willPresentNotification:withCompletionHandler:)]) {
        [host userNotificationCenter:center
             willPresentNotification:notification
               withCompletionHandler:^(UNNotificationPresentationOptions options) {
            completionHandler(ours ? (options | oursOptions) : options);
        }];
        return;
    }
    // No host decision: present ours, preserve the system's
    // foreground suppression for the host's own notifications.
    completionHandler(ours ? oursOptions
                           : UNNotificationPresentationOptionNone);
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))completionHandler {
    id<UNUserNotificationCenterDelegate> host = self.hostDelegate;
    if ([host respondsToSelector:
            @selector(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:)]) {
        [host userNotificationCenter:center
            didReceiveNotificationResponse:response
                     withCompletionHandler:completionHandler];
        return;
    }
    completionHandler();
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    openSettingsForNotification:(UNNotification *)notification {
    id<UNUserNotificationCenterDelegate> host = self.hostDelegate;
    if ([host respondsToSelector:
            @selector(userNotificationCenter:openSettingsForNotification:)]) {
        [host userNotificationCenter:center
            openSettingsForNotification:notification];
    }
}
@end

void LCUpdaterInstallUpdateNotificationDelegate(void) {
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    LCUpdaterNotificationDelegate *delegate =
        [LCUpdaterNotificationDelegate sharedDelegate];
    if (center.delegate == delegate) {
        return;
    }
    if (center.delegate != nil) {
        // Chain the host delegate; never clobber it.
        delegate.hostDelegate = center.delegate;
    }
    center.delegate = delegate;
}

void LCUpdaterUpdateNotificationAuthorization(
    void (^completion)(BOOL authorized, BOOL determined)) {
    [[UNUserNotificationCenter currentNotificationCenter]
        getNotificationSettingsWithCompletionHandler:
            ^(UNNotificationSettings *settings) {
        UNAuthorizationStatus status = settings.authorizationStatus;
        BOOL authorized =
            status == UNAuthorizationStatusAuthorized ||
            status == UNAuthorizationStatusProvisional ||
            status == UNAuthorizationStatusEphemeral;
        BOOL determined = status != UNAuthorizationStatusNotDetermined;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(authorized, determined);
            }
        });
    }];
}

void LCUpdaterRequestUpdateNotificationPermission(
    void (^completion)(BOOL granted)) {
    LCUpdaterInstallUpdateNotificationDelegate();
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    [center requestAuthorizationWithOptions:
        (UNAuthorizationOptionAlert | UNAuthorizationOptionSound |
         UNAuthorizationOptionBadge)
        completionHandler:^(BOOL granted, NSError * _Nullable error) {
            (void)error;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) {
                    completion(granted);
                }
            });
        }];
}

/// One evaluation posts at a time (main queue only): the fingerprint
/// is stored only after the async settings/add round-trip, so two
/// overlapping evaluations of the same set would otherwise both pass
/// the dedupe check and post twice. An evaluation that arrives while
/// one is in flight is replayed once it finishes, against the then
/// current set.
static BOOL kNotificationEvaluationInFlight = NO;
static BOOL kNotificationEvaluationPending = NO;

/// Coalescing: a background wave lands in legs — app refresh,
/// plugin check and tweak check each call LCUpdaterEvaluate… as
/// they finish, seconds apart. Evaluating each leg immediately
/// posted one notification per growing set (fingerprint changed
/// every leg). Instead every call (re)arms a ~3s debounce; only
/// the quiet-period expiry evaluates, once, against the whole set.
/// If a leg is still running at expiry, wait another interval
/// (bounded, so a hung check cannot suppress notifications
/// forever) rather than announcing a partial set.
static NSTimer *kNotificationDebounceTimer = nil;
static NSUInteger kNotificationDebounceWaits = 0;
static const NSTimeInterval kNotificationDebounceInterval = 3.0;
static const NSUInteger kNotificationDebounceMaxWaits = 10;

static void LCUpdaterEvaluateUpdateNotificationNow(void);

/// Background task held across the debounce + evaluation, so
/// backgrounding the app mid-debounce does not lose the alert.
/// The timer also runs in common modes, so it fires while the
/// run loop is tracking (scrolling, modal presentation).
// UIBackgroundTaskInvalid is an extern const, not a compile-time
// constant, so it cannot initialize a file-scope variable; track
// "held" separately instead of using it as the sentinel value.
static UIBackgroundTaskIdentifier kNotificationBackgroundTask;
static BOOL kNotificationBackgroundTaskHeld = NO;

static void LCUpdaterEndNotificationBackgroundTask(void) {
    if (kNotificationBackgroundTaskHeld) {
        kNotificationBackgroundTaskHeld = NO;
        [[UIApplication sharedApplication]
            endBackgroundTask:kNotificationBackgroundTask];
        kNotificationBackgroundTask = UIBackgroundTaskInvalid;
    }
}

static void LCUpdaterBeginNotificationBackgroundTask(void) {
    if (kNotificationBackgroundTaskHeld) {
        return;
    }
    kNotificationBackgroundTask = [[UIApplication sharedApplication]
        beginBackgroundTaskWithName:@"LCAppUpdater.UpdateAlerts"
                  expirationHandler:^{
        // Time is up: evaluate what we have now rather than losing
        // the alert with the suspended debounce timer.
        UIBackgroundTaskIdentifier expiring = kNotificationBackgroundTask;
        BOOL wasHeld = kNotificationBackgroundTaskHeld;
        kNotificationBackgroundTaskHeld = NO;
        kNotificationBackgroundTask = UIBackgroundTaskInvalid;
        if (kNotificationDebounceTimer) {
            [kNotificationDebounceTimer invalidate];
            kNotificationDebounceTimer = nil;
            kNotificationDebounceWaits = kNotificationDebounceMaxWaits;
            LCUpdaterEvaluateUpdateNotificationNow();
        }
        if (wasHeld && expiring != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:expiring];
        }
    }];
    kNotificationBackgroundTaskHeld =
        kNotificationBackgroundTask != UIBackgroundTaskInvalid;
}

static void LCUpdaterArmNotificationDebounce(void) {
    LCUpdaterBeginNotificationBackgroundTask();
    [kNotificationDebounceTimer invalidate];
    kNotificationDebounceTimer = [NSTimer
        timerWithTimeInterval:kNotificationDebounceInterval
                      repeats:NO
                        block:^(__unused NSTimer *timer) {
        kNotificationDebounceTimer = nil;
        LCUpdaterEvaluateUpdateNotificationNow();
    }];
    [[NSRunLoop mainRunLoop] addTimer:kNotificationDebounceTimer
                              forMode:NSRunLoopCommonModes];
}

static void LCUpdaterFinishNotificationEvaluation(void) {
    kNotificationEvaluationInFlight = NO;
    LCUpdaterEndNotificationBackgroundTask();
    if (kNotificationEvaluationPending) {
        kNotificationEvaluationPending = NO;
        LCUpdaterArmNotificationDebounce();
    }
}

void LCUpdaterEvaluateUpdateNotification(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterEvaluateUpdateNotification();
        });
        return;
    }
    if (!LCUpdaterNotifyUpdatesEnabled()) return;
    LCUpdaterInstallUpdateNotificationDelegate();
    if (kNotificationEvaluationInFlight) {
        kNotificationEvaluationPending = YES;
        return;
    }
    LCUpdaterArmNotificationDebounce();
}

/// YES when an empty update set can be trusted as "nothing
/// pending": every leg of the wave has finished successfully.
/// A partial/failed empty (source error, tweak/plugin check not
/// run yet or failed) must not clear the dedupe fingerprint —
/// clearing would renotify the same updates once the missing leg
/// lands.
static BOOL LCUpdaterUpdateSetIsAuthoritative(
    LCUpdaterSnapshot *snapshot) {
    if (!snapshot ||
        [LCUpdaterService sharedService].refreshInFlight) {
        return NO;
    }
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
        if (status.errorMessage.length) {
            return NO;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
        if (status.errorMessage.length) {
            return NO;
        }
    }
    // Local legs have no completion flags; snapshot errors above are
    // the authoritative-empty guard available here.
    return YES;
}

static NSString *LCUpdaterUpdateSetFingerprint(NSArray<NSString *> *identifiers) {
    if (!identifiers.count) return @"";
    return [[identifiers sortedArrayUsingSelector:@selector(compare:)]
        componentsJoinedByString:@"\n"];
}
static BOOL LCUpdaterShouldNotifyUpdateSet(BOOL enabled,
                                           NSArray<NSString *> *identifiers,
                                           NSString *lastFingerprint) {
    if (!enabled || !identifiers.count) return NO;
    return ![LCUpdaterUpdateSetFingerprint(identifiers)
        isEqualToString:lastFingerprint ?: @""];
}
static void LCUpdaterEvaluateUpdateNotificationNow(void) {
    if (kNotificationEvaluationInFlight) {
        kNotificationEvaluationPending = YES;
        return;
    }
    LCUpdaterBeginNotificationBackgroundTask();
    LCUpdaterTweakManager *tweaks = [LCUpdaterTweakManager sharedManager];
    LCUpdaterSelfUpdate *pluginUpdater = [LCUpdaterSelfUpdate sharedUpdater];
    (void)tweaks; (void)pluginUpdater;
    if ([LCUpdaterService sharedService].refreshInFlight &&
        kNotificationDebounceWaits < kNotificationDebounceMaxWaits) {
        kNotificationDebounceWaits++;
        LCUpdaterArmNotificationDebounce();
        return;
    }
    kNotificationDebounceWaits = 0;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    if (!snapshot) {
        // No app snapshot yet (self-update/tweak check landed first):
        // the set is partial, so neither store nor clear the dedupe
        // fingerprint — clearing here would renotify the same updates
        // once the refresh lands, and storing a plugin-only set would
        // double-notify. The refresh completion re-evaluates whole.
        LCUpdaterEndNotificationBackgroundTask();
        return;
    }
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    NSUInteger appCount = 0;
    for (LCAppUpdateMatch *match in snapshot.updates ?: @[]) {
        if ([match.sourceApp.gitHubFullName.lowercaseString
                isEqualToString:@"boshao1996/lc-sanheyi"] ||
            [match.sourceApp.gitHubFullName.lowercaseString
                isEqualToString:@"rainhuih/lcappupdater"]) {
            // LCAppUpdater bound/added as an app source is announced
            // once below as the plugin update, never also as an
            // "App updates: 1" (double count seen on device).
            continue;
        }
        NSString *bundleID = match.installed.bundleIdentifier ?: @"";
        // Stable identity only: version + build. displayVersion also
        // carries the asset name and a localized pre-release tag,
        // either of which would renotify an unchanged update.
        NSString *version = match.sourceApp.latestVersion.version ?: @"";
        NSString *build = match.sourceApp.latestVersion.buildVersion;
        [identifiers addObject:
            [NSString stringWithFormat:@"app:%@|%@|%@",
                                       bundleID.lowercaseString, version,
                                       build ?: @""]];
        appCount++;
    }
    NSMutableArray<NSString *> *tweakIdentifiers = [NSMutableArray array];
    NSDictionary *tweakResults =
        [LCUpdaterTweakManager sharedManager].sharedUpdateResults;
    for (NSString *path in tweakResults) {
        LCUpdaterTweakUpdateInfo *info = tweakResults[path];
        if (!info.available) continue;
        // Own plugin counted once below, never also as a tweak.
        if ([path.lastPathComponent.lowercaseString
                containsString:@"lc-sanheyi"]) continue;
        [tweakIdentifiers addObject:
            [NSString stringWithFormat:@"tweak:%@|%@",
                path.lowercaseString, info.version ?: @""]];
    }
    [identifiers addObjectsFromArray:tweakIdentifiers];
    LCUpdaterSelfUpdateInfo *plugin =
        [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    BOOL pluginUpdate = plugin.isNewer && plugin.version.length;
    if (pluginUpdate) {
        [identifiers addObject:
            [@"plugin:" stringByAppendingString:plugin.version]];
    }

    NSString *fingerprint = LCUpdaterUpdateSetFingerprint(identifiers);
    if (fingerprint.length == 0) {
        // Nothing pending: forget the last set so the same updates
        // reappearing later (after an install/uninstall cycle)
        // notify again instead of being deduped forever — but only
        // when this empty is authoritative. A partial/failed empty
        // keeps the fingerprint.
        if (LCUpdaterUpdateSetIsAuthoritative(snapshot)) {
            [defaults removeObjectForKey:kLastNotifiedFingerprintKey];
        }
        LCUpdaterEndNotificationBackgroundTask();
        return;
    }
    if (!LCUpdaterShouldNotifyUpdateSet(
            LCUpdaterNotifyUpdatesEnabled(), identifiers,
            [defaults stringForKey:kLastNotifiedFingerprintKey])) {
        LCUpdaterEndNotificationBackgroundTask();
        return;
    }

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (appCount > 0) {
        [parts addObject:LCLocalizedFormat(@"应用更新 %lu 个",
                                           (unsigned long)appCount)];
    }
    if (tweakIdentifiers.count > 0) {
        [parts addObject:LCLocalizedFormat(@"插件更新 %lu 个",
            (unsigned long)tweakIdentifiers.count)];
    }
    if (pluginUpdate) {
        [parts addObject:LCLocalizedFormat(@"LC三合一 更新 %@",
                                           plugin.version)];
    }
    NSString *body = [parts componentsJoinedByString:@" · "];

    kNotificationEvaluationInFlight = YES;
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    [center getNotificationSettingsWithCompletionHandler:
        ^(UNNotificationSettings *settings) {
            UNAuthorizationStatus status = settings.authorizationStatus;
            BOOL allowed = status == UNAuthorizationStatusAuthorized ||
                status == UNAuthorizationStatusProvisional ||
                status == UNAuthorizationStatusEphemeral;
            if (!allowed) {
                // Never prompt from a background check; the toggle
                // flow owns the permission request. The fingerprint
                // is not stored, so granting permission later lets
                // the next check announce this set.
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterFinishNotificationEvaluation();
                });
                return;
            }
            UNMutableNotificationContent *content =
                [[UNMutableNotificationContent alloc] init];
            content.title = LCLocalized(@"有可用更新");
            content.body = body;
            content.sound = [UNNotificationSound defaultSound];
            UNNotificationRequest *request =
                [UNNotificationRequest requestWithIdentifier:
                    kNotificationIdentifier
                    content:content trigger:nil];
            [center addNotificationRequest:request
                withCompletionHandler:^(NSError * _Nullable error) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (error) {
                            // Fingerprint not stored: next check retries.
                        } else {
                            [[NSUserDefaults standardUserDefaults]
                                setObject:fingerprint
                                   forKey:kLastNotifiedFingerprintKey];
                        }
                        LCUpdaterFinishNotificationEvaluation();
                    });
                }];
        }];
}
