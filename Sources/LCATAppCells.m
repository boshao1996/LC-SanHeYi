#import "LCATAppCells.h"
#import "LCATGlassAndDecor.h"
#import "LCATCommon.h"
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

static void LCATApplyIconDecoration(UIImageView *iconView,
                                    UIView *glowWrapper,
                                    CGFloat iconSize,
                                    LCATSettingsStore *settings,
                                    LCATLayoutConfig *cfg,
                                    UIColor *accent) {
    CGFloat radius = cfg.iconCornerRadius > 0.5 ? MIN(cfg.iconCornerRadius, iconSize * 0.5) : iconSize * 0.225;
    iconView.layer.cornerRadius = radius;
    iconView.layer.cornerCurve = kCACornerCurveContinuous;
    iconView.clipsToBounds = YES;

    if (cfg.iconBorderEnabled) {
        iconView.layer.borderWidth = 0.75;
        iconView.layer.borderColor = (settings.activePreset.isDark
                                      ? [UIColor colorWithWhite:1.0 alpha:0.22]
                                      : [UIColor colorWithWhite:1.0 alpha:0.55]).CGColor;
    } else {
        iconView.layer.borderWidth = 0.0;
        iconView.layer.borderColor = nil;
    }

    if (glowWrapper) {
        glowWrapper.layer.cornerRadius = radius;
        glowWrapper.layer.cornerCurve = kCACornerCurveContinuous;
        if (!settings.ultraMinimalMode && !settings.lowPowerMode && cfg.iconGlowEnabled) {
            glowWrapper.layer.shadowColor = accent.CGColor;
            glowWrapper.layer.shadowRadius = MIN(8.0, settings.activePreset.defaultGlowRadius * 0.55);
            glowWrapper.layer.shadowOffset = CGSizeMake(0, 2.5);
            glowWrapper.layer.shadowOpacity = settings.activePreset.isDark ? 0.30 : 0.18;
        } else {
            glowWrapper.layer.shadowOpacity = 0.0;
            glowWrapper.layer.shadowRadius = 0.0;
            glowWrapper.layer.shadowPath = nil;
        }
    }
}

#pragma mark - LCATBaseAppCell

