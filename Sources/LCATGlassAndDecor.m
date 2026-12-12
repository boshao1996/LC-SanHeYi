#import "LCATGlassAndDecor.h"
#import "LCATCommon.h"
#import "LCATEmbeddedAssets.h"
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <dlfcn.h>

BOOL LCATIsNativeLiquidGlassAvailable(void) {
    static BOOL available = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = NSClassFromString(@"UIGlassEffect");
        if (cls != Nil) {
            available = YES;
        } else {
            void *sym = dlsym(RTLD_DEFAULT, "_UISolariumEnabled");
            if (sym) {
                BOOL (*fn)(void) = (BOOL (*)(void))sym;
                available = fn();
            }
        }
    });
    return available;
}

void LCATHapticImpact(UIImpactFeedbackStyle style, CGFloat baseIntensity) {
    CGFloat strength = [LCATSettingsStore shared].hapticStrength;
    if (strength <= 0.01) return;
    CGFloat scaled = (CGFloat)LCATClamp(baseIntensity * (strength / 0.65), 0.15, 1.0);
    UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:style];
    [gen prepare];
    if (@available(iOS 13.0, *)) {
        [gen impactOccurredWithIntensity:scaled];
    } else {
        [gen impactOccurred];
    }
}

void LCATHapticSelection(void) {
    if ([LCATSettingsStore shared].hapticStrength <= 0.01) return;
    UISelectionFeedbackGenerator *gen = [UISelectionFeedbackGenerator new];
    [gen prepare];
    [gen selectionChanged];
}

void LCATAnimateButtonGlow(UIView *view, UIColor *glowColor) {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (!view || ![store effectiveAnimationsEnabled] || !store.animButtonGlowEnabled) return;
    CGFloat dur = [store effectiveDuration:0.28];
    if (dur <= 0.01) return;

    CALayer *pulse = [CALayer layer];
    pulse.frame = view.bounds;
    pulse.cornerRadius = view.layer.cornerRadius;
    pulse.borderWidth = 1.6;
    pulse.borderColor = [glowColor colorWithAlphaComponent:0.85].CGColor;
    pulse.backgroundColor = [glowColor colorWithAlphaComponent:0.16].CGColor;
    [view.layer addSublayer:pulse];

    CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @(0.96);
    scale.toValue = @(1.10);
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(0.95);
    fade.toValue = @(0.0);
    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = @[scale, fade];
    group.duration = dur;
    group.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    group.removedOnCompletion = NO;
    group.fillMode = kCAFillModeForwards;
    [pulse addAnimation:group forKey:@"lcatGlowPulse"];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((dur + 0.04) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [pulse removeFromSuperlayer];
    });
}

UIColor *LCATReadableTextColorOverColor(UIColor *backgroundColor, UIColor *preferredColor) {
    if (!backgroundColor) return preferredColor ?: UIColor.labelColor;
    CGFloat br = 0, bg = 0, bb = 0, ba = 1;
    if (![backgroundColor getRed:&br green:&bg blue:&bb alpha:&ba]) {
        CGFloat w = 0.5;
        [backgroundColor getWhite:&w alpha:&ba];
        br = bg = bb = w;
    }
    CGFloat tr = 0, tg = 0, tb = 0, ta = 1;
    UIColor *pref = preferredColor ?: UIColor.labelColor;
    if (![pref getRed:&tr green:&tg blue:&tb alpha:&ta]) {
        CGFloat w = 0;
        [pref getWhite:&w alpha:&ta];
        tr = tg = tb = w;
    }
    double lBg = LCATRelativeLuminance(br, bg, bb);
    double lTx = LCATRelativeLuminance(tr, tg, tb);
    if (LCATContrastRatio(lBg, lTx) >= 4.2) return pref;
    return lBg < 0.42 ? [UIColor colorWithWhite:0.97 alpha:1.0] : [UIColor colorWithRed:0.08 green:0.14 blue:0.13 alpha:1.0];
}

