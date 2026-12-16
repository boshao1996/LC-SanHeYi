#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Zero-swizzle global beautifier for LiveContainer's secondary pages (Sources, Tweaks, Settings,
// and pushed subpages). Mounts a shared lightweight themed glass backdrop behind SwiftUI Lists/Forms,
// softens list cells to translucent theme glass, and harmonizes navigation bar & tab bar tinting.
// Completely reversible and purges cached backdrop textures before game launch / on memory warning.
@interface LCATPageBeautifier : NSObject

+ (instancetype)shared;

// Called periodically on active window scenes to apply or restore styling across visible tabs.
- (void)refreshWindow:(UIWindow *)window skippingViewController:(nullable UIViewController *)skipVC;

// Lightweight pointer/enum drift check so SwiftUI tab switches never revert Liquid Glass style or tint.
- (void)syncBarsIfNeededInWindow:(UIWindow *)window;

// Refresh all currently tracked secondary backdrops immediately when user changes theme/settings.
- (void)reloadAllActiveBackdrops;

// Plugin-owned pages (e.g. the source grid overlay) are not SwiftUI hosting
// controllers, so the window walk never reaches them. They call this from
// viewDidLoad/viewWillAppear to get the same themed backdrop; turning
// 美化其他页面 off restores the plain system background.
- (void)applyBeautifyToPluginViewController:(UIViewController *)vc;

// Performance & lifecycle guards
- (void)suspendAndPurgeTextures:(BOOL)purge;
- (void)resumeIfNeeded;

@end

NS_ASSUME_NONNULL_END
