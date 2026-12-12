#import "LCATSettingsViewController.h"
#import "LCATCommon.h"
#import "LCATThemeModel.h"
#import "LCATGlassAndDecor.h"
#import "LCATHostBridge.h"
#import "LCATAudioAndMascot.h"
#import "LCATThemePackManager.h"
#import "LCATEmbeddedAssets.h"
#import <PhotosUI/PhotosUI.h>
#import <objc/message.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

typedef NS_ENUM(NSInteger, LCATPickerTarget) {
    LCATPickerTargetPortraitBg = 0,
    LCATPickerTargetLandscapeBg = 1,
    LCATPickerTargetMascotImage = 2,
    LCATPickerTargetCustomFont = 3,
    LCATPickerTargetMascotVoice = 4,
    LCATPickerTargetBGMTrack = 5,
    LCATPickerTargetThemePack = 6,
    LCATPickerTargetLive2DHTML = 7,
    LCATPickerTargetGameBackup = 8
};

typedef NS_ENUM(NSInteger, LCATColorTarget) {
    LCATColorTargetPrimary = 0,
    LCATColorTargetText = 1,
    LCATColorTargetCardBorder = 2
};

#pragma mark - Live Interactive Mini-Preview Header

@interface LCATLivePreviewHeader : UIView
@property (nonatomic, strong) UIView *canvasView;
@property (nonatomic, strong) CAGradientLayer *bgGrad;
@property (nonatomic, strong) LCATGlassView *mockCard;
@property (nonatomic, strong) UIImageView *ranaIcon;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
- (void)refreshPreview;
@end

@implementation LCATLivePreviewHeader

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;

        _canvasView = [UIView new];
        _canvasView.layer.cornerRadius = 22.0;
        _canvasView.layer.cornerCurve = kCACornerCurveContinuous;
        _canvasView.clipsToBounds = YES;
        [self addSubview:_canvasView];

        _bgGrad = [CAGradientLayer layer];
        _bgGrad.startPoint = CGPointMake(0.1, 0.0);
        _bgGrad.endPoint = CGPointMake(0.9, 1.0);
        [_canvasView.layer addSublayer:_bgGrad];

        _mockCard = [[LCATGlassView alloc] initWithCornerRadius:16.0];
        [_canvasView addSubview:_mockCard];

        _ranaIcon = [[UIImageView alloc] initWithImage:LCATRanaPawIcon()];
        _ranaIcon.contentMode = UIViewContentModeScaleAspectFit;
        [_mockCard.contentView addSubview:_ranaIcon];

        _titleLabel = [UILabel new];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_mockCard.contentView addSubview:_titleLabel];

        _subLabel = [UILabel new];
        _subLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_mockCard.contentView addSubview:_subLabel];

        _badgeLabel = [UILabel new];
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badgeLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightBold];
        _badgeLabel.layer.cornerRadius = 10.0;
        _badgeLabel.clipsToBounds = YES;
        [_mockCard.contentView addSubview:_badgeLabel];

        [self refreshPreview];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    if (w < 40.0 || h < 40.0) return;

    CGFloat padX = 16.0;
    CGFloat padY = 8.0;
    CGRect canvasFrame = CGRectMake(padX, padY, MAX(0.0, w - padX * 2.0), MAX(0.0, h - padY * 2.0));
    self.canvasView.frame = canvasFrame;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.bgGrad.frame = self.canvasView.bounds;
    [CATransaction commit];

    CGFloat cw = self.canvasView.bounds.size.width;
    CGFloat ch = self.canvasView.bounds.size.height;
    CGFloat cardPadX = 12.0;
    CGFloat cardPadY = 12.0;
    self.mockCard.frame = CGRectMake(cardPadX, cardPadY, MAX(0.0, cw - cardPadX * 2.0), MAX(0.0, ch - cardPadY * 2.0));

    CGFloat mw = self.mockCard.bounds.size.width;
    CGFloat mh = self.mockCard.bounds.size.height;
    CGFloat iconSz = MIN(46.0, MAX(32.0, mh - 24.0));
    self.ranaIcon.frame = CGRectMake(12.0, floor((mh - iconSz) * 0.5), iconSz, iconSz);

    CGFloat badgeW = 68.0;
    CGFloat badgeH = 22.0;
    self.badgeLabel.frame = CGRectMake(MAX(12.0, mw - badgeW - 12.0), floor((mh - badgeH) * 0.5), badgeW, badgeH);

    CGFloat textX = CGRectGetMaxX(self.ranaIcon.frame) + 12.0;
    CGFloat textW = MAX(40.0, CGRectGetMinX(self.badgeLabel.frame) - textX - 8.0);
    CGFloat titleY = floor(mh * 0.5) - 21.0;
    self.titleLabel.frame = CGRectMake(textX, MAX(8.0, titleY), textW, 22.0);
    self.subLabel.frame = CGRectMake(textX, CGRectGetMaxY(self.titleLabel.frame) + 3.0, textW, 18.0);
}

- (void)refreshPreview {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    LCATThemePreset *preset = [store activePreset];
    self.bgGrad.colors = @[(id)preset.canvasTopColor.CGColor, (id)preset.canvasBottomColor.CGColor];

    [self.mockCard applyThemeWithTint:preset.cardTintColor
                          borderColor:[store resolvedCardBorderColor]
                              opacity:store.cardOpacity
                               isDark:preset.isDark
                         glassEnabled:store.liquidGlassEnabled
                    preferNativeGlass:store.preferNativeLiquidGlass
                       glassIntensity:store.glassIntensity];

    self.ranaIcon.image = store.ranaDecorationsEnabled ? LCATRanaPawIcon() : [UIImage systemImageNamed:@"sparkles"];
    self.ranaIcon.tintColor = [store resolvedPrimaryColor];
    self.titleLabel.text = [NSString stringWithFormat:@"%@ · %@", preset.displayName, [LCATSettingsStore nameForLayoutMode:store.layoutMode]];
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:MAX(13.0, store.fontSize + 1.0) weight:UIFontWeightBold];
    self.titleLabel.textColor = [store resolvedTextColor];

    self.subLabel.text = [NSString stringWithFormat:@"实时预览 · 粒子：%@ · 玻璃 %@", [LCATSettingsStore nameForParticleType:store.particleType], store.liquidGlassEnabled ? @"开" : @"关"];
    self.subLabel.font = [[LCATFontManager shared] fontOfSize:MAX(10.5, store.fontSize - 2.0) weight:UIFontWeightRegular];
    self.subLabel.textColor = [store resolvedSecondaryTextColor];

    self.badgeLabel.text = LCATIsNativeLiquidGlassAvailable() ? @"iOS 26 玻璃" : @"液态玻璃";
    self.badgeLabel.backgroundColor = [[store resolvedPrimaryColor] colorWithAlphaComponent:0.22];
    self.badgeLabel.textColor = [store resolvedPrimaryColor];
}

@end

#pragma mark - LCATSettingsViewController

@interface LCATSettingsViewController () <PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIColorPickerViewControllerDelegate>
@property (nonatomic, strong) LCATLivePreviewHeader *previewHeader;
@property (nonatomic) LCATPickerTarget pendingPickerTarget;
@property (nonatomic) LCATColorTarget pendingColorTarget;
@property (nonatomic) BOOL mascotDragOn;
@end