static NSCache<NSString *, UIColor *> *LCATDominantColorCache(void) {
    static NSCache *cache = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 128;
    });
    return cache;
}

void LCATPurgeDominantColorCache(void) {
    [LCATDominantColorCache() removeAllObjects];
}

UIColor * _Nullable LCATExtractDominantColorForImage(UIImage * _Nullable image, NSString * _Nullable cacheKey) {
    if (!image || !image.CGImage) return nil;
    if (cacheKey.length > 0) {
        UIColor *hit = [LCATDominantColorCache() objectForKey:cacheKey];
        if (hit) return hit;
    }
    enum { kSampleDim = 16 };
    const size_t dim = kSampleDim;
    uint8_t pixels[kSampleDim * kSampleDim * 4];
    memset(pixels, 0, sizeof(pixels));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(pixels, dim, dim, 8, dim * 4, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
    CGContextDrawImage(ctx, CGRectMake(0, 0, dim, dim), image.CGImage);
    CGContextRelease(ctx);

    double bestScore = -1.0;
    double bestR = 0.27, bestG = 0.77, bestB = 0.47;
    double sumR = 0, sumG = 0, sumB = 0, sumW = 0;

    for (size_t i = 0; i < dim * dim; i++) {
        uint8_t a = pixels[i * 4 + 3];
        if (a < 160) continue;
        double r = pixels[i * 4 + 0] / 255.0;
        double g = pixels[i * 4 + 1] / 255.0;
        double b = pixels[i * 4 + 2] / 255.0;
        double maxC = MAX(r, MAX(g, b));
        double minC = MIN(r, MIN(g, b));
        double sat = (maxC > 0.001) ? (maxC - minC) / maxC : 0.0;
        double lum = 0.299 * r + 0.587 * g + 0.114 * b;
        // Favor vibrant, mid-bright colors (avoid near-black/near-white borders)
        double lumWeight = 1.0 - fabs(lum - 0.55) * 1.45;
        if (lumWeight < 0.08) lumWeight = 0.08;
        double weight = (sat * sat * 2.4 + 0.12) * lumWeight;
        sumR += r * weight;
        sumG += g * weight;
        sumB += b * weight;
        sumW += weight;
        if (sat > 0.22 && lum > 0.16 && lum < 0.88 && weight > bestScore) {
            bestScore = weight;
            bestR = r; bestG = g; bestB = b;
        }
    }

    UIColor *rawColor = nil;
    if (bestScore > 0.25 && sumW > 0.001) {
        // Blend vibrant peak with weighted average for refined anime glow
        rawColor = [UIColor colorWithRed:(bestR * 0.65 + (sumR / sumW) * 0.35)
                                   green:(bestG * 0.65 + (sumG / sumW) * 0.35)
                                    blue:(bestB * 0.65 + (sumB / sumW) * 0.35)
                                   alpha:1.0];
    } else if (sumW > 0.001) {
        rawColor = [UIColor colorWithRed:sumR / sumW green:sumG / sumW blue:sumB / sumW alpha:1.0];
    }
    if (!rawColor) return nil;

    CGFloat h = 0, s = 0, v = 0, al = 1;
    if ([rawColor getHue:&h saturation:&s brightness:&v alpha:&al]) {
        s = (CGFloat)LCATClamp(s * 1.15, 0.28, 0.86);
        v = (CGFloat)LCATClamp(v, 0.45, 0.92);
        rawColor = [UIColor colorWithHue:h saturation:s brightness:v alpha:1.0];
    }
    if (cacheKey.length > 0) {
        [LCATDominantColorCache() setObject:rawColor forKey:cacheKey];
    }
    return rawColor;
}

void LCATStyleButton(UIButton *button, LCATButtonStyle style, UIColor *primary, UIColor *textColor, BOOL isDark) {
    if (!button) return;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    button.layer.cornerRadius = 15.0;
    button.layer.shadowOpacity = 0.0;
    switch (style) {
        case LCATButtonStyleLiquidPill:
            button.backgroundColor = [primary colorWithAlphaComponent:isDark ? 0.24 : 0.18];
            button.layer.borderWidth = 1.0;
            button.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:isDark ? 0.24 : 0.62].CGColor;
            button.tintColor = textColor;
            [button setTitleColor:textColor forState:UIControlStateNormal];
            break;
        case LCATButtonStyleAnimeRim:
            button.backgroundColor = isDark ? [UIColor colorWithWhite:0.08 alpha:0.64] : [UIColor colorWithWhite:1.0 alpha:0.72];
            button.layer.borderWidth = 1.0;
            button.layer.borderColor = [primary colorWithAlphaComponent:0.72].CGColor;
            button.tintColor = primary;
            [button setTitleColor:textColor forState:UIControlStateNormal];
            break;
        case LCATButtonStyleSoftPastel:
            button.backgroundColor = [primary colorWithAlphaComponent:isDark ? 0.34 : 0.22];
            button.layer.borderWidth = 0.5;
            button.layer.borderColor = [primary colorWithAlphaComponent:0.35].CGColor;
            button.tintColor = textColor;
            [button setTitleColor:textColor forState:UIControlStateNormal];
            break;
        case LCATButtonStyleMinimal:
            button.backgroundColor = [UIColor.clearColor colorWithAlphaComponent:0.0];
            button.layer.borderWidth = 0.0;
            button.tintColor = textColor;
            [button setTitleColor:textColor forState:UIControlStateNormal];
            break;
    }
}

