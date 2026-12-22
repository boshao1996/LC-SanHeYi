#import "LCATSettingsViewController.h"
#import "LCATGlassAlert.h"
#import "LCATCommon.h"
#import "LCATThemeModel.h"
#import "LCATGlassAndDecor.h"
#import "LCATHostBridge.h"
#import "LCATEmbeddedAssets.h"
#import "LCATImageCropViewController.h"
#import <PhotosUI/PhotosUI.h>
#import <objc/message.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

typedef NS_ENUM(NSInteger, LCATPickerTarget) {
    LCATPickerTargetPortraitBg = 0,
    LCATPickerTargetLandscapeBg = 1,
    LCATPickerTargetCustomFont = 3,
};

typedef NS_ENUM(NSInteger, LCATColorTarget) {
    LCATColorTargetPrimary = 0,
    LCATColorTargetText = 1,
    LCATColorTargetCardBorder = 2,
    LCATColorTargetAppText = 3
};

#pragma mark - Preset Picker (主题列表统一字号)

// 不用 LCATGlassAlertController 动作表选主题：第一套「乐奈·抹茶」文案最长，
// 系统会把那一行字体自动缩小，与其余 8 套大小不一、排版不对称。
// 自绘列表固定字号：标题 16、副标题 12.5，各套完全一致。
@interface LCATPresetPickerViewController : UITableViewController
@property (nonatomic, copy) NSArray<LCATThemePreset *> *presets;
@property (nonatomic, copy) NSString *selectedPresetId;
@property (nonatomic, copy) NSString *footerText;
@property (nonatomic, copy) void (^onSelect)(LCATThemePreset *preset);
@end

@implementation LCATPresetPickerViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = 56.0;
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)(self.presets ?: [LCATThemePreset allPresets]).count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return self.footerText;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    LCATThemePreset *p = (self.presets ?: [LCATThemePreset allPresets])[(NSUInteger)indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = [NSString stringWithFormat:@"%@（%@）", p.displayName, p.isDark ? @"深色" : @"浅色"];
    cell.textLabel.font = [[LCATFontManager shared] fontOfSize:16.0 weight:UIFontWeightMedium];
    cell.detailTextLabel.text = p.subtitle;
    cell.detailTextLabel.font = [[LCATFontManager shared] fontOfSize:12.5 weight:UIFontWeightRegular];
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.accessoryType = [p.presetId isEqualToString:self.selectedPresetId]
        ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCATThemePreset *p = (self.presets ?: [LCATThemePreset allPresets])[(NSUInteger)indexPath.row];
    if (self.onSelect) self.onSelect(p);
    if (self.navigationController.viewControllers.firstObject != self) {
        [self.navigationController popViewControllerAnimated:YES];
    } else {
        [self dismissSelf];
    }
}

@end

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
        _badgeLabel.font = [[LCATFontManager shared] fontOfSize:10.5 weight:UIFontWeightBold];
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

    self.mockCard.preserveBorderColor = store.customCardBorderColorHex.length > 0;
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
    self.titleLabel.font = [[LCATFontManager shared] fontOfSize:store.fontSize + 1.0 weight:UIFontWeightBold];
    self.titleLabel.textColor = [store resolvedTextColor];

    self.subLabel.text = store.autoDayNightThemeEnabled
        ? [NSString stringWithFormat:@"实时预览 · 自动识别日夜（%@）· 玻璃 %@",
           [store isNightPeriod] ? @"夜间" : @"日间",
           store.liquidGlassEnabled ? @"开" : @"关"]
        : [NSString stringWithFormat:@"实时预览 · 玻璃 %@", store.liquidGlassEnabled ? @"开" : @"关"];
    self.subLabel.font = [[LCATFontManager shared] fontOfSize:MAX(8.0, store.fontSize - 2.0) weight:UIFontWeightRegular];
    self.subLabel.textColor = [store resolvedSecondaryTextColor];

    self.badgeLabel.font = [[LCATFontManager shared] fontOfSize:10.5 weight:UIFontWeightBold];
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
@end

@implementation LCATSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

static void LCATSyncVisibleControlTints(UIView *view, UIColor *primary) {
    if (!view) return;
    if ([view isKindOfClass:UISwitch.class]) {
        ((UISwitch *)view).onTintColor = primary;
        return;
    }
    if ([view isKindOfClass:UISlider.class]) {
        ((UISlider *)view).minimumTrackTintColor = primary;
        return;
    }
    for (UIView *sub in view.subviews) {
        LCATSyncVisibleControlTints(sub, primary);
    }
}