@implementation LCATSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"主题美化";
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"]) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"切回原版"
                                                                                 style:UIBarButtonItemStylePlain
                                                                                target:self
                                                                                action:@selector(switchToVanillaHostUI)];
    }
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissSelf)];
    self.view.tintColor = [LCATSettingsStore.shared resolvedPrimaryColor];

    self.previewHeader = [[LCATLivePreviewHeader alloc] initWithFrame:CGRectMake(0, 0, MAX(320.0, self.view.bounds.size.width), 114.0)];
    self.previewHeader.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.tableView.tableHeaderView = self.previewHeader;

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(onSettingsChanged) name:LCATSettingsDidChangeNotification object:nil];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat w = self.tableView.bounds.size.width;
    if (w > 40.0 && self.previewHeader && fabs(self.previewHeader.frame.size.width - w) > 0.5) {
        self.previewHeader.frame = CGRectMake(0, 0, w, 114.0);
        [self.previewHeader setNeedsLayout];
        [self.previewHeader layoutIfNeeded];
        self.tableView.tableHeaderView = self.previewHeader;
    }
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)onSettingsChanged {
    self.view.tintColor = [LCATSettingsStore.shared resolvedPrimaryColor];
    [self.previewHeader refreshPreview];
}

- (void)dismissSelf {
    if (self.mascotDragOn && self.toggleMascotDragBlock) {
        self.mascotDragOn = NO;
        self.toggleMascotDragBlock(NO);
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)switchToVanillaHostUI {
    if (self.mascotDragOn && self.toggleMascotDragBlock) {
        self.mascotDragOn = NO;
        self.toggleMascotDragBlock(NO);
    }
    [self dismissViewControllerAnimated:YES completion:^{
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        [ud setBool:NO forKey:@"LCUltimateBuiltInAnimeThemeEnabled"];
        [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:[LCATSettingsStore shared]];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUltimateBuiltInThemeModeDidChange" object:nil];
    }];
}

#pragma mark - Table Structure

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 9;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"内置二次元主题（一键切换，含要乐奈默认特调）";
        case 1: return @"自定义背景与视差（PNG/JPEG/HEIC/GIF/MP4）";
        case 2: return @"应用布局、图标与字体";
        case 3: return @"液态玻璃与界面样式";
        case 4: return @"动态粒子、交互动画与触觉反馈";
        case 5: return @"二次元角色看板娘系统";
        case 6: return @"背景音乐系统（进入游戏自动停止并释放）";
        case 7: return @"主题包与游戏外观备份 (.lctheme / .lcbackup)";
        case 8: return @"性能优化、兼容性与维护";
        default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return 5;  // Preset selector / Primary color / Text color / Card border color / Rana decor toggle
        case 1: return 11; // Portrait bg / Landscape bg / Blur / Brightness / Opacity / Scale / OffsetX / OffsetY / Crop / Parallax / Clear bg
        case 2: return 17; // Layout / Columns / IconSize / Spacing / CornerRadius / IconBorder / IconGlow / CardOpacity / ShowNames / FontFamily / FontSize / ShowJIT / PerGameAutoTheme / SortMode / CategoryBar / AutoAccent / OpenDetailOnTap
        case 3: return 10; // LiquidGlass / Native iOS26 Glass / Intensity / NavStyle / ButtonStyle / PopupStyle / GlobalBars / BeautifyOtherPages / AutoLandscapeConsole / StatusPill
        case 4: return 12; // ParticlesToggle / ParticleType / Density / Speed / AnimMaster / AnimSpeed / CardScale / IconBounce / Crossfade / LaunchFlash / MenuGlass+ButtonGlow / HapticStrength
        case 5: return 11; // MascotToggle / ImportPNG / X / Y / Scale / Opacity / LayerAbove / DragEdit / Breathing / Voices+Dialogues / LocalLive2D
        case 6: return 8;  // BGMToggle / ImportAudio / Volume / SingleLoop / Shuffle / Fade / MiniBGMController / Next+Clear
        case 7: return 4;  // Import .lctheme / Export .lctheme / Export .lcbackup / Import .lcbackup
        case 8: return 4;  // LowPower / UltraMinimal / GameController / ResetDefaults
        default: return 0;
    }
}

#pragma mark - Cell Builders

