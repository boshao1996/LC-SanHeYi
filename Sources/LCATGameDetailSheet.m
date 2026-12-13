#import "LCATGameDetailSheet.h"
#import "LCATGlassAlert.h"
#import "LCATCommon.h"
#import "LCATGlassAndDecor.h"
#import "LCATBackgroundEngine.h"
#import "LCATSpringBoardUI.h"
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface LCATGameDetailSheetViewController () <UIDocumentPickerDelegate>
@property (nonatomic, strong) LCATAppEntry *entry;
@property (nonatomic, strong, nullable) UIImage *initialIcon;
@property (nonatomic, copy) void (^onLaunch)(NSString * _Nullable, NSNumber * _Nullable);
@property (nonatomic, copy) void (^onEditAppear)(void);
@property (nonatomic, copy) void (^onQuickRename)(void);
@property (nonatomic, copy) void (^onQuickIcon)(void);
@property (nonatomic, copy) void (^onPickCategory)(void);

@property (nonatomic, strong) UIImageView *backdropImageView;
@property (nonatomic, strong) UIVisualEffectView *backdropBlur;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *contentStack;
@property (nonatomic, strong) UIImageView *heroBannerView;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subLabel;
@property (nonatomic, strong) UILabel *statsLabel;
@property (nonatomic, strong) UILabel *bioLabel;
@property (nonatomic, strong) UIButton *pinButton;
@property (nonatomic, strong) UISwitch *jitToggleSwitch;
@property (nonatomic, strong) UILabel *jitToggleSubtitleLabel;
@property (nonatomic, strong) UIButton *jitScriptBtn;
@property (nonatomic, strong) UIButton *tweakFolderBtn;
@end

@implementation LCATGameDetailSheetViewController

- (instancetype)initWithAppEntry:(LCATAppEntry *)entry
                      cachedIcon:(nullable UIImage *)icon
                     onLaunchApp:(void (^)(NSString * _Nullable, NSNumber * _Nullable))onLaunch
                    onEditAppear:(void (^)(void))onEditAppear
                   onQuickRename:(void (^)(void))onQuickRename
                     onQuickIcon:(void (^)(void))onQuickIcon
                  onPickCategory:(void (^)(void))onPickCategory {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _entry = entry;
        _initialIcon = icon;
        _onLaunch = [onLaunch copy];
        _onEditAppear = [onEditAppear copy];
        _onQuickRename = [onQuickRename copy];
        _onQuickIcon = [onQuickIcon copy];
        _onPickCategory = [onPickCategory copy];
    }
    return self;
}

