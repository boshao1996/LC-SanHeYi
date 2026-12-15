#import "LCATSpringBoardUI.h"
#import "LCATGlassAndDecor.h"
#import "LCATThemeModel.h"

static const NSInteger kLCATActiveToastTag = 0x544F4153;

@interface LCATToastBannerView ()
+ (void)showInView:(UIView *)container
        symbolName:(NSString *)symbolName
           message:(NSString *)message
   symbolTintColor:(nullable UIColor *)symbolTintColor
            height:(CGFloat)height
          iconSize:(CGFloat)iconSize
          fontSize:(CGFloat)fontSize
     dismissDelay:(NSTimeInterval)dismissDelay;
@end

@implementation LCATToastBannerView

+ (void)showInView:(UIView *)container
        symbolName:(NSString *)symbolName
           message:(NSString *)message {
    [self showInView:container
          symbolName:symbolName
             message:message
     symbolTintColor:nil
              height:38.0
            iconSize:18.0
            fontSize:13.0
       dismissDelay:1.55];
}

+ (void)showCopiedInView:(UIView *)container {
    [self showInView:container
          symbolName:@"checkmark.circle.fill"
             message:@"已复制，打开 SideStore 自动签名安装"
     symbolTintColor:[UIColor systemGreenColor]
              height:52.0
            iconSize:30.0
            fontSize:15.0
       dismissDelay:1.2];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, @"已复制");
}

+ (void)showInView:(UIView *)container
        symbolName:(NSString *)symbolName
           message:(NSString *)message
   symbolTintColor:(nullable UIColor *)symbolTintColor
            height:(CGFloat)height
          iconSize:(CGFloat)iconSize
          fontSize:(CGFloat)fontSize
     dismissDelay:(NSTimeInterval)dismissDelay {
    if (!container || message.length == 0) return;

    UIView *old = [container viewWithTag:kLCATActiveToastTag];
    [old removeFromSuperview];

    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATThemePreset *p = [s activePreset];

    LCATGlassView *pill = [[LCATGlassView alloc] initWithCornerRadius:height * 0.5];
    pill.tag = kLCATActiveToastTag;
    pill.userInteractionEnabled = NO;
    pill.isAccessibilityElement = YES;
    pill.accessibilityLabel = message;
    pill.preserveBorderColor = s.customCardBorderColorHex.length > 0;
    [pill applyThemeWithTint:p.cardTintColor
                 borderColor:[s resolvedCardBorderColor]
                     opacity:0.90
                      isDark:p.isDark
                glassEnabled:s.liquidGlassEnabled
           preferNativeGlass:s.preferNativeLiquidGlass
              glassIntensity:s.glassIntensity];

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:iconSize * 0.75
                                                                                     weight:UIFontWeightSemibold];
    UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbolName ?: @"checkmark.circle.fill"
                                                                  withConfiguration:cfg]];
    iv.tintColor = symbolTintColor ?: [s resolvedPrimaryColor];
    iv.contentMode = UIViewContentModeScaleAspectFit;
    [pill.contentView addSubview:iv];

    UILabel *lbl = [UILabel new];
    lbl.text = message;
    lbl.font = [[LCATFontManager shared] fontOfSize:fontSize weight:UIFontWeightSemibold];
    lbl.textColor = [s resolvedTextColor];
    lbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [pill.contentView addSubview:lbl];

    CGFloat horizontalPadding = height > 44.0 ? 18.0 : 14.0;
    CGFloat iconLabelSpacing = height > 44.0 ? 10.0 : 6.0;
    CGFloat contentWidth = horizontalPadding * 2.0 + iconSize + iconLabelSpacing;
    CGFloat maxW = MIN(320.0, container.bounds.size.width - 40.0);
    CGSize txtSz = [lbl sizeThatFits:CGSizeMake(MAX(0.0, maxW - contentWidth), height)];
    CGFloat pw = MIN(maxW, MAX(120.0, txtSz.width + contentWidth));
    CGFloat ph = height;
    CGFloat topY = MAX(52.0, container.safeAreaInsets.top + 8.0);
    pill.frame = CGRectMake((container.bounds.size.width - pw) * 0.5, topY, pw, ph);
    iv.frame = CGRectMake(horizontalPadding, (ph - iconSize) * 0.5, iconSize, iconSize);
    CGFloat labelX = horizontalPadding + iconSize + iconLabelSpacing;
    lbl.frame = CGRectMake(labelX, 0, MAX(0.0, pw - labelX - horizontalPadding), ph);

    pill.alpha = 0.0;
    pill.transform = CGAffineTransformMakeTranslation(0, -18.0);
    [container addSubview:pill];
    [container bringSubviewToFront:pill];

    [UIView animateWithDuration:0.32
                          delay:0
         usingSpringWithDamping:0.74
          initialSpringVelocity:0.6
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        pill.alpha = 1.0;
        pill.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        if (!finished || pill.superview != container) return;
        [UIView animateWithDuration:0.26
                              delay:dismissDelay
                            options:UIViewAnimationOptionCurveEaseIn
                         animations:^{
            pill.alpha = 0.0;
            pill.transform = CGAffineTransformMakeTranslation(0, -14.0);
        } completion:^(BOOL f) {
            [pill removeFromSuperview];
        }];
    }];
}

@end