- (UITableViewCell *)switchCellTitle:(NSString *)title value:(BOOL)value tag:(NSInteger)tag action:(SEL)sel {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = title;
    cell.textLabel.font = [UIFont systemFontOfSize:15.0];
    UISwitch *sw = [UISwitch new];
    sw.on = value;
    sw.tag = tag;
    sw.onTintColor = [LCATSettingsStore.shared resolvedPrimaryColor];
    [sw addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = sw;
    return cell;
}

- (UITableViewCell *)sliderCellTitle:(NSString *)title
                         valueString:(NSString *)valStr
                               value:(float)value
                                 min:(float)minVal
                                 max:(float)maxVal
                                 tag:(NSInteger)tag {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(16, 6, 200, 20)];
    lbl.text = title;
    lbl.font = [UIFont systemFontOfSize:14.0];
    [cell.contentView addSubview:lbl];

    UILabel *valLbl = [[UILabel alloc] initWithFrame:CGRectMake(cell.contentView.bounds.size.width - 96, 6, 80, 20)];
    valLbl.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    valLbl.text = valStr;
    valLbl.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
    valLbl.textColor = UIColor.secondaryLabelColor;
    valLbl.textAlignment = NSTextAlignmentRight;
    valLbl.tag = 9999;
    [cell.contentView addSubview:valLbl];

    UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(16, 28, cell.contentView.bounds.size.width - 32, 30)];
    sl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    sl.minimumValue = minVal;
    sl.maximumValue = maxVal;
    sl.value = value;
    sl.tag = tag;
    sl.minimumTrackTintColor = [LCATSettingsStore.shared resolvedPrimaryColor];
    [sl addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [sl addTarget:self action:@selector(sliderFinished:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [cell.contentView addSubview:sl];
    return cell;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 1 && indexPath.row >= 2 && indexPath.row <= 7) return 64.0;
    if (indexPath.section == 2 && (indexPath.row == 1 || indexPath.row == 2 || indexPath.row == 3 || indexPath.row == 4 || indexPath.row == 7 || indexPath.row == 10)) return 64.0;
    if (indexPath.section == 3 && indexPath.row == 2) return 64.0;
    if (indexPath.section == 4 && (indexPath.row == 2 || indexPath.row == 3 || indexPath.row == 5 || indexPath.row == 11)) return 64.0;
    if (indexPath.section == 5 && indexPath.row >= 2 && indexPath.row <= 5) return 64.0;
    if (indexPath.section == 6 && indexPath.row == 2) return 64.0;
    return UITableViewAutomaticDimension;
}

- (UITableViewCell *)valueCellTitle:(NSString *)title detail:(nullable NSString *)detail colorDot:(nullable UIColor *)dot {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.textLabel.text = title;
    cell.textLabel.font = [UIFont systemFontOfSize:15.0];
    cell.detailTextLabel.text = detail;
    if (dot) {
        UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 22, 22)];
        v.layer.cornerRadius = 11;
        v.backgroundColor = dot;
        v.layer.borderWidth = 1;
        v.layer.borderColor = UIColor.separatorColor.CGColor;
        cell.accessoryView = v;
    } else {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSInteger sec = indexPath.section, row = indexPath.row;

    if (sec == 0) {
        if (row == 0) return [self valueCellTitle:@"切换内置二次元主题（9 套）" detail:s.activePreset.displayName colorDot:nil];
        if (row == 1) return [self valueCellTitle:@"全局主题主色" detail:s.customPrimaryColorHex ?: @"跟随预设" colorDot:[s resolvedPrimaryColor]];
        if (row == 2) return [self valueCellTitle:@"全局文字颜色" detail:s.customTextColorHex ?: @"跟随预设" colorDot:[s resolvedTextColor]];
        if (row == 3) return [self valueCellTitle:@"卡片边框颜色" detail:s.customCardBorderColorHex ?: @"跟随预设" colorDot:[s resolvedCardBorderColor]];
        return [self switchCellTitle:@"要乐奈（Kaname Rāna）元素装饰" value:s.ranaDecorationsEnabled tag:100 action:@selector(switchChanged:)];
    }
    if (sec == 1) {
        if (row == 0) return [self valueCellTitle:@"竖屏背景（图片 / GIF / MP4）" detail:s.portraitBackgroundPath ? @"已设置" : @"主题默认" colorDot:nil];
        if (row == 1) return [self valueCellTitle:@"横屏独立背景" detail:s.landscapeBackgroundPath ? @"已设置" : @"跟随竖屏" colorDot:nil];
        if (row == 2) return [self sliderCellTitle:@"背景模糊程度" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.backgroundBlur * 100)] value:(float)s.backgroundBlur min:0 max:1 tag:200];
        if (row == 3) return [self sliderCellTitle:@"背景亮度调节" valueString:[NSString stringWithFormat:@"%+d%%", (int)lround(s.backgroundBrightness * 100)] value:(float)s.backgroundBrightness min:-0.5f max:0.5f tag:201];
        if (row == 4) return [self sliderCellTitle:@"背景透明度" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.backgroundOpacity * 100)] value:(float)s.backgroundOpacity min:0 max:1 tag:202];
        if (row == 5) return [self sliderCellTitle:@"背景缩放比例" valueString:[NSString stringWithFormat:@"%.2fx", s.backgroundScale] value:(float)s.backgroundScale min:1.0f max:2.5f tag:203];
        if (row == 6) return [self sliderCellTitle:@"背景水平偏移" valueString:[NSString stringWithFormat:@"%+d%%", (int)lround(s.backgroundOffsetX * 100)] value:(float)s.backgroundOffsetX min:-0.5f max:0.5f tag:204];
        if (row == 7) return [self sliderCellTitle:@"背景垂直偏移" valueString:[NSString stringWithFormat:@"%+d%%", (int)lround(s.backgroundOffsetY * 100)] value:(float)s.backgroundOffsetY min:-0.5f max:0.5f tag:205];
        if (row == 8) {
            NSArray *modes = @[@"铺满裁剪", @"完整适应", @"自由偏移"];
            return [self valueCellTitle:@"背景裁剪模式" detail:modes[(NSUInteger)MIN(2, MAX(0, s.backgroundCropMode))] colorDot:nil];
        }
        if (row == 9) return [self switchCellTitle:@"视差滚动与陀螺仪效果" value:s.parallaxEnabled tag:101 action:@selector(switchChanged:)];
        UITableViewCell *c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        c.textLabel.text = @"清除自定义背景（恢复主题画布）";
        c.textLabel.textColor = UIColor.systemRedColor;
        return c;
    }
    if (sec == 2) {
        BOOL hostManaged = [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
        if (row == 0) return [self valueCellTitle:(hostManaged ? @"应用展示布局模式（5 种）" : @"应用展示布局模式（6 种）") detail:[LCATSettingsStore nameForLayoutMode:s.layoutMode] colorDot:nil];
        if (row == 1) return [self sliderCellTitle:@"每行应用数量（网格/极简）" valueString:[NSString stringWithFormat:@"%ld 列", (long)s.columnsPerRow] value:(float)s.columnsPerRow min:2 max:6 tag:210];
        if (row == 2) return [self sliderCellTitle:@"应用图标大小" valueString:[NSString stringWithFormat:@"%d pt", (int)lround(s.iconSize)] value:(float)s.iconSize min:40 max:96 tag:211];
        if (row == 3) return [self sliderCellTitle:@"应用卡片间距" valueString:[NSString stringWithFormat:@"%d pt", (int)lround(s.itemSpacing)] value:(float)s.itemSpacing min:4 max:28 tag:212];
        if (row == 4) return [self sliderCellTitle:@"图标圆角（0 为 iOS 自动）" valueString:s.iconCornerRadius < 0.5 ? @"自动" : [NSString stringWithFormat:@"%d pt", (int)lround(s.iconCornerRadius)] value:(float)s.iconCornerRadius min:0 max:44 tag:213];
        if (row == 5) return [self switchCellTitle:@"图标描边边框" value:s.iconBorderEnabled tag:102 action:@selector(switchChanged:)];
        if (row == 6) return [self switchCellTitle:@"图标柔和发光效果" value:s.iconGlowEnabled tag:103 action:@selector(switchChanged:)];
        if (row == 7) return [self sliderCellTitle:@"游戏卡片透明度" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.cardOpacity * 100)] value:(float)s.cardOpacity min:0.12f max:1.0f tag:214];
        if (row == 8) return [self switchCellTitle:@"显示应用名称" value:s.showAppNames tag:104 action:@selector(switchChanged:)];
        if (row == 9) return [self valueCellTitle:@"全局字体（支持导入 TTF/OTF）" detail:s.fontStyleKey colorDot:nil];
        if (row == 10) return [self sliderCellTitle:@"全局文字大小" valueString:[NSString stringWithFormat:@"%.1f pt", s.fontSize] value:(float)s.fontSize min:10 max:20 tag:215];
        if (row == 11) return [self switchCellTitle:@"显示 JIT 状态标记" value:s.showJITBadge tag:105 action:@selector(switchChanged:)];
        if (row == 12) return [self switchCellTitle:@"选中游戏自动切换背景与主题色" value:s.autoSwitchThemePerGame tag:106 action:@selector(switchChanged:)];
        if (row == 13) return [self valueCellTitle:@"应用排序方式" detail:[LCATSettingsStore nameForSortMode:s.sortMode] colorDot:nil];
        if (row == 14) return [self switchCellTitle:@"显示游戏分类筛选栏" value:s.showCategoryBar tag:129 action:@selector(switchChanged:)];
        if (row == 15) return [self switchCellTitle:@"智能图标/封面自动取色光效" value:s.autoGameAccentColor tag:130 action:@selector(switchChanged:)];
        return [self switchCellTitle:@"轻点游戏先打开详情页" value:s.openDetailOnTap tag:131 action:@selector(switchChanged:)];
    }
    if (sec == 3) {
        if (row == 0) return [self switchCellTitle:@"启用 iOS 液态玻璃材质" value:s.liquidGlassEnabled tag:107 action:@selector(switchChanged:)];
        if (row == 1) {
            NSString *label = LCATIsNativeLiquidGlassAvailable()
                ? @"优先 iOS 26/27 原生 UIGlassEffect（已支持）"
                : @"优先 iOS 26/27 原生玻璃（当前兼容回退）";
            return [self switchCellTitle:label value:s.preferNativeLiquidGlass tag:108 action:@selector(switchChanged:)];
        }
        if (row == 2) return [self sliderCellTitle:@"液态玻璃通透/模糊强度" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.glassIntensity * 100)] value:(float)s.glassIntensity min:0.1f max:1.0f tag:220];
        if (row == 3) {
            NSArray *st = @[@"液态玻璃顶栏", @"悬浮胶囊顶栏", @"紧凑顶栏", @"标准通透"];
            return [self valueCellTitle:@"导航栏样式" detail:st[(NSUInteger)MIN(3, MAX(0, s.navBarStyle))] colorDot:nil];
        }
        if (row == 4) {
            NSArray *st = @[@"液态玻璃胶囊", @"二次元光效描边", @"柔和粉彩", @"极简无框"];
            return [self valueCellTitle:@"按钮样式" detail:st[(NSUInteger)MIN(3, MAX(0, s.buttonStyle))] colorDot:nil];
        }
        if (row == 5) {
            NSArray *st = @[@"液态玻璃弹窗", @"深色磨砂", @"浅色清透", @"二次元星框"];
            return [self valueCellTitle:@"弹窗样式" detail:st[(NSUInteger)MIN(3, MAX(0, s.popupStyle))] colorDot:nil];
        }
        if (row == 6) return [self switchCellTitle:@"全局导航栏与底部标签栏透明美化" value:s.applyGlobalBarTheming tag:109 action:@selector(switchChanged:)];
        if (row == 7) return [self switchCellTitle:@"美化其他页面（源 / 模块 / 设置）" value:s.beautifyOtherPages tag:128 action:@selector(switchChanged:)];
        if (row == 8) return [self switchCellTitle:@"横屏自动切换游戏主机模式" value:s.autoLandscapeConsoleMode tag:110 action:@selector(switchChanged:)];
        return [self switchCellTitle:@"显示底部状态小胶囊（存储 / 证书）" value:s.showStatusPill tag:132 action:@selector(switchChanged:)];
    }
    if (sec == 4) {
        if (row == 0) return [self switchCellTitle:@"启用动态粒子特效" value:s.particlesEnabled tag:111 action:@selector(switchChanged:)];
        if (row == 1) return [self valueCellTitle:@"粒子特效类型" detail:[LCATSettingsStore nameForParticleType:s.particleType] colorDot:nil];
        if (row == 2) return [self sliderCellTitle:@"动态粒子数量" valueString:[NSString stringWithFormat:@"%ld", (long)s.particleDensity] value:(float)s.particleDensity min:4 max:80 tag:230];
        if (row == 3) return [self sliderCellTitle:@"粒子飘落速度" valueString:[NSString stringWithFormat:@"%.2fx", s.particleSpeed] value:(float)s.particleSpeed min:0.3f max:2.0f tag:231];
        if (row == 4) return [self switchCellTitle:@"界面交互动画总开关" value:s.animationsEnabled tag:112 action:@selector(switchChanged:)];
        if (row == 5) return [self sliderCellTitle:@"页面动画速度" valueString:[NSString stringWithFormat:@"%.2fx", s.animationSpeed] value:(float)s.animationSpeed min:0.5f max:2.0f tag:232];
        if (row == 6) return [self switchCellTitle:@"卡片选中轻微放大动画" value:s.animCardScaleEnabled tag:113 action:@selector(switchChanged:)];
        if (row == 7) return [self switchCellTitle:@"图标点击弹性反馈动画" value:s.animIconBounceEnabled tag:114 action:@selector(switchChanged:)];
        if (row == 8) return [self switchCellTitle:@"游戏背景交叉淡入淡出" value:s.animBgCrossfadeEnabled tag:115 action:@selector(switchChanged:)];
        if (row == 9) return [self switchCellTitle:@"启动游戏简短过渡光效（不延长启动）" value:s.animLaunchFlashEnabled tag:116 action:@selector(switchChanged:)];
        if (row == 10) return [self switchCellTitle:@"菜单玻璃动画与按钮点击光效" value:s.animMenuGlassEnabled tag:117 action:@selector(switchChanged:)];
        return [self sliderCellTitle:@"触觉反馈强度" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.hapticStrength * 100)] value:(float)s.hapticStrength min:0 max:1 tag:233];
    }
    if (sec == 5) {
        if (row == 0) return [self switchCellTitle:@"启用二次元看板娘" value:s.mascotEnabled tag:118 action:@selector(switchChanged:)];
        if (row == 1) return [self valueCellTitle:@"导入透明 PNG 角色立绘" detail:s.mascotImagePath ? @"已导入" : @"默认乐奈头像" colorDot:nil];
        if (row == 2) return [self sliderCellTitle:@"看板娘水平位置 X" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.mascotPosX * 100)] value:(float)s.mascotPosX min:0.1f max:0.9f tag:240];
        if (row == 3) return [self sliderCellTitle:@"看板娘垂直位置 Y" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.mascotPosY * 100)] value:(float)s.mascotPosY min:0.18f max:0.88f tag:241];
        if (row == 4) return [self sliderCellTitle:@"看板娘大小缩放" valueString:[NSString stringWithFormat:@"%.2fx", s.mascotScale] value:(float)s.mascotScale min:0.35f max:1.8f tag:242];
        if (row == 5) return [self sliderCellTitle:@"看板娘透明度" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.mascotOpacity * 100)] value:(float)s.mascotOpacity min:0.1f max:1.0f tag:243];
        if (row == 6) return [self switchCellTitle:@"显示在图标上层（非立绘区穿透不遮挡）" value:s.mascotAboveApps tag:119 action:@selector(switchChanged:)];
        if (row == 7) return [self switchCellTitle:@"在主界面直接拖动调整看板娘位置" value:self.mascotDragOn tag:120 action:@selector(switchChanged:)];
        if (row == 8) return [self switchCellTitle:@"看板娘柔和呼吸动画" value:s.mascotBreathingEnabled tag:121 action:@selector(switchChanged:)];
        if (row == 9) return [self valueCellTitle:@"语音与自定义对话设置" detail:[NSString stringWithFormat:@"%lu语音/%lu台词", (unsigned long)s.mascotVoiceFiles.count, (unsigned long)s.mascotDialogues.count] colorDot:nil];
        return [self valueCellTitle:@"本地 Live2D HTML 扩展（实验性）" detail:s.mascotLive2DHTMLPath ? @"已配置" : @"未配置" colorDot:nil];
    }
    if (sec == 6) {
        if (row == 0) return [self switchCellTitle:@"启用主界面背景音乐 (BGM)" value:s.bgmEnabled tag:122 action:@selector(switchChanged:)];
        if (row == 1) return [self valueCellTitle:@"导入音乐（MP3/AAC/WAV/M4A）" detail:[NSString stringWithFormat:@"%lu 首", (unsigned long)s.bgmTrackFiles.count] colorDot:nil];
        if (row == 2) return [self sliderCellTitle:@"背景音乐音量" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.bgmVolume * 100)] value:(float)s.bgmVolume min:0 max:1 tag:250];
        if (row == 3) return [self switchCellTitle:@"单曲循环" value:s.bgmSingleLoop tag:123 action:@selector(switchChanged:)];
        if (row == 4) return [self switchCellTitle:@"歌单随机播放" value:s.bgmShuffle tag:124 action:@selector(switchChanged:)];
        if (row == 5) return [self switchCellTitle:@"淡入淡出过渡效果" value:s.bgmFadeEnabled tag:125 action:@selector(switchChanged:)];
        if (row == 6) return [self switchCellTitle:@"显示悬浮迷你音乐控制器" value:s.showMiniBGMController tag:133 action:@selector(switchChanged:)];
        return [self valueCellTitle:@"切歌 / 管理与清空歌单" detail:[[LCATBGMManager shared] currentTrackDisplayName] ?: @"未播放" colorDot:nil];
    }
    if (sec == 7) {
        if (row == 0) return [self valueCellTitle:@"从文件导入 .lctheme 主题包" detail:@"安全校验" colorDot:nil];
        if (row == 1) return [self valueCellTitle:@"导出当前配置为 .lctheme 主题包" detail:@"含壁纸/立绘/音乐" colorDot:nil];
        if (row == 2) return [self valueCellTitle:@"导出全部游戏外观与分类备份 (.lcbackup)" detail:@"含图标/封面/名称" colorDot:nil];
        return [self valueCellTitle:@"从文件恢复游戏外观备份 (.lcbackup)" detail:@"一键还原" colorDot:nil];
    }
    // sec == 8
    if (row == 0) return [self switchCellTitle:@"低功耗模式（停用粒子/视差/动态壁纸）" value:s.lowPowerMode tag:126 action:@selector(switchChanged:)];
    if (row == 1) return [self switchCellTitle:@"极简零动画模式（关闭全部动态效果）" value:s.ultraMinimalMode tag:127 action:@selector(switchChanged:)];
    if (row == 2) return [self switchCellTitle:@"启用蓝牙手柄操控启动器 (GameController)" value:s.gameControllerEnabled tag:134 action:@selector(switchChanged:)];
    UITableViewCell *reset = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    reset.textLabel.text = @"恢复默认设置";
    reset.textLabel.textColor = UIColor.systemRedColor;
    reset.textLabel.textAlignment = NSTextAlignmentCenter;
    return reset;
}

