#import "LCATAppCells.h"
#import "LCATGlassAndDecor.h"
#import "LCATIconView.h"
#import "LCATCommon.h"
#import "LCATGridMetrics.h"
#import <QuartzCore/QuartzCore.h>

static UIColor *LCATResolveGameAccent(LCATAppEntry *entry,
                                      LCATGameCustomConfig *gameConfig,
                                      UIImage * _Nullable cover,
                                      UIImage * _Nullable icon,
                                      LCATSettingsStore *settings) {
    if (gameConfig.themeColorHex.length > 0) {
        return [LCATSettingsStore colorFromHex:gameConfig.themeColorHex fallback:[settings resolvedPrimaryColor]];
    }
    // 用户明确设了全局主色时盖过智能取色；每应用独立主题色仍优先（上方）
    if (!settings.customPrimaryColorHex.length && settings.autoGameAccentColor) {
        UIImage *sample = cover ?: icon;
        NSString *key = cover ? [entry.storageKey stringByAppendingString:@":cover"] : entry.storageKey;
        UIColor *autoColor = LCATExtractDominantColorForImage(sample, key);
        if (autoColor) return autoColor;
    }
    return [settings resolvedPrimaryColor];
}

static UIColor *LCATAdaptiveDesktopLabelColor(LCATSettingsStore *settings, BOOL isDarkWall) {
    if (settings.customTextColorHex.length > 0) {
        return [settings resolvedTextColor];
    }
    if (isDarkWall) {
        return [UIColor colorWithWhite:1.0 alpha:0.96];
    }
    return [UIColor colorWithRed:0.06 green:0.09 blue:0.14 alpha:0.92];
}

static void LCATApplyAdaptiveLabelShadow(UILabel *label, BOOL isDarkWall, BOOL needsShadow, LCATSettingsStore *settings) {
    if (!settings.complexBgReadabilityEnabled || (!isDarkWall && !needsShadow)) {
        label.layer.shadowOpacity = 0.0;
        label.layer.shadowRadius = 0.0;
        return;
    }
    label.layer.shadowColor = isDarkWall ? UIColor.blackColor.CGColor : [UIColor colorWithWhite:1.0 alpha:0.85].CGColor;
    label.layer.shadowOpacity = isDarkWall ? 0.42f : 0.55f;
    label.layer.shadowRadius = isDarkWall ? 2.4f : 1.6f;
    label.layer.shadowOffset = CGSizeMake(0, isDarkWall ? 1.0f : 0.5f);
    label.layer.masksToBounds = NO;
}

static UILabel *LCATMakeBadgeLabel(NSString *text, UIColor *bg, UIColor *fg) {
    UILabel *l = [UILabel new];
    l.text = text;
    l.font = [[LCATFontManager shared] fontOfSize:9.5 weight:UIFontWeightBold];
    l.textColor = fg;
    l.backgroundColor = bg;
    l.textAlignment = NSTextAlignmentCenter;
    l.layer.cornerRadius = 6.0;
    l.clipsToBounds = YES;
    return l;
}

static void LCATUpdateIconShadowPath(UIView *glowWrapper) {
    if (!glowWrapper) return;
    if (glowWrapper.layer.shadowOpacity > 0.01 && !CGRectIsEmpty(glowWrapper.bounds)) {
        glowWrapper.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:glowWrapper.bounds
                                                                cornerRadius:glowWrapper.layer.cornerRadius].CGPath;
    } else {
        glowWrapper.layer.shadowPath = nil;
    }
}

// 单元格配置来源：启动器注入的 effective 布局优先，否则自身布局。
static LCATLayoutMode LCATCellConfigMode(NSNumber *injected, LCATLayoutMode ownMode) {
    if (!injected) return ownMode;
    NSInteger m = injected.integerValue;
    if (m < LCATLayoutModeNativeList || m > LCATLayoutModeFeaturedGrid) return ownMode;
    return (LCATLayoutMode)m;
}

// 与 LCATIconView 内层裁剪同一套圆角算法，外层不再封顶滑杆/预设。
static CGFloat LCATIconCornerRadiusForSize(LCATCornerStyle style, LCATLayoutConfig *cfg, CGFloat size) {
    if (size <= 1.0) return 0.0;
    switch (style) {
        case LCATCornerStyleLight: return size * 0.16;
        case LCATCornerStyleSoft: return size * 0.26;
        case LCATCornerStyleExtraRounded: return size * 0.32;
        case LCATCornerStyleCircle: return size * 0.50;
        case LCATCornerStyleCustom:
        case LCATCornerStyleSystemSquircle:
        default:
            return cfg.iconCornerRadius > 0.5 ? MIN(cfg.iconCornerRadius, size * 0.50) : size * 0.2237;
    }
}

static void LCATApplyIconDecoration(UIView *iconView,
                                    UIView *glowWrapper,
                                    CGFloat iconSize,
                                    LCATSettingsStore *settings,
                                    LCATLayoutConfig *cfg,
                                    UIColor *accent) {
    (void)accent;
    // 描边/发光/阴影/高光统一由 LCATIconView 按完整配置绘制，
    // 这里只同步外层圆角，避免双层描边与双重发光。
    CGFloat radius = LCATIconCornerRadiusForSize(settings.iconCornerStyle, cfg, iconSize);
    iconView.layer.cornerRadius = radius;
    iconView.layer.cornerCurve = settings.iconCornerStyle == LCATCornerStyleCircle
        ? kCACornerCurveCircular : kCACornerCurveContinuous;
    iconView.clipsToBounds = NO; // 内层已裁剪；外层裁剪会切掉阴影与角标
    iconView.layer.borderWidth = 0.0;
    iconView.layer.borderColor = nil;
    if (glowWrapper) {
        glowWrapper.layer.cornerRadius = radius;
        glowWrapper.layer.cornerCurve = iconView.layer.cornerCurve;
        glowWrapper.layer.shadowOpacity = 0.0;
        glowWrapper.layer.shadowRadius = 0.0;
        glowWrapper.layer.shadowPath = nil;
    }
}

#pragma mark - LCATBaseAppCell

@interface LCATBaseAppCell ()
@property (nonatomic) BOOL cachedSmartTrim;
@property (nonatomic, strong, nullable) UIButton *jiggleDeleteButton;
@property (nonatomic, copy, nullable) void (^jiggleDeleteHandler)(void);
@property (nonatomic) BOOL jiggleActive;
@property (nonatomic) CFTimeInterval jigglePhase;
@end

@implementation LCATBaseAppCell

- (void)prepareForReuse {
    [super prepareForReuse];
    self.contentView.transform = CGAffineTransformIdentity;
    self.contentView.alpha = 1.0;
    UIView *target = [self contextMenuPreviewTargetView];
    if ([target isKindOfClass:LCATGlassView.class]) {
        [(LCATGlassView *)target setGlassPressed:NO animated:NO];
    }
    [self setJiggleEditing:NO phase:0 showDeleteBadge:NO onDeleteTapped:nil];
}

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    self.representedKey = entry.storageKey;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    NSString *title = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.accessibilityLabel = title;
    NSMutableArray<NSString *> *vals = [NSMutableArray array];
    if (entry.isLocked) [vals addObject:@"已锁定"];
    if (entry.isJITNeeded) [vals addObject:@"需要 JIT"];
    self.accessibilityValue = vals.count ? [vals componentsJoinedByString:@"，"] : nil;
}

- (void)updateIconImage:(UIImage *)icon {}
- (void)updateCoverImage:(nullable UIImage *)cover {}

- (UIView *)contextMenuPreviewTargetView {
    return self.contentView;
}

- (CGFloat)contextMenuPreviewCornerRadius {
    return 18.0;
}