#pragma mark - LCATGlassView

@interface LCATGlassView ()
@property (nonatomic, strong) UIVisualEffectView *effectView;
@property (nonatomic, strong) UIView *tintOverlayView;
@property (nonatomic, strong) CAGradientLayer *specularRimLayer;
@property (nonatomic, strong) CAGradientLayer *rimGradientLayer;
@property (nonatomic, strong) CAShapeLayer *rimMaskLayer;
@property (nonatomic) BOOL glassPressed;
@property (nonatomic, strong) UIView *innerContentView;
@property (nonatomic) BOOL usingNativeGlass;
@end

@implementation LCATGlassView

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithCornerRadius:18.0];
}

- (instancetype)initWithCornerRadius:(CGFloat)cornerRadius {
    if ((self = [super initWithFrame:CGRectZero])) {
        _cornerRadius = cornerRadius;
        _interactiveGlass = NO;
        _specularBoost = 1.0;
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.cornerRadius = cornerRadius;

        _effectView = [[UIVisualEffectView alloc] initWithEffect:nil];
        _effectView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _effectView.userInteractionEnabled = NO;
        [self addSubview:_effectView];

        _tintOverlayView = [UIView new];
        _tintOverlayView.userInteractionEnabled = NO;
        [self addSubview:_tintOverlayView];

        _specularRimLayer = [CAGradientLayer layer];
        _specularRimLayer.opacity = 0.85f;
        _specularRimLayer.startPoint = CGPointMake(0.15, 0.0);
        _specularRimLayer.endPoint = CGPointMake(0.85, 1.0);
        [self.layer addSublayer:_specularRimLayer];

        // 边缘折射高光：渐变描边（顶部亮、底部微亮），enhancedRim 时才显示
        _rimGradientLayer = [CAGradientLayer layer];
        _rimGradientLayer.startPoint = CGPointMake(0.5, 0.0);
        _rimGradientLayer.endPoint = CGPointMake(0.5, 1.0);
        _rimGradientLayer.opacity = 0.8f;
        _rimGradientLayer.hidden = YES;
        _rimMaskLayer = [CAShapeLayer layer];
        _rimMaskLayer.fillColor = UIColor.clearColor.CGColor;
        _rimMaskLayer.strokeColor = UIColor.whiteColor.CGColor;
        _rimMaskLayer.lineWidth = 1.0;
        _rimGradientLayer.mask = _rimMaskLayer;
        [self.layer addSublayer:_rimGradientLayer];

        _innerContentView = [UIView new];
        _innerContentView.backgroundColor = UIColor.clearColor;
        [self addSubview:_innerContentView];
    }
    return self;
}