- (NSString *)formattedLastPlayedForConfig:(LCATGameCustomConfig *)cfg {
    NSTimeInterval ts = cfg.lastPlayedTimestamp;
    if (ts <= 0 && self.entry.lastLaunched) {
        ts = self.entry.lastLaunched.timeIntervalSince1970;
    }
    if (ts <= 0) return @"尚未记录";
    NSTimeInterval diff = NSDate.date.timeIntervalSince1970 - ts;
    if (diff < 60) return @"刚刚";
    if (diff < 3600) return [NSString stringWithFormat:@"%d 分钟前", (int)(diff / 60)];
    if (diff < 86400) return [NSString stringWithFormat:@"%d 小时前", (int)(diff / 3600)];
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"MM-dd HH:mm";
    return [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:ts]];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATThemePreset *preset = [s activePreset];
    LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:self.entry.storageKey];

    self.view.backgroundColor = preset.canvasTopColor;

    // Soft blurred full-screen backdrop
    self.backdropImageView = [[UIImageView alloc] initWithFrame:self.view.bounds];
    self.backdropImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backdropImageView.contentMode = UIViewContentModeScaleAspectFill;
    self.backdropImageView.clipsToBounds = YES;
    self.backdropImageView.alpha = 0.65;
    [self.view addSubview:self.backdropImageView];

    self.backdropBlur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:preset.isDark ? UIBlurEffectStyleSystemChromeMaterialDark : UIBlurEffectStyleSystemChromeMaterialLight]];
    self.backdropBlur.frame = self.view.bounds;
    self.backdropBlur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.backdropBlur];

    self.scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    self.scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:self.scrollView];

    self.contentStack = [UIStackView new];
    self.contentStack.axis = UILayoutConstraintAxisVertical;
    self.contentStack.spacing = 14.0;
    self.contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scrollView addSubview:self.contentStack];
    [NSLayoutConstraint activateConstraints:@[
        [self.contentStack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:16],
        [self.contentStack.leadingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16],
        [self.contentStack.trailingAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16],
        [self.contentStack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-32]
    ]];

    UIColor *accent = cfg.themeColorHex.length
        ? [LCATSettingsStore colorFromHex:cfg.themeColorHex fallback:[s resolvedPrimaryColor]]
        : ((!s.customPrimaryColorHex.length && s.autoGameAccentColor) ? (LCATExtractDominantColorForImage(self.initialIcon, self.entry.storageKey) ?: [s resolvedPrimaryColor]) : [s resolvedPrimaryColor]);
    UIColor *textColor = [s resolvedTextColor];
    UIColor *subText = [s resolvedSecondaryTextColor];

    // 1. Top Bar (Close + Pin)
    UIStackView *topRow = [UIStackView new];
    topRow.axis = UILayoutConstraintAxisHorizontal;
    topRow.distribution = UIStackViewDistributionEqualSpacing;
    self.pinButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self updatePinButtonAppearanceWithPinned:cfg.isPinned accent:accent];
    [self.pinButton addTarget:self action:@selector(togglePin) forControlEvents:UIControlEventTouchUpInside];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    closeBtn.tintColor = subText;
    [closeBtn addTarget:self action:@selector(dismissSelf) forControlEvents:UIControlEventTouchUpInside];
    [topRow addArrangedSubview:self.pinButton];
    [topRow addArrangedSubview:closeBtn];
    [self.contentStack addArrangedSubview:topRow];

    // 2. Hero Banner Card
    LCATGlassView *heroCard = [[LCATGlassView alloc] initWithCornerRadius:22.0];
    heroCard.preserveBorderColor = s.customCardBorderColorHex.length > 0;
    [heroCard applyThemeWithTint:preset.cardTintColor borderColor:(s.customCardBorderColorHex.length ? [s resolvedCardBorderColor] : accent) opacity:s.cardOpacity
                          isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
               preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];
    [heroCard.heightAnchor constraintEqualToConstant:196.0].active = YES;

    self.heroBannerView = [UIImageView new];
    self.heroBannerView.contentMode = UIViewContentModeScaleAspectFill;
    self.heroBannerView.clipsToBounds = YES;
    self.heroBannerView.translatesAutoresizingMaskIntoConstraints = NO;
    [heroCard.contentView addSubview:self.heroBannerView];
    [NSLayoutConstraint activateConstraints:@[
        [self.heroBannerView.topAnchor constraintEqualToAnchor:heroCard.contentView.topAnchor],
        [self.heroBannerView.leadingAnchor constraintEqualToAnchor:heroCard.contentView.leadingAnchor],
        [self.heroBannerView.trailingAnchor constraintEqualToAnchor:heroCard.contentView.trailingAnchor],
        [self.heroBannerView.bottomAnchor constraintEqualToAnchor:heroCard.contentView.bottomAnchor]
    ]];

    UIView *scrim = [UIView new];
    scrim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.38];
    scrim.translatesAutoresizingMaskIntoConstraints = NO;
    [heroCard.contentView addSubview:scrim];
    [NSLayoutConstraint activateConstraints:@[
        [scrim.topAnchor constraintEqualToAnchor:heroCard.contentView.topAnchor],
        [scrim.leadingAnchor constraintEqualToAnchor:heroCard.contentView.leadingAnchor],
        [scrim.trailingAnchor constraintEqualToAnchor:heroCard.contentView.trailingAnchor],
        [scrim.bottomAnchor constraintEqualToAnchor:heroCard.contentView.bottomAnchor]
    ]];

    self.iconView = [UIImageView new];
    self.iconView.image = self.initialIcon ?: [UIImage systemImageNamed:@"gamecontroller.fill"];
    self.iconView.contentMode = UIViewContentModeScaleAspectFill;
    self.iconView.layer.cornerRadius = 16.0;
    self.iconView.layer.cornerCurve = kCACornerCurveContinuous;
    self.iconView.layer.borderWidth = 1.5;
    self.iconView.layer.borderColor = [accent colorWithAlphaComponent:0.9].CGColor;
    self.iconView.clipsToBounds = YES;
    self.iconView.translatesAutoresizingMaskIntoConstraints = NO;
    [heroCard.contentView addSubview:self.iconView];

    self.titleLabel = [UILabel new];
    self.titleLabel.text = cfg.customDisplayName.length ? cfg.customDisplayName : self.entry.originalName;
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:21.0 weight:UIFontWeightBold];
    self.titleLabel.textColor = UIColor.whiteColor;
    self.titleLabel.numberOfLines = 2;
    self.titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [heroCard.contentView addSubview:self.titleLabel];

    self.subLabel = [UILabel new];
    NSMutableArray *meta = [NSMutableArray array];
    if (self.entry.version.length) [meta addObject:[@"v" stringByAppendingString:self.entry.version]];
    if (cfg.categoryTag.length) [meta addObject:cfg.categoryTag];
    if (self.entry.isJITNeeded) [meta addObject:@"JIT"];
    [meta addObject:self.entry.isShared ? @"共享应用" : @"私有应用"];
    self.subLabel.text = [meta componentsJoinedByString:@" · "];
    self.subLabel.font = [[LCATFontManager shared] fontOfSize:12.5 weight:UIFontWeightMedium];
    self.subLabel.textColor = [UIColor colorWithWhite:0.90 alpha:1.0];
    self.subLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [heroCard.contentView addSubview:self.subLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.iconView.leadingAnchor constraintEqualToAnchor:heroCard.contentView.leadingAnchor constant:16],
        [self.iconView.bottomAnchor constraintEqualToAnchor:heroCard.contentView.bottomAnchor constant:-16],
        [self.iconView.widthAnchor constraintEqualToConstant:68],
        [self.iconView.heightAnchor constraintEqualToConstant:68],
        [self.titleLabel.leadingAnchor constraintEqualToAnchor:self.iconView.trailingAnchor constant:14],
        [self.titleLabel.trailingAnchor constraintEqualToAnchor:heroCard.contentView.trailingAnchor constant:-16],
        [self.titleLabel.bottomAnchor constraintEqualToAnchor:self.subLabel.topAnchor constant:-4],
        [self.subLabel.leadingAnchor constraintEqualToAnchor:self.titleLabel.leadingAnchor],
        [self.subLabel.trailingAnchor constraintEqualToAnchor:self.titleLabel.trailingAnchor],
        [self.subLabel.bottomAnchor constraintEqualToAnchor:self.iconView.bottomAnchor constant:-2]
    ]];
    [self.contentStack addArrangedSubview:heroCard];

    // 3. Play Stats Strip
    LCATGlassView *statsCard = [[LCATGlassView alloc] initWithCornerRadius:16.0];
    statsCard.preserveBorderColor = s.customCardBorderColorHex.length > 0;
    [statsCard applyThemeWithTint:preset.cardTintColor borderColor:[s resolvedCardBorderColor] opacity:s.cardOpacity
                           isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
                preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];
    self.statsLabel = [UILabel new];
    self.statsLabel.text = [NSString stringWithFormat:@"游玩次数：%lu 次   ·   上次游玩：%@   ·   容器：%lu",
                            (unsigned long)cfg.playCount, [self formattedLastPlayedForConfig:cfg], (unsigned long)self.entry.containers.count];
    self.statsLabel.font = [[LCATFontManager shared] fontOfSize:12.5 weight:UIFontWeightMedium];
    self.statsLabel.textColor = textColor;
    self.statsLabel.textAlignment = NSTextAlignmentCenter;
    self.statsLabel.numberOfLines = 2;
    self.statsLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [statsCard.contentView addSubview:self.statsLabel];
    [NSLayoutConstraint activateConstraints:@[
        [self.statsLabel.topAnchor constraintEqualToAnchor:statsCard.contentView.topAnchor constant:12],
        [self.statsLabel.bottomAnchor constraintEqualToAnchor:statsCard.contentView.bottomAnchor constant:-12],
        [self.statsLabel.leadingAnchor constraintEqualToAnchor:statsCard.contentView.leadingAnchor constant:12],
        [self.statsLabel.trailingAnchor constraintEqualToAnchor:statsCard.contentView.trailingAnchor constant:-12]
    ]];
    [self.contentStack addArrangedSubview:statsCard];

    // 4. Primary Launch Buttons
    UIStackView *ctaRow = [UIStackView new];
    ctaRow.axis = UILayoutConstraintAxisHorizontal;
    ctaRow.spacing = 10.0;
    ctaRow.distribution = UIStackViewDistributionFillProportionally;

    UIButton *playBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [playBtn setTitle:@"  立即启动游戏" forState:UIControlStateNormal];
    [playBtn setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
    playBtn.titleLabel.font = [[LCATFontManager shared] fontOfSize:15.5 weight:UIFontWeightBold];
    playBtn.backgroundColor = accent;
    playBtn.tintColor = UIColor.whiteColor;
    [playBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    playBtn.layer.cornerRadius = 16.0;
    playBtn.layer.cornerCurve = kCACornerCurveContinuous;
    [playBtn.heightAnchor constraintEqualToConstant:48.0].active = YES;
    [playBtn addTarget:self action:@selector(launchNormal) forControlEvents:UIControlEventTouchUpInside];

    UIButton *jitBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [jitBtn setTitle:@" JIT" forState:UIControlStateNormal];
    [jitBtn setImage:[UIImage systemImageNamed:@"bolt.fill"] forState:UIControlStateNormal];
    jitBtn.titleLabel.font = [[LCATFontManager shared] fontOfSize:14.0 weight:UIFontWeightBold];
    jitBtn.backgroundColor = [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:0.92];
    jitBtn.tintColor = UIColor.whiteColor;
    [jitBtn setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    jitBtn.layer.cornerRadius = 16.0;
    jitBtn.layer.cornerCurve = kCACornerCurveContinuous;
    [jitBtn.widthAnchor constraintEqualToConstant:92.0].active = YES;
    [jitBtn addTarget:self action:@selector(launchJIT) forControlEvents:UIControlEventTouchUpInside];

    [ctaRow addArrangedSubview:playBtn];
    [ctaRow addArrangedSubview:jitBtn];
    [self.contentStack addArrangedSubview:ctaRow];

    // 4.5. Persistent JIT Switch, JIT Script & Tweak Folder Control Card
    LCATGlassView *jitCard = [[LCATGlassView alloc] initWithCornerRadius:18.0];
    jitCard.preserveBorderColor = s.customCardBorderColorHex.length > 0;
    [jitCard applyThemeWithTint:preset.cardTintColor borderColor:[s resolvedCardBorderColor] opacity:s.cardOpacity
                         isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
              preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];

    UIStackView *jitCardStack = [UIStackView new];
    jitCardStack.axis = UILayoutConstraintAxisVertical;
    jitCardStack.spacing = 10.0;
    jitCardStack.translatesAutoresizingMaskIntoConstraints = NO;
    [jitCard.contentView addSubview:jitCardStack];
    [NSLayoutConstraint activateConstraints:@[
        [jitCardStack.topAnchor constraintEqualToAnchor:jitCard.contentView.topAnchor constant:12],
        [jitCardStack.bottomAnchor constraintEqualToAnchor:jitCard.contentView.bottomAnchor constant:-12],
        [jitCardStack.leadingAnchor constraintEqualToAnchor:jitCard.contentView.leadingAnchor constant:14],
        [jitCardStack.trailingAnchor constraintEqualToAnchor:jitCard.contentView.trailingAnchor constant:-14]
    ]];

    UIStackView *jitSwitchRow = [UIStackView new];
    jitSwitchRow.axis = UILayoutConstraintAxisHorizontal;
    jitSwitchRow.alignment = UIStackViewAlignmentCenter;
    jitSwitchRow.spacing = 10.0;

    UIImageView *boltIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"bolt.circle.fill"]];
    boltIcon.tintColor = [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:1.0];
    boltIcon.contentMode = UIViewContentModeScaleAspectFit;
    [boltIcon.widthAnchor constraintEqualToConstant:24.0].active = YES;
    [boltIcon.heightAnchor constraintEqualToConstant:24.0].active = YES;

    UIStackView *jitTextCol = [UIStackView new];
    jitTextCol.axis = UILayoutConstraintAxisVertical;
    jitTextCol.spacing = 2.0;
    UILabel *jitTitleLbl = [UILabel new];
    jitTitleLbl.text = @"默认启用 JIT 启动";
    jitTitleLbl.font = [[LCATFontManager shared] fontOfSize:14.5 weight:UIFontWeightSemibold];
    jitTitleLbl.textColor = textColor;
    self.jitToggleSubtitleLabel = [UILabel new];
    self.jitToggleSubtitleLabel.font = [[LCATFontManager shared] fontOfSize:11.5 weight:UIFontWeightRegular];
    self.jitToggleSubtitleLabel.textColor = subText;
    [jitTextCol addArrangedSubview:jitTitleLbl];
    [jitTextCol addArrangedSubview:self.jitToggleSubtitleLabel];

    self.jitToggleSwitch = [UISwitch new];
    self.jitToggleSwitch.on = self.entry.isJITNeeded;
    self.jitToggleSwitch.enabled = !self.entry.is32Bit;
    self.jitToggleSwitch.onTintColor = [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:1.0];
    [self.jitToggleSwitch addTarget:self action:@selector(jitSwitchChanged:) forControlEvents:UIControlEventValueChanged];

    [jitSwitchRow addArrangedSubview:boltIcon];
    [jitSwitchRow addArrangedSubview:jitTextCol];
    [jitSwitchRow addArrangedSubview:self.jitToggleSwitch];
    [jitCardStack addArrangedSubview:jitSwitchRow];

    UIStackView *jitSubBtnsRow = [UIStackView new];
    jitSubBtnsRow.axis = UILayoutConstraintAxisHorizontal;
    jitSubBtnsRow.spacing = 8.0;
    jitSubBtnsRow.distribution = UIStackViewDistributionFillEqually;

    self.jitScriptBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.jitScriptBtn setImage:[UIImage systemImageNamed:@"doc.text"] forState:UIControlStateNormal];
    self.jitScriptBtn.titleLabel.font = [[LCATFontManager shared] fontOfSize:12.0 weight:UIFontWeightMedium];
    self.jitScriptBtn.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.jitScriptBtn.heightAnchor constraintEqualToConstant:36.0].active = YES;
    LCATStyleButton(self.jitScriptBtn, LCATButtonStyleLiquidPill, accent, textColor, preset.isDark);
    [self.jitScriptBtn addTarget:self action:@selector(pickJITScript) forControlEvents:UIControlEventTouchUpInside];

    self.tweakFolderBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.tweakFolderBtn setImage:[UIImage systemImageNamed:@"wrench.and.screwdriver"] forState:UIControlStateNormal];
    self.tweakFolderBtn.titleLabel.font = [[LCATFontManager shared] fontOfSize:12.0 weight:UIFontWeightMedium];
    self.tweakFolderBtn.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.tweakFolderBtn.heightAnchor constraintEqualToConstant:36.0].active = YES;
    LCATStyleButton(self.tweakFolderBtn, LCATButtonStyleLiquidPill, accent, textColor, preset.isDark);
    [self.tweakFolderBtn addTarget:self action:@selector(pickTweakFolder) forControlEvents:UIControlEventTouchUpInside];

    [jitSubBtnsRow addArrangedSubview:self.jitScriptBtn];
    [jitSubBtnsRow addArrangedSubview:self.tweakFolderBtn];
    [jitCardStack addArrangedSubview:jitSubBtnsRow];

    [self.contentStack addArrangedSubview:jitCard];
    [self refreshRuntimeStatusUI];

    // 5. Game Bio
    NSString *bioText = cfg.gameBio.length ? cfg.gameBio : (self.entry.remark.length ? self.entry.remark : [NSString stringWithFormat:@"Bundle ID：%@\n可在下方自定义此游戏的简介、独立封面与主题色。", self.entry.bundleId]);
    LCATGlassView *bioCard = [[LCATGlassView alloc] initWithCornerRadius:16.0];
    bioCard.preserveBorderColor = s.customCardBorderColorHex.length > 0;
    [bioCard applyThemeWithTint:preset.cardTintColor borderColor:[s resolvedCardBorderColor] opacity:s.cardOpacity
                         isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
              preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];
    self.bioLabel = [UILabel new];
    self.bioLabel.text = bioText;
    self.bioLabel.font = [[LCATFontManager shared] fontOfSize:13.5 weight:UIFontWeightRegular];
    self.bioLabel.textColor = textColor;
    self.bioLabel.numberOfLines = 0;
    self.bioLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [bioCard.contentView addSubview:self.bioLabel];
    [NSLayoutConstraint activateConstraints:@[
        [self.bioLabel.topAnchor constraintEqualToAnchor:bioCard.contentView.topAnchor constant:12],
        [self.bioLabel.bottomAnchor constraintEqualToAnchor:bioCard.contentView.bottomAnchor constant:-12],
        [self.bioLabel.leadingAnchor constraintEqualToAnchor:bioCard.contentView.leadingAnchor constant:14],
        [self.bioLabel.trailingAnchor constraintEqualToAnchor:bioCard.contentView.trailingAnchor constant:-14]
    ]];
    [self.contentStack addArrangedSubview:bioCard];

    // 6. Multi-Container Quick Switcher (if containers exist)
    if (self.entry.containers.count > 0) {
        UILabel *cHdr = [UILabel new];
        cHdr.text = @"快捷切换数据容器启动";
        cHdr.font = [[LCATFontManager shared] fontOfSize:13.0 weight:UIFontWeightSemibold];
        cHdr.textColor = subText;
        [self.contentStack addArrangedSubview:cHdr];

        UIScrollView *cScroll = [UIScrollView new];
        cScroll.showsHorizontalScrollIndicator = NO;
        [cScroll.heightAnchor constraintEqualToConstant:40.0].active = YES;
        UIStackView *cRow = [UIStackView new];
        cRow.axis = UILayoutConstraintAxisHorizontal;
        cRow.spacing = 8.0;
        cRow.translatesAutoresizingMaskIntoConstraints = NO;
        [cScroll addSubview:cRow];
        [NSLayoutConstraint activateConstraints:@[
            [cRow.topAnchor constraintEqualToAnchor:cScroll.topAnchor],
            [cRow.bottomAnchor constraintEqualToAnchor:cScroll.bottomAnchor],
            [cRow.leadingAnchor constraintEqualToAnchor:cScroll.leadingAnchor],
            [cRow.trailingAnchor constraintEqualToAnchor:cScroll.trailingAnchor],
            [cRow.heightAnchor constraintEqualToAnchor:cScroll.heightAnchor]
        ]];
        for (NSUInteger idx = 0; idx < self.entry.containers.count; idx++) {
            NSDictionary *c = self.entry.containers[idx];
            if (![c isKindOfClass:NSDictionary.class]) continue;
            NSString *name = [c[@"name"] isKindOfClass:NSString.class] ? c[@"name"] : @"容器";
            NSString *folder = [c[@"folderName"] isKindOfClass:NSString.class] ? c[@"folderName"] : @"";
            if (folder.length == 0) continue;
            BOOL isDef = [folder isEqualToString:self.entry.dataUUID];
            UIButton *cb = [UIButton buttonWithType:UIButtonTypeSystem];
            [cb setTitle:[NSString stringWithFormat:@" %@%@ ", name, isDef ? @" ★" : @""] forState:UIControlStateNormal];
            cb.titleLabel.font = [[LCATFontManager shared] fontOfSize:13.0 weight:UIFontWeightMedium];
            cb.tag = (NSInteger)idx;
            LCATStyleButton(cb, LCATButtonStyleLiquidPill, accent, textColor, preset.isDark);
            [cb addTarget:self action:@selector(launchContainerButton:) forControlEvents:UIControlEventTouchUpInside];
            [cRow addArrangedSubview:cb];
        }
        [self.contentStack addArrangedSubview:cScroll];
    }

    // 7. Utility Actions Grid (2 columns x 3 rows)
    NSArray<NSArray *> *rows = @[
        @[@[@"更换图标", @"app.badge.fill", @(1)], @[@"更换名称", @"pencil", @(2)]],
        @[@[@"专属封面/主题", @"photo.on.rectangle.angled", @(3)], @[@"分配游戏分类", @"tag.fill", @(4)]],
        @[@[@"打开数据文件夹", @"folder.fill", @(5)], @[@"打开应用包目录", @"doc.zipper", @(6)]],
        @[@[@"复制启动 URL", @"link", @(7)], @[@"恢复默认外观", @"arrow.counterclockwise", @(8)]]
    ];
    for (NSArray *pair in rows) {
        UIStackView *rStack = [UIStackView new];
        rStack.axis = UILayoutConstraintAxisHorizontal;
        rStack.spacing = 10.0;
        rStack.distribution = UIStackViewDistributionFillEqually;
        for (NSArray *item in pair) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
            [b setTitle:[NSString stringWithFormat:@" %@", item[0]] forState:UIControlStateNormal];
            [b setImage:[UIImage systemImageNamed:item[1]] forState:UIControlStateNormal];
            b.titleLabel.font = [[LCATFontManager shared] fontOfSize:13.0 weight:UIFontWeightMedium];
            b.tag = [item[2] integerValue];
            [b.heightAnchor constraintEqualToConstant:42.0].active = YES;
            LCATStyleButton(b, LCATButtonStyleLiquidPill, accent, textColor, preset.isDark);
            [b addTarget:self action:@selector(utilityActionTapped:) forControlEvents:UIControlEventTouchUpInside];
            [rStack addArrangedSubview:b];
        }
        [self.contentStack addArrangedSubview:rStack];
    }

    [self loadHeroMediaForConfig:cfg];
}

