// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCUpdaterModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterUI : NSObject <UITabBarControllerDelegate>
+ (instancetype)sharedUI;
- (void)installOverlay;
- (void)removeOverlay;
- (void)reloadOverlayPreference;
- (void)updateBadgeWithSnapshot:(nullable LCUpdaterSnapshot *)snapshot;
- (void)presentManager;

/// 1.5.19: present just the Sources page (the "软件源" tab content) in its
/// own sheet. Used by the grid overlay's header button.
- (void)presentSourcesPage;
/// Launch-time auto check result: pop the update alert if newer
/// (respecting the skipped version). Returns YES if presented.
- (BOOL)presentPluginUpdateIfAvailable;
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

NS_ASSUME_NONNULL_END
