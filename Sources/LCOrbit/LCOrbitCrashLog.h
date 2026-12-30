#import <UIKit/UIKit.h>
NS_ASSUME_NONNULL_BEGIN
// 闪退/错误日志：异常与信号捕获、面包屑、查看页。装载失败不影响插件。
@interface LCOrbitCrashLog : NSObject
+ (void)installIfHost;
+ (void)breadcrumb:(NSString *)step;
+ (BOOL)hasPendingCrash;
+ (void)presentViewerFrom:(UIViewController *)presenter;
+ (void)checkPendingCrashAndPrompt;
@end
NS_ASSUME_NONNULL_END