- (void)loadHeroMediaForConfig:(LCATGameCustomConfig *)cfg {
    NSString *heroPath = [cfg fullPathForRelativeFile:cfg.detailBackgroundFile]
                      ?: [cfg fullPathForRelativeFile:cfg.landscapeCoverFile]
                      ?: [cfg fullPathForRelativeFile:cfg.portraitCoverFile];
    if (heroPath) {
        __weak typeof(self) weakSelf = self;
        LCATLoadDownsampledImageAsync(heroPath, 1200.0, ^(UIImage * _Nullable img) {
            if (!weakSelf || !img) return;
            weakSelf.heroBannerView.image = img;
            weakSelf.backdropImageView.image = img;
        });
    } else {
        self.heroBannerView.image = self.initialIcon;
        self.backdropImageView.image = self.initialIcon;
    }
}

- (void)updatePinButtonAppearanceWithPinned:(BOOL)pinned accent:(UIColor *)accent {
    [self.pinButton setImage:[UIImage systemImageNamed:pinned ? @"pin.fill" : @"pin"] forState:UIControlStateNormal];
    [self.pinButton setTitle:pinned ? @" 已置顶" : @" 置顶常玩" forState:UIControlStateNormal];
    self.pinButton.tintColor = pinned ? accent : [LCATSettingsStore.shared resolvedSecondaryTextColor];
}

