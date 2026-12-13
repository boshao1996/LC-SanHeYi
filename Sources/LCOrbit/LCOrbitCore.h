#import <UIKit/UIKit.h>
#import "../SDK/LCOrbitModule.h"
@class LCOrbitOverlayManager;

NS_ASSUME_NONNULL_BEGIN
@interface LCOrbitContext : NSObject
@property (nonatomic, strong, readonly) LCOrbitOverlayManager *overlays;
@end

@interface LCOrbitCore : NSObject
+ (instancetype)sharedCore;
@property (nonatomic, strong, readonly) LCOrbitContext *context;
- (BOOL)registerModule:(id<LCOrbitModule>)module;
- (BOOL)isModuleEnabled:(NSString *)identifier;
- (void)setModule:(NSString *)identifier enabled:(BOOL)enabled;
- (void)start;
@end
NS_ASSUME_NONNULL_END