#pragma mark - Control Handlers

- (void)switchChanged:(UISwitch *)sw {
    LCATHapticSelection();
    LCATSettingsStore *s = [LCATSettingsStore shared];
    BOOL on = sw.on;
    switch (sw.tag) {
        case 100: s.ranaDecorationsEnabled = on; break;
        case 101: s.parallaxEnabled = on; break;
        case 102: s.iconBorderEnabled = on; break;
        case 103: s.iconGlowEnabled = on; break;
        case 104: s.showAppNames = on; break;
        case 105: s.showJITBadge = on; break;
        case 106: s.autoSwitchThemePerGame = on; break;
        case 107: s.liquidGlassEnabled = on; break;
        case 108: s.preferNativeLiquidGlass = on; break;
        case 109: s.applyGlobalBarTheming = on; break;
        case 110: s.autoLandscapeConsoleMode = on; break;
        case 111: s.particlesEnabled = on; break;
        case 112: s.animationsEnabled = on; break;
        case 113: s.animCardScaleEnabled = on; break;
        case 114: s.animIconBounceEnabled = on; break;
        case 115: s.animBgCrossfadeEnabled = on; break;
        case 116: s.animLaunchFlashEnabled = on; break;
        case 117: s.animMenuGlassEnabled = on; s.animButtonGlowEnabled = on; break;
        case 118: s.mascotEnabled = on; break;
        case 119: s.mascotAboveApps = on; break;
        case 120:
            self.mascotDragOn = on;
            if (self.toggleMascotDragBlock) self.toggleMascotDragBlock(on);
            return;
        case 121: s.mascotBreathingEnabled = on; break;
        case 122:
            s.bgmEnabled = on;
            [s saveAndNotify];
            [[LCATBGMManager shared] reloadFromSettingsAndPlayIfForeground];
            return;
        case 123: s.bgmSingleLoop = on; break;
        case 124: s.bgmShuffle = on; break;
        case 125: s.bgmFadeEnabled = on; break;
        case 126: s.lowPowerMode = on; break;
        case 127: s.ultraMinimalMode = on; break;
        case 128: s.beautifyOtherPages = on; break;
        case 129: s.showCategoryBar = on; break;
        case 130: s.autoGameAccentColor = on; break;
        case 131: s.openDetailOnTap = on; break;
        case 132: s.showStatusPill = on; break;
        case 133: s.showMiniBGMController = on; break;
        case 134: s.gameControllerEnabled = on; break;
        default: break;
    }
    [s saveAndNotify];
    [self.previewHeader refreshPreview];
}