- (void)togglePin {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:self.entry.storageKey];
    cfg.isPinned = !cfg.isPinned;
    [s saveGameConfig:cfg];
    [self updatePinButtonAppearanceWithPinned:cfg.isPinned accent:[s resolvedPrimaryColor]];
}

- (void)refreshRuntimeStatusUI {
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:self.entry.storageKey];
    NSMutableArray *meta = [NSMutableArray array];
    if (self.entry.version.length) [meta addObject:[@"v" stringByAppendingString:self.entry.version]];
    if (cfg.categoryTag.length) [meta addObject:cfg.categoryTag];
    if (self.entry.isJITNeeded) [meta addObject:@"JIT"];
    [meta addObject:self.entry.isShared ? @"共享应用" : @"私有应用"];
    self.subLabel.text = [meta componentsJoinedByString:@" · "];

    self.jitToggleSwitch.on = self.entry.isJITNeeded;
    self.jitToggleSwitch.enabled = !self.entry.is32Bit;
    if (self.entry.is32Bit) {
        self.jitToggleSubtitleLabel.text = @"32 位应用必须开启 JIT（实时同步）";
    } else if (self.entry.isJITNeeded) {
        self.jitToggleSubtitleLabel.text = [NSString stringWithFormat:@"已开启 · 引擎：%@", [LCATHostBridge currentJITEnablerDisplayName]];
    } else {
        self.jitToggleSubtitleLabel.text = @"已关闭 · 轻点主界面直接普通启动";
    }

    NSString *scriptShort = [LCATHostBridge displayLabelForJITScript:self.entry.jitLaunchScriptJs];
    [self.jitScriptBtn setTitle:[NSString stringWithFormat:@" 脚本：%@", scriptShort] forState:UIControlStateNormal];
    // 32 位也可点开查看/清除当前脚本
    self.jitScriptBtn.enabled = YES;
    self.jitScriptBtn.alpha = 1.0;

    NSString *tfShort = self.entry.tweakFolder.length ? self.entry.tweakFolder : @"None";
    [self.tweakFolderBtn setTitle:[NSString stringWithFormat:@" 模块：%@", tfShort] forState:UIControlStateNormal];
}