- (void)ensureJiggleDeleteButton {
    if (self.jiggleDeleteButton) return;
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.frame = CGRectMake(0, 0, 22, 22);
    btn.layer.cornerRadius = 11.0;
    btn.clipsToBounds = YES;
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialLight]];
    blur.frame = btn.bounds;
    blur.userInteractionEnabled = NO;
    [btn addSubview:blur];
    UIImageSymbolConfiguration *sym = [UIImageSymbolConfiguration configurationWithPointSize:11.0 weight:UIImageSymbolWeightBold];
    UIImageView *minus = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"minus" withConfiguration:sym]];
    minus.tintColor = [UIColor colorWithWhite:0.15 alpha:0.90];
    minus.contentMode = UIViewContentModeCenter;
    minus.frame = btn.bounds;
    minus.userInteractionEnabled = NO;
    [btn addSubview:minus];
    btn.hidden = YES;
    [btn addTarget:self action:@selector(handleJiggleDeleteTap) forControlEvents:UIControlEventTouchUpInside];
    [self.contentView addSubview:btn];
    self.jiggleDeleteButton = btn;
}

- (void)handleJiggleDeleteTap {
    if (self.jiggleDeleteHandler) self.jiggleDeleteHandler();
}

- (void)layoutJiggleDeleteBadge {
    if (!self.jiggleDeleteButton || self.jiggleDeleteButton.hidden) return;
    UIView *target = [self contextMenuPreviewTargetView];
    CGRect targetFrame = [target convertRect:target.bounds toView:self.contentView];
    self.jiggleDeleteButton.center = CGPointMake(MAX(12.0, CGRectGetMinX(targetFrame) + 3.0),
                                                 MAX(12.0, CGRectGetMinY(targetFrame) + 3.0));
    [self.contentView bringSubviewToFront:self.jiggleDeleteButton];
}

- (void)setJiggleEditing:(BOOL)editing
                   phase:(CFTimeInterval)phase
         showDeleteBadge:(BOOL)showDelete
          onDeleteTapped:(nullable void (^)(void))onDelete {
    self.jiggleActive = editing;
    self.jigglePhase = phase;
    self.jiggleDeleteHandler = [onDelete copy];
    if (editing) {
        if (showDelete) {
            [self ensureJiggleDeleteButton];
            self.jiggleDeleteButton.hidden = NO;
            [self layoutJiggleDeleteBadge];
        } else {
            self.jiggleDeleteButton.hidden = YES;
        }
        if (self.window && ![self.contentView.layer animationForKey:@"lcat_springboard_jiggle"]) {
            CAKeyframeAnimation *rot = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
            rot.values = @[@(-0.032), @(0.032), @(-0.032)];
            rot.duration = 0.25;
            rot.repeatCount = HUGE_VALF;

            CAKeyframeAnimation *bob = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.y"];
            bob.values = @[@(-0.6), @(0.6), @(-0.6)];
            bob.duration = 0.28;
            bob.repeatCount = HUGE_VALF;

            CAAnimationGroup *grp = [CAAnimationGroup animation];
            grp.animations = @[rot, bob];
            grp.duration = 0.28;
            grp.repeatCount = HUGE_VALF;
            grp.timeOffset = phase;
            grp.removedOnCompletion = NO;
            [self.contentView.layer addAnimation:grp forKey:@"lcat_springboard_jiggle"];
        }
    } else {
        [self.contentView.layer removeAnimationForKey:@"lcat_springboard_jiggle"];
        self.jiggleDeleteButton.hidden = YES;
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    // 离屏暂停抖动动画，回屏且仍在编辑才恢复（复用/滚出不白跑动画）。
    if (!self.window) {
        [self.contentView.layer removeAnimationForKey:@"lcat_springboard_jiggle"];
    } else if (self.jiggleActive) {
        [self setJiggleEditing:YES phase:self.jigglePhase
               showDeleteBadge:(self.jiggleDeleteButton && !self.jiggleDeleteButton.hidden)
                onDeleteTapped:self.jiggleDeleteHandler];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.jiggleActive) {
        [self layoutJiggleDeleteBadge];
    }
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (self.jiggleActive) return;
    UIView *target = [self contextMenuPreviewTargetView];
    if ([target isKindOfClass:LCATGlassView.class]) {
        [(LCATGlassView *)target setGlassPressed:highlighted animated:YES];
    }
    self.contentView.transform = CGAffineTransformIdentity;
    self.contentView.alpha = highlighted ? 0.82 : 1.0;
}

@end

#pragma mark - 1. LCATDesktopGridCell

@interface LCATDesktopGridCell ()
@property (nonatomic, strong) LCATGlassView *glassCard;
@property (nonatomic, strong) UIView *iconShadowWrap;
@property (nonatomic, strong) LCATIconView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *jitBadge;
@property (nonatomic, strong) UIImageView *lockBadge;
@property (nonatomic) CGFloat cachedIconSize;
@property (nonatomic) CGFloat cachedFontSize;
@property (nonatomic) BOOL cachedShowName;
@end

@implementation LCATDesktopGridCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;

        _glassCard = [[LCATGlassView alloc] initWithCornerRadius:26.0];
        _glassCard.interactiveGlass = NO; // 卡片多：不逐卡开交互折射，靠模糊+染色+rim 高光，保性能
        _glassCard.enhancedRim = YES;
        _glassCard.specularBoost = 1.3;
        [self.contentView addSubview:_glassCard];

        _iconShadowWrap = [UIView new];
        _iconShadowWrap.backgroundColor = UIColor.clearColor;
        [_glassCard.contentView addSubview:_iconShadowWrap];

        _iconView = [LCATIconView new];
        [_iconShadowWrap addSubview:_iconView];

        _titleLabel = [UILabel new];
        _titleLabel.textAlignment = NSTextAlignmentLeft;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumScaleFactor = 0.90;
        _titleLabel.numberOfLines = 1;
        [_glassCard.contentView addSubview:_titleLabel];

        _versionLabel = [UILabel new];
        _versionLabel.textAlignment = NSTextAlignmentLeft;
        _versionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _versionLabel.numberOfLines = 1;
        [_glassCard.contentView addSubview:_versionLabel];

        _jitBadge = LCATMakeBadgeLabel(@"JIT", [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:0.92], UIColor.whiteColor);
        _jitBadge.hidden = YES;
        [_glassCard.contentView addSubview:_jitBadge];

        _lockBadge = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill"]];
        _lockBadge.contentMode = UIViewContentModeCenter;
        _lockBadge.tintColor = UIColor.whiteColor;
        _lockBadge.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
        _lockBadge.layer.cornerRadius = 9;
        _lockBadge.clipsToBounds = YES;
        _lockBadge.hidden = YES;
        [_glassCard.contentView addSubview:_lockBadge];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self.iconView resetPressStateImmediately];
}