- (void)syncThemeControlsAndAppearance {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATThemePreset *p = [s activePreset];
    UIColor *primary = [s resolvedPrimaryColor];
    UIUserInterfaceStyle targetStyle = UIUserInterfaceStyleUnspecified;

    if (self.overrideUserInterfaceStyle != targetStyle) {
        self.overrideUserInterfaceStyle = targetStyle;
    }
    if (self.navigationController) {
        if (self.navigationController.overrideUserInterfaceStyle != targetStyle) {
            self.navigationController.overrideUserInterfaceStyle = targetStyle;
        }
        if (self.navigationController.navigationBar.overrideUserInterfaceStyle != targetStyle) {
            self.navigationController.navigationBar.overrideUserInterfaceStyle = targetStyle;
        }
        self.navigationController.navigationBar.tintColor = primary; // 导航栏跟主题主色
    }
    self.view.tintColor = primary;
    for (UITableViewCell *cell in self.tableView.visibleCells) {
        LCATSyncVisibleControlTints(cell, primary);
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"主题美化";
    NSUserDefaults *ud0 = NSUserDefaults.standardUserDefaults;
    BOOL themeEnabled = ([ud0 objectForKey:@"LCUltimateBuiltInAnimeThemeEnabled"] == nil) ||
                        [ud0 boolForKey:@"LCUltimateBuiltInAnimeThemeEnabled"];
    if ([ud0 boolForKey:@"LCUltimateBuiltInHostManaged"] && themeEnabled) {
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"切回原版"
                                                                                 style:UIBarButtonItemStylePlain
                                                                                target:self
                                                                                action:@selector(switchToVanillaHostUI)];
    }
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(dismissSelf)];

    self.previewHeader = [[LCATLivePreviewHeader alloc] initWithFrame:CGRectMake(0, 0, MAX(320.0, self.view.bounds.size.width), 114.0)];
    self.previewHeader.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.tableView.tableHeaderView = self.previewHeader;
    [self syncThemeControlsAndAppearance];

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(onSettingsChanged) name:LCATSettingsDidChangeNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self syncThemeControlsAndAppearance];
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
    [self syncThemeControlsAndAppearance];
    [self.previewHeader refreshPreview];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection &&
        previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [[LCATSettingsStore shared] refreshAutoDayNightThemeIfNeeded];
        [self.tableView reloadData];
        [self.previewHeader refreshPreview];
    }
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)switchToVanillaHostUI {
    [self dismissViewControllerAnimated:YES completion:^{
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        [ud setBool:NO forKey:@"LCUltimateBuiltInAnimeThemeEnabled"];
        [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:[LCATSettingsStore shared]];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUltimateBuiltInThemeModeDidChange" object:nil];
    }];
}

#pragma mark - Table Structure

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"内置二次元主题";
        case 1: return @"自定义背景与视差（PNG/JPEG/HEIC/GIF/MP4）";
        case 2: return @"应用布局、图标与字体（四项按布局，其余全局）";
        case 3: return @"液态玻璃与界面样式";
        case 4: return @"性能优化、兼容性与维护";
        default: return nil;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch (section) {
        case 0: return @"自动识别日夜关闭时，选日间/夜间主题即立即应用。全局文字颜色作用于 APP 界面与各布局应用文字（应用文字颜色优先）；源/模块/设置页保持系统色。要乐奈装饰关闭时显示各主题的预设图案。";
        case 1: return @"铺满裁剪：居中铺满，忽略缩放/偏移。完整适应：整图居中。自由偏移：才应用上方缩放与偏移滑杆。低功耗/极简零动画时 GIF 与视频壁纸只显示静态帧。";
        case 2: return @"列数/图标大小/间距滑杆拖到 0 为自动（该布局默认值），1 列可直接选。横屏策略选独立后用横屏独立布局；圆角预设优先于圆角滑杆，动滑杆切回自定义、选系统拟合清全局圆角滑杆。密度标准档不改现有外观。本块只有每行应用数量/应用图标大小/应用卡片间距/文字大小四项按布局模式分别保存；其余全部为全局一份、不按布局分别保存（图标圆角/描边边框/柔和发光/卡片透明度/显示应用名称/应用文字颜色/全局字体/JIT 标记/选中游戏自动切换/排序方式/分类筛选栏/自动取色光效/轻点打开详情/横屏策略与独立布局/布局密度/圆角样式/自然阴影/高光/智能去白边/极简小圆点/复杂背景可读性），改一处所有布局生效。排序关系：隐藏应用沉底，置顶应用排在非置顶之前，其余再按所选排序方式（自定义/最近游玩/次数/名称）。封面与简介在卡片/横向封面/海报与详情页显示；桌面网格与极简模式只显示图标和名称。极简模式显示名称时出名称标签（文字大小/颜色生效）；极简无卡片，卡片透明度对它不生效。关显示名称时副标题/简介/元信息一并隐藏。";
        case 3: return @"液态玻璃总开关关闭时卡片与选中分类胶囊为非玻璃实底外观。底部状态小胶囊关闭时手柄连接也不强制显示。";
        default: return nil;
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: return [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"] ? 8 : 7;
            // (启用内置主题) / Auto day/night / Light / Dark / Primary / Text / Border / Rana
        case 1: return 11; // Portrait bg / Landscape bg / Blur / Brightness / Opacity / Scale / OffsetX / OffsetY / Crop / Parallax / Clear bg
        case 2: return 27; // 上 18 项 + 横屏策略/横屏独立布局/布局密度/圆角样式 + 自然阴影/高光/智能去白边/极简小圆点/复杂背景可读性
        case 3: return 9; // LiquidGlass / Native iOS26 Glass / Intensity / ButtonStyle / PopupStyle / GlobalBars / BeautifyOtherPages / AutoLandscapeConsole / StatusPill
        case 4: return 4;  // LowPower / UltraMinimal / GameController / ResetDefaults
        default: return 0;
    }
}

#pragma mark - Cell Builders

- (UITableViewCell *)switchCellTitle:(NSString *)title value:(BOOL)value tag:(NSInteger)tag action:(SEL)sel {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = title;
    cell.textLabel.font = [[LCATFontManager shared] fontOfSize:15.0 weight:UIFontWeightRegular];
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
    lbl.font = [[LCATFontManager shared] fontOfSize:14.0 weight:UIFontWeightRegular];
    [cell.contentView addSubview:lbl];

    UILabel *valLbl = [[UILabel alloc] initWithFrame:CGRectMake(cell.contentView.bounds.size.width - 96, 6, 80, 20)];
    valLbl.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    valLbl.text = valStr;
    valLbl.font = [[LCATFontManager shared] fontOfSize:13.0 weight:UIFontWeightMedium];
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
    if (indexPath.section == 2 && (indexPath.row == 1 || indexPath.row == 2 || indexPath.row == 3 || indexPath.row == 4 || indexPath.row == 7 || indexPath.row == 11)) return 64.0;
    if (indexPath.section == 3 && indexPath.row == 2) return 64.0;

    return UITableViewAutomaticDimension;
}

