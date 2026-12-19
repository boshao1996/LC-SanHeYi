// LCAppUpdater — optional local notification for background update
// checks. Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Default OFF. Permission is requested only when the user turns the
// Settings toggle on; evaluating a check never prompts. The same
// update set (app bundle+version, tweak path+version, plugin
// version) is notified once — the fingerprint of the last notified
// set is persisted and compared before scheduling.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterNotifyUpdatesDefaultsKey;
    // LCAppUpdaterNotifyUpdates (NSNumber bool, default NO)

BOOL LCUpdaterNotifyUpdatesEnabled(void);
void LCUpdaterSetNotifyUpdatesEnabled(BOOL enabled);

/// Install the foreground-presentation delegate (banner/list/sound
/// for this plugin's update alerts) if needed. A host delegate is
/// never clobbered: it is kept and chained — its presentation
/// decision stands for its own notifications and is augmented for
/// ours, and responses/settings open forward to it.
void LCUpdaterInstallUpdateNotificationDelegate(void);

/// Current authorization: authorized (alerts allowed) and whether
/// the user has determined it at all. Completion on the main queue.
/// The Settings toggle reflects this instead of diverging from it.
void LCUpdaterUpdateNotificationAuthorization(
    void (^completion)(BOOL authorized, BOOL determined));

/// Request UNUserNotificationCenter authorization. Call ONLY from
/// the user enabling the toggle. Completion runs on the main queue
/// with whether alerts are allowed.
void LCUpdaterRequestUpdateNotificationPermission(
    void (^completion)(BOOL granted));

/// Note that a background check leg (app refresh, tweak check, or
/// plugin check) completed. Calls are coalesced with a ~3s
/// debounce (waiting, bounded, for legs still running) so one wave
/// posts at most one notification for the whole update set, when
/// it is new. No-op when disabled, empty, already notified, or
/// when notification permission is not granted; a partial/failed
/// empty set never clears the dedupe fingerprint. Main queue only.
void LCUpdaterEvaluateUpdateNotification(void);

NS_ASSUME_NONNULL_END