- (UIView *)contentView {
    return self.innerContentView;
}

- (void)setCornerRadius:(CGFloat)cornerRadius {
    _cornerRadius = cornerRadius;
    self.layer.cornerRadius = cornerRadius;
    self.specularRimLayer.cornerRadius = cornerRadius;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.effectView.frame = self.bounds;
    self.tintOverlayView.frame = self.bounds;
    self.innerContentView.frame = self.bounds;
    self.specularRimLayer.frame = self.bounds;
    self.specularRimLayer.cornerRadius = self.cornerRadius;
    self.rimGradientLayer.frame = self.bounds;
    self.rimMaskLayer.frame = self.bounds;
    CGRect rimRect = CGRectInset(self.bounds, 0.5, 0.5);
    self.rimMaskLayer.path = [UIBezierPath bezierPathWithRoundedRect:rimRect
                                                        cornerRadius:MAX(0.0, self.cornerRadius - 0.5)].CGPath;
}

- (void)setGlassPressed:(BOOL)pressed animated:(BOOL)animated {
    if (self.glassPressed == pressed) return;
    self.glassPressed = pressed;
    float rimOpacity = pressed ? 1.0f : 0.8f;
    float sheenOpacity = pressed ? 1.0f : 0.85f;
    if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.rimGradientLayer.opacity = rimOpacity;
        self.specularRimLayer.opacity = sheenOpacity;
        [CATransaction commit];
        return;
    }
    [CATransaction begin];
    [CATransaction setAnimationDuration:pressed ? 0.12 : 0.30];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    self.rimGradientLayer.opacity = rimOpacity;
    self.specularRimLayer.opacity = sheenOpacity;
    [CATransaction commit];
}