- (void)setHighlighted:(BOOL)highlighted {
    // Keep title stationary and never leak wallpaper through icon alpha — let LCATIconView handle native dark press overlay
    [super setHighlighted:highlighted];
    if (self.jiggleActive) return;
    // Cancel base cell transform so only the icon itself gently scales, matching iOS SpringBoard
    self.contentView.transform = CGAffineTransformIdentity;
    [self.iconView setPressed:highlighted animated:YES];
}

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    [super configureWithEntry:entry gameConfig:gameConfig icon:icon cover:cover settings:settings isSelected:isSelected];
    UIColor *accent = LCATResolveGameAccent(entry, gameConfig, cover, icon, settings);
    self.cachedSmartTrim = settings.smartIconNormalizeEnabled;
    // 卡片底色：单应用色/全局主色优先；都没设时只有开智能取色才提取图标主色，
    // 关时用主题主色（accent 已按此规则解析），不再无条件取色。
    UIColor *iconTint = accent;
    LCATThemePreset *preset = [settings activePreset];
    LCATLayoutMode cfgMode = LCATCellConfigMode(self.configLayoutMode, LCATLayoutModeDesktopGrid);
    LCATLayoutConfig *cfg = [settings layoutConfigForMode:cfgMode];
    self.glassCard.preserveBorderColor = settings.customCardBorderColorHex.length > 0;
    [self.glassCard applyThemeWithTint:iconTint
                           borderColor:settings.customCardBorderColorHex.length ? [settings resolvedCardBorderColor] : [UIColor colorWithWhite:1.0 alpha:0.55]
                               opacity:cfg.cardOpacity
                                isDark:preset.isDark
                          glassEnabled:settings.liquidGlassEnabled
                     preferNativeGlass:settings.preferNativeLiquidGlass
                        glassIntensity:settings.glassIntensity];

    self.cachedIconSize = cfg.effectiveIconSize * LCATLayoutDensityIconScale(settings.layoutDensity);
    self.cachedFontSize = cfg.fontSize;
    self.cachedShowName = cfg.showAppNames;
    [self.iconView configureWithImage:icon ?: [UIImage systemImageNamed:@"app.fill"]
                             cacheKey:self.representedKey accent:accent settings:settings
                         layoutConfig:cfg isDarkWall:preset.isDark
                             needsJIT:entry.isJITNeeded isLocked:entry.isLocked minimalMode:NO];
    self.titleLabel.text = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize + 4.0 weight:UIFontWeightSemibold];
    UIColor *appText = [settings resolvedAppTextColorForMode:cfgMode fallback:([settings hasCustomBackgroundImage] ? UIColor.whiteColor : [UIColor colorWithWhite:0.08 alpha:0.92])];
    self.titleLabel.textColor = appText;
    self.titleLabel.hidden = !cfg.showAppNames;
    self.titleLabel.layer.shadowOpacity = 0.0;
    self.versionLabel.text = entry.version.length ? entry.version : entry.bundleId;
    self.versionLabel.font = [[LCATFontManager shared] fontOfSize:MAX(8.0, cfg.fontSize + 0.5) weight:UIFontWeightRegular];
    self.versionLabel.textColor = (cfg.appTextColorHex.length || settings.customTextColorHex.length) ? [appText colorWithAlphaComponent:0.55] : ([settings hasCustomBackgroundImage] ? [UIColor.whiteColor colorWithAlphaComponent:0.65] : [UIColor colorWithWhite:0.15 alpha:0.55]);
    self.versionLabel.hidden = !cfg.showAppNames;

    // JIT/锁定标记统一由图标视图绘制（极简小圆点开关随之生效），不叠双标记。
    self.jitBadge.hidden = YES;
    self.lockBadge.hidden = YES;

    LCATApplyIconDecoration(self.iconView, self.iconShadowWrap, self.cachedIconSize, settings, cfg, accent);
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon {
    [self.iconView updateRawImage:icon cacheKey:self.representedKey trimOuterBands:self.cachedSmartTrim];
}

- (UIView *)contextMenuPreviewTargetView { return self.glassCard; }
- (CGFloat)contextMenuPreviewCornerRadius { return 26.0; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    self.glassCard.frame = self.bounds;
    CGFloat sz = MIN(self.cachedIconSize > 0 ? self.cachedIconSize : 58.0, h - 24.0);
    self.iconShadowWrap.frame = CGRectMake(14.0, (h - sz) * 0.5, sz, sz);
    self.iconView.frame = self.iconShadowWrap.bounds;
    LCATUpdateIconShadowPath(self.iconShadowWrap);
    self.jitBadge.frame = CGRectMake(CGRectGetMaxX(self.iconShadowWrap.frame) - 22, 6, 26, 14);
    self.lockBadge.frame = CGRectMake(CGRectGetMaxX(self.iconShadowWrap.frame) - 18, CGRectGetMaxY(self.iconShadowWrap.frame) - 18, 18, 18);
    CGFloat textX = CGRectGetMaxX(self.iconShadowWrap.frame) + 12.0;
    CGFloat textW = MAX(40.0, w - textX - 10.0);
    CGFloat titleH = (self.cachedFontSize > 0 ? self.cachedFontSize : 13.0) + 11.0;
    CGFloat versionH = MAX(14.0, (self.cachedFontSize > 0 ? self.cachedFontSize : 13.0) + 7.0);
    self.titleLabel.frame = CGRectMake(textX, h * 0.5 - titleH + 2.0, textW, titleH);
    self.versionLabel.frame = CGRectMake(textX, h * 0.5 + 2.0, textW, versionH);
}

@end

#pragma mark - 2. LCATAnimeCardCell

@interface LCATAnimeCardCell ()
@property (nonatomic, strong) LCATGlassView *glassCard;
@property (nonatomic, strong) UIImageView *bannerImageView;
@property (nonatomic, strong) CAGradientLayer *bannerScrim;
@property (nonatomic, strong) UIView *accentStripe;
@property (nonatomic, strong) UIView *iconShadowWrap;
@property (nonatomic, strong) LCATIconView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *jitBadge;
@property (nonatomic, strong) UILabel *sharedBadge;
@property (nonatomic, strong) UIImageView *lockBadge;
@property (nonatomic) CGFloat cachedIconSize;
@end