- (UITableViewCell *)valueCellTitle:(NSString *)title detail:(nullable NSString *)detail colorDot:(nullable UIColor *)dot {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.textLabel.text = title;
    cell.textLabel.font = [[LCATFontManager shared] fontOfSize:15.0 weight:UIFontWeightRegular];
    cell.detailTextLabel.font = [[LCATFontManager shared] fontOfSize:14.0 weight:UIFontWeightRegular];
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
        // 宿主内置模式保留「启用内置主题」入口：切回原版后也能在这里写回开启
        BOOL hostManaged = [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
        NSInteger r = hostManaged ? row - 1 : row;
        if (r == -1) {
            NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
            BOOL enabled = ([ud objectForKey:@"LCUltimateBuiltInAnimeThemeEnabled"] == nil) ||
                           [ud boolForKey:@"LCUltimateBuiltInAnimeThemeEnabled"];
            return [self switchCellTitle:@"启用内置主题" value:enabled tag:136 action:@selector(switchChanged:)];
        }
        if (r == 0) return [self switchCellTitle:@"自动识别日夜" value:s.autoDayNightThemeEnabled tag:135 action:@selector(switchChanged:)];
        if (r == 1) return [self valueCellTitle:@"日间主题" detail:s.lightPreset.displayName colorDot:nil];
        if (r == 2) return [self valueCellTitle:@"夜间主题" detail:s.darkPreset.displayName colorDot:nil];
        if (r == 3) return [self valueCellTitle:@"全局主题主色" detail:s.customPrimaryColorHex ?: @"跟随预设" colorDot:[s resolvedPrimaryColor]];
        if (r == 4) return [self valueCellTitle:@"全局文字颜色" detail:s.customTextColorHex ?: @"跟随预设" colorDot:[s resolvedTextColor]];
        if (r == 5) return [self valueCellTitle:@"卡片边框颜色" detail:s.customCardBorderColorHex ?: @"跟随预设" colorDot:[s resolvedCardBorderColor]];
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
        c.textLabel.font = [[LCATFontManager shared] fontOfSize:15.0 weight:UIFontWeightRegular];
        c.textLabel.textColor = UIColor.systemRedColor;
        return c;
    }
    if (sec == 2) {
        BOOL hostManaged = [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
        if (row == 0) return [self valueCellTitle:(hostManaged ? @"应用展示布局模式（8 种）" : @"应用展示布局模式（9 种）") detail:[LCATSettingsStore nameForLayoutMode:s.layoutMode] colorDot:nil];
        if (row == 1) return [self sliderCellTitle:@"每行应用数量（0 为自动）" valueString:s.columnsPerRow <= 0 ? @"自动" : [NSString stringWithFormat:@"%ld 列", (long)s.columnsPerRow] value:(float)s.columnsPerRow min:0 max:6 tag:210];
        if (row == 2) return [self sliderCellTitle:@"应用图标大小（0 为自动）" valueString:s.iconSize < 0.5 ? @"自动" : [NSString stringWithFormat:@"%d pt", (int)lround(s.iconSize)] value:(float)s.iconSize min:0 max:96 tag:211];
        if (row == 3) return [self sliderCellTitle:@"应用卡片间距（0 为自动）" valueString:s.itemSpacing < 0.5 ? @"自动" : [NSString stringWithFormat:@"%d pt", (int)lround(s.itemSpacing)] value:(float)s.itemSpacing min:0 max:28 tag:212];
        if (row == 4) return [self sliderCellTitle:@"图标圆角（0 为 iOS 自动）" valueString:s.iconCornerRadius < 0.5 ? @"自动" : [NSString stringWithFormat:@"%d pt", (int)lround(s.iconCornerRadius)] value:(float)s.iconCornerRadius min:0 max:44 tag:213];
        if (row == 5) return [self switchCellTitle:@"图标描边边框" value:s.iconBorderEnabled tag:102 action:@selector(switchChanged:)];
        if (row == 6) return [self switchCellTitle:@"图标柔和发光效果" value:s.iconGlowEnabled tag:103 action:@selector(switchChanged:)];
        if (row == 7) return [self sliderCellTitle:@"游戏卡片透明度" valueString:[NSString stringWithFormat:@"%d%%", (int)lround(s.cardOpacity * 100)] value:(float)s.cardOpacity min:0.12f max:1.0f tag:214];
        if (row == 8) return [self switchCellTitle:@"显示应用名称" value:s.showAppNames tag:104 action:@selector(switchChanged:)];
        if (row == 9) return [self valueCellTitle:@"文字颜色（全局）" detail:s.appTextColorHex ?: @"跟随主题" colorDot:[s resolvedAppTextColorForMode:s.layoutMode fallback:[s resolvedTextColor]]];
        if (row == 10) return [self valueCellTitle:@"全局字体（支持导入 TTF/OTF）" detail:s.fontStyleKey colorDot:nil];
        if (row == 11) return [self sliderCellTitle:@"文字大小（当前布局）" valueString:[NSString stringWithFormat:@"%.1f pt", s.fontSize] value:(float)s.fontSize min:10 max:20 tag:215];
        if (row == 12) return [self switchCellTitle:@"显示 JIT 状态标记（全局）" value:s.showJITBadge tag:105 action:@selector(switchChanged:)];
        if (row == 13) return [self switchCellTitle:@"选中游戏自动切换背景与主题色" value:s.autoSwitchThemePerGame tag:106 action:@selector(switchChanged:)];
        if (row == 14) return [self valueCellTitle:@"应用排序方式" detail:[LCATSettingsStore nameForSortMode:s.sortMode] colorDot:nil];
        if (row == 15) return [self switchCellTitle:@"显示游戏分类筛选栏" value:s.showCategoryBar tag:129 action:@selector(switchChanged:)];
        if (row == 16) return [self switchCellTitle:@"智能图标/封面自动取色光效" value:s.autoGameAccentColor tag:130 action:@selector(switchChanged:)];
        if (row == 17) return [self switchCellTitle:@"轻点游戏先打开详情页" value:s.openDetailOnTap tag:131 action:@selector(switchChanged:)];
        if (row == 18) return [self valueCellTitle:@"横屏布局策略" detail:[LCATSettingsStore nameForLandscapePolicy:s.landscapePolicy] colorDot:nil];
        if (row == 19) return [self valueCellTitle:@"横屏独立布局" detail:[LCATSettingsStore nameForLayoutMode:s.landscapeLayoutMode] colorDot:nil];
        if (row == 20) return [self valueCellTitle:@"布局密度" detail:[LCATSettingsStore nameForLayoutDensity:s.layoutDensity] colorDot:nil];
        if (row == 21) return [self valueCellTitle:@"图标圆角样式" detail:[LCATSettingsStore nameForCornerStyle:s.iconCornerStyle] colorDot:nil];
        if (row == 22) return [self switchCellTitle:@"图标自然阴影" value:s.iconNaturalShadowEnabled tag:140 action:@selector(switchChanged:)];
        if (row == 23) return [self switchCellTitle:@"图标高光" value:s.iconHighlightEnabled tag:141 action:@selector(switchChanged:)];
        if (row == 24) return [self switchCellTitle:@"智能去白边" value:s.smartIconNormalizeEnabled tag:142 action:@selector(switchChanged:)];
        if (row == 25) return [self switchCellTitle:@"极简小圆点标记" value:s.minimalDotBadgeEnabled tag:143 action:@selector(switchChanged:)];
        return [self switchCellTitle:@"复杂背景可读性" value:s.complexBgReadabilityEnabled tag:144 action:@selector(switchChanged:)];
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
            NSArray *st = @[@"液态玻璃胶囊", @"二次元光效描边", @"柔和粉彩", @"极简无框"];
            return [self valueCellTitle:@"按钮样式" detail:st[(NSUInteger)MIN(3, MAX(0, s.buttonStyle))] colorDot:nil];
        }
        if (row == 4) {
            NSArray *st = @[@"液态玻璃弹窗", @"深色磨砂", @"浅色清透", @"二次元星框"];
            return [self valueCellTitle:@"弹窗样式" detail:st[(NSUInteger)MIN(3, MAX(0, s.popupStyle))] colorDot:nil];
        }
        if (row == 5) return [self switchCellTitle:@"全局导航栏与底部标签栏透明美化" value:s.applyGlobalBarTheming tag:109 action:@selector(switchChanged:)];
        if (row == 6) return [self switchCellTitle:@"美化其他页面（源 / 模块 / 设置）" value:s.beautifyOtherPages tag:128 action:@selector(switchChanged:)];
        if (row == 7) return [self switchCellTitle:@"横屏自动切换游戏主机模式" value:s.autoLandscapeConsoleMode tag:110 action:@selector(switchChanged:)];
        return [self switchCellTitle:@"显示底部状态小胶囊（存储 / 证书）" value:s.showStatusPill tag:132 action:@selector(switchChanged:)];
    }
    // sec == 4
    if (row == 0) return [self switchCellTitle:@"低功耗模式（停用视差/动态壁纸）" value:s.lowPowerMode tag:126 action:@selector(switchChanged:)];
    if (row == 1) return [self switchCellTitle:@"极简零动画模式（关闭全部动态效果）" value:s.ultraMinimalMode tag:127 action:@selector(switchChanged:)];
    if (row == 2) return [self switchCellTitle:@"启用蓝牙手柄操控启动器 (GameController)" value:s.gameControllerEnabled tag:134 action:@selector(switchChanged:)];
    UITableViewCell *reset = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    reset.textLabel.text = @"恢复主题与布局默认";
    reset.textLabel.font = [[LCATFontManager shared] fontOfSize:15.0 weight:UIFontWeightRegular];
    reset.textLabel.textColor = UIColor.systemRedColor;
    reset.textLabel.textAlignment = NSTextAlignmentCenter;
    return reset;
}

