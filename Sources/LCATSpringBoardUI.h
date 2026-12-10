#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Native iOS Dynamic Island / Liquid Glass floating pill toast for unobtrusive confirmation feedback.
@interface LCATToastBannerView : UIView
+ (void)showInView:(UIView *)container
        symbolName:(NSString *)symbolName
           message:(NSString *)message;
@end

NS_ASSUME_NONNULL_END