@implementation LCATAnimeCardCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;

        _glassCard = [[LCATGlassView alloc] initWithCornerRadius:20.0];
        _glassCard.interactiveGlass = NO;
        _glassCard.userInteractionEnabled = NO;
        [self.contentView addSubview:_glassCard];

        _bannerImageView = [UIImageView new];
        _bannerImageView.contentMode = UIViewContentModeScaleAspectFill;
        _bannerImageView.clipsToBounds = YES;
        [_glassCard.contentView addSubview:_bannerImageView];

        _bannerScrim = [CAGradientLayer layer];
        _bannerScrim.startPoint = CGPointMake(0.5, 0.0);
        _bannerScrim.endPoint = CGPointMake(0.5, 1.0);
        [_bannerImageView.layer addSublayer:_bannerScrim];

        _accentStripe = [UIView new];
        _accentStripe.layer.cornerRadius = 1.5;
        [_glassCard.contentView addSubview:_accentStripe];

        _iconShadowWrap = [UIView new];
        [_glassCard.contentView addSubview:_iconShadowWrap];

        _iconView = [LCATIconView new];
        [_iconShadowWrap addSubview:_iconView];

        _titleLabel = [UILabel new];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_glassCard.contentView addSubview:_titleLabel];

        _subtitleLabel = [UILabel new];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_glassCard.contentView addSubview:_subtitleLabel];

        _jitBadge = LCATMakeBadgeLabel(@"JIT", [UIColor colorWithRed:0.92 green:0.54 blue:0.16 alpha:0.92], UIColor.whiteColor);
        _jitBadge.hidden = YES;
        [_glassCard.contentView addSubview:_jitBadge];

        _sharedBadge = LCATMakeBadgeLabel(@"共享", [UIColor colorWithRed:0.26 green:0.62 blue:0.94 alpha:0.88], UIColor.whiteColor);
        [_glassCard.contentView addSubview:_sharedBadge];

        _lockBadge = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill"]];
        _lockBadge.contentMode = UIViewContentModeCenter;
        _lockBadge.tintColor = UIColor.whiteColor;
        _lockBadge.backgroundColor = [UIColor colorWithWhite:0 alpha:0.65];
        _lockBadge.layer.cornerRadius = 9;
        _lockBadge.clipsToBounds = YES;
        _lockBadge.hidden = YES;
        [_glassCard.contentView addSubview:_lockBadge];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self.iconView resetPressStateImmediately];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (!self.jiggleActive) {
        [self.iconView setPressed:highlighted animated:YES];
    }
}

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    [super configureWithEntry:entry gameConfig:gameConfig icon:icon cover:cover settings:settings isSelected:isSelected];

    LCATThemePreset *preset = [settings activePreset];
    UIColor *accent = LCATResolveGameAccent(entry, gameConfig, cover, icon, settings);
    self.cachedSmartTrim = settings.smartIconNormalizeEnabled;
    UIColor *border = settings.customCardBorderColorHex.length ? [settings resolvedCardBorderColor]
        : ((isSelected || settings.autoGameAccentColor) ? accent : [settings resolvedCardBorderColor]);

    LCATLayoutConfig *cfg = [settings layoutConfigForMode:LCATLayoutModeAnimeCard];
    self.glassCard.preserveBorderColor = settings.customCardBorderColorHex.length > 0;
    [self.glassCard applyThemeWithTint:preset.cardTintColor
                           borderColor:border
                               opacity:cfg.cardOpacity
                                isDark:preset.isDark
                          glassEnabled:settings.liquidGlassEnabled
                     preferNativeGlass:settings.preferNativeLiquidGlass
                        glassIntensity:settings.glassIntensity];

    self.bannerImageView.image = cover ?: icon;
    self.bannerImageView.alpha = cover ? 0.92 : 0.24;
    self.bannerScrim.colors = @[
        (id)[UIColor.clearColor CGColor],
        (id)[(preset.isDark ? [UIColor colorWithWhite:0.05 alpha:0.85] : [UIColor colorWithWhite:1.0 alpha:0.80]) CGColor]
    ];

    self.accentStripe.hidden = YES;
    self.cachedIconSize = cfg.effectiveIconSize * LCATLayoutDensityIconScale(settings.layoutDensity);
    [self.iconView configureWithImage:icon ?: [UIImage systemImageNamed:@"gamecontroller.fill"]
                             cacheKey:self.representedKey accent:accent settings:settings
                         layoutConfig:cfg isDarkWall:preset.isDark
                             needsJIT:entry.isJITNeeded isLocked:entry.isLocked minimalMode:NO];
    LCATApplyIconDecoration(self.iconView, self.iconShadowWrap, self.cachedIconSize, settings, cfg, accent);

    NSString *title = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.text = title;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize + 0.5 weight:UIFontWeightSemibold];
    UIColor *appText = [settings resolvedAppTextColorForMode:LCATLayoutModeAnimeCard fallback:[settings resolvedAppInterfaceTextColor]];
    self.titleLabel.textColor = appText;
    self.titleLabel.hidden = !cfg.showAppNames;

    NSString *bio = gameConfig.gameBio.length ? gameConfig.gameBio : (entry.remark.length ? entry.remark : (entry.version.length ? [@"v" stringByAppendingString:entry.version] : entry.bundleId));
    self.subtitleLabel.text = bio;
    self.subtitleLabel.font = [[LCATFontManager shared] fontOfSize:MAX(8.0, cfg.fontSize - 2.0) weight:UIFontWeightRegular];
    self.subtitleLabel.textColor = cfg.appTextColorHex.length ? [appText colorWithAlphaComponent:0.55] : [settings resolvedAppInterfaceSecondaryTextColor];
    self.subtitleLabel.hidden = !cfg.showAppNames; // 关显示名称时副标题一并隐藏
    self.jitBadge.font = [[LCATFontManager shared] fontOfSize:9.5 weight:UIFontWeightBold];
    self.sharedBadge.font = [[LCATFontManager shared] fontOfSize:9.5 weight:UIFontWeightBold];

    self.jitBadge.hidden = YES; // 图标视图统一绘制 JIT/锁定标记
    self.sharedBadge.hidden = !entry.isShared;
    self.lockBadge.hidden = YES;

    self.transform = CGAffineTransformIdentity;
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon {
    [self.iconView updateRawImage:icon cacheKey:self.representedKey trimOuterBands:self.cachedSmartTrim];
    if (!self.bannerImageView.image) self.bannerImageView.image = icon;
}

- (void)updateCoverImage:(nullable UIImage *)cover {
    if (cover) {
        self.bannerImageView.image = cover;
        self.bannerImageView.alpha = 0.92;
    }
}

- (UIView *)contextMenuPreviewTargetView { return self.glassCard; }
- (CGFloat)contextMenuPreviewCornerRadius { return self.glassCard.cornerRadius; }

- (void)layoutSubviews {
    [super layoutSubviews];
    self.glassCard.frame = self.contentView.bounds;
    CGFloat w = self.glassCard.bounds.size.width;
    CGFloat h = self.glassCard.bounds.size.height;

    CGFloat bannerH = floor(h * 0.58);
    self.bannerImageView.frame = CGRectMake(0, 0, w, bannerH);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.bannerScrim.frame = self.bannerImageView.bounds;
    [CATransaction commit];

    self.accentStripe.frame = CGRectMake(10, bannerH - 3, 28, 3);
    CGFloat iconSz = MIN(self.cachedIconSize > 0 ? self.cachedIconSize : 48.0, MAX(38.0, h * 0.65));
    self.iconShadowWrap.frame = CGRectMake(10, h - iconSz - 10, iconSz, iconSz);
    self.iconView.frame = self.iconShadowWrap.bounds;
    LCATUpdateIconShadowPath(self.iconShadowWrap);

    CGFloat textX = CGRectGetMaxX(self.iconShadowWrap.frame) + 10;
    CGFloat textW = MAX(20, w - textX - 10);
    self.titleLabel.frame = CGRectMake(textX, CGRectGetMinY(self.iconShadowWrap.frame) + 3, textW, 20);
    self.subtitleLabel.frame = CGRectMake(textX, CGRectGetMaxY(self.titleLabel.frame) + 2, textW, 16);
    CGFloat badgeX = w - 8;
    if (!self.jitBadge.hidden) {
        badgeX -= 30;
        self.jitBadge.frame = CGRectMake(badgeX, 8, 30, 15);
        badgeX -= 4;
    }
    if (!self.sharedBadge.hidden) {
        badgeX -= 30;
        self.sharedBadge.frame = CGRectMake(badgeX, 8, 30, 15);
    }
    self.lockBadge.frame = CGRectMake(8, 8, 18, 18);
}

@end

#pragma mark - 3. LCATHorizontalCoverCell

@interface LCATHorizontalCoverCell ()
@property (nonatomic, strong) LCATGlassView *glassCard;
@property (nonatomic, strong) UIImageView *coverImageView;
@property (nonatomic, strong) CAGradientLayer *bottomGradient;
@property (nonatomic, strong) UIView *iconShadowWrap;
@property (nonatomic, strong) LCATIconView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *bioLabel;
@property (nonatomic, strong) UILabel *jitBadge;
@property (nonatomic) CGFloat cachedIconSize;
@end

