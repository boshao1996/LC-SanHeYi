#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/// In-process events only; other Guests must use persistent storage or an explicit host bridge.
@interface LCOrbitEventBus : NSObject
- (void)publish:(NSString *)event payload:(nullable NSDictionary *)payload;
@end
NS_ASSUME_NONNULL_END