- (nullable UIVisualEffect *)createNativeGlassEffectWithTint:(nullable UIColor *)tint {
    Class glassCls = NSClassFromString(@"UIGlassEffect");
    if (!glassCls) return nil;
    id effect = nil;
    SEL styleSel = NSSelectorFromString(@"effectWithStyle:");
    if ([glassCls respondsToSelector:styleSel]) {
        // UIGlassEffectStyleRegular == 0
        effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(glassCls, styleSel, 0);
    } else {
        effect = [glassCls new];
    }
    if (![effect isKindOfClass:UIVisualEffect.class]) return nil;
    SEL interactiveSel = NSSelectorFromString(@"setInteractive:");
    if ([effect respondsToSelector:interactiveSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, interactiveSel, self.interactiveGlass);
    }
    SEL tintSel = NSSelectorFromString(@"setTintColor:");
    if (tint && [effect respondsToSelector:tintSel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(effect, tintSel, tint);
    }
    return (UIVisualEffect *)effect;
}

- (void)applyThemeWithTint:(nullable UIColor *)tintColor
               borderColor:(nullable UIColor *)borderColor
                   opacity:(CGFloat)opacity
                    isDark:(BOOL)isDark
              glassEnabled:(BOOL)glassEnabled
         preferNativeGlass:(BOOL)preferNativeGlass
            glassIntensity:(CGFloat)intensity {
    CGFloat clampedOpacity = (CGFloat)LCATClamp(opacity, 0.08, 1.0);
    CGFloat clampedGlass = (CGFloat)LCATClamp(intensity, 0.1, 1.0);
    UIColor *baseTint = tintColor ?: (isDark ? [UIColor colorWithWhite:0.12 alpha:1.0] : UIColor.whiteColor);

    self.usingNativeGlass = NO;
    if (glassEnabled && preferNativeGlass && !self.borderless && LCATIsNativeLiquidGlassAvailable()) {
        UIColor *nativeTint = [baseTint colorWithAlphaComponent:MIN(0.32, clampedOpacity * 0.35)];
        UIVisualEffect *native = [self createNativeGlassEffectWithTint:nativeTint];
        if (native) {
            self.effectView.effect = native;
            self.effectView.alpha = clampedGlass;
            self.effectView.hidden = NO;
            self.usingNativeGlass = YES;
        }
    }

    if (glassEnabled && !self.usingNativeGlass) {
        UIBlurEffectStyle blurStyle = isDark ? UIBlurEffectStyleSystemUltraThinMaterialDark : UIBlurEffectStyleSystemUltraThinMaterialLight;
        if (clampedGlass > 0.72) {
            blurStyle = isDark ? UIBlurEffectStyleSystemThinMaterialDark : UIBlurEffectStyleSystemThinMaterialLight;
        }
        self.effectView.effect = [UIBlurEffect effectWithStyle:blurStyle];
        self.effectView.alpha = (CGFloat)LCATClamp(clampedGlass * 0.94, 0.25, 0.96);
        self.effectView.hidden = NO;
    } else if (!glassEnabled) {
        self.effectView.effect = nil;
        self.effectView.hidden = YES;
    }

    // Translucent tint coat (clean minimalist surface when blur/glass is off)
    CGFloat tintAlpha = glassEnabled ? (self.usingNativeGlass ? clampedOpacity * 0.22 : clampedOpacity * 0.42) : MIN(0.92, clampedOpacity);
    self.tintOverlayView.backgroundColor = [baseTint colorWithAlphaComponent:tintAlpha];

    // Specular optical sheen only when glass shader is explicitly active
    if (glassEnabled && clampedGlass >= 0.35) {
        self.specularRimLayer.hidden = NO;
        CGFloat topHighlight = MIN(0.55, (isDark ? 0.12 : 0.30) * clampedGlass * MAX(0.5, self.specularBoost));
        CGFloat botHighlight = isDark ? 0.02 : 0.05;
        self.specularRimLayer.colors = @[
            (id)[UIColor.whiteColor colorWithAlphaComponent:topHighlight].CGColor,
            (id)[UIColor.whiteColor colorWithAlphaComponent:0.01].CGColor,
            (id)[UIColor.whiteColor colorWithAlphaComponent:botHighlight].CGColor
        ];
        self.specularRimLayer.locations = @[@0.0, @0.45, @1.0];
    } else {
        self.specularRimLayer.hidden = YES;
    }

    if (self.enhancedRim && glassEnabled && !self.borderless) {
        self.rimGradientLayer.hidden = NO;
        CGFloat rimTop = (isDark ? 0.55 : 0.85) * clampedGlass;
        self.rimGradientLayer.colors = @[
            (id)[UIColor.whiteColor colorWithAlphaComponent:rimTop].CGColor,
            (id)[UIColor.whiteColor colorWithAlphaComponent:0.08].CGColor,
            (id)[UIColor.whiteColor colorWithAlphaComponent:isDark ? 0.18 : 0.32].CGColor
        ];
        self.rimGradientLayer.locations = @[@0.0, @0.5, @1.0];
    } else {
        self.rimGradientLayer.hidden = YES;
    }

    if (self.borderless) {
        // 去描边优化：无边框线、无 specular 高光、底色再弱一档、去阴影
        self.layer.borderWidth = 0.0;
        self.layer.borderColor = nil;
        self.layer.shadowOpacity = 0.0;
        self.specularRimLayer.hidden = YES;
        self.rimGradientLayer.hidden = YES;
        self.tintOverlayView.backgroundColor = [baseTint colorWithAlphaComponent:tintAlpha * 0.55];
        return;
    }
    // Crisp minimalist hairline border
    UIColor *rim = borderColor ?: (isDark ? [UIColor colorWithWhite:1.0 alpha:0.18] : [UIColor colorWithWhite:0.0 alpha:0.08]);
    self.layer.borderWidth = glassEnabled ? 0.75 : 0.5;
    self.layer.borderColor = [rim colorWithAlphaComponent:glassEnabled ? (isDark ? 0.26 : 0.45) : (isDark ? 0.16 : 0.24)].CGColor;
}

@end

#pragma mark - LCATDecorOverlayView

@interface LCATDecorOverlayView ()
@property (nonatomic, strong) CAShapeLayer *hairlineLayer;
@property (nonatomic, strong) UIImageView *topLeftEmblem;
@property (nonatomic, strong) UIImageView *topRightEmblem;
@property (nonatomic, strong) UIImageView *bottomCornerEmblem;
@property (nonatomic) LCATDecorMotif currentMotif;
@property (nonatomic) BOOL currentRanaMode;
@property (nonatomic, strong) UIColor *currentAccent;
@end

@implementation LCATDecorOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = UIColor.clearColor;
        _hairlineLayer = [CAShapeLayer layer];
        _hairlineLayer.fillColor = UIColor.clearColor.CGColor;
        _hairlineLayer.lineWidth = 0.85;
        [self.layer addSublayer:_hairlineLayer];

        _topLeftEmblem = [UIImageView new];
        _topLeftEmblem.contentMode = UIViewContentModeScaleAspectFit;
        _topLeftEmblem.alpha = 0.75;
        [self addSubview:_topLeftEmblem];

        _topRightEmblem = [UIImageView new];
        _topRightEmblem.contentMode = UIViewContentModeScaleAspectFit;
        _topRightEmblem.alpha = 0.75;
        [self addSubview:_topRightEmblem];

        _bottomCornerEmblem = [UIImageView new];
        _bottomCornerEmblem.contentMode = UIViewContentModeScaleAspectFit;
        _bottomCornerEmblem.alpha = 0.62;
        [self addSubview:_bottomCornerEmblem];
    }
    return self;
}

