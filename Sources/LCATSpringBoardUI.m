#import "LCATSpringBoardUI.h"
#import "LCATGlassAndDecor.h"
#import "LCATThemeModel.h"

static const NSInteger kLCATActiveToastTag = 0x544F4153;

@implementation LCATToastBannerView

+ (void)showInView:(UIView *)container
        symbolName:(NSString *)symbolName
           message:(NSString *)message {
    if (!container || message.length == 0) return;

    UIView *old = [container viewWithTag:kLCATActiveToastTag];
    [old removeFromSuperview];

    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATThemePreset *p = [s activePreset];

    LCATGlassView *pill = [[LCATGlassView alloc] initWithCornerRadius:20.0];
    pill.tag = kLCATActiveToastTag;
    pill.userInteractionEnabled = NO;
    [pill applyThemeWithTint:p.cardTintColor
                 borderColor:[s resolvedCardBorderColor]
                     opacity:0.90
                      isDark:p.isDark
                glassEnabled:s.liquidGlassEnabled
           preferNativeGlass:s.preferNativeLiquidGlass
              glassIntensity:MAX(0.75, s.glassIntensity)];

    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:13.5 weight:UIFontWeightSemibold];
    UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbolName ?: @"checkmark.circle.fill" withConfiguration:cfg]];
    iv.tintColor = [s resolvedPrimaryColor];
    iv.contentMode = UIViewContentModeScaleAspectFit;
    [pill.contentView addSubview:iv];

    UILabel *lbl = [UILabel new];
    lbl.text = message;
    lbl.font = [[LCATFontManager shared] fontOfSize:13.0 weight:UIFontWeightSemibold];
    lbl.textColor = [s resolvedTextColor];
    lbl.lineBreakMode = NSLineBreakByTruncatingTail;
    [pill.contentView addSubview:lbl];

    CGFloat maxW = MIN(320.0, container.bounds.size.width - 40.0);
    CGSize txtSz = [lbl sizeThatFits:CGSizeMake(maxW - 48.0, 22.0)];
    CGFloat pw = MIN(maxW, MAX(120.0, txtSz.width + 48.0));
    CGFloat ph = 38.0;
    CGFloat topY = MAX(52.0, container.safeAreaInsets.top + 8.0);
    pill.frame = CGRectMake((container.bounds.size.width - pw) * 0.5, topY, pw, ph);
    iv.frame = CGRectMake(14.0, (ph - 18.0) * 0.5, 18.0, 18.0);
    lbl.frame = CGRectMake(38.0, 0, pw - 50.0, ph);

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
        [UIView animateWithDuration:0.26
                              delay:1.55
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