- (void)sliderChanged:(UISlider *)sl {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    float v = sl.value;
    NSString *fmt = @"";
    switch (sl.tag) {
        case 200: s.backgroundBlur = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        case 201: s.backgroundBrightness = v; fmt = [NSString stringWithFormat:@"%+d%%", (int)lround(v * 100)]; break;
        case 202: s.backgroundOpacity = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        case 203: s.backgroundScale = v; fmt = [NSString stringWithFormat:@"%.2fx", v]; break;
        case 204: s.backgroundOffsetX = v; fmt = [NSString stringWithFormat:@"%+d%%", (int)lround(v * 100)]; break;
        case 205: s.backgroundOffsetY = v; fmt = [NSString stringWithFormat:@"%+d%%", (int)lround(v * 100)]; break;
        case 210: s.columnsPerRow = lround(v); sl.value = s.columnsPerRow; fmt = [NSString stringWithFormat:@"%ld 列", (long)s.columnsPerRow]; break;
        case 211: s.iconSize = round(v); fmt = [NSString stringWithFormat:@"%d pt", (int)s.iconSize]; break;
        case 212: s.itemSpacing = round(v); fmt = [NSString stringWithFormat:@"%d pt", (int)s.itemSpacing]; break;
        case 213: s.iconCornerRadius = round(v); fmt = s.iconCornerRadius < 0.5 ? @"自动" : [NSString stringWithFormat:@"%d pt", (int)s.iconCornerRadius]; break;
        case 214: s.cardOpacity = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        case 215: s.fontSize = round(v * 2.0) / 2.0; fmt = [NSString stringWithFormat:@"%.1f pt", s.fontSize]; break;
        case 220: s.glassIntensity = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        case 230: s.particleDensity = lround(v); fmt = [NSString stringWithFormat:@"%ld", (long)s.particleDensity]; break;
        case 231: s.particleSpeed = v; fmt = [NSString stringWithFormat:@"%.2fx", v]; break;
        case 232: s.animationSpeed = v; fmt = [NSString stringWithFormat:@"%.2fx", v]; break;
        case 233: s.hapticStrength = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        case 240: s.mascotPosX = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        case 241: s.mascotPosY = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        case 242: s.mascotScale = v; fmt = [NSString stringWithFormat:@"%.2fx", v]; break;
        case 243: s.mascotOpacity = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        case 250:
            s.bgmVolume = v;
            fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)];
            [[LCATBGMManager shared] updateVolumeLive:v];
            break;
        default: break;
    }
    UILabel *valLbl = [sl.superview viewWithTag:9999];
    if ([valLbl isKindOfClass:UILabel.class]) valLbl.text = fmt;
    [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:s];
    [self.previewHeader refreshPreview];
}

- (void)sliderFinished:(UISlider *)sl {
    [[LCATSettingsStore shared] saveAndNotify];
}

