#import "LCOrbitEventBus.h"

@implementation LCOrbitEventBus {
    NSNotificationCenter *_center;
}
- (instancetype)init {
    if((self=[super init])) _center=[NSNotificationCenter new];
    return self;
}
- (void)publish:(NSString *)event payload:(NSDictionary *)payload {
    if(!event.length) return;
    void (^deliver)(void)=^{ [_center postNotificationName:event object:self userInfo:payload ?: @{}]; };
    if(NSThread.isMainThread) deliver();
    else dispatch_async(dispatch_get_main_queue(),deliver);
}
@end