@implementation LCATHorizontalCoverCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        _glassCard = [[LCATGlassView alloc] initWithCornerRadius:22.0];
        _glassCard.interactiveGlass = NO;
        _glassCard.userInteractionEnabled = NO;
        [self.contentView addSubview:_glassCard];

        _coverImageView = [UIImageView new];
        _coverImageView.contentMode = UIViewContentModeScaleAspectFill;
        _coverImageView.clipsToBounds = YES;
        [_glassCard.contentView addSubview:_coverImageView];

        _bottomGradient = [CAGradientLayer layer];
        _bottomGradient.colors = @[
            (id)[UIColor.clearColor CGColor],
            (id)[[UIColor colorWithWhite:0.04 alpha:0.84] CGColor]
        ];
        _bottomGradient.locations = @[@0.38, @1.0];
        [_coverImageView.layer addSublayer:_bottomGradient];

        _iconShadowWrap = [UIView new];
        [_glassCard.contentView addSubview:_iconShadowWrap];

        _iconView = [LCATIconView new];
        [_iconShadowWrap addSubview:_iconView];

        _titleLabel = [UILabel new];
        _titleLabel.textColor = UIColor.whiteColor;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_glassCard.contentView addSubview:_titleLabel];

        _bioLabel = [UILabel new];
        _bioLabel.textColor = [UIColor colorWithWhite:0.88 alpha:1.0];
        _bioLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_glassCard.contentView addSubview:_bioLabel];

        _jitBadge = LCATMakeBadgeLabel(@"JIT", [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:0.95], UIColor.whiteColor);
        _jitBadge.hidden = YES;
        [_glassCard.contentView addSubview:_jitBadge];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self.iconView resetPressStateImmediately];
}

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    [super configureWithEntry:entry gameConfig:gameConfig icon:icon cover:cover settings:settings isSelected:isSelected];
    UIColor *accent = LCATResolveGameAccent(entry, gameConfig, cover, icon, settings);
    self.cachedSmartTrim = settings.smartIconNormalizeEnabled;

    LCATLayoutConfig *cfg = [settings layoutConfigForMode:LCATLayoutModeHorizontalCover];
    self.glassCard.preserveBorderColor = settings.customCardBorderColorHex.length > 0;
    [self.glassCard applyThemeWithTint:accent
                           borderColor:settings.customCardBorderColorHex.length ? [settings resolvedCardBorderColor] : (isSelected ? accent : [settings resolvedCardBorderColor])
                               opacity:cfg.cardOpacity
                                isDark:YES
                          glassEnabled:settings.liquidGlassEnabled
                     preferNativeGlass:settings.preferNativeLiquidGlass
                        glassIntensity:settings.glassIntensity];

    self.coverImageView.image = cover ?: icon;
    self.coverImageView.alpha = cover ? 0.98 : 0.42;
    self.cachedIconSize = cfg.effectiveIconSize * LCATLayoutDensityIconScale(settings.layoutDensity);
    [self.iconView configureWithImage:icon ?: [UIImage systemImageNamed:@"gamecontroller.fill"]
                             cacheKey:self.representedKey accent:accent settings:settings
                         layoutConfig:cfg isDarkWall:YES
                             needsJIT:entry.isJITNeeded isLocked:entry.isLocked minimalMode:NO];
    LCATApplyIconDecoration(self.iconView, self.iconShadowWrap, self.cachedIconSize, settings, cfg, accent);

    self.titleLabel.text = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize + 3.0 weight:UIFontWeightBold];
    UIColor *appText = [settings resolvedAppTextColorForMode:LCATLayoutModeHorizontalCover fallback:UIColor.whiteColor];
    self.titleLabel.textColor = appText;
    self.bioLabel.textColor = (cfg.appTextColorHex.length || settings.customTextColorHex.length) ? [appText colorWithAlphaComponent:0.55] : [UIColor colorWithWhite:0.88 alpha:1.0];
    self.titleLabel.hidden = !cfg.showAppNames;

    self.bioLabel.text = gameConfig.gameBio.length ? gameConfig.gameBio : (entry.remark.length ? entry.remark : @"轻点启动 · 长按自定义专属封面与主题");
    self.bioLabel.font = [[LCATFontManager shared] fontOfSize:MAX(8.0, cfg.fontSize - 1.0) weight:UIFontWeightRegular];
    self.bioLabel.hidden = !cfg.showAppNames; // 关显示名称时简介一并隐藏
    self.jitBadge.hidden = YES; // 图标视图统一绘制 JIT 标记

    self.transform = CGAffineTransformIdentity;
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon {
    [self.iconView updateRawImage:icon cacheKey:self.representedKey trimOuterBands:self.cachedSmartTrim];
    if (!self.coverImageView.image) self.coverImageView.image = icon;
}
- (void)updateCoverImage:(nullable UIImage *)cover {
    if (cover) { self.coverImageView.image = cover; self.coverImageView.alpha = 0.98; }
}

- (UIView *)contextMenuPreviewTargetView { return self.glassCard; }
- (CGFloat)contextMenuPreviewCornerRadius { return self.glassCard.cornerRadius; }

- (void)layoutSubviews {
    [super layoutSubviews];
    self.glassCard.frame = self.contentView.bounds;
    self.coverImageView.frame = self.glassCard.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.bottomGradient.frame = self.coverImageView.bounds;
    [CATransaction commit];

    CGFloat w = self.glassCard.bounds.size.width;
    CGFloat h = self.glassCard.bounds.size.height;
    CGFloat iconSz = self.cachedIconSize > 0 ? self.cachedIconSize : 52.0;
    self.iconShadowWrap.frame = CGRectMake(14, h - iconSz - 14, iconSz, iconSz);
    self.iconView.frame = self.iconShadowWrap.bounds;
    LCATUpdateIconShadowPath(self.iconShadowWrap);
    self.titleLabel.frame = CGRectMake(14 + iconSz + 12, h - 62, w - iconSz - 42, 24);
    self.bioLabel.frame = CGRectMake(14 + iconSz + 12, h - 36, w - iconSz - 42, 18);
    self.jitBadge.frame = CGRectMake(w - 44, 12, 32, 17);
}

@end

#pragma mark - 4. LCATLargePosterCell

@interface LCATLargePosterCell ()
@property (nonatomic, strong) LCATGlassView *glassCard;
@property (nonatomic, strong) UIImageView *posterImageView;
@property (nonatomic, strong) CAGradientLayer *posterGradient;
@property (nonatomic, strong) LCATGlassView *bottomPlate;
@property (nonatomic, strong) UIView *miniIconShadowWrap;
@property (nonatomic, strong) LCATIconView *miniIconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *jitBadge;
@property (nonatomic) CGFloat cachedIconSize;
@end

@implementation LCATLargePosterCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        _glassCard = [[LCATGlassView alloc] initWithCornerRadius:18.0];
        _glassCard.interactiveGlass = NO;
        _glassCard.userInteractionEnabled = NO;
        [self.contentView addSubview:_glassCard];

        _posterImageView = [UIImageView new];
        _posterImageView.contentMode = UIViewContentModeScaleAspectFill;
        _posterImageView.clipsToBounds = YES;
        [_glassCard.contentView addSubview:_posterImageView];

        _posterGradient = [CAGradientLayer layer];
        _posterGradient.colors = @[
            (id)[UIColor.clearColor CGColor],
            (id)[[UIColor colorWithWhite:0.03 alpha:0.84] CGColor]
        ];
        _posterGradient.locations = @[@0.52, @1.0];
        [_posterImageView.layer addSublayer:_posterGradient];

        _bottomPlate = [[LCATGlassView alloc] initWithCornerRadius:14.0];
        [_glassCard.contentView addSubview:_bottomPlate];

        _miniIconShadowWrap = [UIView new];
        [_bottomPlate.contentView addSubview:_miniIconShadowWrap];
        _miniIconView = [LCATIconView new];
        [_miniIconShadowWrap addSubview:_miniIconView];

        _titleLabel = [UILabel new];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.textColor = UIColor.whiteColor;
        [_bottomPlate.contentView addSubview:_titleLabel];

        _metaLabel = [UILabel new];
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.textColor = [UIColor colorWithWhite:0.86 alpha:1.0];
        [_bottomPlate.contentView addSubview:_metaLabel];

        _jitBadge = LCATMakeBadgeLabel(@"JIT", [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:0.95], UIColor.whiteColor);
        _jitBadge.hidden = YES;
        [_glassCard.contentView addSubview:_jitBadge];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self.miniIconView resetPressStateImmediately];
    self.miniIconView.hidden = NO; // 复用后恢复小图标显示
    self.miniIconShadowWrap.hidden = NO;
}

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    [super configureWithEntry:entry gameConfig:gameConfig icon:icon cover:cover settings:settings isSelected:isSelected];
    LCATThemePreset *preset = [settings activePreset];
    UIColor *accent = LCATResolveGameAccent(entry, gameConfig, cover, icon, settings);
    self.cachedSmartTrim = settings.smartIconNormalizeEnabled;

    LCATLayoutConfig *cfg = [settings layoutConfigForMode:LCATLayoutModeLargePoster];
    self.glassCard.preserveBorderColor = settings.customCardBorderColorHex.length > 0;
    self.bottomPlate.preserveBorderColor = settings.customCardBorderColorHex.length > 0;
    [self.glassCard applyThemeWithTint:preset.cardTintColor
                           borderColor:settings.customCardBorderColorHex.length ? [settings resolvedCardBorderColor] : (isSelected ? accent : [settings resolvedCardBorderColor])
                               opacity:cfg.cardOpacity
                                isDark:preset.isDark
                          glassEnabled:settings.liquidGlassEnabled
                     preferNativeGlass:settings.preferNativeLiquidGlass
                        glassIntensity:settings.glassIntensity];

    [self.bottomPlate applyThemeWithTint:preset.cardTintColor
                             borderColor:settings.customCardBorderColorHex.length ? [settings resolvedCardBorderColor] : accent
                                 opacity:MIN(0.92, cfg.cardOpacity + 0.14)
                                  isDark:preset.isDark
                            glassEnabled:settings.liquidGlassEnabled
                       preferNativeGlass:NO
                          glassIntensity:settings.glassIntensity];

    self.posterImageView.image = cover ?: icon;
    self.posterImageView.alpha = cover ? 1.0 : 0.48;
    self.cachedIconSize = cfg.effectiveIconSize * LCATLayoutDensityIconScale(settings.layoutDensity);
    self.miniIconView.hidden = NO;
    self.miniIconShadowWrap.hidden = NO;
    [self.miniIconView configureWithImage:icon ?: [UIImage systemImageNamed:@"gamecontroller.fill"]
                                 cacheKey:self.representedKey accent:accent settings:settings
                             layoutConfig:cfg isDarkWall:preset.isDark
                                 needsJIT:entry.isJITNeeded isLocked:entry.isLocked minimalMode:NO];
    // 海报小图标同样吃圆角/描边/发光/阴影/高光/小圆点设置
    LCATApplyIconDecoration(self.miniIconView, self.miniIconShadowWrap, self.cachedIconSize, settings, cfg, accent);
    self.titleLabel.text = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize + 1.0 weight:UIFontWeightBold];
    UIColor *appText = [settings resolvedAppTextColorForMode:LCATLayoutModeLargePoster fallback:[settings resolvedAppInterfaceTextColor]];
    self.titleLabel.textColor = appText;
    self.titleLabel.hidden = !cfg.showAppNames;

    self.metaLabel.text = gameConfig.gameBio.length ? gameConfig.gameBio : (entry.isShared ? @"共享应用" : @"私有应用");
    self.metaLabel.font = [[LCATFontManager shared] fontOfSize:MAX(8.0, cfg.fontSize - 2.0) weight:UIFontWeightRegular];
    self.metaLabel.textColor = cfg.appTextColorHex.length ? [appText colorWithAlphaComponent:0.55] : [settings resolvedAppInterfaceSecondaryTextColor];
    self.metaLabel.hidden = !cfg.showAppNames; // 关显示名称时元信息一并隐藏
    self.jitBadge.hidden = YES; // 图标视图统一绘制 JIT 标记

    self.transform = CGAffineTransformIdentity;
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon {
    self.miniIconView.hidden = NO;
    [self.miniIconView updateRawImage:icon cacheKey:self.representedKey trimOuterBands:self.cachedSmartTrim];
    if (!self.posterImageView.image) self.posterImageView.image = icon;
}
- (void)updateCoverImage:(nullable UIImage *)cover {
    if (cover) {
        self.posterImageView.image = cover;
        self.posterImageView.alpha = 1.0;
        self.miniIconView.hidden = NO; // 封面到达不藏小图标
    }
}