#pragma mark - Control Handlers

- (void)switchChanged:(UISwitch *)sw {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    BOOL on = sw.on;
    if (sw.tag == 136) {
        // 启用内置主题：写回开启并广播，宿主立即恢复主题界面
        [NSUserDefaults.standardUserDefaults setBool:on forKey:@"LCUltimateBuiltInAnimeThemeEnabled"];
        [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:s];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUltimateBuiltInThemeModeDidChange" object:nil];
        self.navigationItem.leftBarButtonItem = on
            ? [[UIBarButtonItem alloc] initWithTitle:@"切回原版" style:UIBarButtonItemStylePlain target:self action:@selector(switchToVanillaHostUI)]
            : nil;
        [self.tableView reloadData];
        return;
    }
    if (sw.tag == 135) {
        [s applyAutoDayNightThemeEnabled:on];
        [self.tableView reloadData];
        [self.previewHeader refreshPreview];
        return;
    }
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
        case 126: s.lowPowerMode = on; break;
        case 127: s.ultraMinimalMode = on; break;
        case 128: s.beautifyOtherPages = on; break;
        case 129:
            s.showCategoryBar = on;
            if (!on) s.selectedCategoryKey = @"__all__"; // 关分类栏切回全部、不过滤
            break;
        case 130: s.autoGameAccentColor = on; break;
        case 131: s.openDetailOnTap = on; break;
        case 132: s.showStatusPill = on; break;
        case 134: s.gameControllerEnabled = on; break;
        // 140-144 与自动识别日夜(135)/启用内置主题(136)分开，不再撞 tag 被提前 return 吃掉。
        case 140: s.iconNaturalShadowEnabled = on; break;
        case 141: s.iconHighlightEnabled = on; break;
        case 142: s.smartIconNormalizeEnabled = on; break;
        case 143: s.minimalDotBadgeEnabled = on; break;
        case 144: s.complexBgReadabilityEnabled = on; break;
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
        case 210: {
            NSInteger cols = lround(v);
            if (cols < 0) cols = 0; // 0=自动，1 列可直接选
            if (cols > 6) cols = 6;
            s.columnsPerRow = cols;
            sl.value = (float)cols;
            fmt = cols <= 0 ? @"自动" : [NSString stringWithFormat:@"%ld 列", (long)cols];
            break;
        }
        case 211: {
            CGFloat sz = round(v);
            if (sz < 20.0) sz = 0.0;
            else sz = MAX(40.0, sz);
            s.iconSize = sz;
            sl.value = (float)sz;
            fmt = sz < 0.5 ? @"自动" : [NSString stringWithFormat:@"%d pt", (int)sz];
            break;
        }
        case 212: {
            CGFloat sp = round(v);
            if (sp < 2.0) sp = 0.0;
            else sp = MAX(4.0, sp);
            s.itemSpacing = sp;
            sl.value = (float)sp;
            fmt = sp < 0.5 ? @"自动" : [NSString stringWithFormat:@"%d pt", (int)sp];
            break;
        }
        case 213:
            s.iconCornerRadius = round(v);
            s.iconCornerStyle = (s.iconCornerRadius < 0.5) ? LCATCornerStyleSystemSquircle : LCATCornerStyleCustom;
            fmt = s.iconCornerRadius < 0.5 ? @"自动" : [NSString stringWithFormat:@"%d pt", (int)s.iconCornerRadius];
            break;
        case 214: s.cardOpacity = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        case 215: s.fontSize = round(v * 2.0) / 2.0; fmt = [NSString stringWithFormat:@"%.1f pt", s.fontSize]; break;
        case 220: s.glassIntensity = v; fmt = [NSString stringWithFormat:@"%d%%", (int)lround(v * 100)]; break;
        default: break;
    }
    UILabel *valLbl = [sl.superview viewWithTag:9999];
    if ([valLbl isKindOfClass:UILabel.class]) valLbl.text = fmt;
    [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:s];
    [self.previewHeader refreshPreview];
}