- (UIImage *)vectorMotifImageFor:(LCATDecorMotif)motif color:(UIColor *)color {
    CGSize sz = CGSizeMake(32, 32);
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        [color setFill];
        [color setStroke];
        CGFloat cx = 16, cy = 16;
        switch (motif) {
            case LCATDecorMotifStar:
            case LCATDecorMotifSunHalo: {
                UIBezierPath *p = [UIBezierPath bezierPath];
                for (int i = 0; i < 8; i++) {
                    CGFloat ang = (CGFloat)(i * M_PI / 4.0);
                    CGFloat rad = (i % 2 == 0) ? 13.0 : 3.4;
                    CGPoint pt = CGPointMake(cx + cos(ang) * rad, cy + sin(ang) * rad);
                    if (i == 0) [p moveToPoint:pt]; else [p addLineToPoint:pt];
                }
                [p closePath];
                [p fill];
                break;
            }
            case LCATDecorMotifMoon: {
                UIBezierPath *outer = [UIBezierPath bezierPathWithArcCenter:CGPointMake(cx, cy) radius:11 startAngle:0 endAngle:M_PI * 2 clockwise:YES];
                [outer fill];
                CGContextSetBlendMode(c, kCGBlendModeClear);
                UIBezierPath *cut = [UIBezierPath bezierPathWithArcCenter:CGPointMake(cx + 5, cy - 3) radius:9.5 startAngle:0 endAngle:M_PI * 2 clockwise:YES];
                [cut fill];
                break;
            }
            case LCATDecorMotifButterfly: {
                UIBezierPath *lw = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(3, 6, 12, 11)];
                UIBezierPath *rw = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(17, 6, 12, 11)];
                UIBezierPath *lb = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(6, 16, 9, 10)];
                UIBezierPath *rb = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(17, 16, 9, 10)];
                [lw fill]; [rw fill]; [lb fill]; [rb fill];
                break;
            }
            case LCATDecorMotifSakura:
            case LCATDecorMotifSpiderLily:
            case LCATDecorMotifLeaf: {
                for (int i = 0; i < 5; i++) {
                    CGContextSaveGState(c);
                    CGContextTranslateCTM(c, cx, cy);
                    CGContextRotateCTM(c, (CGFloat)(i * (2.0 * M_PI / 5.0)));
                    UIBezierPath *petal = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(-3.5, -13, 7, 11)];
                    [petal fill];
                    CGContextRestoreGState(c);
                }
                break;
            }
            case LCATDecorMotifCrystal:
            case LCATDecorMotifRanaCat:
            default: {
                UIBezierPath *diamond = [UIBezierPath bezierPath];
                [diamond moveToPoint:CGPointMake(cx, 3)];
                [diamond addLineToPoint:CGPointMake(27, cy)];
                [diamond addLineToPoint:CGPointMake(cx, 29)];
                [diamond addLineToPoint:CGPointMake(5, cy)];
                [diamond closePath];
                diamond.lineWidth = 1.6;
                [diamond stroke];
                UIBezierPath *inner = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(cx - 3, cy - 3, 6, 6)];
                [inner fill];
                break;
            }
        }
    }];
}