#pragma mark - Row Selection

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSInteger sec = indexPath.section, row = indexPath.row;

    if (sec == 0) {
        if (row == 0) [self showPresetPicker];
        else if (row == 1) [self pickColorForTarget:LCATColorTargetPrimary title:@"全局主题主色"];
        else if (row == 2) [self pickColorForTarget:LCATColorTargetText title:@"全局文字颜色"];
        else if (row == 3) [self pickColorForTarget:LCATColorTargetCardBorder title:@"卡片边框颜色"];
    } else if (sec == 1) {
        if (row == 0) [self showMediaSourceSheetForTarget:LCATPickerTargetPortraitBg allowVideo:YES];
        else if (row == 1) [self showMediaSourceSheetForTarget:LCATPickerTargetLandscapeBg allowVideo:YES];
        else if (row == 8) [self showOptionsTitle:@"背景裁剪模式" items:@[@"铺满裁剪", @"完整适应", @"自由偏移"] handler:^(NSInteger idx) {
            s.backgroundCropMode = (LCATCropMode)idx;
            [s saveAndNotify];
            [self.tableView reloadData];
        }];
        else if (row == 10) {
            s.portraitBackgroundPath = nil;
            s.landscapeBackgroundPath = nil;
            [s saveAndNotify];
            [self.tableView reloadData];
        }
    } else if (sec == 2) {
        if (row == 0) {
            BOOL hostManaged = [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
            NSInteger startIdx = hostManaged ? 1 : 0;
            NSMutableArray *names = [NSMutableArray array];
            for (NSInteger i = startIdx; i <= 5; i++) [names addObject:[LCATSettingsStore nameForLayoutMode:(LCATLayoutMode)i]];
            [self showOptionsTitle:@"选择应用展示布局" items:names handler:^(NSInteger idx) {
                s.layoutMode = (LCATLayoutMode)(idx + startIdx);
                [s saveAndNotify];
                [self.tableView reloadData];
            }];
        } else if (row == 9) {
            [self showFontPicker];
        } else if (row == 13) {
            NSMutableArray *modes = [NSMutableArray array];
            for (NSInteger i = 0; i <= 3; i++) [modes addObject:[LCATSettingsStore nameForSortMode:(LCATSortMode)i]];
            [self showOptionsTitle:@"选择应用排序方式" items:modes handler:^(NSInteger idx) {
                s.sortMode = (LCATSortMode)idx;
                [s saveAndNotify];
                [self.tableView reloadData];
            }];
        }
    } else if (sec == 3) {
        if (row == 3) [self showOptionsTitle:@"导航栏样式" items:@[@"液态玻璃顶栏", @"悬浮胶囊顶栏", @"紧凑顶栏", @"标准通透"] handler:^(NSInteger idx) {
            s.navBarStyle = (LCATNavBarStyle)idx; [s saveAndNotify]; [self.tableView reloadData];
        }];
        else if (row == 4) [self showOptionsTitle:@"按钮样式" items:@[@"液态玻璃胶囊", @"二次元光效描边", @"柔和粉彩", @"极简无框"] handler:^(NSInteger idx) {
            s.buttonStyle = (LCATButtonStyle)idx; [s saveAndNotify]; [self.tableView reloadData];
        }];
        else if (row == 5) [self showOptionsTitle:@"弹窗样式" items:@[@"液态玻璃弹窗", @"深色磨砂", @"浅色清透", @"二次元星框"] handler:^(NSInteger idx) {
            s.popupStyle = (LCATPopupStyle)idx; [s saveAndNotify]; [self.tableView reloadData];
        }];
    } else if (sec == 4) {
        if (row == 1) {
            NSMutableArray *names = [NSMutableArray array];
            for (NSInteger i = 0; i <= 9; i++) [names addObject:[LCATSettingsStore nameForParticleType:(LCATParticleType)i]];
            [self showOptionsTitle:@"选择动态粒子类型" items:names handler:^(NSInteger idx) {
                s.particleType = (LCATParticleType)idx; [s saveAndNotify]; [self.tableView reloadData];
            }];
        }
    } else if (sec == 5) {
        if (row == 1) [self showMediaSourceSheetForTarget:LCATPickerTargetMascotImage allowVideo:NO];
        else if (row == 9) [self showMascotVoiceAndDialogueSheet];
        else if (row == 10) [self showLive2DImportSheet];
    } else if (sec == 6) {
        if (row == 1) [self openFilePickerForTarget:LCATPickerTargetBGMTrack types:@[UTTypeAudio, UTTypeMP3, UTTypeWAV, UTTypeMPEG4Audio]];
        else if (row == 7) [self showBGMManageSheet];
    } else if (sec == 7) {
        if (row == 0) {
            UTType *lcThemeType = [UTType typeWithFilenameExtension:@"lctheme"] ?: UTTypeData;
            [self openFilePickerForTarget:LCATPickerTargetThemePack types:@[lcThemeType, UTTypeZIP, UTTypeData]];
        } else if (row == 1) {
            [self promptExportThemePack];
        } else if (row == 2) {
            [self exportGamesBackup];
        } else if (row == 3) {
            UTType *lcBackupType = [UTType typeWithFilenameExtension:@"lcbackup"] ?: UTTypeData;
            [self openFilePickerForTarget:LCATPickerTargetGameBackup types:@[lcBackupType, UTTypeZIP, UTTypeData]];
        }
    } else if (sec == 8) {
        if (row == 3) [self confirmResetAllDefaults];
    }
}

#pragma mark - Pickers & Action Sheets

