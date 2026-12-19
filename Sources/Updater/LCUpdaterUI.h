// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCUpdaterModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterUI : NSObject <UITabBarControllerDelegate>
+ (instancetype)sharedUI;
- (void)installOverlay;
- (void)updateBadgeWithSnapshot:(nullable LCUpdaterSnapshot *)snapshot;
- (void)decrementBadgeCount;
@property (nonatomic, assign, readonly) NSUInteger badgeCount;
extern NSNotificationName const LCUpdaterBadgeDidChangeNotification;
- (void)presentManager;

/// 1.5.19: present just the Sources page (the "软件源" tab content) in its
/// own sheet. Used by the grid overlay's header button.
- (void)presentSourcesPage;
@end

/// Resume an interrupted Update-All auto-install chain (host restart /
/// foreground). No-op unless a batch was confirmed and still pending.
void LCUpdaterResumeAutoInstallChainIfNeeded(void);

/// Present the unified "发现插件更新" alert (立即更新 / 稍后 / 跳过此版本 /
/// 查看完整说明) from `host` when it is on screen — the floating-bead
/// settings live in their own high-level window, so presenting from the
/// host's normal-level top controller would hide the alert behind it.
/// Returns NO when there is no newer version or `host` is already
/// presenting something. Does not consult the skipped-version setting;
/// callers that prompt automatically check that themselves.
BOOL LCUpdaterPresentPluginUpdateAlert(UIViewController * _Nullable host);

/// 恢复上一版本(vX.X) row title: carries the previous stable version once
/// fetched, plain 恢复上一版本 before that.
NSString *LCUpdaterRestorePreviousTitle(void);
/// Fetch the previous stable version (for the row title) if not cached yet;
/// completion (main queue) fires either way so callers can refresh the row.
void LCUpdaterRefreshPreviousVersion(void (^ _Nullable completion)(void));
/// Confirm and restore the previous stable version from `host`: fetches it
/// if needed, confirms 当前 → 上一版本， then downloads/verifies/backups/
/// replaces/signs through the unified pipeline and offers a restart.
void LCUpdaterPresentRestorePreviousVersion(UIViewController * _Nullable host);

/// Upstream 1.5.23 locked-source unlock prompt (UDID + code, optional
/// pay entry). Completion(YES) after redeem + source refresh.
void LCUpdaterPresentUnlock(UIViewController * _Nullable host,
                            NSString * _Nullable appName,
                            NSURL * _Nullable unlockURL,
                            NSURL * _Nullable payURL,
                            NSURL * _Nullable sourceURL,
                            void (^ _Nullable completion)(BOOL success));
/// Upstream 1.5.23 auto-translation: completion(translated) only when
/// a key is configured and text language differs from UI language.
void LCUpdaterMaybeTranslateText(NSString * _Nullable text,
                                 void (^completion)(NSString *translated));

NS_ASSUME_NONNULL_END