@interface LCATBaseAppCell ()
@property (nonatomic, strong, nullable) UIButton *jiggleDeleteButton;
@property (nonatomic, copy, nullable) void (^jiggleDeleteHandler)(void);
@property (nonatomic) BOOL jiggleActive;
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
    self.accessibilityLabel = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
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
    self.jiggleDeleteHandler = [onDelete copy];
    if (editing) {
        if (showDelete) {
            [self ensureJiggleDeleteButton];
            self.jiggleDeleteButton.hidden = NO;
            [self layoutJiggleDeleteBadge];
        } else {
            self.jiggleDeleteButton.hidden = YES;
        }
        if (![self.contentView.layer animationForKey:@"lcat_springboard_jiggle"]) {
            CAKeyframeAnimation *rot = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
            rot.values = @[@(-0.036), @(0.036), @(-0.036)];
            rot.duration = 0.25;
            rot.repeatCount = HUGE_VALF;

            CAKeyframeAnimation *bob = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.y"];
            bob.values = @[@(-0.7), @(0.7), @(-0.7)];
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
@property (nonatomic, strong) UIImageView *iconView;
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

        _iconView = [UIImageView new];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        [_iconShadowWrap addSubview:_iconView];

        _titleLabel = [UILabel new];
        _titleLabel.textAlignment = NSTextAlignmentLeft;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.allowsDefaultTighteningForTruncation = YES;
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

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    [super configureWithEntry:entry gameConfig:gameConfig icon:icon cover:cover settings:settings isSelected:isSelected];
    UIColor *accent = LCATResolveGameAccent(entry, gameConfig, cover, icon, settings);
    // 卡片底色：单应用色/全局主色优先；都没设时只有开智能取色才提取图标主色，
    // 关时用主题主色（accent 已按此规则解析），不再无条件取色。
    UIColor *iconTint = accent;
    LCATThemePreset *preset = [settings activePreset];
    LCATLayoutConfig *cfg = [settings layoutConfigForMode:LCATLayoutModeDesktopGrid];
    self.glassCard.preserveBorderColor = settings.customCardBorderColorHex.length > 0;
    [self.glassCard applyThemeWithTint:iconTint
                           borderColor:settings.customCardBorderColorHex.length ? [settings resolvedCardBorderColor] : [UIColor colorWithWhite:1.0 alpha:0.55]
                               opacity:cfg.cardOpacity
                                isDark:preset.isDark
                          glassEnabled:settings.liquidGlassEnabled
                     preferNativeGlass:settings.preferNativeLiquidGlass
                        glassIntensity:settings.glassIntensity];

    self.cachedIconSize = cfg.iconSize;
    self.cachedFontSize = cfg.fontSize;
    self.cachedShowName = cfg.showAppNames;
    self.iconView.image = icon ?: [UIImage systemImageNamed:@"app.fill"];
    self.titleLabel.text = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize + 4.0 weight:UIFontWeightSemibold];
    UIColor *appText = [settings resolvedAppTextColorForMode:LCATLayoutModeDesktopGrid fallback:([settings hasCustomBackgroundImage] ? UIColor.whiteColor : [UIColor colorWithWhite:0.08 alpha:0.92])];
    self.titleLabel.textColor = appText;
    self.titleLabel.hidden = !cfg.showAppNames;
    self.titleLabel.layer.shadowOpacity = 0.0;
    self.versionLabel.text = entry.version.length ? entry.version : entry.bundleId;
    self.versionLabel.font = [[LCATFontManager shared] fontOfSize:MAX(8.0, cfg.fontSize + 0.5) weight:UIFontWeightRegular];
    self.versionLabel.textColor = (cfg.appTextColorHex.length || settings.customTextColorHex.length) ? [appText colorWithAlphaComponent:0.55] : ([settings hasCustomBackgroundImage] ? [UIColor.whiteColor colorWithAlphaComponent:0.65] : [UIColor colorWithWhite:0.15 alpha:0.55]);
    self.versionLabel.hidden = !cfg.showAppNames;

    self.jitBadge.font = [[LCATFontManager shared] fontOfSize:9.5 weight:UIFontWeightBold];
    self.jitBadge.hidden = !(cfg.showJITBadge && entry.isJITNeeded);
    self.lockBadge.hidden = !entry.isLocked;

    LCATApplyIconDecoration(self.iconView, self.iconShadowWrap, cfg.iconSize, settings, cfg, accent);
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon { self.iconView.image = icon; }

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
@property (nonatomic, strong) UIImageView *iconView;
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

        _glassCard = [[LCATGlassView alloc] initWithCornerRadius:16.0];
        _glassCard.interactiveGlass = NO;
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

        _iconView = [UIImageView new];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        [_iconShadowWrap addSubview:_iconView];

        _titleLabel = [UILabel new];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_glassCard.contentView addSubview:_titleLabel];

        _subtitleLabel = [UILabel new];
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_glassCard.contentView addSubview:_subtitleLabel];

        _jitBadge = LCATMakeBadgeLabel(@"JIT", [UIColor colorWithRed:0.92 green:0.54 blue:0.16 alpha:0.92], UIColor.whiteColor);
        [_glassCard.contentView addSubview:_jitBadge];

        _sharedBadge = LCATMakeBadgeLabel(@"共享", [UIColor colorWithRed:0.26 green:0.62 blue:0.94 alpha:0.88], UIColor.whiteColor);
        [_glassCard.contentView addSubview:_sharedBadge];

        _lockBadge = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill"]];
        _lockBadge.contentMode = UIViewContentModeCenter;
        _lockBadge.tintColor = UIColor.whiteColor;
        _lockBadge.backgroundColor = [UIColor colorWithWhite:0 alpha:0.62];
        _lockBadge.layer.cornerRadius = 9;
        _lockBadge.clipsToBounds = YES;
        [_glassCard.contentView addSubview:_lockBadge];
    }
    return self;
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
    self.bannerImageView.alpha = cover ? 0.88 : 0.24;
    self.bannerScrim.colors = @[
        (id)[UIColor.clearColor CGColor],
        (id)[(preset.isDark ? [UIColor colorWithWhite:0.05 alpha:0.82] : [UIColor colorWithWhite:1.0 alpha:0.75]) CGColor]
    ];

    self.accentStripe.hidden = YES;
    self.iconView.image = icon ?: [UIImage systemImageNamed:@"gamecontroller.fill"];
    self.cachedIconSize = cfg.iconSize;
    LCATApplyIconDecoration(self.iconView, self.iconShadowWrap, cfg.iconSize, settings, cfg, accent);

    NSString *title = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.text = title;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize + 0.5 weight:UIFontWeightSemibold];
    UIColor *appText = [settings resolvedAppTextColorForMode:cfg == [settings layoutConfigForMode:LCATLayoutModeAnimeCard] ? LCATLayoutModeAnimeCard : LCATLayoutModeLargePoster fallback:[settings resolvedAppInterfaceTextColor]];
    self.titleLabel.textColor = appText;
    self.titleLabel.hidden = !cfg.showAppNames;

    NSString *bio = gameConfig.gameBio.length ? gameConfig.gameBio : (entry.remark.length ? entry.remark : (entry.version.length ? [@"v" stringByAppendingString:entry.version] : entry.bundleId));
    self.subtitleLabel.text = bio;
    self.subtitleLabel.font = [[LCATFontManager shared] fontOfSize:MAX(8.0, cfg.fontSize - 2.0) weight:UIFontWeightRegular];
    self.subtitleLabel.textColor = cfg.appTextColorHex.length ? [appText colorWithAlphaComponent:0.55] : [settings resolvedAppInterfaceSecondaryTextColor];
    self.subtitleLabel.hidden = !cfg.showAppNames; // 关显示名称时副标题一并隐藏
    self.jitBadge.font = [[LCATFontManager shared] fontOfSize:9.5 weight:UIFontWeightBold];
    self.sharedBadge.font = [[LCATFontManager shared] fontOfSize:9.5 weight:UIFontWeightBold];

    self.jitBadge.hidden = !(cfg.showJITBadge && entry.isJITNeeded);
    self.sharedBadge.hidden = !entry.isShared;
    self.lockBadge.hidden = !entry.isLocked;

    self.transform = CGAffineTransformIdentity;
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon {
    self.iconView.image = icon;
    if (!self.bannerImageView.image) self.bannerImageView.image = icon;
}