- (void)showOptionsTitle:(NSString *)title items:(NSArray<NSString *> *)items handler:(void (^)(NSInteger idx))handler {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSUInteger i = 0; i < items.count; i++) {
        [sheet addAction:[UIAlertAction actionWithTitle:items[i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { handler((NSInteger)i); }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showPresetPicker {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"内置二次元主题（9 套）" message:@"选择后立即生效，无需重启" preferredStyle:UIAlertControllerStyleActionSheet];
    for (LCATThemePreset *p in [LCATThemePreset allPresets]) {
        NSString *label = [NSString stringWithFormat:@"%@ — %@", p.displayName, p.subtitle];
        [sheet addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            LCATHapticImpact(UIImpactFeedbackStyleMedium, 0.7);
            [[LCATSettingsStore shared] applyPresetWithId:p.presetId];
            [self.tableView reloadData];
            [self.previewHeader refreshPreview];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)pickColorForTarget:(LCATColorTarget)target title:(NSString *)title {
    self.pendingColorTarget = target;
    LCATSettingsStore *s = [LCATSettingsStore shared];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"打开系统调色板" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIColorPickerViewController *cp = [UIColorPickerViewController new];
        cp.delegate = self;
        cp.supportsAlpha = NO;
        if (target == LCATColorTargetPrimary) cp.selectedColor = [s resolvedPrimaryColor];
        else if (target == LCATColorTargetText) cp.selectedColor = [s resolvedTextColor];
        else cp.selectedColor = [s resolvedCardBorderColor];
        [self presentViewController:cp animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"恢复跟随当前主题预设" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        if (target == LCATColorTargetPrimary) s.customPrimaryColorHex = nil;
        else if (target == LCATColorTargetText) s.customTextColorHex = nil;
        else s.customCardBorderColorHex = nil;
        [s saveAndNotify];
        [self.tableView reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)viewController {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSString *hex = [LCATSettingsStore hexFromColor:viewController.selectedColor];
    if (self.pendingColorTarget == LCATColorTargetPrimary) s.customPrimaryColorHex = hex;
    else if (self.pendingColorTarget == LCATColorTargetText) s.customTextColorHex = hex;
    else s.customCardBorderColorHex = hex;
    [s saveAndNotify];
    [self.tableView reloadData];
}

- (void)showFontPicker {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"全局字体设置" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"系统默认字体" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        s.fontStyleKey = @"system"; [s saveAndNotify]; [self.tableView reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"柔和圆体 (Rounded)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        s.fontStyleKey = @"rounded"; [s saveAndNotify]; [self.tableView reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"日系衬线 (Serif)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        s.fontStyleKey = @"serif"; [s saveAndNotify]; [self.tableView reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"从文件导入 .ttf / .otf 字体" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openFilePickerForTarget:LCATPickerTargetCustomFont types:@[UTTypeFont, UTTypeData]];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showMediaSourceSheetForTarget:(LCATPickerTarget)target allowVideo:(BOOL)allowVideo {
    self.pendingPickerTarget = target;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"选择素材来源" message:allowVideo ? @"支持 PNG / JPEG / HEIC / GIF / MP4" : @"推荐使用透明背景 PNG 立绘" preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"从相册选择" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
        cfg.selectionLimit = 1;
        cfg.filter = allowVideo
            ? [PHPickerFilter anyFilterMatchingSubfilters:@[[PHPickerFilter imagesFilter], [PHPickerFilter videosFilter]]]
            : [PHPickerFilter imagesFilter];
        PHPickerViewController *p = [[PHPickerViewController alloc] initWithConfiguration:cfg];
        p.delegate = self;
        [self presentViewController:p animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"从「文件」导入" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSArray<UTType *> *types = allowVideo ? @[UTTypeImage, UTTypeGIF, UTTypeMovie, UTTypeMPEG4Movie] : @[UTTypePNG, UTTypeImage];
        [self openFilePickerForTarget:target types:types];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)openFilePickerForTarget:(LCATPickerTarget)target types:(NSArray<UTType *> *)types {
    self.pendingPickerTarget = target;
    UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    doc.delegate = self;
    [self presentViewController:doc animated:YES completion:nil];
}

- (void)showMascotVoiceAndDialogueSheet {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"看板娘语音与对话" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"导入角色语音 (MP3/AAC/WAV/M4A)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openFilePickerForTarget:LCATPickerTargetMascotVoice types:@[UTTypeAudio, UTTypeMP3, UTTypeWAV, UTTypeMPEG4Audio]];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"添加自定义点击台词" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIAlertController *al = [UIAlertController alertControllerWithTitle:@"新增看板娘对话" message:@"点击看板娘时随机/依次弹出" preferredStyle:UIAlertControllerStyleAlert];
        [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"例如：抹茶芭菲真好吃喵～"; }];
        [al addAction:[UIAlertAction actionWithTitle:@"添加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *ok) {
            NSString *txt = [al.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (txt.length) {
                NSMutableArray *arr = [s.mascotDialogues mutableCopy];
                [arr addObject:txt];
                s.mascotDialogues = arr;
                [s saveAndNotify];
                [self.tableView reloadData];
            }
        }]];
        [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:al animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"清空已导入语音" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        s.mascotVoiceFiles = @[];
        [s saveAndNotify];
        [self.tableView reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showLive2DImportSheet {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Live2D 看板娘（实验性扩展）"
                                                                   message:@"由于 Live2D Cubism Core SDK 为专有闭源库，本模块不内置 Cubism 二进制。可导入本地自包含 Live2D HTML 入口页面，在主界面渲染并在启动游戏前完全释放。"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"导入本地 Live2D HTML 入口" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [self openFilePickerForTarget:LCATPickerTargetLive2DHTML types:@[UTTypeHTML]];
    }]];
    if (s.mascotLive2DHTMLPath.length) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"移除 Live2D 配置" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            s.mascotLive2DHTMLPath = nil;
            [s saveAndNotify];
            [self.tableView reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showBGMManageSheet {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"背景音乐管理" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"切换到下一首" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [[LCATBGMManager shared] playNextTrack];
        [self.tableView reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"清空音乐歌单" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [[LCATBGMManager shared] stopImmediatelyForGameLaunch];
        s.bgmTrackFiles = @[];
        s.bgmEnabled = NO;
        [s saveAndNotify];
        [self.tableView reloadData];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

#pragma mark - PHPicker & UIDocumentPicker Callbacks

- (void)importFileFromURL:(NSURL *)url target:(LCATPickerTarget)target {
    if (!url) return;
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSString *ext = url.pathExtension.lowercaseString;
    NSFileManager *fm = NSFileManager.defaultManager;

    if (target == LCATPickerTargetGameBackup) {
        NSUInteger restored = 0;
        NSError *err = nil;
        if ([LCATThemePackManager importGamesCustomizationBackupAtURL:url restoredCountOut:&restored error:&err]) {
            [self.tableView reloadData];
            [self showAlertTitle:@"游戏外观备份已恢复"
                         message:[NSString stringWithFormat:@"已成功还原 %lu 款游戏的专属图标、封面、名称、简介与分类配置。", (unsigned long)restored]];
        } else {
            [self showAlertTitle:@"备份恢复失败" message:err.localizedDescription ?: @"无法解析该 .lcbackup 备份文件"];
        }
        return;
    }

    if (target == LCATPickerTargetThemePack) {
        NSError *err = nil;
        LCATThemePackInspection *insp = [LCATThemePackManager inspectThemePackAtURL:url error:&err];
        if (!insp) {
            [self showAlertTitle:@"主题包验证失败" message:err.localizedDescription ?: @"无法解析该 .lctheme 文件"];
            return;
        }
        NSString *msg = [NSString stringWithFormat:@"作者：%@ · 版本：%@\n内容：%@\n\n%@",
                         insp.author, insp.version, insp.summaryBadges, insp.packDescription];
        UIAlertController *confirm = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"导入主题「%@」？", insp.packName]
                                                                         message:msg
                                                                  preferredStyle:UIAlertControllerStyleAlert];
        [confirm addAction:[UIAlertAction actionWithTitle:@"安全导入并应用" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            NSError *applyErr = nil;
            if ([LCATThemePackManager applyInspectedThemePack:insp error:&applyErr]) {
                [self.tableView reloadData];
                [self.previewHeader refreshPreview];
                [[LCATBGMManager shared] reloadFromSettingsAndPlayIfForeground];
                [self showAlertTitle:@"导入成功" message:@"主题包已应用，所有素材均已通过路径与格式安全校验。"];
            } else {
                [self showAlertTitle:@"应用失败" message:applyErr.localizedDescription ?: @"写入素材失败"];
            }
        }]];
        [confirm addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:confirm animated:YES completion:nil];
        return;
    }

    if (target == LCATPickerTargetPortraitBg || target == LCATPickerTargetLandscapeBg) {
        if (![@[@"png", @"jpg", @"jpeg", @"heic", @"gif", @"mp4", @"mov"] containsObject:ext]) {
            [self showAlertTitle:@"格式不支持" message:@"背景仅支持 PNG、JPEG、HEIC、GIF、MP4/MOV。"];
            return;
        }
        NSString *fname = [NSString stringWithFormat:@"%@_%lld.%@",
                           target == LCATPickerTargetPortraitBg ? @"portrait" : @"landscape",
                           (long long)NSDate.date.timeIntervalSince1970, ext];
        NSString *dst = [LCATSubdirectory(@"Backgrounds") stringByAppendingPathComponent:fname];
        [fm removeItemAtPath:dst error:nil];
        NSError *copyErr = nil;
        if ([fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:dst] error:&copyErr]) {
            if (target == LCATPickerTargetPortraitBg) s.portraitBackgroundPath = fname;
            else s.landscapeBackgroundPath = fname;
            [s saveAndNotify];
            [self.tableView reloadData];
        }
    } else if (target == LCATPickerTargetMascotImage) {
        NSString *fname = [NSString stringWithFormat:@"mascot_%lld.%@", (long long)NSDate.date.timeIntervalSince1970, ext.length ? ext : @"png"];
        NSString *dst = [LCATSubdirectory(@"Mascot") stringByAppendingPathComponent:fname];
        [fm removeItemAtPath:dst error:nil];
        if ([fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:dst] error:nil]) {
            s.mascotImagePath = fname;
            s.mascotEnabled = YES;
            [s saveAndNotify];
            [self.tableView reloadData];
        }
    } else if (target == LCATPickerTargetCustomFont) {
        if (![ext isEqualToString:@"ttf"] && ![ext isEqualToString:@"otf"]) {
            [self showAlertTitle:@"格式不支持" message:@"请选择 .ttf 或 .otf 字体文件。"];
            return;
        }
        NSString *fname = [NSString stringWithFormat:@"custom_font_%lld.%@", (long long)NSDate.date.timeIntervalSince1970, ext];
        NSString *dst = [LCATSubdirectory(@"Fonts") stringByAppendingPathComponent:fname];
        if ([fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:dst] error:nil]) {
            if ([[LCATFontManager shared] registerCustomFontAtRelativePath:fname]) {
                s.customFontPath = fname;
                s.fontStyleKey = @"custom";
                [s saveAndNotify];
                [self.tableView reloadData];
            } else {
                [self showAlertTitle:@"字体加载失败" message:@"该字体文件无法被 CoreText 注册，请更换标准 TTF/OTF 字体。"];
            }
        }
    } else if (target == LCATPickerTargetMascotVoice) {
        NSString *fname = [NSString stringWithFormat:@"voice_%lld_%@", (long long)NSDate.date.timeIntervalSince1970, LCATSanitizeFolderKey(url.lastPathComponent)];
        NSString *dst = [LCATSubdirectory(@"Mascot/Voices") stringByAppendingPathComponent:fname];
        if ([fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:dst] error:nil]) {
            NSMutableArray *arr = [s.mascotVoiceFiles mutableCopy];
            [arr addObject:fname];
            s.mascotVoiceFiles = arr;
            [s saveAndNotify];
            [self.tableView reloadData];
        }
    } else if (target == LCATPickerTargetBGMTrack) {
        NSString *fname = [NSString stringWithFormat:@"bgm_%lld_%@", (long long)NSDate.date.timeIntervalSince1970, LCATSanitizeFolderKey(url.lastPathComponent)];
        NSString *dst = [LCATSubdirectory(@"BGM") stringByAppendingPathComponent:fname];
        if ([fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:dst] error:nil]) {
            NSMutableArray *arr = [s.bgmTrackFiles mutableCopy];
            [arr addObject:fname];
            s.bgmTrackFiles = arr;
            s.bgmEnabled = YES;
            [s saveAndNotify];
            [[LCATBGMManager shared] reloadFromSettingsAndPlayIfForeground];
            [self.tableView reloadData];
        }
    } else if (target == LCATPickerTargetLive2DHTML) {
        NSString *fname = LCATSanitizeFolderKey(url.lastPathComponent);
        NSString *dst = [LCATSubdirectory(@"Mascot/Live2D") stringByAppendingPathComponent:fname];
        [fm removeItemAtPath:dst error:nil];
        if ([fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:dst] error:nil]) {
            s.mascotLive2DHTMLPath = fname;
            s.mascotEnabled = YES;
            [s saveAndNotify];
            [self.tableView reloadData];
        }
    }
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    NSItemProvider *prov = results.firstObject.itemProvider;
    if (!prov) return;
    LCATPickerTarget target = self.pendingPickerTarget;

    if ((target == LCATPickerTargetPortraitBg || target == LCATPickerTargetLandscapeBg) &&
        [prov hasItemConformingToTypeIdentifier:UTTypeMovie.identifier]) {
        [prov loadFileRepresentationForTypeIdentifier:UTTypeMovie.identifier completionHandler:^(NSURL *url, NSError *err) {
            if (!url) return;
            NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"lcat_vid_%lld.mp4", (long long)NSDate.date.timeIntervalSince1970]];
            [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
            if ([NSFileManager.defaultManager copyItemAtURL:url toURL:[NSURL fileURLWithPath:tmp] error:nil]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self importFileFromURL:[NSURL fileURLWithPath:tmp] target:target];
                    [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
                });
            }
        }];
        return;
    }

    if ([prov hasItemConformingToTypeIdentifier:UTTypeGIF.identifier] && target != LCATPickerTargetMascotImage) {
        [prov loadFileRepresentationForTypeIdentifier:UTTypeGIF.identifier completionHandler:^(NSURL *url, NSError *err) {
            if (!url) return;
            NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"lcat_gif_%lld.gif", (long long)NSDate.date.timeIntervalSince1970]];
            [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
            if ([NSFileManager.defaultManager copyItemAtURL:url toURL:[NSURL fileURLWithPath:tmp] error:nil]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self importFileFromURL:[NSURL fileURLWithPath:tmp] target:target];
                    [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
                });
            }
        }];
        return;
    }

    if ([prov canLoadObjectOfClass:UIImage.class]) {
        [prov loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> obj, NSError *err) {
            UIImage *img = [obj isKindOfClass:UIImage.class] ? (UIImage *)obj : nil;
            if (!img) return;
            BOOL keepPNG = (target == LCATPickerTargetMascotImage);
            NSData *data = keepPNG ? UIImagePNGRepresentation(img) : UIImageJPEGRepresentation(img, 0.90);
            NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"lcat_img_%lld.%@", (long long)NSDate.date.timeIntervalSince1970, keepPNG ? @"png" : @"jpg"]];
            if (data && [data writeToFile:tmp atomically:YES]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self importFileFromURL:[NSURL fileURLWithPath:tmp] target:target];
                    [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
                });
            }
        }];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (urls.firstObject) {
        [self importFileFromURL:urls.firstObject target:self.pendingPickerTarget];
    }
}

