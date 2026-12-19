#import "LCATIconView.h"
#import "LCATIconNormalizer.h"
#import <QuartzCore/QuartzCore.h>

@interface LCATIconView ()
@property (nonatomic, strong) CALayer *ambientShadowLayer;
@property (nonatomic, strong) CALayer *contactShadowLayer;
@property (nonatomic, strong) CALayer *glowShadowLayer;
@property (nonatomic, strong, readwrite) UIView *iconClipView;
@property (nonatomic, strong, readwrite) UIImageView *imageView;
@property (nonatomic, strong) CAGradientLayer *highlightLayer;
@property (nonatomic, strong) UIView *pressedOverlay;

@property (nonatomic, strong) UIView *jitBadgeContainer;
@property (nonatomic, strong) UIImageView *jitBoltView;
@property (nonatomic, strong) UIView *lockBadgeContainer;
@property (nonatomic, strong) UIImageView *lockGlyphView;

@property (nonatomic) LCATCornerStyle cornerStyle;
@property (nonatomic) CGFloat customCornerRadius;
@property (nonatomic) BOOL naturalShadowEnabled;
@property (nonatomic) BOOL adaptiveBorderEnabled;
@property (nonatomic) BOOL highlightEnabled;
@property (nonatomic) BOOL glowEnabled;
@property (nonatomic) BOOL minimalDotBadge;
@property (nonatomic) BOOL smartNormalize;
@property (nonatomic) BOOL darkWall;
@property (nonatomic) BOOL minimalMode;
@property (nonatomic, strong) UIColor *accentColor;
@property (nonatomic, copy, nullable) NSString *pendingNormKey;
@property (nonatomic) CGSize lastLayoutBoundsSize;
@end

@implementation LCATIconView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = NO;
        self.userInteractionEnabled = NO;

        _ambientShadowLayer = [CALayer layer];
        _ambientShadowLayer.masksToBounds = NO;
        [self.layer addSublayer:_ambientShadowLayer];

        _contactShadowLayer = [CALayer layer];
        _contactShadowLayer.masksToBounds = NO;
        [self.layer addSublayer:_contactShadowLayer];

        _glowShadowLayer = [CALayer layer];
        _glowShadowLayer.masksToBounds = NO;
        _glowShadowLayer.hidden = YES;
        [self.layer addSublayer:_glowShadowLayer];

        _iconClipView = [UIView new];
        _iconClipView.backgroundColor = UIColor.clearColor;
        _iconClipView.clipsToBounds = YES;
        _iconClipView.userInteractionEnabled = NO;
        if (@available(iOS 13.0, *)) {
            _iconClipView.layer.cornerCurve = kCACornerCurveContinuous;
        }
        [self addSubview:_iconClipView];

        _imageView = [UIImageView new];
        _imageView.contentMode = UIViewContentModeScaleAspectFill;
        _imageView.clipsToBounds = YES;
        _imageView.backgroundColor = UIColor.clearColor;
        [_iconClipView addSubview:_imageView];

        _highlightLayer = [CAGradientLayer layer];
        _highlightLayer.colors = @[
            (id)[UIColor colorWithWhite:1.0 alpha:0.055].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.015].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor
        ];
        _highlightLayer.locations = @[@0.0, @0.28, @0.58];
        _highlightLayer.startPoint = CGPointMake(0.5, 0.0);
        _highlightLayer.endPoint = CGPointMake(0.5, 1.0);
        [_iconClipView.layer addSublayer:_highlightLayer];

        _pressedOverlay = [UIView new];
        _pressedOverlay.backgroundColor = UIColor.blackColor;
        _pressedOverlay.alpha = 0.0;
        _pressedOverlay.userInteractionEnabled = NO;
        [_iconClipView addSubview:_pressedOverlay];

        // Badges outside iconClipView so squircle never clips them
        _jitBadgeContainer = [UIView new];
        _jitBadgeContainer.backgroundColor = UIColor.systemOrangeColor;
        _jitBadgeContainer.layer.shadowColor = UIColor.blackColor.CGColor;
        _jitBadgeContainer.layer.shadowOpacity = 0.16;
        _jitBadgeContainer.layer.shadowRadius = 1.5;
        _jitBadgeContainer.layer.shadowOffset = CGSizeMake(0, 1.0);
        _jitBadgeContainer.hidden = YES;
        [self addSubview:_jitBadgeContainer];

        UIImageSymbolConfiguration *boltCfg = [UIImageSymbolConfiguration configurationWithPointSize:10.0 weight:UIFontWeightSemibold];
        _jitBoltView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"bolt.fill" withConfiguration:boltCfg]];
        _jitBoltView.tintColor = UIColor.whiteColor;
        _jitBoltView.contentMode = UIViewContentModeCenter;
        [_jitBadgeContainer addSubview:_jitBoltView];

        _lockBadgeContainer = [UIView new];
        _lockBadgeContainer.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.84];
        _lockBadgeContainer.layer.shadowColor = UIColor.blackColor.CGColor;
        _lockBadgeContainer.layer.shadowOpacity = 0.16;
        _lockBadgeContainer.layer.shadowRadius = 1.5;
        _lockBadgeContainer.layer.shadowOffset = CGSizeMake(0, 1.0);
        _lockBadgeContainer.hidden = YES;
        [self addSubview:_lockBadgeContainer];

        UIImageSymbolConfiguration *lockCfg = [UIImageSymbolConfiguration configurationWithPointSize:9.5 weight:UIFontWeightSemibold];
        _lockGlyphView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill" withConfiguration:lockCfg]];
        _lockGlyphView.tintColor = UIColor.whiteColor;
        _lockGlyphView.contentMode = UIViewContentModeCenter;
        [_lockBadgeContainer addSubview:_lockGlyphView];
    }
    return self;
}