- (void)sliderFinished:(UISlider *)sl {
    [[LCATSettingsStore shared] saveAndNotify];
    if (sl.tag == 213) {
        [self.tableView reloadData];
    }
}

#pragma mark - Row Selection

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSInteger sec = indexPath.section, row = indexPath.row;

    if (sec == 0) {
        BOOL hostManaged = [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
        NSInteger r = hostManaged ? row - 1 : row;
        if (r == 1) [self showPresetPickerDark:NO];
        else if (r == 2) [self showPresetPickerDark:YES];
        else if (r == 3) [self pickColorForTarget:LCATColorTargetPrimary title:@"全局主题主色"];
        else if (r == 4) [self pickColorForTarget:LCATColorTargetText title:@"全局文字颜色"];
        else if (r == 5) [self pickColorForTarget:LCATColorTargetCardBorder title:@"卡片边框颜色"];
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
            // 选择器按数组顺序自上而下显示：正序清单，原版列表在最上、
            // 精选混合桌面在最下，与右下角菜单真机显示一致。
            NSArray<NSNumber *> *order = [LCATSettingsStore layoutModesInSettingsDisplayOrderHostManaged:hostManaged];
            NSMutableArray *names = [NSMutableArray array];
            for (NSNumber *mode in order) {
                [names addObject:[LCATSettingsStore nameForLayoutMode:(LCATLayoutMode)mode.integerValue]];
            }
            [self showOptionsTitle:@"选择应用展示布局" items:names handler:^(NSInteger idx) {
                s.layoutMode = (LCATLayoutMode)order[(NSUInteger)idx].integerValue;
                [s saveAndNotify];
                [self.tableView reloadData];
            }];
        } else if (row == 9) {
            [self pickColorForTarget:LCATColorTargetAppText title:@"文字颜色（全局）"];
        } else if (row == 10) {
            [self showFontPicker];
        } else if (row == 14) {
            NSMutableArray *modes = [NSMutableArray array];
            for (NSInteger i = 0; i <= 3; i++) [modes addObject:[LCATSettingsStore nameForSortMode:(LCATSortMode)i]];
            [self showOptionsTitle:@"选择应用排序方式" items:modes handler:^(NSInteger idx) {
                s.sortMode = (LCATSortMode)idx;
                [s saveAndNotify];
                [self.tableView reloadData];
            }];
        } else if (row == 18) {
            NSMutableArray *items = [NSMutableArray array];
            for (NSInteger i = 0; i <= 2; i++) [items addObject:[LCATSettingsStore nameForLandscapePolicy:(LCATLandscapePolicy)i]];
            [self showOptionsTitle:@"横屏布局策略" items:items handler:^(NSInteger idx) {
                s.landscapePolicy = (LCATLandscapePolicy)idx;
                // 选跟随/独立时清掉旧的横屏主机开关，避免它继续盖过策略。
                if (s.landscapePolicy != LCATLandscapePolicyConsole) s.autoLandscapeConsoleMode = NO;
                [s saveAndNotify];
                [self.tableView reloadData];
            }];
        } else if (row == 19) {
            BOOL hostManaged = [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
            // 与主布局共用正序清单：原版列表在最上、精选混合桌面在最下。
            NSArray<NSNumber *> *order = [LCATSettingsStore layoutModesInSettingsDisplayOrderHostManaged:hostManaged];
            NSMutableArray *names = [NSMutableArray array];
            for (NSNumber *mode in order) {
                [names addObject:[LCATSettingsStore nameForLayoutMode:(LCATLayoutMode)mode.integerValue]];
            }
            [self showOptionsTitle:@"横屏独立布局（选中即启用独立策略）" items:names handler:^(NSInteger idx) {
                s.landscapeLayoutMode = (LCATLayoutMode)order[(NSUInteger)idx].integerValue;
                s.landscapePolicy = LCATLandscapePolicyIndependent;
                s.autoLandscapeConsoleMode = NO;
                [s saveAndNotify];
                [self.tableView reloadData];
            }];
        } else if (row == 20) {
            NSMutableArray *items = [NSMutableArray array];
            for (NSInteger i = 0; i <= 2; i++) [items addObject:[LCATSettingsStore nameForLayoutDensity:(LCATLayoutDensity)i]];
            [self showOptionsTitle:@"布局密度" items:items handler:^(NSInteger idx) {
                s.layoutDensity = (LCATLayoutDensity)idx;
                [s saveAndNotify];
                [self.tableView reloadData];
            }];
        } else if (row == 21) {
            NSMutableArray *items = [NSMutableArray array];
            for (NSInteger i = 0; i <= 5; i++) [items addObject:[LCATSettingsStore nameForCornerStyle:(LCATCornerStyle)i]];
            [self showOptionsTitle:@"图标圆角样式" items:items handler:^(NSInteger idx) {
                s.iconCornerStyle = (LCATCornerStyle)idx;
                if (s.iconCornerStyle == LCATCornerStyleSystemSquircle) {
                    s.iconCornerRadius = 0; // 系统拟合清全局圆角滑杆
                } else if (s.iconCornerStyle == LCATCornerStyleCustom && s.iconCornerRadius < 0.5) {
                    s.iconCornerRadius = round([s currentLayoutConfig].effectiveIconSize * 0.2237);
                }
                [s saveAndNotify];
                [self.tableView reloadData];
            }];
        }
    } else if (sec == 3) {
        if (row == 3) [self showOptionsTitle:@"按钮样式" items:@[@"液态玻璃胶囊", @"二次元光效描边", @"柔和粉彩", @"极简无框"] handler:^(NSInteger idx) {
            s.buttonStyle = (LCATButtonStyle)idx; [s saveAndNotify]; [self.tableView reloadData];
        }];
        else if (row == 4) [self showOptionsTitle:@"弹窗样式" items:@[@"液态玻璃弹窗", @"深色磨砂", @"浅色清透", @"二次元星框"] handler:^(NSInteger idx) {
            s.popupStyle = (LCATPopupStyle)idx; [s saveAndNotify]; [self.tableView reloadData];
        }];
    } else if (sec == 4) {
        if (row == 3) [self confirmResetAllDefaults];
    }
}