#pragma mark - Theme Pack Export / Logs / Updates / Reset

- (void)promptExportThemePack {
    UIAlertController *al = [UIAlertController alertControllerWithTitle:@"导出 .lctheme 主题包" message:@"将打包当前主题配色、壁纸、字体、看板娘与音乐" preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"主题包名称（如：要乐奈抹茶）"; }];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"作者署名（可选）"; }];
    [al addAction:[UIAlertAction actionWithTitle:@"打包并分享" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *name = al.textFields[0].text ?: @"MyLCTheme";
        NSString *author = al.textFields[1].text ?: @"LCAnimeTheme";
        UIImage *prev = self.capturePreviewBlock ? self.capturePreviewBlock() : nil;
        NSError *err = nil;
        NSURL *exported = [LCATThemePackManager exportCurrentThemePackWithName:name author:author previewImage:prev error:&err];
        if (!exported) {
            [self showAlertTitle:@"导出失败" message:err.localizedDescription ?: @"打包主题失败"];
            return;
        }
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[exported] applicationActivities:nil];
        share.popoverPresentationController.sourceView = self.view;
        [self presentViewController:share animated:YES completion:nil];
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

- (void)exportGamesBackup {
    NSError *err = nil;
    NSURL *exported = [LCATThemePackManager exportGamesCustomizationBackupWithError:&err];
    if (!exported) {
        [self showAlertTitle:@"导出失败" message:err.localizedDescription ?: @"打包游戏外观配置失败"];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[exported] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    [self presentViewController:share animated:YES completion:nil];
}

- (void)exportLogFile {
    NSURL *url = [NSURL fileURLWithPath:LCATLogFilePath()];
    if (![NSFileManager.defaultManager fileExistsAtPath:url.path]) {
        [self showAlertTitle:@"暂无日志" message:@"尚未写入诊断日志。"];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.view;
    [self presentViewController:share animated:YES completion:nil];
}

- (void)checkUpdates {
    // Route through the unified checker (403/429 web fallback, asset
    // selection, version compare) instead of a bare API call.
    Class cls = NSClassFromString(@"LCUpdaterSelfUpdate");
    id updater = cls ? [cls performSelector:@selector(sharedUpdater)] : nil;
    if (!updater) { [self showAlertTitle:@"检查更新失败" message:@"更新检查器未加载，请重启 LiveContainer 后再试。"]; return; }
    __weak typeof(self) weakSelf = self;
    void (^done)(id, NSError *) = ^(id info, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf; if (!self) return;
            BOOL hasUpdate = info && [[info valueForKey:@"isNewer"] boolValue];
            NSString *latest = [info valueForKey:@"version"] ?: @"";
            if (!info && error) { [self showAlertTitle:@"检查更新失败" message:error.localizedDescription ?: @"未能获取 GitHub Releases 信息"]; return; }
            NSString *notes = [info valueForKey:@"notes"];
            NSString *title = hasUpdate ? [NSString stringWithFormat:@"发现新版本 %@", latest] : @"已是最新版本";
            NSString *msg = hasUpdate ? (notes.length ? notes : @"请前往 GitHub Releases 下载最新 LC-SanHeYi 插件 并重新导入签名。") : [NSString stringWithFormat:@"当前版本 %@ 与最新 Release %@ 一致。", LCAT_VERSION, latest];
            UIAlertController *al = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
            if (hasUpdate) [al addAction:[UIAlertAction actionWithTitle:@"前往 GitHub 下载" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://github.com/boshao1996/LC-SanHeYi/releases/latest"] options:@{} completionHandler:nil]; }]];
            [al addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:al animated:YES completion:nil];
        });
    };
    ((void (*)(id, SEL, BOOL, id))objc_msgSend)(updater, @selector(checkForUpdateForced:completion:), YES, done);
}

- (void)confirmResetAllDefaults {
    UIAlertController *al = [UIAlertController alertControllerWithTitle:@"恢复默认设置？"
                                                                message:@"将重置所有主题、布局、特效、看板娘与音乐设置回默认要乐奈·抹茶风格（不会影响任何游戏存档或应用）。"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [al addAction:[UIAlertAction actionWithTitle:@"确认重置" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [[LCATBGMManager shared] stopImmediatelyForGameLaunch];
        [[LCATSettingsStore shared] resetToDefaults];
        [self.tableView reloadData];
        [self.previewHeader refreshPreview];
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

- (void)showAlertTitle:(NSString *)title message:(NSString *)msg {
    UIAlertController *al = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [al addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

@end