- (CGFloat)cornerRadiusForSize:(CGFloat)size {
    if (size <= 1.0) return 0.0;
    switch (self.cornerStyle) {
        case LCATCornerStyleLight: return size * 0.16;
        case LCATCornerStyleSoft: return size * 0.26;
        case LCATCornerStyleExtraRounded: return size * 0.32;
        case LCATCornerStyleCircle: return size * 0.50;
        case LCATCornerStyleCustom:
        case LCATCornerStyleSystemSquircle:
        default:
            // 圆角滑杆按布局分别保存：当前布局滑杆 >0 就按滑杆值走，
            // 内层裁剪不再把滑杆封顶在系统拟合值；滑杆为 0 才自动拟合。
            // 选「系统拟合」预设时设置页会把当前布局滑杆清 0。
            if (self.customCornerRadius > 0.5) {
                return MIN(self.customCornerRadius, size * 0.50);
            }
            return size * 0.2237;
    }
}

- (CGFloat)currentCornerRadius {
    CGFloat size = MIN(CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds));
    return [self cornerRadiusForSize:size];
}

- (void)configureWithImage:(nullable UIImage *)image
                  cacheKey:(nullable NSString *)cacheKey
                    accent:(UIColor *)accent
                  settings:(LCATSettingsStore *)settings
                isDarkWall:(BOOL)isDarkWall
                  needsJIT:(BOOL)needsJIT
                  isLocked:(BOOL)isLocked
               minimalMode:(BOOL)minimalMode {
    [self configureWithImage:image cacheKey:cacheKey accent:accent settings:settings
                layoutConfig:nil isDarkWall:isDarkWall needsJIT:needsJIT
                    isLocked:isLocked minimalMode:minimalMode];
}

- (void)configureWithImage:(nullable UIImage *)image
                  cacheKey:(nullable NSString *)cacheKey
                    accent:(UIColor *)accent
                  settings:(LCATSettingsStore *)settings
              layoutConfig:(nullable LCATLayoutConfig *)layoutConfig
                isDarkWall:(BOOL)isDarkWall
                  needsJIT:(BOOL)needsJIT
                  isLocked:(BOOL)isLocked
               minimalMode:(BOOL)minimalMode {
    self.cornerStyle = settings.iconCornerStyle;
    self.customCornerRadius = layoutConfig ? layoutConfig.iconCornerRadius : settings.iconCornerRadius;
    self.naturalShadowEnabled = !settings.ultraMinimalMode && settings.iconNaturalShadowEnabled;
    self.adaptiveBorderEnabled = layoutConfig ? layoutConfig.iconBorderEnabled : settings.iconBorderEnabled;
    self.highlightEnabled = !settings.ultraMinimalMode && !settings.lowPowerMode && settings.iconHighlightEnabled;
    self.glowEnabled = !settings.ultraMinimalMode && !settings.lowPowerMode &&
        (layoutConfig ? layoutConfig.iconGlowEnabled : settings.iconGlowEnabled);
    self.minimalDotBadge = settings.minimalDotBadgeEnabled || minimalMode;
    self.smartNormalize = settings.smartIconNormalizeEnabled;
    self.darkWall = isDarkWall;
    self.minimalMode = minimalMode;
    self.accentColor = accent ?: UIColor.systemBlueColor;

    BOOL showJIT = settings.showJITBadge && needsJIT;
    // In minimal icon mode, still show lock badge if locked and compact JIT dot if needed
    self.jitBadgeContainer.hidden = !showJIT;
    self.lockBadgeContainer.hidden = !isLocked;

    [self updateRawImage:image cacheKey:cacheKey trimOuterBands:self.smartNormalize];
    [self applyVisualAppearance];
}