- (UIView *)contextMenuPreviewTargetView { return self.glassCard; }
- (CGFloat)contextMenuPreviewCornerRadius { return self.glassCard.cornerRadius; }

- (void)layoutSubviews {
    [super layoutSubviews];
    self.glassCard.frame = self.contentView.bounds;
    self.posterImageView.frame = self.glassCard.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.posterGradient.frame = self.posterImageView.bounds;
    [CATransaction commit];

    CGFloat w = self.glassCard.bounds.size.width;
    CGFloat h = self.glassCard.bounds.size.height;
    // 小图标按滑杆原值（40–96）呈现，底板随之增高，不再卡在 40–44 段
    CGFloat miniSz = self.cachedIconSize > 0 ? self.cachedIconSize : 40.0;
    CGFloat plateH = MAX(54.0, miniSz + 14.0);
    self.bottomPlate.frame = CGRectMake(8, h - plateH - 8, w - 16, plateH);
    self.miniIconShadowWrap.frame = CGRectMake(8, (plateH - miniSz) * 0.5, miniSz, miniSz);
    self.miniIconView.frame = self.miniIconShadowWrap.bounds;
    LCATUpdateIconShadowPath(self.miniIconShadowWrap);
    CGFloat textY = MAX(8.0, plateH * 0.5 - 21.0);
    self.titleLabel.frame = CGRectMake(16 + miniSz, textY, MAX(20, self.bottomPlate.bounds.size.width - miniSz - 24), 20);
    self.metaLabel.frame = CGRectMake(16 + miniSz, textY + 21.0, MAX(20, self.bottomPlate.bounds.size.width - miniSz - 24), 16);
    self.jitBadge.frame = CGRectMake(w - 40, 10, 30, 16);
}

@end

#pragma mark - 5. LCATMinimalIconCell

@interface LCATMinimalIconCell ()
@property (nonatomic, strong) UIView *iconShadowWrap;
@property (nonatomic, strong) LCATIconView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIView *jitDot;
@property (nonatomic) CGFloat cachedIconSize;
@property (nonatomic) CGFloat cachedFontSize;
@property (nonatomic) BOOL cachedShowName;
@end

@implementation LCATMinimalIconCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        _iconShadowWrap = [UIView new];
        [self.contentView addSubview:_iconShadowWrap];

        _iconView = [LCATIconView new];
        [_iconShadowWrap addSubview:_iconView];

        _titleLabel = [UILabel new];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.numberOfLines = 1;
        _titleLabel.hidden = YES;
        [self.contentView addSubview:_titleLabel];

        _jitDot = [UIView new];
        _jitDot.backgroundColor = [UIColor colorWithRed:0.95 green:0.56 blue:0.18 alpha:1.0];
        _jitDot.layer.cornerRadius = 4.0;
        _jitDot.layer.borderWidth = 1.0;
        _jitDot.layer.borderColor = UIColor.whiteColor.CGColor;
        _jitDot.hidden = YES;
        [self.contentView addSubview:_jitDot];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self.iconView resetPressStateImmediately];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (!self.jiggleActive) {
        [self.iconView setPressed:highlighted animated:YES];
    }
}

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    [super configureWithEntry:entry gameConfig:gameConfig icon:icon cover:cover settings:settings isSelected:isSelected];
    LCATThemePreset *preset = [settings activePreset];
    UIColor *accent = LCATResolveGameAccent(entry, gameConfig, cover, icon, settings);
    self.cachedSmartTrim = settings.smartIconNormalizeEnabled;
    LCATLayoutConfig *cfg = [settings layoutConfigForMode:LCATLayoutModeMinimalIcon];
    self.cachedIconSize = cfg.effectiveIconSize * LCATLayoutDensityIconScale(settings.layoutDensity);
    self.cachedFontSize = cfg.fontSize;
    self.cachedShowName = cfg.showAppNames;
    [self.iconView configureWithImage:icon ?: [UIImage systemImageNamed:@"app.fill"]
                             cacheKey:self.representedKey accent:accent settings:settings
                         layoutConfig:cfg isDarkWall:preset.isDark
                             needsJIT:entry.isJITNeeded isLocked:entry.isLocked minimalMode:YES];
    // 极简模式显示名称时出名称标签，文字大小/颜色设置随之生效
    self.titleLabel.text = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize weight:UIFontWeightMedium];
    self.titleLabel.textColor = [settings resolvedAppTextColorForMode:LCATLayoutModeMinimalIcon
                                                               fallback:[settings resolvedAppInterfaceTextColor]];
    self.titleLabel.hidden = !cfg.showAppNames;
    self.jitDot.hidden = YES; // 图标视图统一绘制 JIT 小圆点/标记
    CGFloat sz = MAX(38.0, MIN(self.bounds.size.width - 6.0, self.cachedIconSize));
    LCATApplyIconDecoration(self.iconView, self.iconShadowWrap, sz, settings, cfg, accent);
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon {
    [self.iconView updateRawImage:icon cacheKey:self.representedKey trimOuterBands:self.cachedSmartTrim];
}