#pragma mark - Pickers & Action Sheets

- (void)showOptionsTitle:(NSString *)title items:(NSArray<NSString *> *)items handler:(void (^)(NSInteger idx))handler {
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:title message:nil preferredStyle:LCATGlassAlertStyleActionSheet];
    for (NSUInteger i = 0; i < items.count; i++) {
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:items[i] style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) { handler((NSInteger)i); }]];
    }
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showPresetPickerDark:(BOOL)dark {
    // 日间只显示浅色 5 套，夜间只显示深色 4 套。
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSMutableArray<LCATThemePreset *> *filtered = [NSMutableArray array];
    for (LCATThemePreset *p in [LCATThemePreset allPresets]) {
        if (p.isDark == dark) [filtered addObject:p];
    }
    __weak typeof(self) weakSelf = self;
    [self presentPresetPickerTitle:dark ? @"夜间主题（深色 4 套）" : @"日间主题（浅色 5 套）"
                           presets:filtered
                  selectedPresetId:dark ? s.darkPreset.presetId : s.lightPreset.presetId
                        footerText:!s.autoDayNightThemeEnabled
                            ? @"自动识别日夜已关闭：选中即立即应用为当前主题"
                            : (dark ? @"只显示深色主题，18:00–06:00 自动生效"
                                    : @"只显示浅色主题，06:00–18:00 自动生效")
                           handler:^(LCATThemePreset *p) {
        [[LCATSettingsStore shared] applyDayNightPresetWithId:p.presetId darkSlot:dark];
        [weakSelf.tableView reloadData];
        [weakSelf.previewHeader refreshPreview];
    }];
}

