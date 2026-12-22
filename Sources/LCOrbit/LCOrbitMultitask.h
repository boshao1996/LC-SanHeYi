#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
FOUNDATION_EXPORT NSString *const LCOrbitMultitaskLaunchFailedNotification;
FOUNDATION_EXPORT NSString *const LCOrbitMultitaskMenuRequestedNotification;
FOUNDATION_EXPORT NSString *const LCOrbitMultitaskConfigurationChangedNotification;
// Posted after showHome hid every task window and landed back on the LC
// app list (blank-tap in the switcher, dock home button). Theme module
// listens to restore the custom background immediately instead of waiting
// for its guest-visibility poll to notice.
FOUNDATION_EXPORT NSString *const LCOrbitMultitaskDidShowHomeNotification;

// The user switch is the single source of truth in every process (host and
// guest read the same LCOrbit config file). Window management itself only
// runs in the injected LC host; isEnabled is that narrower host state.
@interface LCOrbitMultitask : NSObject
// User setting only, identical in host and guest. Absent = never turned on
// = strict classic single-task.
+ (BOOL)isUserMultitaskEnabled;
// Host process is actively managing multitask windows right now.
+ (BOOL)isEnabled;
// A task window is actually covering the LC list right now, whatever the
// user switch says (e.g. opened from the list while the switch is off).
// Home/close paths key off this, never off the switch alone.
+ (BOOL)hasVisibleTaskWindow;
// System mode never participates in window geometry/visibility enforcement.
+ (BOOL)isManagingWindows;
+ (BOOL)setEnabled:(BOOL)enabled error:(NSError * _Nullable * _Nullable)error;
// The switcher is always the adaptive layout; there is no system-menu mode
// or settings entry. Layout is chosen by orb gestures (see FloatingMenu).
+ (BOOL)usesAdaptiveSwitcher;
// 0 = iPhone cards, 1 = iPad layout. The latter uses native system windows
// when available, and the LC grid on hosts with a single system scene.
+ (NSInteger)taskSwitcherPresentation;
+ (BOOL)setTaskSwitcherPresentation:(NSInteger)presentation error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)usesNativeTaskWindows;
// Immutable exact-task handles. Tokens prevent old cards from targeting a restarted task.
+ (NSArray<NSDictionary *> *)runningTasks;
+ (NSArray<NSDictionary *> *)runningTasksForApps:(NSArray<NSDictionary *> *)apps;
+ (BOOL)activateTask:(NSDictionary *)task error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)closeTask:(NSDictionary *)task error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)closeTaskFromOverview:(NSDictionary *)task error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)shouldShowFloatingMenu;
+ (BOOL)launchGuest:(NSDictionary *)guest error:(NSError * _Nullable * _Nullable)error;
// Dock/list launch: window slide-in even when the multitask switch is off.
// Single-task stays strict: after the target activates, other task
// windows are closed so only one guest keeps running.
+ (BOOL)launchGuestFromDock:(NSDictionary *)guest error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)isDockWindowMode;
+ (void)noteSingleWindowLaunch;
+ (BOOL)isCurrentGuest:(NSDictionary *)guest;
// Close the actual AVKit PiP session, not the running Guest process.
+ (BOOL)isPiPActive;
+ (BOOL)stopPiPIfActive:(NSError * _Nullable * _Nullable)error;
+ (BOOL)automaticPiPEnabledForGuest:(NSDictionary *)guest;
+ (BOOL)setAutomaticPiPEnabled:(BOOL)enabled forGuest:(NSDictionary *)guest error:(NSError * _Nullable * _Nullable)error;
+ (nullable NSDictionary *)activeGuestForAutomaticPiP;
+ (void)showHome;
// Task switcher opened: pause every preview task's playing video
// (PiP task exempt). Dismissing/cancelling the switcher
// deliberately does not resume; only entering a task does, via the
// activation paths (didActivateWindow / native activate), plus
// resumeActiveGuestVideo for the dock tap on the already-current app,
// which never re-activates its window.
+ (void)pauseActiveGuestVideoForTaskSwitcher;
+ (void)resumeActiveGuestVideo;
// Slide-in: hold the "playing" resume signal until the animation
// finishes / scene is ready, then finish (no-op if no longer active).
+ (void)deferGuestVideoPlayingForWindow:(id)window;
+ (void)finishDeferredGuestVideoPlayingForWindow:(id)window;
// Exact target close: no fallback to the foreground task or a namesake app.
+ (BOOL)isRunningGuest:(NSDictionary *)guest;
+ (BOOL)closeGuest:(NSDictionary *)guest error:(NSError * _Nullable * _Nullable)error;
+ (NSArray *)windows;
+ (nullable id)activeWindow;
+ (void)recordWindow:(id)window bundle:(NSString *)bundle container:(NSString *)container;
+ (void)forgetWindow:(nullable id)window;
+ (void)didActivateWindow:(id)window;
+ (void)didHideWindow:(id)window;
@end

// UIKit adapter installs guarded runtime hooks without linking LC classes.
@interface LCOrbitMultitask (Presentation)
+ (BOOL)installHooksWithError:(NSError * _Nullable * _Nullable)error;
+ (void)refreshPresentation;
// Switcher card already expanded to fullscreen: the activation that
// follows must not replay the dock window-expand effect on top of it.
+ (void)suppressDockSwitchAnimationForBundle:(nullable NSString *)bundle container:(nullable NSString *)container;
// Record LC windows opened before hooks existed, without changing presentation.
+ (void)recordExistingWindows;
// Per-App UI mode: 0=default full-window, 1=UIKit-safe-area experiment
// (full viewport), 2=legacy physical avoidance (shrunk viewport).
+ (NSInteger)topInsetModeForBundle:(NSString *)bundle;
+ (void)setTopInsetMode:(NSInteger)mode forBundle:(NSString *)bundle;
@end
NS_ASSUME_NONNULL_END