- (UIView *)contextMenuPreviewTargetView { return self.iconView; }
- (CGFloat)contextMenuPreviewCornerRadius { return self.iconView.layer.cornerRadius; }

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat labelH = self.cachedShowName ? ((self.cachedFontSize > 0 ? self.cachedFontSize : 13.0) + 8.0) : 0.0;
    CGFloat sz = MAX(38.0, MIN(MIN(w, h - labelH) - 6.0, self.cachedIconSize > 0 ? self.cachedIconSize : 56.0));
    self.iconShadowWrap.frame = CGRectMake((w - sz) * 0.5, (h - labelH - sz) * 0.5, sz, sz);
    self.iconView.frame = self.iconShadowWrap.bounds;
    LCATUpdateIconShadowPath(self.iconShadowWrap);
    self.titleLabel.frame = CGRectMake(2.0, h - labelH, MAX(20.0, w - 4.0), labelH);
    self.jitDot.frame = CGRectMake(CGRectGetMaxX(self.iconShadowWrap.frame) - 8, CGRectGetMinY(self.iconShadowWrap.frame), 8, 8);
}

@end

#pragma mark - 6. LCATBannerTileCell

@interface LCATBannerTileCell ()
@property (nonatomic, strong) LCATGlassView *glassCard;
@property (nonatomic, strong) UIImageView *coverImageView;
@property (nonatomic, strong) CAGradientLayer *horizontalScrim;
@property (nonatomic, strong) LCATIconView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *tagPill;
@property (nonatomic) CGFloat cachedIconSize;
@end

@implementation LCATBannerTileCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        _glassCard = [[LCATGlassView alloc] initWithCornerRadius:20.0];
        _glassCard.interactiveGlass = NO;
        _glassCard.userInteractionEnabled = NO;
        [self.contentView addSubview:_glassCard];

        _coverImageView = [UIImageView new];
        _coverImageView.contentMode = UIViewContentModeScaleAspectFill;
        _coverImageView.clipsToBounds = YES;
        [_glassCard.contentView addSubview:_coverImageView];

        _horizontalScrim = [CAGradientLayer layer];
        _horizontalScrim.startPoint = CGPointMake(0.0, 0.5);
        _horizontalScrim.endPoint = CGPointMake(1.0, 0.5);
        [_coverImageView.layer addSublayer:_horizontalScrim];

        _iconView = [LCATIconView new];
        [_glassCard.contentView addSubview:_iconView];

        _titleLabel = [UILabel new];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_glassCard.contentView addSubview:_titleLabel];

        _subtitleLabel = [UILabel new];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_glassCard.contentView addSubview:_subtitleLabel];

        _tagPill = LCATMakeBadgeLabel(@"", UIColor.clearColor, UIColor.labelColor);
        [_glassCard.contentView addSubview:_tagPill];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self.iconView resetPressStateImmediately];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (!self.jiggleActive) {
        [self.iconView setPressed:highlighted animated:YES];
    }
}

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    [super configureWithEntry:entry gameConfig:gameConfig icon:icon cover:cover settings:settings isSelected:isSelected];
    LCATThemePreset *preset = [settings activePreset];
    UIColor *accent = LCATResolveGameAccent(entry, gameConfig, cover, icon, settings);
    self.cachedSmartTrim = settings.smartIconNormalizeEnabled;

    // 横幅读 effective 布局配置（横幅自身或精选），不读选中布局的串配置。
    LCATLayoutMode cfgMode = LCATCellConfigMode(self.configLayoutMode, LCATLayoutModeBannerTiles);
    LCATLayoutConfig *cfg = [settings layoutConfigForMode:cfgMode];
    self.cachedIconSize = cfg.effectiveIconSize * LCATLayoutDensityIconScale(settings.layoutDensity);
    [self.glassCard applyThemeWithTint:preset.cardTintColor
                           borderColor:settings.customCardBorderColorHex.length ? [settings resolvedCardBorderColor] : (isSelected ? accent : [settings resolvedCardBorderColor])
                               opacity:MIN(0.92, cfg.cardOpacity + 0.08)
                                isDark:preset.isDark
                          glassEnabled:settings.liquidGlassEnabled
                     preferNativeGlass:settings.preferNativeLiquidGlass
                        glassIntensity:settings.glassIntensity];

    BOOL hasCover = (cover != nil);
    self.coverImageView.image = cover ?: icon;
    self.coverImageView.alpha = hasCover ? 0.90 : 0.14;

    UIColor *scrimBase = preset.isDark ? [UIColor colorWithWhite:0.06 alpha:0.92] : [UIColor colorWithWhite:1.0 alpha:0.90];
    UIColor *scrimMid = preset.isDark ? [UIColor colorWithWhite:0.06 alpha:0.55] : [UIColor colorWithWhite:1.0 alpha:0.45];
    self.horizontalScrim.colors = @[
        (id)scrimBase.CGColor,
        (id)scrimMid.CGColor,
        (id)[UIColor.clearColor CGColor]
    ];
    self.horizontalScrim.locations = @[@0.0, @0.32, @0.85];

    [self.iconView configureWithImage:icon
                             cacheKey:entry.storageKey
                               accent:accent
                             settings:settings
                         layoutConfig:cfg
                           isDarkWall:preset.isDark
                             needsJIT:entry.isJITNeeded
                             isLocked:entry.isLocked
                          minimalMode:NO];
    LCATApplyIconDecoration(self.iconView, nil, self.cachedIconSize, settings, cfg, accent);

    self.titleLabel.text = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:MAX(15.0, cfg.fontSize + 2.5) weight:UIFontWeightSemibold];
    UIColor *appText = [settings resolvedAppTextColorForMode:cfgMode fallback:[settings resolvedTextColor]];
    self.titleLabel.textColor = appText;
    self.titleLabel.hidden = !cfg.showAppNames;

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (gameConfig.categoryTag.length > 0) [parts addObject:gameConfig.categoryTag];
    else if (gameConfig.gameBio.length > 0) [parts addObject:gameConfig.gameBio];
    else if (entry.version.length > 0) [parts addObject:[@"v" stringByAppendingString:entry.version]];
    if (gameConfig.playCount > 0) [parts addObject:[NSString stringWithFormat:@"%lu次", (unsigned long)gameConfig.playCount]];
    self.subtitleLabel.text = parts.count ? [parts componentsJoinedByString:@" · "] : entry.bundleId;
    self.subtitleLabel.font = [[LCATFontManager shared] fontOfSize:MAX(11.0, cfg.fontSize - 1.5) weight:UIFontWeightRegular];
    self.subtitleLabel.textColor = (cfg.appTextColorHex.length || settings.customTextColorHex.length)
        ? [appText colorWithAlphaComponent:0.55] : [settings resolvedSecondaryTextColor];
    self.subtitleLabel.hidden = !cfg.showAppNames; // 关显示名称时副标题一并隐藏

    if (entry.isShared) {
        self.tagPill.hidden = NO;
        self.tagPill.text = @"共享";
        self.tagPill.backgroundColor = [accent colorWithAlphaComponent:0.18];
        self.tagPill.textColor = accent;
    } else {
        self.tagPill.hidden = YES;
    }
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon {
    [self.iconView updateRawImage:icon cacheKey:self.representedKey trimOuterBands:self.cachedSmartTrim];
    if (!self.coverImageView.image) self.coverImageView.image = icon;
}

- (void)updateCoverImage:(nullable UIImage *)cover {
    if (cover) {
        self.coverImageView.image = cover;
        self.coverImageView.alpha = 0.90;
    }
}

- (UIView *)contextMenuPreviewTargetView { return self.glassCard; }
- (CGFloat)contextMenuPreviewCornerRadius { return self.glassCard.cornerRadius; }