- (void)updateCoverImage:(nullable UIImage *)cover {
    if (cover) {
        self.bannerImageView.image = cover;
        self.bannerImageView.alpha = 0.88;
    }
}

- (UIView *)contextMenuPreviewTargetView { return self.glassCard; }
- (CGFloat)contextMenuPreviewCornerRadius { return self.glassCard.cornerRadius; }

- (void)layoutSubviews {
    [super layoutSubviews];
    self.glassCard.frame = self.contentView.bounds;
    CGFloat w = self.glassCard.bounds.size.width;
    CGFloat h = self.glassCard.bounds.size.height;

    CGFloat bannerH = floor(h * 0.54);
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
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *bioLabel;
@property (nonatomic, strong) UILabel *jitBadge;
@property (nonatomic) CGFloat cachedIconSize;
@end

@implementation LCATHorizontalCoverCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        _glassCard = [[LCATGlassView alloc] initWithCornerRadius:20.0];
        _glassCard.interactiveGlass = NO;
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
        _bottomGradient.locations = @[@0.35, @1.0];
        [_coverImageView.layer addSublayer:_bottomGradient];

        _iconShadowWrap = [UIView new];
        [_glassCard.contentView addSubview:_iconShadowWrap];

        _iconView = [UIImageView new];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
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
        [_glassCard.contentView addSubview:_jitBadge];
    }
    return self;
}

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    [super configureWithEntry:entry gameConfig:gameConfig icon:icon cover:cover settings:settings isSelected:isSelected];
    UIColor *accent = LCATResolveGameAccent(entry, gameConfig, cover, icon, settings);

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
    self.iconView.image = icon ?: [UIImage systemImageNamed:@"gamecontroller.fill"];
    self.cachedIconSize = cfg.iconSize;
    LCATApplyIconDecoration(self.iconView, self.iconShadowWrap, cfg.iconSize, settings, cfg, accent);

    self.titleLabel.text = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize + 3.0 weight:UIFontWeightBold];
    UIColor *appText = [settings resolvedAppTextColorForMode:LCATLayoutModeHorizontalCover fallback:UIColor.whiteColor];
    self.titleLabel.textColor = appText;
    self.bioLabel.textColor = (cfg.appTextColorHex.length || settings.customTextColorHex.length) ? [appText colorWithAlphaComponent:0.55] : [UIColor colorWithWhite:0.88 alpha:1.0];
    self.titleLabel.hidden = !cfg.showAppNames;

    self.bioLabel.text = gameConfig.gameBio.length ? gameConfig.gameBio : (entry.remark.length ? entry.remark : @"轻点启动 · 长按自定义专属封面与主题");
    self.bioLabel.font = [[LCATFontManager shared] fontOfSize:MAX(8.0, cfg.fontSize - 1.0) weight:UIFontWeightRegular];
    self.bioLabel.hidden = !cfg.showAppNames; // 关显示名称时简介一并隐藏
    self.jitBadge.font = [[LCATFontManager shared] fontOfSize:9.5 weight:UIFontWeightBold];
    self.jitBadge.hidden = !(cfg.showJITBadge && entry.isJITNeeded);

    self.transform = CGAffineTransformIdentity;
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon {
    self.iconView.image = icon;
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
@property (nonatomic, strong) LCATGlassView *bottomPlate;
@property (nonatomic, strong) UIView *miniIconShadowWrap;
@property (nonatomic, strong) UIImageView *miniIconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *jitBadge;
@property (nonatomic) CGFloat cachedIconSize;
@end

@implementation LCATLargePosterCell

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        _glassCard = [[LCATGlassView alloc] initWithCornerRadius:20.0];
        _glassCard.interactiveGlass = NO;
        [self.contentView addSubview:_glassCard];

        _posterImageView = [UIImageView new];
        _posterImageView.contentMode = UIViewContentModeScaleAspectFill;
        _posterImageView.clipsToBounds = YES;
        [_glassCard.contentView addSubview:_posterImageView];

        _bottomPlate = [[LCATGlassView alloc] initWithCornerRadius:14.0];
        [_glassCard.contentView addSubview:_bottomPlate];

        _miniIconShadowWrap = [UIView new];
        [_bottomPlate.contentView addSubview:_miniIconShadowWrap];
        _miniIconView = [UIImageView new];
        _miniIconView.contentMode = UIViewContentModeScaleAspectFill;
        _miniIconView.layer.cornerRadius = 8.0;
        _miniIconView.clipsToBounds = YES;
        [_miniIconShadowWrap addSubview:_miniIconView];

        _titleLabel = [UILabel new];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_bottomPlate.contentView addSubview:_titleLabel];

        _metaLabel = [UILabel new];
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_bottomPlate.contentView addSubview:_metaLabel];

        _jitBadge = LCATMakeBadgeLabel(@"JIT", [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:0.95], UIColor.whiteColor);
        [_glassCard.contentView addSubview:_jitBadge];
    }
    return self;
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
    self.cachedIconSize = cfg.iconSize;
    self.miniIconView.image = icon ?: [UIImage systemImageNamed:@"gamecontroller.fill"];
    // 海报小图标同样吃圆角/描边/发光设置
    LCATApplyIconDecoration(self.miniIconView, self.miniIconShadowWrap, cfg.iconSize, settings, cfg, accent);
    self.titleLabel.text = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize + 1.0 weight:UIFontWeightBold];
    UIColor *appText = [settings resolvedAppTextColorForMode:cfg == [settings layoutConfigForMode:LCATLayoutModeAnimeCard] ? LCATLayoutModeAnimeCard : LCATLayoutModeLargePoster fallback:[settings resolvedAppInterfaceTextColor]];
    self.titleLabel.textColor = appText;
    self.titleLabel.hidden = !cfg.showAppNames;

    self.metaLabel.text = gameConfig.gameBio.length ? gameConfig.gameBio : (entry.isShared ? @"共享应用" : @"私有应用");
    self.metaLabel.font = [[LCATFontManager shared] fontOfSize:MAX(8.0, cfg.fontSize - 2.0) weight:UIFontWeightRegular];
    self.metaLabel.textColor = cfg.appTextColorHex.length ? [appText colorWithAlphaComponent:0.55] : [settings resolvedAppInterfaceSecondaryTextColor];
    self.metaLabel.hidden = !cfg.showAppNames; // 关显示名称时元信息一并隐藏
    self.jitBadge.font = [[LCATFontManager shared] fontOfSize:9.5 weight:UIFontWeightBold];
    self.jitBadge.hidden = !(cfg.showJITBadge && entry.isJITNeeded);

    self.transform = CGAffineTransformIdentity;
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon {
    self.miniIconView.image = icon;
    if (!self.posterImageView.image) self.posterImageView.image = icon;
}
- (void)updateCoverImage:(nullable UIImage *)cover {
    if (cover) { self.posterImageView.image = cover; self.posterImageView.alpha = 1.0; }
}

