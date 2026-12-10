#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Full-bleed themed launcher mounted safely as a child VC onto LiveContainer's My Apps host page.
// Zero method swizzling; 100% coexistence with LCFloatingMenu, LCQuickLaunch, SideStore, and Live2/Live3.
@interface LCATLauncherViewController : UIViewController

@property (nonatomic) BOOL wasAway;

- (CGFloat)hostTopInset;
- (void)syncWithHostNavigationGeometry;
- (void)scheduleNavigationGeometrySettlePass;
- (void)refreshApps;

// Performance & lifecycle guards
- (void)suspendForBackgroundOrMultitask:(BOOL)purgeTextures;
- (void)resumeForForeground;
- (void)handleMemoryWarningCleanup;
- (void)restoreHostBarsIfNeeded;

@end

NS_ASSUME_NONNULL_END
