#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
typedef UIView * _Nullable (^LCOrbitTaskDockIconProvider)(NSDictionary *app,CGFloat size,BOOL current);
// Phone overview keeps live task views in their original hierarchy. A
// transparent window above the host captures whole-card task gestures.
@interface LCOrbitTaskSwitcher : NSObject
// The drawer supplies its cached, ordered inventory. Dock selection restores
// task visibility/input before the drawer's normal validated launch path.
+ (BOOL)presentInScene:(UIWindowScene *)scene
                  apps:(NSArray<NSDictionary *> * _Nullable)apps
          dockIconSize:(CGFloat)size
          iconProvider:(nullable LCOrbitTaskDockIconProvider)provider
         launchHandler:(void (^ _Nullable)(NSDictionary *app))handler
                 error:(NSError * _Nullable * _Nullable)error;
+ (void)dismiss;
// 「显示应用栏」拨动后即时刷新已打开的切换器（只管切换器底部应用栏）。
+ (void)refreshDockVisibility;
// Video-matched home effect: snapshot of the outgoing window shrinks
// with rounded corners and slides right while the app list reveals
// underneath. No icon zoom. App-to-app switching animates the real
// windows in LCOrbitMultitaskUI instead; this only covers going home.
+ (void)playWindowSwitchTransitionInScene:(UIWindowScene *)scene homeward:(BOOL)homeward;
+ (void)dismissAnimatedWithHome;
// Remains YES until saved visibility/input has been restored. Runtime hooks
// must leave these controllers alone while their live previews are presented.
+ (BOOL)isPresentingWindow:(UIViewController *)window;
// YES while the overview (live previews) is on screen; visibility
// changes during it are previews, not task entry.
+ (BOOL)isPresenting;
@end
NS_ASSUME_NONNULL_END