- (void)jitSwitchChanged:(UISwitch *)sw {
    BOOL nextJIT = sw.on;
    NSError *err = nil;
    if ([LCATHostBridge setEntry:self.entry jitNeeded:nextJIT error:&err]) {
        [self refreshRuntimeStatusUI];
        if (self.onStateChanged) self.onStateChanged();
        [LCATToastBannerView showInView:self.view
                             symbolName:nextJIT ? @"bolt.fill" : @"bolt.slash"
                                message:nextJIT ? @"已开启默认 JIT（立即生效）" : @"已关闭默认 JIT（立即生效）"];
    } else {
        sw.on = !nextJIT;
        LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"无法切换 JIT"
                                                                    message:err.localizedDescription ?: @"写入失败"
                                                             preferredStyle:LCATGlassAlertStyleAlert];
        [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
        [self presentViewController:al animated:YES completion:nil];
    }
}

- (void)pickJITScript {
    if (self.entry.is32Bit) {
        // 32 位：查看当前脚本 / 清除回默认，不提供切换
        NSString *curLabel = [LCATHostBridge displayLabelForJITScript:self.entry.jitLaunchScriptJs];
        LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"JIT 启动脚本（32 位）"
            message:[NSString stringWithFormat:@"当前脚本：%@", curLabel]
            preferredStyle:LCATGlassAlertStyleActionSheet];
        __weak typeof(self) weakSelf = self;
        if (self.entry.jitLaunchScriptJs.length > 0) {
            [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"清除脚本（恢复默认）" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
                if ([LCATHostBridge setEntry:weakSelf.entry jitLaunchScriptJs:nil error:nil]) {
                    [weakSelf refreshRuntimeStatusUI];
                    if (weakSelf.onStateChanged) weakSelf.onStateChanged();
                    [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.text.fill" message:@"JIT 脚本已清除，恢复默认"];
                }
            }]];
        }
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
        sheet.popoverPresentationController.sourceView = self.jitScriptBtn;
        sheet.popoverPresentationController.sourceRect = self.jitScriptBtn.bounds;
        [self presentViewController:sheet animated:YES completion:nil];
        return;
    }
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"选择 JIT 启动脚本"
                                                                   message:@"内置 StikJIT 会直接生效；\n外置 StikDebug 更改自定义脚本后若未刷新可重开一次 LiveContainer。"
                                                            preferredStyle:LCATGlassAlertStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    void (^applyScript)(NSString * _Nullable, NSString *) = ^(NSString * _Nullable val, NSString *label) {
        if ([LCATHostBridge setEntry:weakSelf.entry jitLaunchScriptJs:val error:nil]) {
            [weakSelf refreshRuntimeStatusUI];
            if (weakSelf.onStateChanged) weakSelf.onStateChanged();
            [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.text.fill" message:[NSString stringWithFormat:@"JIT 脚本已设为 %@", label]];
        }
    };
    NSString *cur = self.entry.jitLaunchScriptJs ?: @"";
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:(cur.length == 0 ? @"✓ 默认 (universal.js)" : @"默认 (universal.js)")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(nil, @"默认 (universal.js)"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"auto"] ? @"✓ 自动匹配 (StikDebug 规则)" : @"自动匹配 (StikDebug 规则)")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"auto", @"自动匹配 (StikDebug 规则)"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"/Frameworks/StikJIT.framework/universal.js"] ? @"✓ universal.js" : @"universal.js")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"/Frameworks/StikJIT.framework/universal.js", @"universal.js"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"/Frameworks/StikJIT.framework/legacy.js"] ? @"✓ legacy.js" : @"legacy.js")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"/Frameworks/StikJIT.framework/legacy.js", @"legacy.js"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"/Geode.js"] ? @"✓ Geode.js" : @"Geode.js")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"/Geode.js", @"Geode.js"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:([cur isEqualToString:@"/maciOS.js"] ? @"✓ maciOS.js" : @"maciOS.js")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) { applyScript(@"/maciOS.js", @"maciOS.js"); }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从「文件」导入 .js 脚本…"
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(LCATGlassAlertAction *a) {
        UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJavaScript] asCopy:YES];
        doc.allowsMultipleSelection = NO;
        doc.delegate = weakSelf;
        [weakSelf presentViewController:doc animated:YES completion:nil];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.jitScriptBtn;
    sheet.popoverPresentationController.sourceRect = self.jitScriptBtn.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)pickTweakFolder {
    NSArray<NSString *> *folders = [LCATHostBridge availableTweakFolders];
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"选择单游戏模块文件夹"
                                                                   message:nil
                                                            preferredStyle:LCATGlassAlertStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    NSString *noneTitle = (self.entry.tweakFolder.length == 0) ? @"✓ None（不使用单游戏模块）" : @"None（不使用单游戏模块）";
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:noneTitle style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        if ([LCATHostBridge setEntry:weakSelf.entry tweakFolder:nil error:nil]) {
            [weakSelf refreshRuntimeStatusUI];
            if (weakSelf.onStateChanged) weakSelf.onStateChanged();
            [LCATToastBannerView showInView:weakSelf.view symbolName:@"wrench" message:@"已设为不使用模块文件夹"];
        }
    }]];
    for (NSString *tf in folders) {
        NSString *t = [tf isEqualToString:self.entry.tweakFolder] ? [@"✓ " stringByAppendingString:tf] : tf;
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:t style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
            if ([LCATHostBridge setEntry:weakSelf.entry tweakFolder:tf error:nil]) {
                [weakSelf refreshRuntimeStatusUI];
                if (weakSelf.onStateChanged) weakSelf.onStateChanged();
                [LCATToastBannerView showInView:weakSelf.view symbolName:@"wrench.and.screwdriver.fill" message:[NSString stringWithFormat:@"模块文件夹已设为「%@」", tf]];
            }
        }]];
    }
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.tweakFolderBtn;
    sheet.popoverPresentationController.sourceRect = self.tweakFolderBtn.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (!data.length) return;
    NSString *b64 = [data base64EncodedStringWithOptions:0];
    if ([LCATHostBridge setEntry:self.entry jitLaunchScriptJs:b64 error:nil]) {
        [self refreshRuntimeStatusUI];
        if (self.onStateChanged) self.onStateChanged();
        [LCATToastBannerView showInView:self.view symbolName:@"doc.text.fill" message:[NSString stringWithFormat:@"已导入脚本「%@」", url.lastPathComponent]];
    }
}

