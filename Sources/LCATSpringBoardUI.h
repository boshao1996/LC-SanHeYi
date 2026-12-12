#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Native iOS Dynamic Island / Liquid Glass floating pill toast for unobtrusive confirmation feedback.
@interface LCATToastBannerView : UIView
+ (void)showInView:(UIView *)container
        symbolName:(NSString *)symbolName
           message:(NSString *)message;
// 顶部玻璃胶囊「✓ 已复制」：绿色勾圆 + 文字，约 1.5 秒后开始消失。
+ (void)showCopiedInView:(UIView *)container;
@end

NS_ASSUME_NONNULL_END
