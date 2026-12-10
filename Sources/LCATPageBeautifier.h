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

// Refresh all currently tracked secondary backdrops immediately when user changes theme/settings.
- (void)reloadAllActiveBackdrops;

// Performance & lifecycle guards
- (void)suspendAndPurgeTextures:(BOOL)purge;
- (void)resumeIfNeeded;

@end

NS_ASSUME_NONNULL_END