- (UIView *)contextMenuPreviewTargetView { return self.glassCard; }
- (CGFloat)contextMenuPreviewCornerRadius { return self.glassCard.cornerRadius; }

- (void)layoutSubviews {
    [super layoutSubviews];
    self.glassCard.frame = self.contentView.bounds;
    self.posterImageView.frame = self.glassCard.bounds;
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
@property (nonatomic, strong) UIImageView *iconView;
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

        _iconView = [UIImageView new];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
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

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected {
    [super configureWithEntry:entry gameConfig:gameConfig icon:icon cover:cover settings:settings isSelected:isSelected];
    UIColor *accent = LCATResolveGameAccent(entry, gameConfig, cover, icon, settings);
    LCATLayoutConfig *cfg = [settings layoutConfigForMode:LCATLayoutModeMinimalIcon];
    self.cachedIconSize = cfg.iconSize;
    self.cachedFontSize = cfg.fontSize;
    self.cachedShowName = cfg.showAppNames;
    self.iconView.image = icon ?: [UIImage systemImageNamed:@"app.fill"];
    // 极简模式显示名称时出名称标签，文字大小/颜色设置随之生效
    self.titleLabel.text = gameConfig.customDisplayName.length ? gameConfig.customDisplayName : entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:cfg.fontSize weight:UIFontWeightMedium];
    self.titleLabel.textColor = [settings resolvedAppTextColorForMode:LCATLayoutModeMinimalIcon
                                                               fallback:[settings resolvedAppInterfaceTextColor]];
    self.titleLabel.hidden = !cfg.showAppNames;
    self.jitDot.hidden = !(cfg.showJITBadge && entry.isJITNeeded);
    CGFloat sz = MAX(38.0, MIN(self.bounds.size.width - 6.0, cfg.iconSize));
    LCATApplyIconDecoration(self.iconView, self.iconShadowWrap, sz, settings, cfg, accent);
    [self setNeedsLayout];
}

- (void)updateIconImage:(UIImage *)icon { self.iconView.image = icon; }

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