- (void)applyPreset:(LCATThemePreset *)preset accentColor:(UIColor *)accentColor ranaDecorMode:(BOOL)ranaDecorMode {
    self.currentMotif = preset.decorMotif;
    self.currentRanaMode = ranaDecorMode;
    self.currentAccent = accentColor ?: preset.primaryColor;

    self.hairlineLayer.strokeColor = [self.currentAccent colorWithAlphaComponent:preset.isDark ? 0.24 : 0.28].CGColor;
    if (ranaDecorMode) {
        self.topLeftEmblem.image = LCATRanaPawIcon();
        self.topRightEmblem.image = LCATRanaPickIcon();
        self.bottomCornerEmblem.image = LCATRanaMatchaIcon();
        self.topLeftEmblem.alpha = 0.72;
        self.topRightEmblem.alpha = 0.72;
        self.bottomCornerEmblem.alpha = 0.52;
    } else {
        UIImage *motif = [self vectorMotifImageFor:preset.decorMotif color:[self.currentAccent colorWithAlphaComponent:0.75]];
        self.topLeftEmblem.image = motif;
        self.topRightEmblem.image = motif;
        self.bottomCornerEmblem.image = nil;
        self.topLeftEmblem.alpha = 0.55;
        self.topRightEmblem.alpha = 0.55;
    }
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    if (w < 40 || h < 40) return;

    UIEdgeInsets safe = self.window ? self.window.safeAreaInsets : self.safeAreaInsets;
    // Stay strictly clear of Dynamic Island / status bar clock & battery AND native toolbar pills
    CGFloat topY = MAX(58.0, safe.top + 48.0);
    CGFloat botY = h - MAX(20.0, safe.bottom + 14.0);

    // Subtle Genshin-style fine corner brackets & delicate emblems
    UIBezierPath *p = [UIBezierPath bezierPath];
    CGFloat m = 10.0, arm = 15.0;
    // Top-left L
    [p moveToPoint:CGPointMake(m, topY + arm)];
    [p addLineToPoint:CGPointMake(m, topY)];
    [p addLineToPoint:CGPointMake(m + arm, topY)];
    // Top-right L
    [p moveToPoint:CGPointMake(w - m - arm, topY)];
    [p addLineToPoint:CGPointMake(w - m, topY)];
    [p addLineToPoint:CGPointMake(w - m, topY + arm)];
    // Bottom-left L
    [p moveToPoint:CGPointMake(m, botY - arm)];
    [p addLineToPoint:CGPointMake(m, botY)];
    [p addLineToPoint:CGPointMake(m + arm, botY)];
    // Bottom-right L
    [p moveToPoint:CGPointMake(w - m - arm, botY)];
    [p addLineToPoint:CGPointMake(w - m, botY)];
    [p addLineToPoint:CGPointMake(w - m, botY - arm)];
    self.hairlineLayer.path = p.CGPath;
    self.hairlineLayer.frame = self.bounds;

    CGFloat badgeSz = self.currentRanaMode ? 20.0 : 16.0;
    self.topLeftEmblem.frame = CGRectMake(m + 4, topY + 3, badgeSz, badgeSz);
    self.topRightEmblem.frame = CGRectMake(w - m - badgeSz - 4, topY + 3, badgeSz, badgeSz);
    self.bottomCornerEmblem.frame = CGRectMake(m + 5, botY - badgeSz - 5, badgeSz, badgeSz);
}