- (void)dismissSelf { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)launchNormal {
    [self dismissViewControllerAnimated:YES completion:^{ if (self.onLaunch) self.onLaunch(nil, nil); }];
}

- (void)launchJIT {
    [self dismissViewControllerAnimated:YES completion:^{ if (self.onLaunch) self.onLaunch(nil, @YES); }];
}

- (void)launchContainerButton:(UIButton *)btn {
    if (btn.tag < 0 || btn.tag >= (NSInteger)self.entry.containers.count) return;
    NSDictionary *c = self.entry.containers[(NSUInteger)btn.tag];
    NSString *folder = [c[@"folderName"] isKindOfClass:NSString.class] ? c[@"folderName"] : nil;
    [self dismissViewControllerAnimated:YES completion:^{ if (self.onLaunch) self.onLaunch(folder, nil); }];
}

- (void)utilityActionTapped:(UIButton *)btn {
    switch (btn.tag) {
        case 1: {
            [self dismissViewControllerAnimated:YES completion:^{ if (self.onQuickIcon) self.onQuickIcon(); }];
            break;
        }
        case 2: {
            [self dismissViewControllerAnimated:YES completion:^{ if (self.onQuickRename) self.onQuickRename(); }];
            break;
        }
        case 3: {
            [self dismissViewControllerAnimated:YES completion:^{ if (self.onEditAppear) self.onEditAppear(); }];
            break;
        }
        case 4: {
            [self dismissViewControllerAnimated:YES completion:^{ if (self.onPickCategory) self.onPickCategory(); }];
            break;
        }
        case 5: {
            [LCATHostBridge openDataFolderForEntry:self.entry containerUUID:nil completion:^(BOOL opened, NSString * _Nullable msg, NSString * _Nullable path) {
                if (!opened) [self showFolderFallbackTitle:@"数据文件夹" message:msg path:path];
            }];
            break;
        }
        case 6: {
            [LCATHostBridge openAppBundleFolderForEntry:self.entry completion:^(BOOL opened, NSString * _Nullable msg, NSString * _Nullable path) {
                if (!opened) [self showFolderFallbackTitle:@"应用包目录 (.app)" message:msg path:path];
            }];
            break;
        }
        case 7: {
            NSString *urlStr = [LCATHostBridge launchURLStringForEntry:self.entry containerUUID:nil forceJIT:nil];
            if (urlStr.length) {
                UIPasteboard.generalPasteboard.string = urlStr;
                [LCATToastBannerView showInView:self.view symbolName:@"link" message:@"已复制启动 URL"];
            }
            break;
        }
        case 8: {
            LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:self.entry.storageKey];
            NSString *name = cfg.customDisplayName.length ? cfg.customDisplayName : self.entry.originalName;
            LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:[NSString stringWithFormat:@"恢复「%@」默认外观？", name]
                message:@"将删除该应用的全部自定义：自定义名称、图标/封面、主题色、简介，分类标签与置顶也会一并清除，游玩次数与最近游玩记录同样删除。此操作不可恢复（不影响应用本体与存档）。"
                preferredStyle:LCATGlassAlertStyleAlert];
            __weak typeof(self) weakSelf = self;
            [al addAction:[LCATGlassAlertAction actionWithTitle:@"恢复默认外观" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
                [[LCATSettingsStore shared] resetGameConfigForStorageKey:weakSelf.entry.storageKey];
                if (weakSelf.onStateChanged) weakSelf.onStateChanged();
                [weakSelf dismissSelf];
            }]];
            [al addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
            [self presentViewController:al animated:YES completion:nil];
            break;
        }
        default: break;
    }
}

- (void)showFolderFallbackTitle:(NSString *)title message:(nullable NSString *)msg path:(nullable NSString *)path {
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:title message:msg ?: @"无法跳转" preferredStyle:LCATGlassAlertStyleAlert];
    if (path.length) {
        [al addAction:[LCATGlassAlertAction actionWithTitle:@"复制目录路径" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
            UIPasteboard.generalPasteboard.string = path;
        }]];
    }
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

@end