- (void)presentPresetPickerTitle:(NSString *)title
                         presets:(NSArray<LCATThemePreset *> *)presets
                selectedPresetId:(NSString *)selectedPresetId
                      footerText:(NSString *)footerText
                         handler:(void (^)(LCATThemePreset *preset))handler {
    LCATPresetPickerViewController *picker = [LCATPresetPickerViewController new];
    picker.title = title;
    picker.presets = presets;
    picker.selectedPresetId = selectedPresetId;
    picker.footerText = footerText;
    picker.onSelect = handler;
    if (self.navigationController) {
        [self.navigationController pushViewController:picker animated:YES];
    } else {
        picker.navigationItem.leftBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                          target:picker
                                                          action:@selector(dismissSelf)];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
        [self presentViewController:nav animated:YES completion:nil];
    }
}

- (void)pickColorForTarget:(LCATColorTarget)target title:(NSString *)title {
    self.pendingColorTarget = target;
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:title message:nil preferredStyle:LCATGlassAlertStyleActionSheet];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"打开系统调色板" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        UIColorPickerViewController *cp = [UIColorPickerViewController new];
        cp.delegate = self;
        cp.supportsAlpha = NO;
        if (target == LCATColorTargetPrimary) cp.selectedColor = [s resolvedPrimaryColor];
        else if (target == LCATColorTargetText) cp.selectedColor = [s resolvedTextColor];
        else if (target == LCATColorTargetAppText) cp.selectedColor = [s resolvedAppTextColorForMode:s.layoutMode fallback:[s resolvedTextColor]];
        else cp.selectedColor = [s resolvedCardBorderColor];
        [self presentViewController:cp animated:YES completion:nil];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"恢复跟随当前主题预设" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
        if (target == LCATColorTargetPrimary) s.customPrimaryColorHex = nil;
        else if (target == LCATColorTargetText) s.customTextColorHex = nil;
        else if (target == LCATColorTargetAppText) s.appTextColorHex = nil;
        else s.customCardBorderColorHex = nil;
        [s saveAndNotify];
        [self.tableView reloadData];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)colorPickerViewControllerDidSelectColor:(UIColorPickerViewController *)viewController {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSString *hex = [LCATSettingsStore hexFromColor:viewController.selectedColor];
    if (self.pendingColorTarget == LCATColorTargetPrimary) s.customPrimaryColorHex = hex;
    else if (self.pendingColorTarget == LCATColorTargetText) s.customTextColorHex = hex;
    else if (self.pendingColorTarget == LCATColorTargetAppText) s.appTextColorHex = hex;
    else s.customCardBorderColorHex = hex;
    [s saveAndNotify];
    [self.tableView reloadData];
}

- (void)showFontPicker {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"全局字体设置" message:nil preferredStyle:LCATGlassAlertStyleActionSheet];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"系统默认字体" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        s.fontStyleKey = @"system"; [s saveAndNotify]; [self.tableView reloadData];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"柔和圆体 (Rounded)" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        s.fontStyleKey = @"rounded"; [s saveAndNotify]; [self.tableView reloadData];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"日系衬线 (Serif)" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        s.fontStyleKey = @"serif"; [s saveAndNotify]; [self.tableView reloadData];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从文件导入 .ttf / .otf 字体" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        [self openFilePickerForTarget:LCATPickerTargetCustomFont types:@[UTTypeFont, UTTypeData]];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)showMediaSourceSheetForTarget:(LCATPickerTarget)target allowVideo:(BOOL)allowVideo {
    self.pendingPickerTarget = target;
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"选择素材来源" message:allowVideo ? @"支持 PNG / JPEG / HEIC / GIF / MP4" : @"推荐使用透明背景 PNG 立绘" preferredStyle:LCATGlassAlertStyleActionSheet];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从相册选择" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
        cfg.selectionLimit = 1;
        cfg.filter = allowVideo
            ? [PHPickerFilter anyFilterMatchingSubfilters:@[[PHPickerFilter imagesFilter], [PHPickerFilter videosFilter]]]
            : [PHPickerFilter imagesFilter];
        PHPickerViewController *p = [[PHPickerViewController alloc] initWithConfiguration:cfg];
        p.delegate = self;
        [self presentViewController:p animated:YES completion:nil];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从「文件」导入" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        NSArray<UTType *> *types = allowVideo ? @[UTTypeImage, UTTypeGIF, UTTypeMovie, UTTypeMPEG4Movie] : @[UTTypePNG, UTTypeImage];
        [self openFilePickerForTarget:target types:types];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)openFilePickerForTarget:(LCATPickerTarget)target types:(NSArray<UTType *> *)types {
    self.pendingPickerTarget = target;
    UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    doc.delegate = self;
    [self presentViewController:doc animated:YES completion:nil];
}

#pragma mark - PHPicker & UIDocumentPicker Callbacks

- (void)importFileFromURL:(NSURL *)url target:(LCATPickerTarget)target {
    if (!url) return;
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSString *ext = url.pathExtension.lowercaseString;
    NSFileManager *fm = NSFileManager.defaultManager;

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
    }
}