- (void)updateRawImage:(nullable UIImage *)image cacheKey:(nullable NSString *)cacheKey trimOuterBands:(BOOL)trim {
    if (!image) {
        self.pendingNormKey = nil;
        self.imageView.image = [UIImage systemImageNamed:@"app.fill"];
        self.imageView.tintColor = UIColor.secondaryLabelColor;
        self.imageView.contentMode = UIViewContentModeScaleAspectFit;
        return;
    }
    self.imageView.tintColor = nil;
    self.imageView.contentMode = UIViewContentModeScaleAspectFill;
    if (trim && cacheKey.length > 0) {
        // Show crisp upright immediately, normalize off main thread if not yet cached
        self.imageView.image = image;
        self.pendingNormKey = cacheKey;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            UIImage *norm = [LCATIconNormalizer normalizedIconForImage:image cacheKey:cacheKey trimOuterBands:YES];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || ![strongSelf.pendingNormKey isEqualToString:cacheKey]) return;
                if (norm) strongSelf.imageView.image = norm;
            });
        });
    } else {
        self.pendingNormKey = nil;
        self.imageView.image = trim ? [LCATIconNormalizer normalizedIconForImage:image cacheKey:nil trimOuterBands:YES] : image;
    }
}

- (void)applyVisualAppearance {
    CGFloat size = MIN(CGRectGetWidth(self.bounds), CGRectGetHeight(self.bounds));
    if (size < 2.0) return;

    CGFloat scale = MAX(1.0, self.traitCollection.displayScale);
    CGFloat pixel = 1.0 / scale;
    CGFloat radius = [self cornerRadiusForSize:size];
    CGRect rect = CGRectMake(0, 0, size, size);
    CGPathRef shadowPath = [UIBezierPath bezierPathWithRoundedRect:rect cornerRadius:radius].CGPath;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    self.iconClipView.frame = CGRectMake((CGRectGetWidth(self.bounds) - size) * 0.5,
                                         (CGRectGetHeight(self.bounds) - size) * 0.5,
                                         size, size);
    self.imageView.frame = self.iconClipView.bounds;
    self.highlightLayer.frame = self.iconClipView.bounds;
    self.highlightLayer.hidden = !self.highlightEnabled;
    self.pressedOverlay.frame = self.iconClipView.bounds;

    self.iconClipView.layer.cornerRadius = radius;
    if (@available(iOS 13.0, *)) {
        self.iconClipView.layer.cornerCurve = (self.cornerStyle == LCATCornerStyleCircle) ? kCACornerCurveCircular : kCACornerCurveContinuous;
    }

    if (self.adaptiveBorderEnabled) {
        self.iconClipView.layer.borderWidth = pixel;
        UIColor *edgeColor = self.darkWall
            ? [UIColor colorWithWhite:1.0 alpha:0.11]
            : [UIColor colorWithWhite:0.0 alpha:0.065];
        self.iconClipView.layer.borderColor = edgeColor.CGColor;
    } else {
        self.iconClipView.layer.borderWidth = 0.0;
        self.iconClipView.layer.borderColor = nil;
    }

    CGFloat factor = size / 60.0;
    if (self.naturalShadowEnabled) {
        self.ambientShadowLayer.hidden = NO;
        self.ambientShadowLayer.frame = self.iconClipView.frame;
        self.ambientShadowLayer.shadowColor = UIColor.blackColor.CGColor;
        self.ambientShadowLayer.shadowOpacity = self.darkWall ? 0.20f : 0.11f;
        self.ambientShadowLayer.shadowRadius = 4.0 * factor;
        self.ambientShadowLayer.shadowOffset = CGSizeMake(0, 2.0 * factor);
        self.ambientShadowLayer.shadowPath = shadowPath;

        self.contactShadowLayer.hidden = NO;
        self.contactShadowLayer.frame = self.iconClipView.frame;
        self.contactShadowLayer.shadowColor = UIColor.blackColor.CGColor;
        self.contactShadowLayer.shadowOpacity = self.darkWall ? 0.24f : 0.16f;
        self.contactShadowLayer.shadowRadius = 1.0 * factor;
        self.contactShadowLayer.shadowOffset = CGSizeMake(0, 0.5 * factor);
        self.contactShadowLayer.shadowPath = shadowPath;
    } else {
        self.ambientShadowLayer.hidden = YES;
        self.contactShadowLayer.hidden = YES;
    }

    if (self.glowEnabled) {
        self.glowShadowLayer.hidden = NO;
        self.glowShadowLayer.frame = self.iconClipView.frame;
        self.glowShadowLayer.shadowColor = self.accentColor.CGColor;
        self.glowShadowLayer.shadowOpacity = self.darkWall ? 0.28f : 0.16f;
        self.glowShadowLayer.shadowRadius = 7.0 * factor;
        self.glowShadowLayer.shadowOffset = CGSizeMake(0, 2.5 * factor);
        self.glowShadowLayer.shadowPath = shadowPath;
    } else {
        self.glowShadowLayer.hidden = YES;
    }

    // JIT Badge geometry
    if (!self.jitBadgeContainer.hidden) {
        if (self.minimalDotBadge) {
            CGFloat d = 7.0;
            self.jitBoltView.hidden = YES;
            self.jitBadgeContainer.frame = CGRectMake(CGRectGetMaxX(self.iconClipView.frame) - d + 1.5,
                                                      CGRectGetMinY(self.iconClipView.frame) - 1.5,
                                                      d, d);
            self.jitBadgeContainer.layer.cornerRadius = d * 0.5;
            self.jitBadgeContainer.layer.borderWidth = pixel;
            self.jitBadgeContainer.layer.borderColor = UIColor.whiteColor.CGColor;
        } else {
            CGFloat d = MIN(21.0, MAX(15.0, size * 0.28));
            CGFloat inset = d * 0.16;
            self.jitBoltView.hidden = NO;
            self.jitBadgeContainer.frame = CGRectMake(CGRectGetMaxX(self.iconClipView.frame) - d + inset,
                                                      CGRectGetMinY(self.iconClipView.frame) - inset,
                                                      d, d);
            self.jitBadgeContainer.layer.cornerRadius = d * 0.5;
            self.jitBadgeContainer.layer.borderWidth = pixel;
            self.jitBadgeContainer.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.92].CGColor;
            UIImageSymbolConfiguration *boltCfg = [UIImageSymbolConfiguration configurationWithPointSize:MAX(8.5, d * 0.55) weight:UIFontWeightSemibold];
            self.jitBoltView.preferredSymbolConfiguration = boltCfg;
            self.jitBoltView.frame = self.jitBadgeContainer.bounds;
        }
    }

    // Lock Badge geometry
    if (!self.lockBadgeContainer.hidden) {
        CGFloat d = MIN(19.0, MAX(14.0, size * 0.25));
        CGFloat inset = d * 0.12;
        self.lockBadgeContainer.frame = CGRectMake(CGRectGetMinX(self.iconClipView.frame) - inset,
                                                   CGRectGetMaxY(self.iconClipView.frame) - d + inset,
                                                   d, d);
        self.lockBadgeContainer.layer.cornerRadius = d * 0.5;
        self.lockBadgeContainer.layer.borderWidth = pixel;
        self.lockBadgeContainer.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.30].CGColor;
        UIImageSymbolConfiguration *lockCfg = [UIImageSymbolConfiguration configurationWithPointSize:MAX(8.0, d * 0.52) weight:UIFontWeightSemibold];
        self.lockGlyphView.preferredSymbolConfiguration = lockCfg;
        self.lockGlyphView.frame = self.lockBadgeContainer.bounds;
    }

    [CATransaction commit];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!CGSizeEqualToSize(self.lastLayoutBoundsSize, self.bounds.size)) {
        self.lastLayoutBoundsSize = self.bounds.size;
        [self applyVisualAppearance];
    }
}

- (void)traitCollectionDidChange:(nullable UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.displayScale != self.traitCollection.displayScale) {
        [self applyVisualAppearance];
    }
}

- (void)setPressed:(BOOL)pressed animated:(BOOL)animated {
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    CGFloat scale = (pressed && !reduceMotion) ? 0.965 : 1.0;
    CGFloat overlayAlpha = pressed ? 0.19 : 0.0;

    if (!animated) {
        [self.layer removeAllAnimations];
        [self.pressedOverlay.layer removeAllAnimations];
        self.transform = CGAffineTransformMakeScale(scale, scale);
        self.pressedOverlay.alpha = overlayAlpha;
        return;
    }

    UIViewAnimationOptions opts = UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction;
    void (^changes)(void) = ^{
        self.transform = CGAffineTransformMakeScale(scale, scale);
        self.pressedOverlay.alpha = overlayAlpha;
    };
    if (pressed || reduceMotion) {
        [UIView animateWithDuration:0.08 delay:0 options:(opts | UIViewAnimationOptionCurveEaseOut) animations:changes completion:nil];
    } else {
        [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.35 options:opts animations:changes completion:nil];
    }
}

- (void)resetPressStateImmediately {
    [self setPressed:NO animated:NO];
}

@end