- (void)layoutSubviews {
    [super layoutSubviews];
    self.glassCard.frame = self.contentView.bounds;
    CGFloat w = self.glassCard.bounds.size.width;
    CGFloat h = self.glassCard.bounds.size.height;

    CGFloat coverW = floor(w * 0.56);
    self.coverImageView.frame = CGRectMake(w - coverW, 0, coverW, h);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.horizontalScrim.frame = self.coverImageView.bounds;
    [CATransaction commit];

    CGFloat wantIcon = self.cachedIconSize > 0 ? self.cachedIconSize : 56.0;
    CGFloat iconSz = MIN(wantIcon, MAX(36.0, h - 16.0));
    self.iconView.frame = CGRectMake(14.0, floor((h - iconSz) * 0.5), iconSz, iconSz);

    CGFloat textX = CGRectGetMaxX(self.iconView.frame) + 12.0;
    CGFloat textW = MAX(40.0, w - textX - 16.0);
    CGFloat midY = floor(h * 0.5);
    self.titleLabel.frame = CGRectMake(textX, midY - 21.0, textW, 22.0);
    self.subtitleLabel.frame = CGRectMake(textX, midY + 4.0, textW, 17.0);
    self.tagPill.frame = CGRectMake(w - 44.0, 10.0, 34.0, 16.0);
}

@end

#pragma mark - 7. LCATFolderCell

@interface LCATFolderCell ()
@property (nonatomic, strong) LCATGlassView *folderGlass;
@property (nonatomic, strong) NSArray<UIImageView *> *miniIcons;
@property (nonatomic, strong) UILabel *moreBadge;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic) BOOL cachedShowName;
@property (nonatomic) LCATCornerStyle cachedMiniCornerStyle;
@property (nonatomic) CGFloat cachedMiniCornerRadius;
@end

@implementation LCATFolderCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        _folderGlass = [[LCATGlassView alloc] initWithCornerRadius:26.0];
        _folderGlass.interactiveGlass = NO;
        _folderGlass.userInteractionEnabled = NO;
        [self.contentView addSubview:_folderGlass];

        NSMutableArray<UIImageView *> *arr = [NSMutableArray arrayWithCapacity:4];
        for (int i = 0; i < 4; i++) {
            UIImageView *iv = [UIImageView new];
            iv.contentMode = UIViewContentModeScaleAspectFill;
            iv.clipsToBounds = YES;
            if (@available(iOS 13.0, *)) {
                iv.layer.cornerCurve = kCACornerCurveContinuous;
            }
            [_folderGlass.contentView addSubview:iv];
            [arr addObject:iv];
        }
        _miniIcons = arr;

        _moreBadge = [UILabel new];
        _moreBadge.textAlignment = NSTextAlignmentCenter;
        _moreBadge.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
        _moreBadge.clipsToBounds = YES;
        if (@available(iOS 13.0, *)) {
            _moreBadge.layer.cornerCurve = kCACornerCurveContinuous;
        }
        _moreBadge.hidden = YES;
        [_folderGlass.contentView addSubview:_moreBadge];

        _titleLabel = [UILabel new];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontSizeToFitWidth = YES;
        _titleLabel.minimumScaleFactor = 0.88;
        [self.contentView addSubview:_titleLabel];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    self.contentView.transform = CGAffineTransformIdentity;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    CGFloat scale = highlighted ? 0.96 : 1.0;
    [UIView animateWithDuration:0.14 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.contentView.transform = CGAffineTransformMakeScale(scale, scale);
    } completion:nil];
}

- (void)configureWithTitle:(NSString *)title
                   entries:(NSArray<LCATAppEntry *> *)entries
                 iconImages:(NSArray<UIImage *> *)icons
                totalCount:(NSUInteger)totalCount
                  settings:(LCATSettingsStore *)settings
                isDarkWall:(BOOL)isDarkWall
           needsTextShadow:(BOOL)needsTextShadow {
    LCATThemePreset *preset = [settings activePreset];
    // 文件夹读 effective 布局配置；玻璃跟液态玻璃总开关。
    LCATLayoutMode cfgMode = LCATCellConfigMode(self.configLayoutMode, LCATLayoutModeCollectionFolders);
    LCATLayoutConfig *cfg = [settings layoutConfigForMode:cfgMode];
    self.cachedShowName = cfg.showAppNames;
    self.cachedMiniCornerRadius = cfg.iconCornerRadius;
    self.cachedMiniCornerStyle = settings.iconCornerStyle;
    [self.folderGlass applyThemeWithTint:preset.cardTintColor
                             borderColor:[settings resolvedCardBorderColor]
                                 opacity:MIN(0.86, MAX(0.50, cfg.cardOpacity))
                                  isDark:preset.isDark
                            glassEnabled:settings.liquidGlassEnabled
                       preferNativeGlass:settings.preferNativeLiquidGlass
                          glassIntensity:MAX(0.45, settings.glassIntensity)];
    self.folderGlass.interactiveGlass = NO;
    self.folderGlass.userInteractionEnabled = NO;

    BOOL showMore = (totalCount > 4);
    for (NSUInteger i = 0; i < 4; i++) {
        UIImageView *iv = self.miniIcons[i];
        if (i == 3 && showMore) {
            iv.hidden = YES;
        } else if (i < icons.count) {
            iv.hidden = NO;
            iv.image = icons[i];
        } else {
            iv.hidden = YES;
            iv.image = nil;
        }
    }

    if (showMore) {
        self.moreBadge.hidden = NO;
        self.moreBadge.text = [NSString stringWithFormat:@"+%lu", (unsigned long)(totalCount - 3)];
        self.moreBadge.backgroundColor = preset.isDark ? [UIColor colorWithWhite:1.0 alpha:0.14] : [UIColor colorWithWhite:0.0 alpha:0.08];
        self.moreBadge.textColor = [settings resolvedAppTextColorForMode:cfgMode fallback:[settings resolvedTextColor]];
    } else {
        self.moreBadge.hidden = YES;
    }

    self.titleLabel.text = title;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:MAX(11.5, cfg.fontSize - 0.5) weight:UIFontWeightMedium];
    self.titleLabel.textColor = [settings resolvedAppTextColorForMode:cfgMode
                                                               fallback:LCATAdaptiveDesktopLabelColor(settings, isDarkWall)];
    self.titleLabel.hidden = !cfg.showAppNames; // 标题跟显示应用名称开关
    LCATApplyAdaptiveLabelShadow(self.titleLabel, isDarkWall, needsTextShadow, settings);
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat tileSz = MIN(w - 8.0, self.cachedShowName ? h - 26.0 : h - 4.0);
    CGFloat tx = floor((w - tileSz) * 0.5);
    self.folderGlass.frame = CGRectMake(tx, 2.0, tileSz, tileSz);
    self.folderGlass.layer.cornerRadius = MAX(18.0, tileSz * 0.22);

    CGFloat pad = MAX(10.0, tileSz * 0.12);
    CGFloat gap = MAX(6.0, tileSz * 0.08);
    CGFloat cellSz = floor((tileSz - pad * 2.0 - gap) * 0.5);
    LCATLayoutConfig *miniCfg = [LCATLayoutConfig new];
    miniCfg.iconCornerRadius = self.cachedMiniCornerRadius;
    CGFloat miniRadius = MAX(4.0, LCATIconCornerRadiusForSize(self.cachedMiniCornerStyle, miniCfg, cellSz));

    for (NSUInteger i = 0; i < 4; i++) {
        NSUInteger row = i / 2;
        NSUInteger col = i % 2;
        CGRect f = CGRectMake(pad + col * (cellSz + gap), pad + row * (cellSz + gap), cellSz, cellSz);
        self.miniIcons[i].frame = f;
        self.miniIcons[i].layer.cornerRadius = miniRadius;
        if (i == 3) {
            self.moreBadge.frame = f;
            self.moreBadge.layer.cornerRadius = miniRadius;
        }
    }

    self.titleLabel.frame = CGRectMake(2.0, CGRectGetMaxY(self.folderGlass.frame) + 5.0, MAX(20.0, w - 4.0), 18.0);
}

@end