@end

#pragma mark - LCATFontManager

@interface LCATFontManager ()
@property (nonatomic, copy, nullable) NSString *loadedFontName;
@property (nonatomic, copy, nullable) NSString *loadedFontPath;
@end

@implementation LCATFontManager

+ (instancetype)shared {
    static LCATFontManager *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [LCATFontManager new]; });
    return inst;
}

- (BOOL)registerCustomFontAtRelativePath:(nullable NSString *)relativePath {
    if (relativePath.length == 0 || !LCATIsSafeRelativePath(relativePath)) {
        self.loadedFontName = nil;
        self.loadedFontPath = nil;
        return NO;
    }
    NSString *fullPath = [LCATSubdirectory(@"Fonts") stringByAppendingPathComponent:relativePath];
    if (![NSFileManager.defaultManager fileExistsAtPath:fullPath]) {
        return NO;
    }
    if ([self.loadedFontPath isEqualToString:fullPath] && self.loadedFontName.length > 0) {
        return YES;
    }
    NSURL *url = [NSURL fileURLWithPath:fullPath];
    CFErrorRef cfErr = NULL;
    // Register for current process (OK if already registered)
    CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, &cfErr);
    if (cfErr) CFRelease(cfErr);

    NSArray *descs = (__bridge_transfer NSArray *)CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)url);
    if (descs.count > 0) {
        CTFontDescriptorRef desc = (__bridge CTFontDescriptorRef)descs.firstObject;
        NSString *psName = (__bridge_transfer NSString *)CTFontDescriptorCopyAttribute(desc, kCTFontNameAttribute);
        if (psName.length > 0) {
            self.loadedFontName = psName;
            self.loadedFontPath = fullPath;
            LCATLog(@"Registered custom font: %@", psName);
            return YES;
        }
    }
    return NO;
}

- (nullable NSString *)activeCustomFontPostScriptName {
    return self.loadedFontName;
}

- (UIFont *)fontOfSize:(CGFloat)size weight:(UIFontWeight)weight {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    CGFloat sz = (CGFloat)LCATClamp(size, 9.0, 40.0);
    if ([store.fontStyleKey isEqualToString:@"custom"] && store.customFontPath.length > 0) {
        if (!self.loadedFontName) {
            [self registerCustomFontAtRelativePath:store.customFontPath];
        }
        if (self.loadedFontName.length > 0) {
            UIFont *custom = [UIFont fontWithName:self.loadedFontName size:sz];
            if (custom) return custom;
        }
    }
    UIFont *base = [UIFont systemFontOfSize:sz weight:weight];
    UIFontDescriptorSystemDesign design = UIFontDescriptorSystemDesignDefault;
    if ([store.fontStyleKey isEqualToString:@"rounded"]) {
        design = UIFontDescriptorSystemDesignRounded;
    } else if ([store.fontStyleKey isEqualToString:@"serif"]) {
        design = UIFontDescriptorSystemDesignSerif;
    }
    if (design != UIFontDescriptorSystemDesignDefault) {
        UIFontDescriptor *desc = [base.fontDescriptor fontDescriptorWithDesign:design];
        if (desc) return [UIFont fontWithDescriptor:desc size:sz];
    }
    return base;
}

@end