- (void)presentCropperForImage:(nullable UIImage *)img target:(LCATPickerTarget)target {
    if (!img) return;
    LCATCropAspectPreset preset = LCATCropAspectPresetOriginal;
    CGFloat maxPx = 2400.0;
    NSString *title = @"裁剪背景图片";
    if (target == LCATPickerTargetPortraitBg) {
        preset = LCATCropAspectPresetPortraitScreen;
        title = @"裁剪竖屏背景";
    } else if (target == LCATPickerTargetLandscapeBg) {
        preset = LCATCropAspectPresetLandscapeScreen;
        title = @"裁剪横屏背景";
    }
    LCATImageCropViewController *crop = [[LCATImageCropViewController alloc] initWithImage:img
                                                                                       title:title
                                                                                defaultRatio:preset
                                                                             maxOutputPixels:maxPx];
    __weak typeof(self) weakSelf = self;
    crop.onCropComplete = ^(UIImage *croppedImage) {
        NSData *data = UIImageJPEGRepresentation(croppedImage, 0.90);
        NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"lcat_crop_%lld.jpg", (long long)NSDate.date.timeIntervalSince1970]];
        if (data && [data writeToFile:tmp atomically:YES]) {
            [weakSelf importFileFromURL:[NSURL fileURLWithPath:tmp] target:target];
            [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
        }
    };
    void (^presentBlock)(void) = ^{
        [weakSelf presentViewController:crop animated:YES completion:nil];
    };
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:YES completion:presentBlock];
    } else {
        presentBlock();
    }
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    NSItemProvider *prov = results.firstObject.itemProvider;
    if (!prov) {
        [picker dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    LCATPickerTarget target = self.pendingPickerTarget;
    __weak typeof(self) weakSelf = self;
    // 相册静态图要进裁剪器：先加载、关相册完成后再弹裁剪，
    // 之前先关相册再异步弹裁剪会被正在消失的相册吞掉（不生效）。
    if ((target == LCATPickerTargetPortraitBg || target == LCATPickerTargetLandscapeBg) &&
        ![prov hasItemConformingToTypeIdentifier:UTTypeMovie.identifier] &&
        ![prov hasItemConformingToTypeIdentifier:UTTypeGIF.identifier]) {
        [prov loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier completionHandler:^(NSURL *url, NSError *err) {
            // 临时 URL 只保证回调期间有效：回调内读成 NSData 物化，
            // 再解码，避免文件被回收后裁剪白图（HEIC 懒解码尤甚）。
            NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
            UIImage *img = data ? [UIImage imageWithData:data] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                [picker dismissViewControllerAnimated:YES completion:^{
                    if (img) [weakSelf presentCropperForImage:img target:target];
                    else [weakSelf showAlertTitle:@"读取失败" message:@"相册图片读取失败，请换一张或从「文件」导入。"];
                }];
            });
        }];
        return;
    }
    [picker dismissViewControllerAnimated:YES completion:nil];

    if ((target == LCATPickerTargetPortraitBg || target == LCATPickerTargetLandscapeBg) &&
        [prov hasItemConformingToTypeIdentifier:UTTypeMovie.identifier]) {
        [prov loadFileRepresentationForTypeIdentifier:UTTypeMovie.identifier completionHandler:^(NSURL *url, NSError *err) {
            if (!url) return;
            NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"lcat_vid_%lld.mp4", (long long)NSDate.date.timeIntervalSince1970]];
            [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
            if ([NSFileManager.defaultManager copyItemAtURL:url toURL:[NSURL fileURLWithPath:tmp] error:nil]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf importFileFromURL:[NSURL fileURLWithPath:tmp] target:target];
                    [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
                });
            }
        }];
        return;
    }

    if ([prov hasItemConformingToTypeIdentifier:UTTypeGIF.identifier]) {
        [prov loadFileRepresentationForTypeIdentifier:UTTypeGIF.identifier completionHandler:^(NSURL *url, NSError *err) {
            if (!url) return;
            NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"lcat_gif_%lld.gif", (long long)NSDate.date.timeIntervalSince1970]];
            [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
            if ([NSFileManager.defaultManager copyItemAtURL:url toURL:[NSURL fileURLWithPath:tmp] error:nil]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf importFileFromURL:[NSURL fileURLWithPath:tmp] target:target];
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
            // 相册选静态背景图与文件导入一致，先走裁剪器。
            if (target == LCATPickerTargetPortraitBg || target == LCATPickerTargetLandscapeBg) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf presentCropperForImage:img target:target];
                });
                return;
            }
            NSData *data = UIImageJPEGRepresentation(img, 0.90);
            NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"lcat_img_%lld.jpg", (long long)NSDate.date.timeIntervalSince1970]];
            if (data && [data writeToFile:tmp atomically:YES]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [weakSelf importFileFromURL:[NSURL fileURLWithPath:tmp] target:target];
                    [NSFileManager.defaultManager removeItemAtPath:tmp error:nil];
                });
            }
        }];
    } else {
        [picker dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    LCATPickerTarget target = self.pendingPickerTarget;
    NSString *ext = url.pathExtension.lowercaseString ?: @"";
    BOOL isCropStaticImage = (target == LCATPickerTargetPortraitBg ||
                              target == LCATPickerTargetLandscapeBg) &&
                             [@[@"png", @"jpg", @"jpeg", @"heic", @"webp", @"bmp"] containsObject:ext];
    if (isCropStaticImage) {
        UIImage *img = [UIImage imageWithContentsOfFile:url.path];
        if (img) {
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf presentCropperForImage:img target:target];
            });
            return;
        }
    }
    [self importFileFromURL:url target:target];
}

#pragma mark - Reset



- (void)confirmResetAllDefaults {
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"恢复主题与布局默认？"
                                                                message:@"将重置所有主题与布局设置回默认要乐奈·抹茶风格。\n只影响主题美化，不影响微珠、多任务、源与更新设置，也不会影响任何游戏存档或应用。"
                                                         preferredStyle:LCATGlassAlertStyleAlert];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"确认重置" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
        [[LCATSettingsStore shared] resetToDefaults];
        [self.tableView reloadData];
        [self.previewHeader refreshPreview];
    }]];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

- (void)showAlertTitle:(NSString *)title message:(NSString *)msg {
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:title message:msg preferredStyle:LCATGlassAlertStyleAlert];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

@end
