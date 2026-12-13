#import <Foundation/Foundation.h>
@class UIWindowScene;

NS_ASSUME_NONNULL_BEGIN
// Installed independently of FloatingMenu enablement so a hidden menu can be restored.
@interface LCOrbitHostSettings : NSObject
+ (void)installWithOpenSettings:(void (^)(UIWindowScene *scene))openSettings;
// YES briefly after a recovery gesture opened settings, so the app list can
// ignore the selection the same touches would otherwise trigger on lift.
+ (BOOL)recoveryGestureRecentlyFired;
@end
NS_ASSUME_NONNULL_END
