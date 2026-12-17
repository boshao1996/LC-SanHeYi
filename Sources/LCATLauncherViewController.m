#import "LCATLauncherViewController.h"
#import "LCATGlassAlert.h"
#import "LCATCommon.h"
#import "LCATHostBridge.h"
#import "LCATThemeModel.h"
#import "LCATGlassAndDecor.h"
#import "LCATBackgroundEngine.h"
#import "LCATAppCells.h"
#import "LCATGridMetrics.h"
#import "LCATIconView.h"
#import "LCATGameDetailEditor.h"
#import "LCATGameDetailSheet.h"
#import "LCATGameControllerNavigator.h"
#import "LCATSettingsViewController.h"
#import "LCATSpringBoardUI.h"
#import "LCATEmbeddedAssets.h"
#import "LCATImageCropViewController.h"
#import "LCOrbit/LCOrbitHostSettings.h"
#import <LocalAuthentication/LocalAuthentication.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <QuartzCore/QuartzCore.h>

@interface LCATPassThroughView : UIView
// 启动器根视图挂载进窗口的回调：UIViewController 没有
// viewWillMoveToWindow:，挂载时机只能从根视图的
// willMoveToWindow: 拿（第一帧上屏前）。
@property (nonatomic, copy) void (^onWillMoveToWindow)(UIWindow *newWindow);
@end
@implementation LCATPassThroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}
- (void)willMoveToWindow:(UIWindow *)newWindow {
    [super willMoveToWindow:newWindow];
    if (self.onWillMoveToWindow) self.onWillMoveToWindow(newWindow);
}
@end

static BOOL LCATIsBuiltInHostManagedMode(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
}

// 布局菜单与右下角布局按钮共用同一套图标：按钮图标随当前选中的
// 布局走（菜单里选中项的图标），只换成白色显示在蓝色圆按钮上。
static NSString *LCATLayoutIconName(LCATLayoutMode mode) {
    switch (mode) {
        case LCATLayoutModeNativeList: return @"list.bullet";
        case LCATLayoutModeDesktopGrid: return @"square.grid.3x3.fill";
        case LCATLayoutModeAnimeCard: return @"rectangle.grid.2x2.fill";
        case LCATLayoutModeHorizontalCover: return @"rectangle.split.3x1.fill";
        case LCATLayoutModeLargePoster: return @"photo.fill";
        case LCATLayoutModeMinimalIcon: return @"circle.grid.3x3.fill";
        case LCATLayoutModeBannerTiles: return @"rectangle.grid.1x2.fill";
        case LCATLayoutModeCollectionFolders: return @"folder.fill";
        case LCATLayoutModeFeaturedGrid: return @"star.square.on.square.fill";
    }
    return @"square.grid.3x3.fill";
}

// 布局图标预渲染成白色位图并缓存：切换时只是换一张现成图片的指针，
// 不在点选当帧做符号生成/染色/解码，避免图标晚于圆按钮上屏。
static UIImage *LCATLayoutButtonIconImage(LCATLayoutMode mode) {
    static NSMutableDictionary<NSNumber *, UIImage *> *cache = nil;
    if (!cache) cache = [NSMutableDictionary dictionary];
    UIImage *cached = cache[@(mode)];
    if (cached) return cached;
    UIImage *symbol = [[UIImage systemImageNamed:LCATLayoutIconName(mode)]
        imageWithTintColor:UIColor.whiteColor
             renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (!symbol) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(24.0, 24.0) format:format];
    UIImage *rendered = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGSize s = symbol.size;
        CGFloat scale = MIN(24.0 / MAX(s.width, 1.0), 24.0 / MAX(s.height, 1.0));
        CGSize fitted = CGSizeMake(s.width * scale, s.height * scale);
        [symbol drawInRect:CGRectMake((24.0 - fitted.width) * 0.5,
                                      (24.0 - fitted.height) * 0.5,
                                      fitted.width, fitted.height)];
    }];
    if (rendered) cache[@(mode)] = rendered;
    return rendered;
}

// 立即同步布局按钮图标。真机两轮确认：图标只要还在菜单按钮子树里
// （按钮自带 imageView、或挂进按钮的独立子层），菜单呈现/关闭时系统
// 接管按钮内容做快照/形变，图标就被吞掉，切完布局蓝圆空几秒才回来。
// 所以图标彻底移出按钮：做按钮的同级覆盖层压在圆按钮正上方，系统
// 动画/隐藏按钮子树都碰不到它，点开、点选、关闭全程都在。此函数
// 只换覆盖层图片与无障碍文案，绝不改按钮图片/颜色/菜单，避免在
// 菜单关闭动画中途再触发按钮内容重建。覆盖层显隐由调用方按
// 原生列表模式管理，这里不强制显示。
static void LCATUpdateLayoutButtonIcon(UIImageView *iconView, UIButton *button, LCATLayoutMode mode) {
    if (!iconView) return;
    // 图标染色随按钮样式：液态玻璃/柔和粉彩白图标压实心底，
    // 二次元描边用主色、极简无框用界面文字色（模板图染色，
    // 仍是同级覆盖层，不进按钮子树）。
    LCATSettingsStore *store = [LCATSettingsStore shared];
    UIColor *iconTint = UIColor.whiteColor;
    if (store.buttonStyle == LCATButtonStyleAnimeRim) {
        iconTint = [store resolvedPrimaryColor];
    } else if (store.buttonStyle == LCATButtonStyleMinimal) {
        iconTint = [store resolvedAppInterfaceTextColor];
    }
    iconView.tintColor = iconTint;
    iconView.image = [LCATLayoutButtonIconImage(mode)
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    button.accessibilityLabel = [NSString stringWithFormat:@"布局，当前%@",
        [LCATSettingsStore nameForLayoutMode:mode]];
}

// APP 页左右下角圆按钮（主题在左、布局在右）：48 圆，底色/描边/
// 图标色随主题「按钮样式」四选一。液态玻璃（默认）为原样：实心
// 系统蓝（设了全局主题主色则跟随主色）、白图标、阴影。
static void LCATStyleCornerButton(UIButton *button) {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    UIColor *primary = [store resolvedPrimaryColor];
    [button setTitle:nil forState:UIControlStateNormal];
    button.layer.cornerRadius = 24.0;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOffset = CGSizeMake(0, 3);
    button.layer.shadowRadius = 6.0;
    switch (store.buttonStyle) {
        case LCATButtonStyleAnimeRim: {
            BOOL dark = [store activePreset].isDark;
            button.backgroundColor = dark ? [UIColor colorWithWhite:0.08 alpha:0.64]
                                          : [UIColor colorWithWhite:1.0 alpha:0.72];
            button.layer.borderWidth = 1.5;
            button.layer.borderColor = [primary colorWithAlphaComponent:0.85].CGColor;
            button.tintColor = primary;
            button.layer.shadowColor = primary.CGColor;
            button.layer.shadowOpacity = 0.30;
            break;
        }
        case LCATButtonStyleSoftPastel:
            button.backgroundColor = [primary colorWithAlphaComponent:0.55];
            button.layer.borderWidth = 0.5;
            button.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:0.55].CGColor;
            button.tintColor = UIColor.whiteColor;
            button.layer.shadowOpacity = 0.15;
            break;
        case LCATButtonStyleMinimal:
            button.backgroundColor = UIColor.clearColor;
            button.layer.borderWidth = 0;
            button.tintColor = [store resolvedAppInterfaceTextColor];
            button.layer.shadowOpacity = 0;
            break;
        default: // LCATButtonStyleLiquidPill
            button.backgroundColor = primary;
            button.layer.borderWidth = 0;
            button.tintColor = UIColor.whiteColor;
            button.layer.shadowOpacity = 0.25;
            break;
    }
}

static BOOL LCATIsNativeSearchField(UIView *view) {
    CGFloat h = view.bounds.size.height;
    if (h < 22.0 || h > 88.0) return NO;
    if ([view isKindOfClass:UISearchTextField.class]) return YES;
    if ([view isKindOfClass:UISearchBar.class]) return YES;
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"Container"] ||
        [name containsString:@"Background"] ||
        [name containsString:@"Dimming"] ||
        [name containsString:@"Backdrop"] ||
        [name containsString:@"Results"] ||
        [name containsString:@"Scope"] ||
        [name containsString:@"Transition"] ||
        [name containsString:@"Wrapper"]) {
        return NO;
    }
    return [name containsString:@"SearchField"] || [name containsString:@"SearchBar"];
}

static void LCATCollectNativeSearchViews(UIView *view, UIView *skip, NSMutableArray<UIView *> *outViews) {
    if (!view || view == skip) return;
    // Only walk the visible branch: other tabs/pages keep their own search
    // bars (源/模块/设置) untouched. A view we already hid stays hidden, so
    // skipping hidden branches here cannot resurrect it; if the host
    // un-hides it, the next pass collects and hides it again.
    if (view.hidden || view.alpha < 0.01) return;
    if (LCATIsNativeSearchField(view) && view.window) {
        // Hide the outermost search-specific container (e.g. the navigation
        // bar's search container), not just the field, so no empty pill or
        // background remnant is left behind. Never ascend into generic
        // chrome (navigation bar / toolbar / tab bar / stacks).
        UIView *target = view;
        while (target.superview && target.superview != skip) {
            UIView *parent = target.superview;
            NSString *parentName = NSStringFromClass(parent.class);
            if (![parentName containsString:@"Search"]) break;
            if ([parent isKindOfClass:UINavigationBar.class] ||
                [parent isKindOfClass:UIToolbar.class] ||
                [parent isKindOfClass:UITabBar.class]) break;
            target = parent;
        }
        if (![outViews containsObject:target]) [outViews addObject:target];
        return;
    }
    for (UIView *sub in view.subviews) LCATCollectNativeSearchViews(sub, skip, outViews);
}

@interface LCATLauncherViewController () <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UICollectionViewDragDelegate, UICollectionViewDropDelegate, UITextFieldDelegate, UIScrollViewDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) UIView *launcherPanel;
@property (nonatomic, strong) LCATBackgroundEngineView *backgroundEngine;

@property (nonatomic, strong) UILabel *appTitleLabel;
@property (nonatomic, strong) UIButton *layoutButton;
// 布局图标覆盖层：与 layoutButton 同级压在其正上方，不进按钮子树，
// 菜单呈现/关闭动画接管按钮时图标不受影响（见图标同步函数注释）。
@property (nonatomic, strong) UIImageView *layoutIconView;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UIButton *doneEditingButton;

@property (nonatomic, strong) LCATGlassView *searchGlassWrap;
@property (nonatomic, strong) UIImageView *searchIconView;
@property (nonatomic, strong) UITextField *searchField;

// Category Filter Strip
@property (nonatomic, strong) UIScrollView *categoryScrollView;
@property (nonatomic, strong) UIStackView *categoryStack;

// Status & Gamepad HUD Pill
@property (nonatomic, strong) LCATGlassView *statusPillGlass;
@property (nonatomic, strong) UILabel *statusPillLabel;
@property (nonatomic, strong) LCATGameControllerNavigator *gamepadNavigator;

@property (nonatomic, strong) UICollectionView *collectionView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) UILabel *footerLabel;

// Horizontal Console / Cover mode focused game action dock
@property (nonatomic, strong) LCATGlassView *consoleActionDock;
@property (nonatomic, strong) UILabel *consoleTitleLabel;
@property (nonatomic, strong) UILabel *consoleBioLabel;
@property (nonatomic, strong) UIButton *consoleLaunchBtn;
@property (nonatomic, strong) UIButton *consoleEditBtn;

// Floating return button visible only when user switches to Native List mode
@property (nonatomic, strong) LCATGlassView *returnPillGlass;
@property (nonatomic, strong) UIButton *returnButton;

// Data & Caches
@property (nonatomic, copy) NSArray<LCATAppEntry *> *entries;
@property (nonatomic, copy) NSArray<LCATAppEntry *> *filtered;
@property (nonatomic, strong) NSCache<NSString *, UIImage *> *customAssetCache;
@property (nonatomic, strong) NSMutableSet<NSString *> *pendingAssetLoads;
@property (nonatomic) NSInteger focusedIndex;
@property (nonatomic) BOOL hiddenUnlocked;
@property (nonatomic) BOOL jiggleEditMode;
// LC 原生搜索框隐藏状态：只在 APP 页（launcher 面板可见）生效，离开/
// 切原生列表时按保存值恢复，不影响源/模块/设置各自的搜索框。
@property (nonatomic, strong) NSMapTable<UINavigationItem *, NSDictionary *> *savedHostSearchControllers;
@property (nonatomic, strong) NSMapTable<UIView *, NSDictionary *> *hiddenHostSearchViews;
@property (nonatomic) BOOL hostSearchHiddenByLauncher;
@property (nonatomic) BOOL enforcingHostSearchHidden;
// iPad 常规宽度下宿主 SwiftUI .searchable 把搜索框装在导航栏右上，
// 且常在启动器挂载后才装回导航项；等下一次 sync/layout 才摘就会
// 先露一下再带动画收回。预提交观察者在每轮 runloop 上屏前检查，
// 同轮摘掉，不给它上屏的机会（iPhone 紧凑宽度搜索在抽屉/底部，
// 本就被面板盖住，所以只在 iPad 看得见闪现）。
// 双观察者：早观察者 order 0 先摘已装好的；SwiftUI 本轮更新常在
// order 0 之后才把搜索装回，晚观察者贴在 CoreAnimation 提交
// （order 2000000）之前再查一遍，赶在这一帧上屏前摘掉。只靠
// order 0 真机仍闪一帧，就是漏了同轮稍晚装回的那次。
@property (nonatomic) CFRunLoopObserverRef hostSearchPreCommitObserver;
@property (nonatomic) CFRunLoopObserverRef hostSearchLatePreCommitObserver;
@property (nonatomic) BOOL lastDarkModeIconEnabled;
@property (nonatomic) NSUInteger geometrySyncToken;
@property (nonatomic) CGFloat lastTopInset;
@property (nonatomic) CGFloat lastPadTitleOffset;
@property (nonatomic) UIEdgeInsets lastSafeInsets;
@property (nonatomic) LCATLayoutMode lastEffectiveLayout;
@property (nonatomic, copy, nullable) NSString *savedHostNavTitle;
@property (nonatomic, strong, nullable) NSNumber *savedHostPrefersLargeTitles;
@property (nonatomic, strong, nullable) UIView *folderModalBackdrop;
@property (nonatomic, strong) NSArray<NSDictionary *> *folderBuckets;

@property (nonatomic, strong, nullable) LCATAppEntry *pendingQuickIconEntry;
@property (nonatomic, strong, nullable) LCATAppEntry *pendingJITScriptEntry;
@property (nonatomic, strong) NSMutableArray<id> *notificationTokens;
// Saved native host navigation title (small "App"), hidden while the big
// centered APP title is shown so the two don't duplicate.
@property (nonatomic, weak, nullable) UINavigationItem *hostNavTitleItem;
@property (nonatomic) BOOL hostNavTitleHidden;
@property (nonatomic) BOOL themeSuspended;
@end

@implementation LCATLauncherViewController

- (void)loadView {
    LCATPassThroughView *rootView = [LCATPassThroughView new];
    __weak typeof(self) weakRootSelf = self;
    rootView.onWillMoveToWindow = ^(UIWindow *newWindow) {
        [weakRootSelf launcherViewWillMoveToWindow:newWindow];
    };
    self.view = rootView;
    self.view.backgroundColor = UIColor.clearColor;

    self.entries = @[];
    self.filtered = @[];
    self.focusedIndex = 0;
    self.lastEffectiveLayout = -1;
    self.lastDarkModeIconEnabled = [LCATHostBridge isDarkModeIconEnabled];
    self.customAssetCache = [NSCache new];
    self.customAssetCache.countLimit = 80;
    self.customAssetCache.totalCostLimit = 28 * 1024 * 1024;
    self.pendingAssetLoads = [NSMutableSet set];

    self.launcherPanel = [UIView new];
    self.launcherPanel.backgroundColor = UIColor.clearColor;
    self.launcherPanel.accessibilityViewIsModal = YES;
    [self.view addSubview:self.launcherPanel];

    self.backgroundEngine = [LCATBackgroundEngineView new];
    __weak typeof(self) weakBgSelf = self;
    self.backgroundEngine.onVisualLuminanceDidChange = ^{
        [weakBgSelf handleBackgroundVisualLuminanceChanged];
    };
    [self.launcherPanel addSubview:self.backgroundEngine];


    // 桌面页顶部标题：APP（浅色主题黑字、深色主题白字，横向居中，安全区顶部下 20，分类条上方）
    self.appTitleLabel = [UILabel new];
    self.appTitleLabel.text = @"APP";
    self.appTitleLabel.textColor = UIColor.whiteColor;
    self.appTitleLabel.font = [[LCATFontManager shared] fontOfSize:28 weight:UIFontWeightBold];
    self.appTitleLabel.textAlignment = NSTextAlignmentCenter;
    self.appTitleLabel.backgroundColor = UIColor.clearColor;
    self.appTitleLabel.userInteractionEnabled = NO;
    [self.launcherPanel addSubview:self.appTitleLabel];

    // 布局按钮移右下角：蓝色圆按钮样式，图标随当前选中布局（白色），
    // 点按仍弹出布局菜单（菜单与图标在 applyThemeAndSettings 里同步）。
    // 用 Custom 类型：不让系统按钮配置接管内容重建；图标是同级覆盖层，
    // 不进按钮子树，菜单动画吞不掉它。
    self.layoutButton = [UIButton buttonWithType:UIButtonTypeCustom];
    self.layoutButton.showsMenuAsPrimaryAction = YES;
    self.layoutIconView = [UIImageView new];
    self.layoutIconView.userInteractionEnabled = NO;
    self.layoutIconView.contentMode = UIViewContentModeScaleAspectFit;
    LCATUpdateLayoutButtonIcon(self.layoutIconView, self.layoutButton,
                               [LCATSettingsStore shared].layoutMode);

    // 主题按钮移左下角（原隐藏按钮的位置）：蓝色圆按钮样式，
    // 只保留原主题图标，点按直接进主题设置。
    self.settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.settingsButton setImage:[UIImage systemImageNamed:@"paintbrush.fill"] forState:UIControlStateNormal];
    self.settingsButton.accessibilityLabel = @"主题";
    [self.settingsButton addTarget:self action:@selector(openThemeSettings) forControlEvents:UIControlEventTouchUpInside];

    // 编辑模式「完成」按钮：顶部胶囊导航已去掉，改挂启动器面板右上角，
    // 仅编辑模式显示（布局见 viewDidLayoutSubviews）。
    self.doneEditingButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.doneEditingButton setTitle:@"完成" forState:UIControlStateNormal];
    self.doneEditingButton.titleLabel.font = [[LCATFontManager shared] fontOfSize:13.5 weight:UIFontWeightBold];
    self.doneEditingButton.layer.cornerRadius = 15.0;
    self.doneEditingButton.layer.cornerCurve = kCACornerCurveContinuous;
    self.doneEditingButton.hidden = YES;
    [self.doneEditingButton addTarget:self action:@selector(exitJiggleEditMode) forControlEvents:UIControlEventTouchUpInside];
    [self.launcherPanel addSubview:self.doneEditingButton];

    // Search Bar wrapped in clean capsule
    self.searchGlassWrap = [[LCATGlassView alloc] initWithCornerRadius:12.0];
    self.searchGlassWrap.borderless = YES;
    [self.launcherPanel addSubview:self.searchGlassWrap];
    UIView *iconWrap = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 28.0, 36.0)];
    iconWrap.userInteractionEnabled = NO;
    UIImageSymbolConfiguration *iconCfg = [UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightMedium];
    self.searchIconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass" withConfiguration:iconCfg]];
    self.searchIconView.frame = CGRectMake(6.0, 9.0, 18.0, 18.0);
    self.searchIconView.contentMode = UIViewContentModeCenter;
    [iconWrap addSubview:self.searchIconView];

    self.searchField = [UITextField new];
    self.searchField.borderStyle = UITextBorderStyleNone;
    self.searchField.backgroundColor = UIColor.clearColor;
    self.searchField.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
    self.searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    self.searchField.returnKeyType = UIReturnKeySearch;
    self.searchField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.searchField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchField.leftView = iconWrap;
    self.searchField.leftViewMode = UITextFieldViewModeAlways;
    self.searchField.placeholder = @"搜索已安装游戏与应用";
    self.searchField.delegate = self;
    [self.searchField addTarget:self action:@selector(searchFieldEditingChanged:) forControlEvents:UIControlEventEditingChanged];
    [self.searchGlassWrap.contentView addSubview:self.searchField];

    // Category Filter Pill Strip
    self.categoryScrollView = [UIScrollView new];
    self.categoryScrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.categoryScrollView.clipsToBounds = YES;
    self.categoryScrollView.showsHorizontalScrollIndicator = NO;
    self.categoryScrollView.alwaysBounceHorizontal = YES;
    self.categoryScrollView.directionalLockEnabled = YES;
    self.categoryScrollView.decelerationRate = UIScrollViewDecelerationRateNormal;
    self.categoryScrollView.backgroundColor = UIColor.clearColor;
    [self.launcherPanel addSubview:self.categoryScrollView];

    self.categoryStack = [UIStackView new];
    self.categoryStack.axis = UILayoutConstraintAxisHorizontal;
    // FillSpacing：装得下时自动拉开间距填满整行，首尾与左右边缘
    // 都是同样的 12pt；分类加多装不下时保持最小间距横向滑动，
    // 滑到末尾「+ 分类」距右边仍是 12pt，不贴边。
    self.categoryStack.distribution = UIStackViewDistributionEqualSpacing;
    self.categoryStack.spacing = 2.0;
    self.categoryStack.alignment = UIStackViewAlignmentCenter;
    self.categoryStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.categoryScrollView addSubview:self.categoryStack];
    [NSLayoutConstraint activateConstraints:@[
        [self.categoryStack.topAnchor constraintEqualToAnchor:self.categoryScrollView.contentLayoutGuide.topAnchor],
        [self.categoryStack.bottomAnchor constraintEqualToAnchor:self.categoryScrollView.contentLayoutGuide.bottomAnchor],
        [self.categoryStack.leadingAnchor constraintEqualToAnchor:self.categoryScrollView.contentLayoutGuide.leadingAnchor constant:0],
        [self.categoryStack.trailingAnchor constraintEqualToAnchor:self.categoryScrollView.contentLayoutGuide.trailingAnchor constant:0],
        [self.categoryStack.heightAnchor constraintEqualToAnchor:self.categoryScrollView.frameLayoutGuide.heightAnchor],
        // 内容至少占满可视宽度（左右各留 12），更宽时按内容宽度滚动
        [self.categoryStack.widthAnchor constraintGreaterThanOrEqualToAnchor:self.categoryScrollView.frameLayoutGuide.widthAnchor]
    ]];
    // 装得下时恰好填满可视宽度（间距自动均分）；装不下时此约束
    // 被胶囊的抗压缩优先级顶开，内容变宽改为横向滑动。
    NSLayoutConstraint *categoryFillWidth = [self.categoryStack.widthAnchor constraintEqualToAnchor:self.categoryScrollView.frameLayoutGuide.widthAnchor];
    categoryFillWidth.priority = UILayoutPriorityRequired - 1;
    categoryFillWidth.active = YES;

    // Collection View
    UICollectionViewFlowLayout *layout = [UICollectionViewFlowLayout new];
    self.collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    self.collectionView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.collectionView.clipsToBounds = YES;
    self.collectionView.backgroundColor = UIColor.clearColor;
    self.collectionView.alwaysBounceVertical = YES;
    self.collectionView.showsHorizontalScrollIndicator = NO;
    self.collectionView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.collectionView.dataSource = self;
    self.collectionView.delegate = self;
    self.collectionView.dragInteractionEnabled = YES;
    self.collectionView.dragDelegate = self;
    self.collectionView.dropDelegate = self;
    self.collectionView.reorderingCadence = UICollectionViewReorderingCadenceImmediate;
    [self.collectionView registerClass:LCATDesktopGridCell.class forCellWithReuseIdentifier:@"grid"];
    [self.collectionView registerClass:LCATAnimeCardCell.class forCellWithReuseIdentifier:@"card"];
    [self.collectionView registerClass:LCATHorizontalCoverCell.class forCellWithReuseIdentifier:@"cover"];
    [self.collectionView registerClass:LCATLargePosterCell.class forCellWithReuseIdentifier:@"poster"];
    [self.collectionView registerClass:LCATMinimalIconCell.class forCellWithReuseIdentifier:@"minimal"];
    [self.collectionView registerClass:LCATBannerTileCell.class forCellWithReuseIdentifier:@"banner"];
    [self.collectionView registerClass:LCATFolderCell.class forCellWithReuseIdentifier:@"folder"];
    [self.collectionView registerClass:UICollectionReusableView.class
            forSupplementaryViewOfKind:UICollectionElementKindSectionHeader
                   withReuseIdentifier:@"sectionHeader"];

    UIRefreshControl *rc = [UIRefreshControl new];
    [rc addTarget:self action:@selector(refreshApps) forControlEvents:UIControlEventValueChanged];
    self.collectionView.refreshControl = rc;

    self.emptyLabel = [UILabel new];
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.text = LCATIsBuiltInHostManagedMode()
        ? @"暂无可显示的应用\n可点击左上角「+」安装 IPA，或在「设置」中切回原版界面"
        : @"暂无可显示的应用\n可点击右下角布局按钮切换原版列表，安装 IPA 或管理隐藏应用";
    self.collectionView.backgroundView = self.emptyLabel;
    [self.launcherPanel addSubview:self.collectionView];

    UITapGestureRecognizer *exitJiggleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleCollectionBackgroundTap:)];
    exitJiggleTap.cancelsTouchesInView = NO;
    [self.collectionView addGestureRecognizer:exitJiggleTap];

    // Horizontal Cover / Console Action Dock
    self.consoleActionDock = [[LCATGlassView alloc] initWithCornerRadius:20.0];
    self.consoleActionDock.hidden = YES;
    [self.launcherPanel addSubview:self.consoleActionDock];

    self.consoleTitleLabel = [UILabel new];
    self.consoleTitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.consoleActionDock.contentView addSubview:self.consoleTitleLabel];

    self.consoleBioLabel = [UILabel new];
    self.consoleBioLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.consoleActionDock.contentView addSubview:self.consoleBioLabel];

    self.consoleLaunchBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.consoleLaunchBtn setTitle:@"启动游戏" forState:UIControlStateNormal];
    [self.consoleLaunchBtn setImage:[UIImage systemImageNamed:@"play.fill"] forState:UIControlStateNormal];
    self.consoleLaunchBtn.titleLabel.font = [[LCATFontManager shared] fontOfSize:13.5 weight:UIFontWeightBold];
    [self.consoleLaunchBtn addTarget:self action:@selector(launchFocusedConsoleApp) forControlEvents:UIControlEventTouchUpInside];
    [self.consoleActionDock.contentView addSubview:self.consoleLaunchBtn];

    self.consoleEditBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.consoleEditBtn setImage:[UIImage systemImageNamed:@"photo.on.rectangle.angled"] forState:UIControlStateNormal];
    [self.consoleEditBtn addTarget:self action:@selector(editFocusedConsoleApp) forControlEvents:UIControlEventTouchUpInside];
    [self.consoleActionDock.contentView addSubview:self.consoleEditBtn];

    // Footer counter (triple-tap Face ID unlock for hidden apps)
    self.footerLabel = [UILabel new];
    self.footerLabel.textAlignment = NSTextAlignmentCenter;
    self.footerLabel.userInteractionEnabled = YES;
    UITapGestureRecognizer *tripleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleFooterTripleTap:)];
    tripleTap.numberOfTapsRequired = 3;
    [self.footerLabel addGestureRecognizer:tripleTap];
    [self.launcherPanel addSubview:self.footerLabel];

    // Compact Status & Gamepad Pill
    self.statusPillGlass = [[LCATGlassView alloc] initWithCornerRadius:12.0];
    self.statusPillGlass.userInteractionEnabled = YES;
    UITapGestureRecognizer *pillTripleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleFooterTripleTap:)];
    pillTripleTap.numberOfTapsRequired = 3;
    [self.statusPillGlass addGestureRecognizer:pillTripleTap];
    [self.launcherPanel addSubview:self.statusPillGlass];
    self.statusPillLabel = [UILabel new];
    self.statusPillLabel.textAlignment = NSTextAlignmentCenter;
    self.statusPillLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.statusPillGlass.contentView addSubview:self.statusPillLabel];

    // Bluetooth / USB-C GameController Navigator
    self.gamepadNavigator = [LCATGameControllerNavigator new];
    __weak typeof(self) weakPadSelf = self;
    self.gamepadNavigator.onAction = ^(LCATGamepadAction action) {
        [weakPadSelf handleGamepadAction:action];
    };
    self.gamepadNavigator.onConnectionChanged = ^(BOOL connected, NSString * _Nullable name) {
        [weakPadSelf refreshStatusPillText];
    };

    // Floating return pill (only visible in Native List Mode)
    self.returnPillGlass = [[LCATGlassView alloc] initWithCornerRadius:20.0];
    self.returnPillGlass.interactiveGlass = NO;
    [self.view addSubview:self.returnPillGlass];

    self.returnButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.returnButton setImage:[UIImage systemImageNamed:@"paintbrush.fill"] forState:UIControlStateNormal];
    [self.returnButton setTitle:@" 主题启动器" forState:UIControlStateNormal];
    self.returnButton.titleLabel.font = [[LCATFontManager shared] fontOfSize:13.5 weight:UIFontWeightBold];
    [self.returnButton addTarget:self action:@selector(returnFromNativeMode) forControlEvents:UIControlEventTouchUpInside];
    [self.returnPillGlass.contentView addSubview:self.returnButton];

    // 左右下角圆按钮挂在 self.view 上压住应用区：左主题、右布局，
    // 只在 APP 页主题桌面显示，原生列表模式下隐藏（见 applyThemeAndSettings）。
    LCATStyleCornerButton(self.settingsButton);
    LCATStyleCornerButton(self.layoutButton);
    [self.view addSubview:self.settingsButton];
    [self.view addSubview:self.layoutButton];
    // 图标覆盖层最后加，压在布局圆按钮正上方（位置见 viewDidLayoutSubviews）。
    [self.view addSubview:self.layoutIconView];

    // Observers
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(onSettingsChanged) name:LCATSettingsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onGameConfigsChanged) name:LCATGameConfigsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onPrepareForGameLaunch) name:LCATPrepareForGameLaunchNotification object:nil];
    __weak typeof(self) weakSelf = self;
    self.notificationTokens = [NSMutableArray array];
    // 微珠坞里改了应用隐藏后桌面列表要立刻刷新，否则卡片还留着、
    // 长按菜单按旧状态显示「隐藏应用」，被误藏的应用无处取消隐藏。
    [self.notificationTokens addObject:[nc addObserverForName:@"LCAppHiddenStateChanged" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        if ([note.object isEqual:@"launcher"]) return;
        [weakSelf refreshApps];
    }]];
    // 切换器点空白/房子回列表：多任务窗口只是盖着启动器，页面没
    // 消失也没重新出现，viewWillAppear 的背景恢复不会触发，启动
    // 应用时挂起剥掉的自定义背景就回不来。收到回列表通知直接
    // 恢复（引擎 resume 自带防护、重复调用安全）；再延一拍补一次，
    // 盖住页签切换落到 APP 页稍晚于通知的情况。
    [self.notificationTokens addObject:[nc addObserverForName:@"LC-SanHeYi.ReturnedHome" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        [weakSelf resumeForForeground];
        __weak typeof(weakSelf) weakerSelf = weakSelf;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (weakerSelf.view.window) [weakerSelf resumeForForeground];
        });
    }]];
    [self.notificationTokens addObject:[nc addObserverForName:UITextFieldTextDidBeginEditingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [weakSelf scheduleNavigationGeometrySettlePass];
    }]];
    [self.notificationTokens addObject:[nc addObserverForName:UITextFieldTextDidEndEditingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [weakSelf scheduleNavigationGeometrySettlePass];
    }]];
    [self.notificationTokens addObject:[nc addObserverForName:UIKeyboardWillShowNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [weakSelf scheduleNavigationGeometrySettlePass];
    }]];
    [self.notificationTokens addObject:[nc addObserverForName:UIKeyboardWillHideNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [weakSelf scheduleNavigationGeometrySettlePass];
    }]];
    [self.notificationTokens addObject:[nc addObserverForName:UIKeyboardDidHideNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        [weakSelf scheduleNavigationGeometrySettlePass];
    }]];

    [self applyThemeAndSettings];
    [self refreshApps];
}

- (void)dealloc {
    [self stopHostSearchPreCommitObserver];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    for (id tok in self.notificationTokens) {
        [NSNotificationCenter.defaultCenter removeObserver:tok];
    }
    [self.notificationTokens removeAllObjects];
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self scheduleNavigationGeometrySettlePass];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection &&
        previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        // 自动识别日夜：生效预设变了会广播，onSettingsChanged 负责整页刷新。
        [[LCATSettingsStore shared] refreshAutoDayNightThemeIfNeeded];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 在 guest/其他页期间可能已跨过日夜时段，
    // 回 APP 页补一次自动识别判定，夜间主题才能真正执行。
    [[LCATSettingsStore shared] refreshAutoDayNightThemeIfNeeded];
    self.wasAway = NO;
    [self updateHostNavTitleHidden:!self.launcherPanel.hidden];
    [self updateHostSearchHidden:!self.launcherPanel.hidden];
    if (!self.launcherPanel.hidden) [self startHostSearchPreCommitObserver];
    [self syncWithHostNavigationGeometry];
    // 回到 APP 界面才恢复主题导航文字色（离开时已还原系统色）
    [self applyGlobalNavigationAndTabBarAppearanceIfEnabled];
    [self resumeForForeground];
    [self refreshApps];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf && !weakSelf.wasAway && weakSelf.view.window) [weakSelf refreshApps];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf && !weakSelf.wasAway && weakSelf.view.window) [weakSelf refreshApps];
    });
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self syncWithHostNavigationGeometry];
    [self applyGlobalNavigationAndTabBarAppearanceIfEnabled];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    self.wasAway = YES;
    [self stopHostSearchPreCommitObserver];
    [self updateHostNavTitleHidden:NO];
    [self updateHostSearchHidden:NO];
    // 主题文字变色只针对 APP 界面：离开 APP 页（含进设置/切源/模块）导航栏还原系统色
    UINavigationBar *bar = self.navigationController.navigationBar;
    if (bar) {
        UINavigationBarAppearance *def = [UINavigationBarAppearance new];
        [def configureWithDefaultBackground];
        bar.standardAppearance = def;
        bar.scrollEdgeAppearance = nil;
        bar.tintColor = nil;
    }
    [self suspendForBackgroundOrMultitask:NO];
}

#pragma mark - Effective Layout Mode & Geometry

- (BOOL)isCurrentlyLandscapeForSize:(CGSize)size {
    return size.width > size.height + 40.0;
}

- (LCATLayoutMode)effectiveLayoutModeForSize:(CGSize)size {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    if (s.layoutMode == LCATLayoutModeNativeList) {
        if (LCATIsBuiltInHostManagedMode()) {
            return LCATLayoutModeDesktopGrid;
        }
        return LCATLayoutModeNativeList;
    }
    if ([self isCurrentlyLandscapeForSize:size]) {
        if (s.landscapePolicy == LCATLandscapePolicyConsole || s.autoLandscapeConsoleMode) {
            return LCATLayoutModeHorizontalCover;
        }
        if (s.landscapePolicy == LCATLandscapePolicyIndependent) {
            LCATLayoutMode lm = s.landscapeLayoutMode;
            return (lm == LCATLayoutModeNativeList) ? LCATLayoutModeDesktopGrid : lm;
        }
    }
    return s.layoutMode;
}

- (LCATLayoutMode)effectiveLayoutMode {
    CGSize sz = self.view.bounds.size;
    if (sz.width < 10.0 || sz.height < 10.0) {
        UIWindow *win = self.view.window;
        sz = win ? win.bounds.size : UIScreen.mainScreen.bounds.size;
    }
    return [self effectiveLayoutModeForSize:sz];
}

- (void)applyUserSelectedLayoutMode:(LCATLayoutMode)mode {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    CGSize sz = self.view.bounds.size;
    BOOL landscape = [self isCurrentlyLandscapeForSize:sz];
    if (mode == LCATLayoutModeNativeList) {
        s.layoutMode = LCATLayoutModeNativeList;
        [s saveAndNotify];
        return;
    }
    if (landscape) {
        if (s.landscapePolicy == LCATLandscapePolicyIndependent) {
            s.landscapeLayoutMode = mode;
        } else {
            // User explicitly selected a layout while in landscape: ensure screen actually obeys!
            if (s.landscapePolicy == LCATLandscapePolicyConsole || s.autoLandscapeConsoleMode) {
                s.landscapePolicy = LCATLandscapePolicyFollowMain;
                s.autoLandscapeConsoleMode = NO;
            }
            s.layoutMode = mode;
        }
    } else {
        s.layoutMode = mode;
    }
    [s saveAndNotify];
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    [self filterApps];
}

static void LCATCollectVisibleBarMaxY(UIView *view, UIView *refView, CGFloat maxAllowedY, CGFloat *ioMaxY) {
    if (!view || view.hidden || view.alpha < 0.05) return;
    if (view.bounds.size.width >= 36.0 && view.bounds.size.height >= 16.0 && view.bounds.size.height <= 220.0) {
        NSString *clsName = NSStringFromClass(view.class);
        if (![clsName containsString:@"Background"] &&
            ![clsName containsString:@"Shadow"] &&
            ![clsName containsString:@"Backdrop"]) {
            CGRect r = [view convertRect:view.bounds toView:refView];
            CGFloat bottom = CGRectGetMaxY(r);
            if (r.origin.y >= -4.0 && bottom <= maxAllowedY && bottom > *ioMaxY) {
                *ioMaxY = bottom;
            }
        }
    }
    for (UIView *sub in view.subviews) {
        LCATCollectVisibleBarMaxY(sub, refView, maxAllowedY, ioMaxY);
    }
}

- (void)syncHostTitleVisibilityForThemedState:(BOOL)themed {
    if (LCATIsBuiltInHostManagedMode()) return;
    UINavigationController *nav = self.navigationController;
    UIViewController *hostVC = self.parentViewController ?: nav.topViewController;
    if (!hostVC || hostVC == self) return;
    UINavigationItem *item = hostVC.navigationItem;
    if (!item) return;
    if (themed) {
        if (item.title.length > 0 && !self.savedHostNavTitle) {
            self.savedHostNavTitle = item.title;
        }
        if (item.title.length > 0) {
            item.title = @"";
        }
        if (item.largeTitleDisplayMode != UINavigationItemLargeTitleDisplayModeNever) {
            item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
        }
        if (nav.navigationBar.prefersLargeTitles) {
            if (!self.savedHostPrefersLargeTitles) {
                self.savedHostPrefersLargeTitles = @(YES);
            }
            nav.navigationBar.prefersLargeTitles = NO;
            [nav.navigationBar setNeedsLayout];
        }
    } else {
        if (self.savedHostNavTitle.length > 0 && item.title.length == 0) {
            item.title = self.savedHostNavTitle;
        }
        if (item.largeTitleDisplayMode == UINavigationItemLargeTitleDisplayModeNever) {
            item.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAutomatic;
        }
        if (self.savedHostPrefersLargeTitles.boolValue) {
            nav.navigationBar.prefersLargeTitles = YES;
            self.savedHostPrefersLargeTitles = nil;
        }
    }
}

- (void)handleBackgroundVisualLuminanceChanged {
    if (self.jiggleEditMode) return;
    [self.collectionView reloadData];
}

- (CGFloat)hostTopInset {
    UINavigationController *nav = self.navigationController;
    CGFloat winSafeTop = self.view.window ? self.view.window.safeAreaInsets.top : self.view.safeAreaInsets.top;
    if (nav && !nav.navigationBarHidden && nav.navigationBar) {
        CGRect bar = [nav.navigationBar convertRect:nav.navigationBar.bounds toView:self.view];
        CGFloat maxY = MAX(0.0, CGRectGetMaxY(bar));
        CGFloat scanCap = winSafeTop + 215.0;
        for (UIView *sub in nav.navigationBar.subviews) {
            LCATCollectVisibleBarMaxY(sub, self.view, scanCap, &maxY);
        }
        return maxY;
    }
    return winSafeTop;
}

- (NSArray<UINavigationItem *> *)hostSearchNavigationItems {
    // APP 页宿主链上的导航项：launcher 自身 + 逐级父控制器（宿主
    // HostingController 等），到导航/标签控制器为止。推入的详情页、
    // 源/模块/设置是别的导航项，永不触碰。
    NSMutableArray<UINavigationItem *> *items = [NSMutableArray array];
    UIViewController *vc = self;
    while (vc && ![vc isKindOfClass:UINavigationController.class] &&
           ![vc isKindOfClass:UITabBarController.class]) {
        if (vc.navigationItem && ![items containsObject:vc.navigationItem]) {
            [items addObject:vc.navigationItem];
        }
        vc = vc.parentViewController;
    }
    return items;
}

- (void)hostSearchPreCommitCheck {
    // 不要求 view.window：冷启动挂载进窗口前宿主可能已把搜索装上
    // 导航项，等进了窗口才摘就已经上屏一帧。面板可见且没离开
    // APP 页（wasAway）才摘，源/模块/设置与原生列表不受影响。
    if (self.launcherPanel.hidden || self.wasAway) return;
    UIViewController *vc = self;
    while (vc && ![vc isKindOfClass:UINavigationController.class] &&
           ![vc isKindOfClass:UITabBarController.class]) {
        if (vc.navigationItem.searchController) {
            [self updateHostSearchHidden:YES];
            return;
        }
        vc = vc.parentViewController;
    }
    // SwiftUI 也可能只把搜索视图挂进导航栏、导航项上查不到
    // searchController；导航栏子树很小，每轮扫一遍兜底，查到
    // 原生搜索视图就走同一条隐藏路径，不等 sync/layout。
    UINavigationBar *bar = self.navigationController.navigationBar;
    if (bar && bar.window) {
        NSMutableArray<UIView *> *targets = [NSMutableArray array];
        LCATCollectNativeSearchViews(bar, self.view, targets);
        for (UIView *target in targets) {
            if (!target.hidden) {
                [self updateHostSearchHidden:YES];
                return;
            }
        }
    }
}

- (void)startHostSearchPreCommitObserver {
    if (self.hostSearchPreCommitObserver) return;
    __weak typeof(self) weakSelf = self;
    // 早观察者 order 0：先摘上一轮已装好的。晚观察者 order
    // 1999999 贴在 CoreAnimation 提交（2000000）之前：SwiftUI
    // 本轮更新在 order 0 之后装回的搜索，赶在这一帧上屏前摘掉。
    // 两者都只做廉价检查，没有就立刻返回。
    self.hostSearchPreCommitObserver = CFRunLoopObserverCreateWithHandler(
        kCFAllocatorDefault, kCFRunLoopBeforeWaiting, true, 0,
        ^(CFRunLoopObserverRef observer, CFRunLoopActivity activity) {
            [weakSelf hostSearchPreCommitCheck];
        });
    self.hostSearchLatePreCommitObserver = CFRunLoopObserverCreateWithHandler(
        kCFAllocatorDefault, kCFRunLoopBeforeWaiting, true, 1999999,
        ^(CFRunLoopObserverRef observer, CFRunLoopActivity activity) {
            [weakSelf hostSearchPreCommitCheck];
        });
    if (self.hostSearchPreCommitObserver) {
        CFRunLoopAddObserver(CFRunLoopGetMain(), self.hostSearchPreCommitObserver,
                             kCFRunLoopCommonModes);
    }
    if (self.hostSearchLatePreCommitObserver) {
        CFRunLoopAddObserver(CFRunLoopGetMain(), self.hostSearchLatePreCommitObserver,
                             kCFRunLoopCommonModes);
    }
    // 启动当下先摘一次，不等第一轮 runloop。
    [self hostSearchPreCommitCheck];
}

- (void)stopHostSearchPreCommitObserver {
    if (self.hostSearchPreCommitObserver) {
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), self.hostSearchPreCommitObserver,
                                kCFRunLoopCommonModes);
        CFRelease(self.hostSearchPreCommitObserver);
        self.hostSearchPreCommitObserver = NULL;
    }
    if (self.hostSearchLatePreCommitObserver) {
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), self.hostSearchLatePreCommitObserver,
                                kCFRunLoopCommonModes);
        CFRelease(self.hostSearchLatePreCommitObserver);
        self.hostSearchLatePreCommitObserver = NULL;
    }
}

- (void)launcherViewWillMoveToWindow:(UIWindow *)newWindow {
    // 根视图挂载进窗口这一刻、第一帧上屏前先摘一次宿主已装好的搜索；
    // 冷启动 viewWillAppear 之前的那一帧靠这里堵。wasAway/面板
    // 隐藏的守卫在检查里，切页回来不误摘其它页的搜索。
    if (newWindow && !self.launcherPanel.hidden) {
        [self startHostSearchPreCommitObserver];
        [self hostSearchPreCommitCheck];
    }
}

- (void)updateHostSearchHidden:(BOOL)hide {
    if (!hide) {
        if (!self.hostSearchHiddenByLauncher &&
            self.savedHostSearchControllers.count == 0 &&
            self.hiddenHostSearchViews.count == 0) return;
        self.hostSearchHiddenByLauncher = NO;
        // 恢复被摘掉的原生搜索控制器（宿主已自己装回新的则不覆盖）。
        for (UINavigationItem *item in self.savedHostSearchControllers.keyEnumerator.allObjects) {
            NSDictionary *saved = [self.savedHostSearchControllers objectForKey:item];
            UISearchController *sc = saved[@"controller"];
            if (sc && !item.searchController) {
                item.searchController = sc;
            }
            if (saved[@"hidesWhenScrolling"]) {
                item.hidesSearchBarWhenScrolling = [saved[@"hidesWhenScrolling"] boolValue];
            }
        }
        [self.savedHostSearchControllers removeAllObjects];
        for (UIView *view in self.hiddenHostSearchViews.keyEnumerator.allObjects) {
            NSDictionary *saved = [self.hiddenHostSearchViews objectForKey:view];
            view.hidden = [saved[@"hidden"] boolValue];
            view.userInteractionEnabled = [saved[@"interaction"] boolValue];
        }
        [self.hiddenHostSearchViews removeAllObjects];
        [self.navigationController.navigationBar setNeedsLayout];
        [self.view setNeedsLayout];
        return;
    }

    // 离开 APP 页（切源/模块/设置、弹层覆盖）后已恢复，延迟的
    // sync/layout 不得再隐藏，更不能扫到当前页面的搜索框。
    if (self.launcherPanel.hidden || self.wasAway || self.enforcingHostSearchHidden) return;
    if (!self.savedHostSearchControllers) {
        self.savedHostSearchControllers = [NSMapTable weakToStrongObjectsMapTable];
    }
    if (!self.hiddenHostSearchViews) {
        self.hiddenHostSearchViews = [NSMapTable weakToStrongObjectsMapTable];
    }
    self.enforcingHostSearchHidden = YES;
    __block BOOL changed = !self.hostSearchHiddenByLauncher;
    self.hostSearchHiddenByLauncher = YES;

    // 摘除不带动画：万一搜索框已上屏（如旋转中途重装），直接消失，
    // 不要再演一遍右上角收回的动画。
    [UIView performWithoutAnimation:^{
    // 主路径：摘掉宿主导航项上的 UISearchController，搜索框连同它在
    // 导航栏/底部工具栏预留的空间一起消失，不留空档。
    // SwiftUI 若重新装回，sync/layout 的重复调用会再次摘掉。
    for (UINavigationItem *item in [self hostSearchNavigationItems]) {
        UISearchController *sc = item.searchController;
        if (!sc) continue;
        NSDictionary *saved = [self.savedHostSearchControllers objectForKey:item];
        if (!saved || saved[@"controller"] != sc) {
            [self.savedHostSearchControllers setObject:@{
                @"controller": sc,
                @"hidesWhenScrolling": @(item.hidesSearchBarWhenScrolling),
            } forKey:item];
        }
        if (sc.isActive) sc.active = NO;
        if (sc.searchBar.text.length) sc.searchBar.text = @"";
        [sc.searchBar resignFirstResponder];
        item.searchController = nil;
        item.hidesSearchBarWhenScrolling = YES;
        changed = YES;
    }

    // 兜底：不经导航项挂载的原生搜索视图（顶部或底部）直接隐藏其
    // 搜索专用容器。只扫当前窗口根控制器的可见分支，跳过 launcher
    // 自身，其它页面的搜索框不在可见分支内，不受影响。
    UIWindow *win = self.view.window;
    BOOL launcherVisible = (win != nil);
    for (UIView *ancestor = self.view; ancestor; ancestor = ancestor.superview) {
        if (ancestor.hidden || ancestor.alpha < 0.01) { launcherVisible = NO; break; }
    }
    if (win && launcherVisible) {
        NSMutableArray<UIView *> *targets = [NSMutableArray array];
        LCATCollectNativeSearchViews(win.rootViewController.view, self.view, targets);
        // 导航栏可能不在根控制器视图的可见分支里，单独扫一遍。
        UINavigationBar *bar = self.navigationController.navigationBar;
        if (bar && bar.window == win) {
            LCATCollectNativeSearchViews(bar, self.view, targets);
        }
        for (UIView *target in targets) {
            if (![self.hiddenHostSearchViews objectForKey:target]) {
                [self.hiddenHostSearchViews setObject:@{
                    @"hidden": @(target.hidden),
                    @"interaction": @(target.userInteractionEnabled),
                } forKey:target];
            }
            if (!target.hidden || target.userInteractionEnabled) changed = YES;
            [target endEditing:YES];
            target.hidden = YES;
            target.userInteractionEnabled = NO;
        }
    }
    }];

    // 搜索已隐藏，清掉旧查询，避免应用列表被看不见的关键词过滤住。
    if (self.searchField.text.length) {
        self.searchField.text = @"";
        [self filterApps];
        changed = YES;
    }

    if (changed) {
        // 晚观察者在提交前摘除时，只 setNeedsLayout 导航栏要到
        // 下一轮才重排，旧布局里的搜索视图还会上屏一帧。同步
        // layoutIfNeeded 让导航栏在这一帧提交前就排掉搜索；
        // enforcing 标志还开着，viewDidLayoutSubviews 的重复
        // 调用会被挡住，不递归。
        UINavigationBar *bar = self.navigationController.navigationBar;
        if (bar) {
            [UIView performWithoutAnimation:^{
                [bar setNeedsLayout];
                [bar layoutIfNeeded];
            }];
        }
        [self.parentViewController.view setNeedsLayout];
        [self.view setNeedsLayout];
    }
    self.enforcingHostSearchHidden = NO;
}

- (void)scheduleNavigationGeometrySettlePass {
    self.geometrySyncToken++;
    NSUInteger token = self.geometrySyncToken;
    [self syncWithHostNavigationGeometry];
    [self.view setNeedsLayout];

    const NSTimeInterval delays[] = { 0.12, 0.32, 0.55 };
    __weak typeof(self) weakSelf = self;
    for (size_t i = 0; i < sizeof(delays) / sizeof(delays[0]); i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.geometrySyncToken != token) return;
            [strongSelf syncWithHostNavigationGeometry];
            [strongSelf.view setNeedsLayout];
        });
    }
}

// iPad 常规宽度下宿主 SwiftUI TabView 的标签栏（源/App/模块/设置）
// 按系统自适应浮到顶部居中，正压住启动器 APP 标题行。WU 定口径：
// 导航自适应不动、标签栏保留在顶部，只把 APP 标题下移让位。
// 下移量按实测标签栏底边算（底边到标题行顶再加 8 间距，上限 90）；
// 量不到时 iPadOS 18+（顶部浮动栏的起始版本）兜底 56。只在 iPad
// 常规宽度生效，iPhone 与 iPad 紧凑宽度（分屏窄窗）标题位置不变；
// 不改尺寸类，源/模块/设置三页排版不受影响。
- (CGFloat)padTopTabBarTitleOffsetForNavBarY:(CGFloat)navBarY {
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) return 0;
    if (self.traitCollection.horizontalSizeClass != UIUserInterfaceSizeClassRegular) return 0;
    UITabBar *tabBar = self.tabBarController.tabBar;
    if (tabBar && !tabBar.hidden && tabBar.window) {
        CGRect tb = [tabBar convertRect:tabBar.bounds toView:self.view];
        // 标签栏在上半屏才算顶部浮动栏；在下方（旧系统）不让位。
        if (!CGRectIsEmpty(tb) && CGRectGetMinY(tb) < self.view.bounds.size.height * 0.5 &&
            tb.size.height >= 30.0 && tb.size.height <= 90.0) {
            return MIN(90.0, MAX(0.0, CGRectGetMaxY(tb) - navBarY + 8.0));
        }
        if (!CGRectIsEmpty(tb) && CGRectGetMinY(tb) >= self.view.bounds.size.height * 0.5) {
            return 0;
        }
    }
    if (@available(iOS 18.0, *)) return 56.0;
    return 0;
}

- (void)syncWithHostNavigationGeometry {
    // APP 页彻底隐藏 LC 原生搜索框（宿主重装时在此再次摘掉）。
    if (!self.launcherPanel.hidden) [self updateHostSearchHidden:YES];
    // 切页签回来不一定走 viewWillAppear（子控制器外观转发不全），
    // sync 是发现节拍必经之路，在此确保预提交观察者活着。
    if (!self.launcherPanel.hidden && !self.wasAway) {
        [self startHostSearchPreCommitObserver];
    }
    CGFloat top = [self hostTopInset];
    UIEdgeInsets safe = self.view.safeAreaInsets;
    // iPad 顶部标签栏迟到/移位时标题让位量变化，触发重排。
    CGFloat padOffset = [self padTopTabBarTitleOffsetForNavBarY:
        (self.view.window ? self.view.window.safeAreaInsets.top : safe.top)];
    if (fabs(top - self.lastTopInset) > 0.5 ||
        fabs(padOffset - self.lastPadTitleOffset) > 0.5 ||
        !UIEdgeInsetsEqualToEdgeInsets(safe, self.lastSafeInsets)) {
        [self.view setNeedsLayout];
    }
    // Sync LiveContainer "Dark Mode Icon" toggle immediately when returning from Settings
    BOOL curDarkIcon = [LCATHostBridge isDarkModeIconEnabled];
    if (curDarkIcon != self.lastDarkModeIconEnabled) {
        self.lastDarkModeIconEnabled = curDarkIcon;
        [self.collectionView reloadData];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    if (CGRectIsEmpty(b)) return;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat w = b.size.width, h = b.size.height;

    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATLayoutMode effLayout = [self effectiveLayoutMode];
    BOOL layoutModeSwitched = (effLayout != self.lastEffectiveLayout);
    if (layoutModeSwitched) {
        self.lastEffectiveLayout = effLayout;
        [self configureCollectionScrollDirectionForLayout:effLayout];
        // 文件夹模式关拖拽交互：drag/context-menu 挂在 collectionView 上
        // 会抢触摸序列、取消点选，文件夹点不开；切回其他布局恢复。
        self.collectionView.dragInteractionEnabled = (effLayout != LCATLayoutModeCollectionFolders);
    }

    self.searchGlassWrap.hidden = YES; // 插件自己的搜索框去掉
    // LC 原生搜索框也彻底隐藏（顶部/底部都算），排版不再避让它。
    if (!self.launcherPanel.hidden) [self updateHostSearchHidden:YES];

    CGFloat winSafeTop = self.view.window ? self.view.window.safeAreaInsets.top : safe.top;
    CGFloat navBarY = winSafeTop;
    CGFloat navBarBottom = 0;
    if (self.navigationController && !self.navigationController.navigationBarHidden && self.navigationController.navigationBar) {
        CGRect nb = [self.navigationController.navigationBar convertRect:self.navigationController.navigationBar.bounds toView:self.view];
        if (!CGRectIsEmpty(nb) && nb.origin.y >= winSafeTop && nb.origin.y <= winSafeTop + 40.0) {
            navBarY = nb.origin.y;
            // 实际导航栏底边（iOS 26 浮动栏常高于假定的 50）：分类条必须排在
            // 它下面，否则上沿被导航栏压住、点击被吃掉。异常高度不采信。
            if (nb.size.height >= 30.0 && nb.size.height <= 80.0) {
                navBarBottom = CGRectGetMaxY(nb);
            }
        }
    }
    // iPad 顶部浮动标签栏让位：标题行与内容一起下移同一量，间距不变。
    CGFloat padTitleOffset = [self padTopTabBarTitleOffsetForNavBarY:navBarY];
    self.lastPadTitleOffset = padTitleOffset;
    CGFloat toolbarBottom = MAX(MAX(winSafeTop + 48.0, navBarY + 50.0), navBarBottom) + padTitleOffset;
    CGFloat hostTop = [self hostTopInset];
    self.lastTopInset = hostTop;
    self.lastSafeInsets = safe;

    self.launcherPanel.frame = b;
    self.backgroundEngine.frame = b;

    if (!self.launcherPanel.hidden) [self updateHostNavTitleHidden:YES];
    // APP 标题：与顶部左右按钮同一行、横向居中对称，不再单独占一行留间距
    CGFloat appTitleH = 50.0;
    CGFloat appTitleW = MIN(180.0, w * 0.4);
    self.appTitleLabel.frame = CGRectMake((w - appTitleW) * 0.5, navBarY + padTitleOffset, appTitleW, appTitleH);

    // 顶部胶囊导航已去掉：分类条/应用区直接排在 APP 标题行下方，
    // 原胶囊行占的高度全部还给内容。
    // 分类条上下间距（上 16 / 下 10），与 APP 标题行、应用列表对称。
    CGFloat contentTop = toolbarBottom + 16.0;
    // 编辑模式「完成」按钮压在分类条右端（仅编辑时显示，临时盖住
    // 最右侧分类，不占常驻布局高度）。
    self.doneEditingButton.frame = CGRectMake(MAX(12.0, w - safe.right - 78.0),
                                              contentTop, 66.0, 32.0);
    self.searchGlassWrap.frame = CGRectZero;

    self.categoryScrollView.hidden = !s.showCategoryBar;
    if (!self.categoryScrollView.hidden) {
        self.categoryScrollView.frame = CGRectMake(12, contentTop, MAX(0, w - 24), 32.0); // 固定区域：左右各留12，滑动内容在此裁剪不贴屏边
        contentTop = CGRectGetMaxY(self.categoryScrollView.frame) + 10.0;
    }

    CGFloat bottomSafe = safe.bottom + 8.0;
    CGFloat bottomCursorY = h - bottomSafe;

    CGFloat footerH = 20.0;
    self.footerLabel.hidden = NO;
    self.footerLabel.frame = CGRectMake(12, MAX(0, bottomCursorY - footerH), w - 24, footerH);
    bottomCursorY = CGRectGetMinY(self.footerLabel.frame) - 4.0;

    // 底部胶囊开关关时不显示，手柄连接也不强制显示（手柄提示只在开关开时借胶囊呈现）
    BOOL showStatus = s.showStatusPill && [self effectiveLayoutMode] != LCATLayoutModeNativeList;
    self.statusPillGlass.hidden = !showStatus;
    if (showStatus) {
        CGSize pillSz = [self.statusPillLabel sizeThatFits:CGSizeMake(w - 40, 22)];
        CGFloat pw = MIN(w - 28, MAX(124.0, pillSz.width + 24.0));
        CGFloat ph = 24.0;
        self.statusPillGlass.frame = CGRectMake((w - pw) * 0.5, MAX(contentTop, bottomCursorY - ph), pw, ph);
        self.statusPillLabel.frame = CGRectInset(self.statusPillGlass.bounds, 10, 2);
        bottomCursorY = CGRectGetMinY(self.statusPillGlass.frame) - 6.0;
    }

    BOOL isHorizontalCover = (effLayout == LCATLayoutModeHorizontalCover);
    self.consoleActionDock.hidden = !isHorizontalCover || self.filtered.count == 0;
    if (!self.consoleActionDock.hidden) {
        CGFloat dockH = 68.0;
        CGFloat dockW = MIN(520.0, w - 28.0);
        self.consoleActionDock.frame = CGRectMake((w - dockW) * 0.5, MAX(contentTop, bottomCursorY - dockH), dockW, dockH);
        [self layoutConsoleDock];
        bottomCursorY = CGRectGetMinY(self.consoleActionDock.frame) - 6.0;
    }

    CGRect colFrame = CGRectMake(0, contentTop, w, MAX(40.0, bottomCursorY - contentTop));
    BOOL resized = !CGSizeEqualToSize(self.collectionView.bounds.size, colFrame.size);
    self.collectionView.frame = colFrame;
    if (resized || layoutModeSwitched) {
        [self.collectionView.collectionViewLayout invalidateLayout];
        if (layoutModeSwitched) {
            self.layoutButton.menu = [self buildLayoutMenu];
            [self filterApps];
        }
    }

    // Floating return pill when in Native List Mode
    CGFloat pillW = 142.0, pillH = 44.0;
    self.returnPillGlass.frame = CGRectMake(MAX(12, w - pillW - 14), MAX(60, h - safe.bottom - pillH - 14), pillW, pillH);
    self.returnButton.frame = self.returnPillGlass.bounds;

    // 左右下角蓝色圆按钮左右镜像：距左右安全区各 18，底边在安全区
    // 上方 14，避开底部标签栏，始终压在应用区之上。
    CGFloat cornerD = 48.0;
    CGFloat cornerY = MAX(60, h - safe.bottom - cornerD - 14.0);
    self.settingsButton.frame = CGRectMake(safe.left + 18.0, cornerY, cornerD, cornerD);
    self.layoutButton.frame = CGRectMake(MAX(safe.left + 18.0, w - safe.right - cornerD - 18.0),
                                         cornerY, cornerD, cornerD);
    // 图标覆盖层与圆按钮同心（24 图标居中于 48 圆），随按钮一起排版、
    // 一起置顶，任何一帧都不会出现按钮已就位而图标还没跟上的空圆。
    self.layoutIconView.frame = CGRectMake(CGRectGetMidX(self.layoutButton.frame) - 12.0,
                                           CGRectGetMidY(self.layoutButton.frame) - 12.0,
                                           24.0, 24.0);
    [self.view bringSubviewToFront:self.settingsButton];
    [self.view bringSubviewToFront:self.layoutButton];
    [self.view bringSubviewToFront:self.layoutIconView];
    [self.launcherPanel bringSubviewToFront:self.doneEditingButton];
}

- (void)layoutConsoleDock {
    CGFloat w = self.consoleActionDock.bounds.size.width;
    CGFloat h = self.consoleActionDock.bounds.size.height;
    CGFloat btnW = 98.0, editW = 40.0;
    self.consoleLaunchBtn.frame = CGRectMake(w - btnW - 10, (h - 38) * 0.5, btnW, 38);
    self.consoleEditBtn.frame = CGRectMake(CGRectGetMinX(self.consoleLaunchBtn.frame) - editW - 8, (h - 38) * 0.5, editW, 38);
    CGFloat textW = MAX(40.0, CGRectGetMinX(self.consoleEditBtn.frame) - 22.0);
    self.consoleTitleLabel.frame = CGRectMake(14, 12, textW, 22);
    self.consoleBioLabel.frame = CGRectMake(14, 36, textW, 18);
}

- (void)configureCollectionScrollDirectionForLayout:(LCATLayoutMode)layout {
    UICollectionViewFlowLayout *fl = (UICollectionViewFlowLayout *)self.collectionView.collectionViewLayout;
    if (layout == LCATLayoutModeHorizontalCover) {
        fl.scrollDirection = UICollectionViewScrollDirectionHorizontal;
        self.collectionView.alwaysBounceVertical = NO;
        self.collectionView.alwaysBounceHorizontal = YES;
        self.collectionView.decelerationRate = UIScrollViewDecelerationRateFast;
    } else {
        fl.scrollDirection = UICollectionViewScrollDirectionVertical;
        self.collectionView.alwaysBounceVertical = YES;
        self.collectionView.alwaysBounceHorizontal = NO;
        self.collectionView.decelerationRate = UIScrollViewDecelerationRateNormal;
    }
}

#pragma mark - Theme & Settings Application

- (void)onSettingsChanged {
    [self applyThemeAndSettings];
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    [self.collectionView.collectionViewLayout invalidateLayout];
    [self.collectionView reloadData];
    [self updateConsoleDockForFocusedIndex];
}

- (void)onGameConfigsChanged {
    [self.customAssetCache removeAllObjects];
    [self.collectionView reloadData];
    [self updateConsoleDockForFocusedIndex];
}

- (void)onPrepareForGameLaunch {
    // Do not purge textures/caches here: purging stripped the theme
    // background (and icons) the moment any app was opened.
    [self suspendForBackgroundOrMultitask:NO];
}

- (void)updateHostNavTitleHidden:(BOOL)hide {
    // The native host page carries a small navigation title ("App"); the
    // launcher shows its own big centered APP in the same row, so hide the
    // small native one while the launcher panel is visible and restore it
    // when switching back to the native list / leaving the page.
    if (!hide) {
        if (self.hostNavTitleHidden && self.hostNavTitleItem &&
            self.hostNavTitleItem.title.length == 0 && self.savedHostNavTitle.length) {
            self.hostNavTitleItem.title = self.savedHostNavTitle;
        }
        self.hostNavTitleHidden = NO;
        return;
    }
    NSMutableArray<UINavigationItem *> *items = [NSMutableArray array];
    if (self.parentViewController.navigationItem) [items addObject:self.parentViewController.navigationItem];
    UIViewController *top = self.navigationController.topViewController;
    if (top && top != self && top.navigationItem &&
        ![items containsObject:top.navigationItem]) [items addObject:top.navigationItem];
    UINavigationItem *barItem = self.navigationController.navigationBar.topItem;
    if (barItem && ![items containsObject:barItem]) [items addObject:barItem];

    NSString *expected = [LCATHostBridge localizedMyAppsTitle];
    for (UINavigationItem *item in items) {
        NSString *title = item.title;
        BOOL isAppTitle = title.length &&
            ([title isEqualToString:@"App"] || [title isEqualToString:@"Apps"] ||
             [title isEqualToString:@"My Apps"] || [title isEqualToString:@"我的应用"] ||
             (expected.length && [title isEqualToString:expected]));
        if (!isAppTitle) continue;
        if (!self.hostNavTitleHidden || self.hostNavTitleItem != item) {
            self.hostNavTitleItem = item;
            self.savedHostNavTitle = title;
        }
        item.title = nil;
        self.hostNavTitleHidden = YES;
    }
}

- (void)applyThemeAndSettings {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATThemePreset *preset = [s activePreset];
    UIColor *primary = [s resolvedPrimaryColor];
    UIColor *textColor = [s resolvedAppInterfaceTextColor];
    UIColor *border = [s resolvedCardBorderColor];

    BOOL hostManaged = LCATIsBuiltInHostManagedMode();
    // 宿主原版列表时强制桌面网格只走 effectiveLayoutMode，不写回保存的布局值
    BOOL native = (!hostManaged && s.layoutMode == LCATLayoutModeNativeList);
    self.launcherPanel.hidden = native;
    self.returnPillGlass.hidden = !native;
    // 原生列表模式没有主题桌面，左右下角主题/布局圆按钮一并隐藏
    self.settingsButton.hidden = native || self.jiggleEditMode;
    self.layoutButton.hidden = native;
    self.layoutIconView.hidden = native;
    LCATStyleCornerButton(self.settingsButton);
    // 布局圆按钮只同步底色/描边（按钮样式），不重刷图标/菜单，避免
    // 菜单关闭动画中途触发内容重建、拖慢图标恢复。
    LCATStyleCornerButton(self.layoutButton);
    [self updateHostNavTitleHidden:!native];
    [self updateHostSearchHidden:!native];
    // 原生列表模式搜索框归宿主，不拦截；主题桌面才预提交摘除。
    if (native) [self stopHostSearchPreCommitObserver];
    else [self startHostSearchPreCommitObserver];

    [self.backgroundEngine reloadFromSettings];
    // 头部 APP 文字走全局文字颜色（未手动设置时跟随预设/自定义背景白字），
    // 不再强制按主题深浅写死黑白
    self.appTitleLabel.textColor = textColor;

    // Search & Dock & Return Pill Liquid Glass
    self.appTitleLabel.font = [[LCATFontManager shared] fontOfSize:28 weight:UIFontWeightBold];
    self.doneEditingButton.titleLabel.font = [[LCATFontManager shared] fontOfSize:13.5 weight:UIFontWeightBold];
    self.consoleLaunchBtn.titleLabel.font = [[LCATFontManager shared] fontOfSize:13.5 weight:UIFontWeightBold];
    self.returnButton.titleLabel.font = [[LCATFontManager shared] fontOfSize:13.5 weight:UIFontWeightBold];
    self.searchGlassWrap.preserveBorderColor = s.customCardBorderColorHex.length > 0;
    [self.searchGlassWrap applyThemeWithTint:preset.cardTintColor borderColor:border opacity:s.cardOpacity * 0.85
                                      isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
                           preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];
    [self.consoleActionDock applyThemeWithTint:preset.cardTintColor borderColor:primary opacity:MIN(0.90, s.cardOpacity + 0.12)
                                        isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
                             preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];
    [self.returnPillGlass applyThemeWithTint:preset.cardTintColor borderColor:primary opacity:0.86
                                      isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
                           preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];

    self.searchField.layer.borderWidth = 0.0;
    self.searchField.layer.borderColor = nil;
    self.searchField.backgroundColor = UIColor.clearColor;
    self.searchField.background = nil;
    self.searchField.borderStyle = UITextBorderStyleNone;
    self.searchField.layer.borderWidth = 0.0;
    self.searchField.layer.borderColor = nil;
    self.searchField.layer.shadowOpacity = 0.0;
    if (s.ranaDecorationsEnabled) {
        UIImage *pawImg = [LCATRanaPawIcon() imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        if (pawImg) {
            UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(18, 18)];
            pawImg = [[r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [pawImg drawInRect:CGRectMake(0, 0, 18, 18)];
            }] imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        }
        [self.settingsButton setImage:pawImg ?: [UIImage systemImageNamed:@"paintbrush.fill"] forState:UIControlStateNormal];
        [self.settingsButton setTitle:nil forState:UIControlStateNormal];
    } else {
        [self.settingsButton setImage:[UIImage systemImageNamed:@"paintbrush.fill"] forState:UIControlStateNormal];
        [self.settingsButton setTitle:nil forState:UIControlStateNormal];
    }
    LCATStyleButton(self.consoleLaunchBtn, s.buttonStyle, primary, textColor, preset.isDark);
    LCATStyleButton(self.consoleEditBtn, s.buttonStyle, primary, textColor, preset.isDark);

    self.doneEditingButton.backgroundColor = [primary colorWithAlphaComponent:0.92];
    [self.doneEditingButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    // 右下角布局按钮图标随选中布局：与菜单选中项同一图标，白色显示，
    // 同级覆盖层承载，菜单动画期间不先空圆后出图标。菜单用延迟元素，
    // 每次打开现建动作与勾选，不在关闭动画中途替换整个菜单。
    LCATUpdateLayoutButtonIcon(self.layoutIconView, self.layoutButton, [self effectiveLayoutMode]);
    if (!self.layoutButton.menu) {
        self.layoutButton.menu = [self buildLayoutMenu];
    }
    [self updateEditingButtonsVisibility];

    self.statusPillGlass.preserveBorderColor = s.customCardBorderColorHex.length > 0;
    [self.statusPillGlass applyThemeWithTint:preset.cardTintColor borderColor:border opacity:MIN(0.88, s.cardOpacity + 0.08)
                                      isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
                           preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];
    self.statusPillLabel.font = [[LCATFontManager shared] fontOfSize:11.0 weight:UIFontWeightMedium];
    self.statusPillLabel.textColor = textColor;
    [self refreshStatusPillText];
    [self rebuildCategoryPills];

    if (!native && s.gameControllerEnabled) {
        [self.gamepadNavigator startListening];
    } else {
        [self.gamepadNavigator stopListeningAndUnbindAll];
    }
    self.returnButton.tintColor = textColor;
    [self.returnButton setTitleColor:textColor forState:UIControlStateNormal];

    self.searchField.textColor = textColor;
    self.searchField.font = [[LCATFontManager shared] fontOfSize:14.0 weight:UIFontWeightRegular];
    self.emptyLabel.textColor = [s resolvedAppInterfaceSecondaryTextColor];
    self.emptyLabel.font = [[LCATFontManager shared] fontOfSize:14.0 weight:UIFontWeightMedium];
    self.footerLabel.textColor = [s resolvedAppInterfaceSecondaryTextColor];
    self.footerLabel.font = [[LCATFontManager shared] fontOfSize:12.5 weight:UIFontWeightMedium];

    self.consoleTitleLabel.font = [[LCATFontManager shared] fontOfSize:15.5 weight:UIFontWeightBold];
    // 模式文字色优先，其次全局文字色
    UIColor *consoleText = [s resolvedAppTextColorForMode:LCATLayoutModeHorizontalCover fallback:textColor];
    self.consoleTitleLabel.textColor = consoleText;
    self.consoleBioLabel.font = [[LCATFontManager shared] fontOfSize:12.0 weight:UIFontWeightRegular];
    self.consoleBioLabel.textColor = ([s layoutConfigForMode:LCATLayoutModeHorizontalCover].appTextColorHex.length || s.customTextColorHex.length)
        ? [consoleText colorWithAlphaComponent:0.65] : [s resolvedAppInterfaceSecondaryTextColor];

    [self applyGlobalNavigationAndTabBarAppearanceIfEnabled];
    [self.view setNeedsLayout];
}

- (void)applyGlobalNavigationAndTabBarAppearanceIfEnabled {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    BOOL hostManaged = LCATIsBuiltInHostManagedMode();
    BOOL hostThemeEnabled = !hostManaged ||
        ([NSUserDefaults.standardUserDefaults objectForKey:@"LCUltimateBuiltInAnimeThemeEnabled"] == nil ||
         [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInAnimeThemeEnabled"]);
    BOOL active = s.applyGlobalBarTheming && hostThemeEnabled && (hostManaged || s.layoutMode != LCATLayoutModeNativeList);
    UITabBarController *tbc = self.tabBarController;
    UINavigationController *nav = self.navigationController;
    UIWindow *win = self.view.window ?: tbc.view.window ?: nav.view.window;
    LCATThemePreset *preset = [s activePreset];
    UIUserInterfaceStyle targetStyle = UIUserInterfaceStyleUnspecified;
    UIColor *primary = active ? [s resolvedPrimaryColor] : nil;

    if (win) {
        if (win.overrideUserInterfaceStyle != targetStyle) {
            win.overrideUserInterfaceStyle = targetStyle;
        }
        if ((primary == nil && win.tintColor != nil) ||
            (primary != nil && ![win.tintColor isEqual:primary])) {
            win.tintColor = primary;
        }
    }

    if (tbc && tbc.tabBar) {
        if (tbc.overrideUserInterfaceStyle != targetStyle) {
            tbc.overrideUserInterfaceStyle = targetStyle;
        }
        if (tbc.tabBar.overrideUserInterfaceStyle != targetStyle) {
            tbc.tabBar.overrideUserInterfaceStyle = targetStyle;
        }
        if (active) {
            // 主题文字变色只针对 APP 界面：标签栏四页共享，保持系统色不染源/模块/设置标签
            tbc.tabBar.tintColor = nil;
            // iOS 26/27 同样生效：透明外观但不叠旧式模糊带，保留系统液态玻璃底；
            // 旧系统用超薄材质模糊。安全范围内只动外观，不动布局/交互。
            UITabBarAppearance *ap = [UITabBarAppearance new];
            [ap configureWithTransparentBackground];
            if (!LCATIsNativeLiquidGlassAvailable()) {
                ap.backgroundEffect = [UIBlurEffect effectWithStyle:preset.isDark ? UIBlurEffectStyleSystemUltraThinMaterialDark : UIBlurEffectStyleSystemUltraThinMaterialLight];
                ap.backgroundColor = [preset.cardTintColor colorWithAlphaComponent:preset.isDark ? 0.25 : 0.30];
            }
            tbc.tabBar.standardAppearance = ap;
            tbc.tabBar.scrollEdgeAppearance = ap;
        } else {
            tbc.tabBar.tintColor = nil;
            UITabBarAppearance *def = [UITabBarAppearance new];
            [def configureWithDefaultBackground];
            tbc.tabBar.standardAppearance = def;
            tbc.tabBar.scrollEdgeAppearance = nil;
        }
    }
    if (nav && nav.navigationBar) {
        if (nav.overrideUserInterfaceStyle != targetStyle) {
            nav.overrideUserInterfaceStyle = targetStyle;
        }
        if (nav.navigationBar.overrideUserInterfaceStyle != targetStyle) {
            nav.navigationBar.overrideUserInterfaceStyle = targetStyle;
        }
        if (active) {
            UINavigationBarAppearance *nap = [UINavigationBarAppearance new];
            [nap configureWithTransparentBackground];
            nap.titleTextAttributes = @{NSForegroundColorAttributeName: [s resolvedAppInterfaceTextColor],
                                        NSFontAttributeName: [[LCATFontManager shared] fontOfSize:17.0 weight:UIFontWeightSemibold]};
            nap.largeTitleTextAttributes = @{NSForegroundColorAttributeName: [s resolvedAppInterfaceTextColor],
                                             NSFontAttributeName: [[LCATFontManager shared] fontOfSize:34.0 weight:UIFontWeightBold]};
            nav.navigationBar.standardAppearance = nap;
            nav.navigationBar.scrollEdgeAppearance = nap;
            nav.navigationBar.tintColor = [s resolvedPrimaryColor];
        } else {
            if (!LCATIsNativeLiquidGlassAvailable()) {
                UINavigationBarAppearance *def = [UINavigationBarAppearance new];
                [def configureWithDefaultBackground];
                nav.navigationBar.standardAppearance = def;
                nav.navigationBar.scrollEdgeAppearance = nil;
            }
            nav.navigationBar.tintColor = nil;
        }
    }
}

#pragma mark - App Scanning & Filtering

- (void)refreshApps {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    self.entries = [LCATHostBridge scanInstalledAppsIncludingHidden:self.hiddenUnlocked
                                                         savedOrder:s.appSortOrder];
    [self filterApps];
    [self.collectionView.refreshControl endRefreshing];
}

- (void)filterApps {
    NSString *q = [self.searchField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    LCATSettingsStore *s = [LCATSettingsStore shared];
    // 分类筛选栏关时切回全部、不过滤（保存的选中分类不生效）
    NSString *catKey = s.showCategoryBar ? (s.selectedCategoryKey ?: @"__all__") : @"__all__";

    NSMutableArray<LCATAppEntry *> *list = [NSMutableArray array];
    for (LCATAppEntry *e in self.entries) {
        LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:e.storageKey];
        if ([catKey isEqualToString:@"__pinned__"]) {
            if (!cfg.isPinned) continue;
        } else if (![catKey isEqualToString:@"__all__"]) {
            if (![cfg.categoryTag isEqualToString:catKey]) continue;
        }
        if (q.length > 0) {
            NSString *disp = cfg.customDisplayName.length ? cfg.customDisplayName : e.originalName;
            if (![disp localizedCaseInsensitiveContainsString:q] &&
                ![e.originalName localizedCaseInsensitiveContainsString:q] &&
                ![e.bundleId localizedCaseInsensitiveContainsString:q]) {
                continue;
            }
        }
        [list addObject:e];
    }

    // Build custom order rank map
    NSMutableDictionary<NSString *, NSNumber *> *orderRank = [NSMutableDictionary dictionary];
    for (NSString *k in s.appSortOrder) {
        if ([k isKindOfClass:NSString.class]) orderRank[k] = @(orderRank.count);
    }

    LCATSortMode mode = s.sortMode;
    [list sortUsingComparator:^NSComparisonResult(LCATAppEntry *a, LCATAppEntry *b) {
        if (a.isHidden != b.isHidden) return a.isHidden ? NSOrderedDescending : NSOrderedAscending;
        LCATGameCustomConfig *ca = [s gameConfigForStorageKey:a.storageKey];
        LCATGameCustomConfig *cb = [s gameConfigForStorageKey:b.storageKey];
        if (ca.isPinned != cb.isPinned) return ca.isPinned ? NSOrderedAscending : NSOrderedDescending;

        if (mode == LCATSortModeRecentPlayed) {
            NSTimeInterval ta = ca.lastPlayedTimestamp > 0 ? ca.lastPlayedTimestamp : a.lastLaunched.timeIntervalSince1970;
            NSTimeInterval tb = cb.lastPlayedTimestamp > 0 ? cb.lastPlayedTimestamp : b.lastLaunched.timeIntervalSince1970;
            if (fabs(ta - tb) > 0.5) return ta > tb ? NSOrderedAscending : NSOrderedDescending;
        } else if (mode == LCATSortModeMostPlayed) {
            if (ca.playCount != cb.playCount) return ca.playCount > cb.playCount ? NSOrderedAscending : NSOrderedDescending;
        } else if (mode == LCATSortModeCustom) {
            NSNumber *ra = orderRank[a.folderName] ?: orderRank[a.storageKey];
            NSNumber *rb = orderRank[b.folderName] ?: orderRank[b.storageKey];
            if (ra && rb) return [ra compare:rb];
            if (ra) return NSOrderedAscending;
            if (rb) return NSOrderedDescending;
        }
        NSString *na = ca.customDisplayName.length ? ca.customDisplayName : a.originalName;
        NSString *nb = cb.customDisplayName.length ? cb.customDisplayName : b.originalName;
        return [na localizedStandardCompare:nb];
    }];

    self.filtered = list;
    [self rebuildFolderBucketsFromFilteredList];
    self.emptyLabel.hidden = self.filtered.count > 0;
    self.footerLabel.text = [LCATHostBridge localizedAppCounterForCount:self.filtered.count];
    if (self.focusedIndex >= (NSInteger)self.filtered.count) self.focusedIndex = MAX(0, (NSInteger)self.filtered.count - 1);
    [self refreshStatusPillText];
    [self.collectionView reloadData];
    [self updateConsoleDockForFocusedIndex];
    [self.view setNeedsLayout];
}

- (void)searchFieldEditingChanged:(UITextField *)textField { [self filterApps]; }
- (BOOL)textFieldShouldReturn:(UITextField *)textField { [textField resignFirstResponder]; return YES; }

#pragma mark - UICollectionView DataSource & Layout

- (void)rebuildFolderBucketsFromFilteredList {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSMutableArray<LCATAppEntry *> *pinned = [NSMutableArray array];
    NSMutableArray<NSString *> *catOrder = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableArray<LCATAppEntry *> *> *catMap = [NSMutableDictionary dictionary];
    NSMutableArray<LCATAppEntry *> *jitList = [NSMutableArray array];
    NSMutableArray<LCATAppEntry *> *otherList = [NSMutableArray array];

    for (LCATAppEntry *e in self.filtered) {
        LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:e.storageKey];
        if (cfg.categoryTag.length > 0) {
            NSMutableArray *arr = catMap[cfg.categoryTag];
            if (!arr) {
                arr = [NSMutableArray array];
                catMap[cfg.categoryTag] = arr;
                [catOrder addObject:cfg.categoryTag];
            }
            [arr addObject:e];
        } else if (cfg.isPinned) {
            [pinned addObject:e];
        } else if (e.isJITNeeded) {
            [jitList addObject:e];
        } else {
            [otherList addObject:e];
        }
    }

    NSMutableArray<NSDictionary *> *buckets = [NSMutableArray array];
    if (pinned.count > 0) {
        [buckets addObject:@{@"key": @"__pinned__", @"title": @"置顶常玩", @"entries": pinned}];
    }
    for (NSString *cat in catOrder) {
        [buckets addObject:@{@"key": [@"cat:" stringByAppendingString:cat], @"title": cat, @"entries": catMap[cat]}];
    }
    if (jitList.count > 0) {
        [buckets addObject:@{@"key": @"__jit__", @"title": @"需 JIT 游戏", @"entries": jitList}];
    }
    if (otherList.count > 0) {
        NSString *title = (buckets.count == 0) ? @"全部应用" : @"标准应用";
        [buckets addObject:@{@"key": @"__other__", @"title": title, @"entries": otherList}];
    }
    self.folderBuckets = buckets;
}

- (NSInteger)featuredCountForLayoutInSize:(CGSize)size {
    NSInteger total = (NSInteger)self.filtered.count;
    if (total <= 0) return 0;
    BOOL wide = (size.width >= 760.0);
    NSInteger cap = wide ? 3 : 2;
    if (total <= cap) return 1;
    return MIN(cap, total - 1);
}

- (nullable LCATAppEntry *)entryForIndexPath:(NSIndexPath *)indexPath {
    if (!indexPath || indexPath.item < 0) return nil;
    LCATLayoutMode mode = [self effectiveLayoutMode];
    if (mode == LCATLayoutModeCollectionFolders) return nil;
    if (mode == LCATLayoutModeFeaturedGrid) {
        NSInteger featuredCount = [self featuredCountForLayoutInSize:self.collectionView.bounds.size];
        NSInteger flatIdx = (indexPath.section == 0) ? indexPath.item : (featuredCount + indexPath.item);
        if (flatIdx >= 0 && flatIdx < (NSInteger)self.filtered.count) {
            return self.filtered[(NSUInteger)flatIdx];
        }
        return nil;
    }
    if (indexPath.item < (NSInteger)self.filtered.count) {
        return self.filtered[(NSUInteger)indexPath.item];
    }
    return nil;
}

- (NSInteger)numberOfSectionsInCollectionView:(UICollectionView *)collectionView {
    if ([self effectiveLayoutMode] == LCATLayoutModeFeaturedGrid) {
        return self.filtered.count > 1 ? 2 : (self.filtered.count > 0 ? 1 : 0);
    }
    return 1;
}

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    LCATLayoutMode mode = [self effectiveLayoutMode];
    if (mode == LCATLayoutModeCollectionFolders) {
        return (NSInteger)self.folderBuckets.count;
    }
    if (mode == LCATLayoutModeFeaturedGrid) {
        NSInteger featuredCount = [self featuredCountForLayoutInSize:collectionView.bounds.size];
        if (section == 0) return featuredCount;
        return MAX(0, (NSInteger)self.filtered.count - featuredCount);
    }
    return (NSInteger)self.filtered.count;
}

- (NSString *)reuseIdForLayout:(LCATLayoutMode)layout section:(NSInteger)section {
    switch (layout) {
        case LCATLayoutModeDesktopGrid: return @"grid";
        case LCATLayoutModeAnimeCard: return @"card";
        case LCATLayoutModeHorizontalCover: return @"cover";
        case LCATLayoutModeLargePoster: return @"poster";
        case LCATLayoutModeMinimalIcon: return @"minimal";
        case LCATLayoutModeBannerTiles: return @"banner";
        case LCATLayoutModeCollectionFolders: return @"folder";
        case LCATLayoutModeFeaturedGrid: return (section == 0) ? @"banner" : @"grid";
        case LCATLayoutModeNativeList:
        default: return @"grid";
    }
}

- (nullable UIImage *)resolveCellIconForEntry:(LCATAppEntry *)entry
                                   gameConfig:(LCATGameCustomConfig *)cfg
                            reloadOnAsyncLoad:(BOOL)reloadOnAsyncLoad {
    NSString *customIconPath = [cfg fullPathForRelativeFile:cfg.customIconFile];
    UIImage *icon = nil;
    if (customIconPath) {
        icon = [self.customAssetCache objectForKey:customIconPath];
        if (!icon) [self loadCustomImageAtPath:customIconPath maxPx:320.0 forStorageKey:entry.storageKey isCover:NO];
    }
    if (!icon) {
        BOOL darkIcon = [LCATHostBridge isDarkModeIconEnabled];
        icon = [LCATHostBridge cachedNativeIconForEntry:entry darkMode:darkIcon];
        if (!icon) {
            icon = [LCATHostBridge fastBundleIconForEntry:entry darkMode:darkIcon];
            NSString *expectedKey = entry.storageKey;
            __weak typeof(self) weakSelf = self;
            [LCATHostBridge loadNativeIconForEntry:entry darkMode:darkIcon completion:^(UIImage * _Nullable nativeImg) {
                if (!nativeImg) return;
                if (reloadOnAsyncLoad) {
                    if ([weakSelf effectiveLayoutMode] == LCATLayoutModeCollectionFolders) {
                        [weakSelf.collectionView reloadData];
                    }
                    return;
                }
                for (UICollectionViewCell *vis in weakSelf.collectionView.visibleCells) {
                    if ([vis isKindOfClass:LCATBaseAppCell.class] && [((LCATBaseAppCell *)vis).representedKey isEqualToString:expectedKey]) {
                        if (!customIconPath) [(LCATBaseAppCell *)vis updateIconImage:nativeImg];
                    }
                }
            }];
        }
    }
    return icon;
}

- (nullable NSString *)preferredCoverPathForConfig:(LCATGameCustomConfig *)cfg layout:(LCATLayoutMode)layout {
    if (layout == LCATLayoutModeHorizontalCover ||
        layout == LCATLayoutModeAnimeCard ||
        layout == LCATLayoutModeBannerTiles ||
        layout == LCATLayoutModeFeaturedGrid) {
        return [cfg fullPathForRelativeFile:cfg.landscapeCoverFile]
            ?: [cfg fullPathForRelativeFile:cfg.detailBackgroundFile]
            ?: [cfg fullPathForRelativeFile:cfg.portraitCoverFile];
    }
    if (layout == LCATLayoutModeLargePoster) {
        return [cfg fullPathForRelativeFile:cfg.portraitCoverFile]
            ?: [cfg fullPathForRelativeFile:cfg.detailBackgroundFile]
            ?: [cfg fullPathForRelativeFile:cfg.landscapeCoverFile];
    }
    return nil;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATLayoutMode layout = [self effectiveLayoutMode];
    BOOL isDarkWall = self.backgroundEngine.effectiveBackgroundIsDark;
    BOOL needsTextShadow = self.backgroundEngine.effectiveBackgroundNeedsTextShadow;
    BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);

    if (layout == LCATLayoutModeCollectionFolders && indexPath.item < (NSInteger)self.folderBuckets.count) {
        LCATFolderCell *fcell = [collectionView dequeueReusableCellWithReuseIdentifier:@"folder" forIndexPath:indexPath];
        NSDictionary *bucket = self.folderBuckets[(NSUInteger)indexPath.item];
        NSArray<LCATAppEntry *> *bEntries = bucket[@"entries"] ?: @[];
        fcell.folderKey = bucket[@"key"];
        NSMutableArray<UIImage *> *miniIcons = [NSMutableArray array];
        NSUInteger maxPreview = MIN((NSUInteger)4, bEntries.count);
        for (NSUInteger i = 0; i < maxPreview; i++) {
            LCATAppEntry *e = bEntries[i];
            LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:e.storageKey];
            UIImage *img = [self resolveCellIconForEntry:e gameConfig:cfg reloadOnAsyncLoad:YES];
            if (img) [miniIcons addObject:img];
        }
        [fcell configureWithTitle:bucket[@"title"] ?: @"文件夹"
                          entries:bEntries
                       iconImages:miniIcons
                       totalCount:bEntries.count
                         settings:s
                       isDarkWall:isDarkWall
                  needsTextShadow:needsTextShadow];
        return fcell;
    }

    LCATBaseAppCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:[self reuseIdForLayout:layout section:indexPath.section] forIndexPath:indexPath];
    LCATAppEntry *entry = [self entryForIndexPath:indexPath];
    if (!entry) return cell;
    LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:entry.storageKey];

    UIImage *icon = [self resolveCellIconForEntry:entry gameConfig:cfg reloadOnAsyncLoad:NO];
    NSString *coverPath = [self preferredCoverPathForConfig:cfg layout:layout];
    UIImage *cover = nil;
    if (coverPath) {
        cover = [self.customAssetCache objectForKey:coverPath];
        if (!cover) [self loadCustomImageAtPath:coverPath maxPx:900.0 forStorageKey:entry.storageKey isCover:YES];
    }

    cell.darkWallContext = isDarkWall;
    cell.needsTextShadowContext = needsTextShadow;
    BOOL usesGridMetrics = (layout == LCATLayoutModeDesktopGrid ||
                            layout == LCATLayoutModeMinimalIcon ||
                            (layout == LCATLayoutModeFeaturedGrid && indexPath.section == 1));
    if (usesGridMetrics) {
        LCATGridMetrics m = LCATComputeGridMetrics(collectionView.bounds.size, isPad, (layout == LCATLayoutModeMinimalIcon), s);
        cell.targetIconSizeOverride = m.iconSize;
    } else {
        cell.targetIconSizeOverride = 0.0;
    }

    BOOL isFocused = (layout == LCATLayoutModeHorizontalCover && indexPath.item == self.focusedIndex);
    [cell configureWithEntry:entry gameConfig:cfg icon:icon cover:cover settings:s isSelected:isFocused];
    __weak typeof(self) weakSelf = self;
    [cell setJiggleEditing:self.jiggleEditMode
                     phase:(CFTimeInterval)(indexPath.item % 5) * 0.055
           showDeleteBadge:(!entry.isShared)
            onDeleteTapped:^{
        [weakSelf confirmRemoveOrHideEntryInJiggle:entry];
    }];
    return cell;
}

- (UICollectionReusableView *)collectionView:(UICollectionView *)collectionView
           viewForSupplementaryElementOfKind:(NSString *)kind
                                 atIndexPath:(NSIndexPath *)indexPath {
    UICollectionReusableView *v = [collectionView dequeueReusableSupplementaryViewOfKind:kind withReuseIdentifier:@"sectionHeader" forIndexPath:indexPath];
    UILabel *lbl = [v viewWithTag:8801];
    if (![lbl isKindOfClass:UILabel.class]) {
        lbl = [UILabel new];
        lbl.tag = 8801;
        lbl.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [v addSubview:lbl];
    }
    BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
    lbl.frame = CGRectMake(isPad ? 22.0 : 16.0, 2.0, MAX(40.0, v.bounds.size.width - (isPad ? 44.0 : 32.0)), MAX(18.0, v.bounds.size.height - 4.0));
    lbl.text = (indexPath.section == 0) ? @"精选应用" : @"全部应用";
    LCATSettingsStore *s = [LCATSettingsStore shared];
    lbl.font = [[LCATFontManager shared] fontOfSize:14.0 weight:UIFontWeightBold];
    if (s.complexBgReadabilityEnabled && self.backgroundEngine.effectiveBackgroundIsDark) {
        lbl.textColor = [UIColor colorWithWhite:0.97 alpha:0.94];
    } else {
        lbl.textColor = [s resolvedTextColor];
    }
    if (s.complexBgReadabilityEnabled && self.backgroundEngine.effectiveBackgroundNeedsTextShadow) {
        lbl.layer.shadowColor = UIColor.blackColor.CGColor;
        lbl.layer.shadowOpacity = self.backgroundEngine.effectiveBackgroundIsDark ? 0.55f : 0.25f;
        lbl.layer.shadowRadius = 3.0;
        lbl.layer.shadowOffset = CGSizeMake(0, 1);
    } else {
        lbl.layer.shadowOpacity = 0.0f;
    }
    return v;
}

- (CGSize)collectionView:(UICollectionView *)collectionView
                  layout:(UICollectionViewLayout *)collectionViewLayout
referenceSizeForHeaderInSection:(NSInteger)section {
    if ([self effectiveLayoutMode] == LCATLayoutModeFeaturedGrid && self.filtered.count > 0) {
        return CGSizeMake(collectionView.bounds.size.width, 28.0);
    }
    return CGSizeZero;
}

- (void)loadCustomImageAtPath:(NSString *)path maxPx:(CGFloat)maxPx forStorageKey:(NSString *)storageKey isCover:(BOOL)isCover {
    if (!path.length || [self.pendingAssetLoads containsObject:path]) return;
    [self.pendingAssetLoads addObject:path];
    __weak typeof(self) weakSelf = self;
    LCATLoadDownsampledImageAsync(path, maxPx, ^(UIImage * _Nullable img) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.pendingAssetLoads removeObject:path];
        if (!img) return;
        NSUInteger cost = (NSUInteger)(img.size.width * img.size.height * 4.0);
        [strongSelf.customAssetCache setObject:img forKey:path cost:cost];
        if ([strongSelf effectiveLayoutMode] == LCATLayoutModeCollectionFolders && !isCover) {
            [strongSelf.collectionView reloadData];
            return;
        }
        for (UICollectionViewCell *vis in strongSelf.collectionView.visibleCells) {
            if ([vis isKindOfClass:LCATBaseAppCell.class] && [((LCATBaseAppCell *)vis).representedKey isEqualToString:storageKey]) {
                if (isCover) [(LCATBaseAppCell *)vis updateCoverImage:img];
                else [(LCATBaseAppCell *)vis updateIconImage:img];
            }
        }
    });
}

- (UIEdgeInsets)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout insetForSectionAtIndex:(NSInteger)section {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATLayoutMode mode = [self effectiveLayoutMode];
    BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
    if (mode == LCATLayoutModeHorizontalCover) {
        return UIEdgeInsetsMake(10, 16, 10, 16);
    }
    if (mode == LCATLayoutModeDesktopGrid) {
        return UIEdgeInsetsMake(12, 16, 22, 16);
    }
    if (mode == LCATLayoutModeBannerTiles || (mode == LCATLayoutModeFeaturedGrid && section == 0)) {
        CGFloat side = isPad ? 20.0 : 14.0;
        return UIEdgeInsetsMake(10.0, side, (mode == LCATLayoutModeFeaturedGrid ? 8.0 : 22.0), side);
    }
    if (mode == LCATLayoutModeCollectionFolders) {
        NSInteger cols = LCATFolderTileColumns(collectionView.bounds.size, isPad);
        CGFloat gap = isPad ? 18.0 : 14.0;
        CGFloat side = isPad ? 24.0 : 16.0;
        CGFloat rawW = floor((collectionView.bounds.size.width - side * 2.0 - gap * (cols - 1)) / cols);
        CGFloat clampedW = MIN(rawW, isPad ? 186.0 : 170.0);
        CGFloat realSide = MAX(14.0, floor((collectionView.bounds.size.width - clampedW * cols - gap * (cols - 1)) * 0.5));
        return UIEdgeInsetsMake(14.0, realSide, 22.0, realSide);
    }
    return UIEdgeInsetsMake(8, isPad ? 20 : 12, 20, isPad ? 20 : 12);
}

- (CGFloat)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout minimumInteritemSpacingForSectionAtIndex:(NSInteger)section {
    LCATLayoutMode mode = [self effectiveLayoutMode];
    BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
    if (mode == LCATLayoutModeBannerTiles || (mode == LCATLayoutModeFeaturedGrid && section == 0)) {
        return isPad ? 14.0 : 10.0;
    }
    if (mode == LCATLayoutModeCollectionFolders) {
        return isPad ? 18.0 : 14.0;
    }
    return [[LCATSettingsStore shared] layoutConfigForMode:mode].itemSpacing;
}

- (CGFloat)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout minimumLineSpacingForSectionAtIndex:(NSInteger)section {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATLayoutMode mode = [self effectiveLayoutMode];
    BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
    if (mode == LCATLayoutModeBannerTiles || (mode == LCATLayoutModeFeaturedGrid && section == 0)) {
        return isPad ? 14.0 : 10.0;
    }
    if (mode == LCATLayoutModeCollectionFolders) {
        return isPad ? 20.0 : 16.0;
    }
    CGFloat sp = [[LCATSettingsStore shared] layoutConfigForMode:mode].itemSpacing;
    return mode == LCATLayoutModeDesktopGrid ? sp + 2.0 : sp;
}

- (CGFloat)horizontalCoverWidthForBounds:(CGRect)b {
    return MAX(120.0, b.size.width - 32.0);
}

- (CGSize)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATLayoutMode mode = [self effectiveLayoutMode];
    CGFloat availW = MAX(100.0, collectionView.bounds.size.width - 24.0);
    LCATLayoutConfig *cfg = [s layoutConfigForMode:mode];
    CGFloat sp = cfg.itemSpacing;
    switch (mode) {
        case LCATLayoutModeDesktopGrid: {
            CGFloat deskW = MAX(100.0, collectionView.bounds.size.width - 32.0);
            // 每行数量按滑杆原值（横屏不再偷偷 +1 顶到上限），图标大小全程有效：卡高随图标走
            NSInteger cols = MAX(1, MIN(6, cfg.columnsPerRow));
            CGFloat w = floor((deskW - sp * (cols - 1)) / cols);
            return CGSizeMake(w, MAX(92.0, cfg.iconSize + 24.0));
        }
        case LCATLayoutModeAnimeCard: {
            NSInteger cols = MAX(1, MIN(6, cfg.columnsPerRow));
            CGFloat w = floor((availW - sp * (cols - 1)) / cols);
            return CGSizeMake(MAX(60.0, w), MAX(144.0, cfg.iconSize + 58.0));
        }
        case LCATLayoutModeHorizontalCover: {
            CGFloat w = [self horizontalCoverWidthForBounds:collectionView.bounds];
            CGFloat h = MAX(120.0, floor((collectionView.bounds.size.height - 20.0 - sp) * 0.5));
            return CGSizeMake(w, h);
        }
        case LCATLayoutModeLargePoster: {
            NSInteger cols = MAX(1, MIN(6, cfg.columnsPerRow));
            CGFloat w = floor((availW - sp * (cols - 1)) / cols);
            return CGSizeMake(MAX(60.0, w), MIN(360.0, MAX(60.0, w) * 1.38));
        }
        case LCATLayoutModeMinimalIcon: {
            NSInteger cols = MAX(1, MIN(6, cfg.columnsPerRow));
            CGFloat w = floor((availW - sp * (cols - 1)) / cols);
            CGFloat nameH = cfg.showAppNames ? cfg.fontSize + 8.0 : 0.0;
            return CGSizeMake(MAX(50.0, w), MAX(52.0, cfg.iconSize + 10.0 + nameH));
        }
        case LCATLayoutModeBannerTiles: {
            BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
            NSInteger cols = LCATBannerTileColumns(collectionView.bounds.size, isPad);
            CGFloat gap = isPad ? 14.0 : 10.0;
            CGFloat side = isPad ? 20.0 : 14.0;
            CGFloat w = floor((collectionView.bounds.size.width - side * 2.0 - gap * (cols - 1)) / cols);
            return CGSizeMake(MAX(200.0, w), isPad ? 104.0 : 94.0);
        }
        case LCATLayoutModeCollectionFolders: {
            BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
            NSInteger cols = LCATFolderTileColumns(collectionView.bounds.size, isPad);
            CGFloat gap = isPad ? 18.0 : 14.0;
            CGFloat baseSide = isPad ? 24.0 : 16.0;
            CGFloat rawW = floor((collectionView.bounds.size.width - baseSide * 2.0 - gap * (cols - 1)) / cols);
            CGFloat w = MIN(rawW, isPad ? 186.0 : 170.0);
            return CGSizeMake(MAX(110.0, w), MAX(138.0, w + 28.0));
        }
        case LCATLayoutModeFeaturedGrid: {
            BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
            if (indexPath.section == 0) {
                NSInteger cols = LCATBannerTileColumns(collectionView.bounds.size, isPad);
                CGFloat gap = isPad ? 14.0 : 10.0;
                CGFloat side = isPad ? 20.0 : 14.0;
                CGFloat w = floor((collectionView.bounds.size.width - side * 2.0 - gap * (cols - 1)) / cols);
                return CGSizeMake(MAX(200.0, w), isPad ? 104.0 : 94.0);
            }
            CGFloat deskW = MAX(100.0, collectionView.bounds.size.width - 32.0);
            NSInteger cols = MAX(1, MIN(6, cfg.columnsPerRow));
            CGFloat w = floor((deskW - sp * (cols - 1)) / cols);
            return CGSizeMake(w, MAX(92.0, cfg.iconSize + 24.0));
        }
        case LCATLayoutModeNativeList:
        default:
            return CGSizeMake(availW, 72.0);
    }
}

#pragma mark - Scrolling, Parallax & Per-Game Auto Background Switch

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if ([self effectiveLayoutMode] != LCATLayoutModeHorizontalCover) {
        [self.backgroundEngine updateScrollParallaxOffset:scrollView.contentOffset.y];
    }
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self updateFocusedHorizontalGameIfNeeded];
}

- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if (!decelerate) [self updateFocusedHorizontalGameIfNeeded];
}

- (void)updateFocusedHorizontalGameIfNeeded {
    if ([self effectiveLayoutMode] != LCATLayoutModeHorizontalCover || self.filtered.count == 0) return;
    CGPoint center = CGPointMake(self.collectionView.contentOffset.x + self.collectionView.bounds.size.width * 0.5,
                                 self.collectionView.bounds.size.height * 0.5);
    NSIndexPath *ip = [self.collectionView indexPathForItemAtPoint:center];
    if (!ip) {
        // Fallback nearest visible item
        CGFloat bestDist = CGFLOAT_MAX;
        for (NSIndexPath *vis in self.collectionView.indexPathsForVisibleItems) {
            UICollectionViewLayoutAttributes *attr = [self.collectionView layoutAttributesForItemAtIndexPath:vis];
            CGFloat d = fabs(attr.center.x - center.x);
            if (d < bestDist) { bestDist = d; ip = vis; }
        }
    }
    if (ip && ip.item != self.focusedIndex && ip.item < (NSInteger)self.filtered.count) {
        self.focusedIndex = ip.item;
        [self updateConsoleDockForFocusedIndex];
        [self.collectionView reloadData];
    }
}

- (void)updateConsoleDockForFocusedIndex {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    if (self.filtered.count == 0) {
        [self.backgroundEngine clearTemporaryGameBackgroundAnimated:YES];
        return;
    }
    NSUInteger idx = (NSUInteger)MAX(0, MIN(self.focusedIndex, (NSInteger)self.filtered.count - 1));
    LCATAppEntry *entry = self.filtered[idx];
    LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:entry.storageKey];
    // 主机坞文案只在横向封面显示；关显示名称时标题/简介一并隐藏
    BOOL showNames = [s layoutConfigForMode:LCATLayoutModeHorizontalCover].showAppNames;
    self.consoleTitleLabel.hidden = !showNames;
    self.consoleBioLabel.hidden = !showNames;
    self.consoleTitleLabel.text = cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;
    self.consoleBioLabel.text = cfg.gameBio.length ? cfg.gameBio : (entry.remark.length ? entry.remark : entry.bundleId);
    // 选中/聚焦自动切换背景与主题色：全部布局生效，不再只有横向封面

    if (s.autoSwitchThemePerGame) {
        NSString *bg = [cfg fullPathForRelativeFile:cfg.detailBackgroundFile]
                    ?: [cfg fullPathForRelativeFile:cfg.landscapeCoverFile]
                    ?: [cfg fullPathForRelativeFile:cfg.portraitCoverFile];
        UIColor *accent = nil;
        if (cfg.themeColorHex.length) {
            accent = [LCATSettingsStore colorFromHex:cfg.themeColorHex fallback:[s resolvedPrimaryColor]];
        } else if (!s.customPrimaryColorHex.length && s.autoGameAccentColor) {
            UIImage *sample = [self resolvedIconForEntry:entry];
            accent = LCATExtractDominantColorForImage(sample, entry.storageKey);
        }
        if (bg || accent) {
            [self.backgroundEngine applyTemporaryGameBackgroundPath:bg themeColor:accent animated:YES];
        } else {
            [self.backgroundEngine clearTemporaryGameBackgroundAnimated:YES];
        }
    } else {
        [self.backgroundEngine clearTemporaryGameBackgroundAnimated:YES];
    }
}

- (nullable UIImage *)resolvedIconForEntry:(LCATAppEntry *)entry {
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
    NSString *custom = [cfg fullPathForRelativeFile:cfg.customIconFile];
    if (custom) {
        UIImage *cImg = [self.customAssetCache objectForKey:custom] ?: [UIImage imageWithContentsOfFile:custom];
        if (cImg) return cImg;
    }
    BOOL darkIcon = [LCATHostBridge isDarkModeIconEnabled];
    return [LCATHostBridge cachedNativeIconForEntry:entry darkMode:darkIcon]
        ?: [LCATHostBridge fastBundleIconForEntry:entry darkMode:darkIcon];
}

#pragma mark - Selection & Game Launch (Zero Artificial Delay!)

- (void)dismissFolderModal {
    UIView *bd = self.folderModalBackdrop;
    if (!bd) return;
    self.folderModalBackdrop = nil;
    UIView *card = [bd viewWithTag:9201];
    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        bd.alpha = 0.0;
        if (card) card.transform = CGAffineTransformMakeScale(0.88, 0.88);
    } completion:^(__unused BOOL finished) {
        [bd removeFromSuperview];
    }];
}

- (nullable LCATAppEntry *)folderEntryForTileTag:(NSInteger)tag {
    for (NSDictionary *b in self.folderBuckets) {
        if ([b[@"key"] isEqualToString:self.folderModalBackdrop.accessibilityIdentifier]) {
            NSArray<LCATAppEntry *> *entries = b[@"entries"];
            if (tag >= 0 && tag < (NSInteger)entries.count) {
                return entries[(NSUInteger)tag];
            }
            break;
        }
    }
    return nil;
}

- (void)handleFolderModalAppTap:(UIControl *)sender {
    LCATAppEntry *entry = [self folderEntryForTileTag:sender.tag];
    [self dismissFolderModal];
    if (entry) {
        if ([LCATSettingsStore shared].openDetailOnTap) {
            [self openGameDetailSheetForEntry:entry];
        } else {
            [self launchEntry:entry containerUUID:nil forceJIT:nil];
        }
    }
}

- (void)handleFolderModalAppLongPress:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    LCATAppEntry *entry = [self folderEntryForTileTag:lp.view.tag];
    if (!entry) return;
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    [self dismissFolderModal];
    [self openGameDetailSheetForEntry:entry];
}

- (void)openFolderModalWithBucket:(NSDictionary *)bucket {
    // 去重：同一文件夹弹窗已开着直接返回，防双路同开一闪就关。
    if (self.folderModalBackdrop &&
        [self.folderModalBackdrop.accessibilityIdentifier isEqualToString:bucket[@"key"]]) return;
    [self dismissFolderModal];
    NSArray<LCATAppEntry *> *bEntries = bucket[@"entries"] ?: @[];
    NSString *title = bucket[@"title"] ?: @"文件夹";
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATThemePreset *preset = [s activePreset];

    UIView *bd = [[UIView alloc] initWithFrame:self.view.bounds];
    bd.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    bd.accessibilityIdentifier = bucket[@"key"];

    UIButton *scrimBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    scrimBtn.frame = bd.bounds;
    scrimBtn.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    scrimBtn.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.42];
    [scrimBtn addTarget:self action:@selector(dismissFolderModal) forControlEvents:UIControlEventTouchUpInside];
    [bd addSubview:scrimBtn];

    [self.view addSubview:bd];
    [self.view bringSubviewToFront:bd];
    self.folderModalBackdrop = bd;

    LCATGlassView *card = [[LCATGlassView alloc] initWithCornerRadius:28.0];
    card.userInteractionEnabled = YES;
    card.tag = 9201;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [card applyThemeWithTint:preset.cardTintColor
                 borderColor:[s resolvedCardBorderColor]
                     opacity:MIN(0.92, MAX(0.55, s.cardOpacity + 0.08))
                      isDark:preset.isDark
                glassEnabled:YES
           preferNativeGlass:s.preferNativeLiquidGlass
              glassIntensity:MAX(0.60, s.glassIntensity)];
    [bd addSubview:card];

    UILabel *titleLbl = [UILabel new];
    titleLbl.translatesAutoresizingMaskIntoConstraints = NO;
    titleLbl.text = [NSString stringWithFormat:@"%@（%lu）", title, (unsigned long)bEntries.count];
    titleLbl.font = [[LCATFontManager shared] fontOfSize:17.5 weight:UIFontWeightBold];
    titleLbl.textColor = [s resolvedTextColor];
    titleLbl.textAlignment = NSTextAlignmentCenter;
    [card.contentView addSubview:titleLbl];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *closeCfg = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIFontWeightMedium];
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:closeCfg] forState:UIControlStateNormal];
    closeBtn.tintColor = [[s resolvedSecondaryTextColor] colorWithAlphaComponent:0.8];
    [closeBtn addTarget:self action:@selector(dismissFolderModal) forControlEvents:UIControlEventTouchUpInside];
    [card.contentView addSubview:closeBtn];

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.showsVerticalScrollIndicator = YES;
    scroll.delaysContentTouches = NO;
    scroll.canCancelContentTouches = YES;
    [card.contentView addSubview:scroll];

    UIStackView *rowsStack = [UIStackView new];
    rowsStack.translatesAutoresizingMaskIntoConstraints = NO;
    rowsStack.axis = UILayoutConstraintAxisVertical;
    rowsStack.spacing = 14.0;
    [scroll addSubview:rowsStack];

    BOOL isPad = (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad);
    NSInteger cols = isPad ? 4 : 3;
    for (NSUInteger i = 0; i < bEntries.count; i += (NSUInteger)cols) {
        UIStackView *row = [UIStackView new];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.distribution = UIStackViewDistributionFillEqually;
        row.spacing = 10.0;
        for (NSInteger c = 0; c < cols; c++) {
            NSUInteger idx = i + (NSUInteger)c;
            if (idx < bEntries.count) {
                LCATAppEntry *entry = bEntries[idx];
                LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:entry.storageKey];
                UIButton *tile = [UIButton buttonWithType:UIButtonTypeCustom];
                tile.tag = (NSInteger)idx;
                [tile.heightAnchor constraintEqualToConstant:92.0].active = YES;
                [tile addTarget:self action:@selector(handleFolderModalAppTap:) forControlEvents:UIControlEventTouchUpInside];
                UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleFolderModalAppLongPress:)];
                [tile addGestureRecognizer:lp];

                LCATIconView *iv = [LCATIconView new];
                iv.translatesAutoresizingMaskIntoConstraints = NO;
                iv.userInteractionEnabled = NO;
                UIImage *img = [self resolveCellIconForEntry:entry gameConfig:cfg reloadOnAsyncLoad:NO];
                UIColor *accent = [s resolvedPrimaryColor];
                [iv configureWithImage:img
                              cacheKey:entry.storageKey
                                accent:accent
                              settings:s
                            isDarkWall:preset.isDark
                              needsJIT:(entry.isJITNeeded && s.showJITBadge)
                              isLocked:entry.isLocked
                           minimalMode:NO];
                [tile addSubview:iv];

                UILabel *lbl = [UILabel new];
                lbl.translatesAutoresizingMaskIntoConstraints = NO;
                lbl.text = cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;
                lbl.font = [[LCATFontManager shared] fontOfSize:11.5 weight:UIFontWeightMedium];
                lbl.textColor = [s resolvedTextColor];
                lbl.textAlignment = NSTextAlignmentCenter;
                lbl.lineBreakMode = NSLineBreakByTruncatingTail;
                lbl.userInteractionEnabled = NO;
                [tile addSubview:lbl];

                [NSLayoutConstraint activateConstraints:@[
                    [iv.topAnchor constraintEqualToAnchor:tile.topAnchor constant:4.0],
                    [iv.centerXAnchor constraintEqualToAnchor:tile.centerXAnchor],
                    [iv.widthAnchor constraintEqualToConstant:58.0],
                    [iv.heightAnchor constraintEqualToConstant:58.0],
                    [lbl.topAnchor constraintEqualToAnchor:iv.bottomAnchor constant:5.0],
                    [lbl.leadingAnchor constraintEqualToAnchor:tile.leadingAnchor constant:2.0],
                    [lbl.trailingAnchor constraintEqualToAnchor:tile.trailingAnchor constant:-2.0]
                ]];
                [row addArrangedSubview:tile];
            } else {
                UIView *spacer = [UIView new];
                spacer.userInteractionEnabled = NO;
                [spacer.heightAnchor constraintEqualToConstant:92.0].active = YES;
                [row addArrangedSubview:spacer];
            }
        }
        [rowsStack addArrangedSubview:row];
    }

    NSInteger rowCount = (NSInteger)((bEntries.count + (NSUInteger)cols - 1) / (NSUInteger)cols);
    CGFloat contentH = MAX(108.0, (CGFloat)rowCount * 92.0 + MAX(0, rowCount - 1) * 14.0);
    CGFloat cardW = isPad ? 420.0 : MIN(340.0, self.view.bounds.size.width - 36.0);
    CGFloat maxScrollH = MIN(contentH, self.view.bounds.size.height * 0.56);
    // 卡片必须给显式高度：LCATGlassView 的 contentView 是 frame 布局
    // （layoutSubviews 里 frame=bounds，无约束钉边），子视图约束传不回
    // 卡片高度，不给高度卡片塌成 0、clipsToBounds 把内容全裁掉，
    // 只剩黑色遮罩。高度 = 上边距16 + 标题约24 + 间距14 + 滚动区 + 下边距16。
    CGFloat cardH = 16.0 + ceil(titleLbl.intrinsicContentSize.height) + 14.0 + maxScrollH + 16.0;

    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:bd.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:bd.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:cardW],
        [card.heightAnchor constraintEqualToConstant:cardH],
        [titleLbl.topAnchor constraintEqualToAnchor:card.contentView.topAnchor constant:16.0],
        [titleLbl.leadingAnchor constraintEqualToAnchor:card.contentView.leadingAnchor constant:44.0],
        [titleLbl.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor constant:-44.0],
        [closeBtn.centerYAnchor constraintEqualToAnchor:titleLbl.centerYAnchor],
        [closeBtn.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor constant:-12.0],
        [closeBtn.widthAnchor constraintEqualToConstant:28.0],
        [closeBtn.heightAnchor constraintEqualToConstant:28.0],
        [scroll.topAnchor constraintEqualToAnchor:titleLbl.bottomAnchor constant:14.0],
        [scroll.leadingAnchor constraintEqualToAnchor:card.contentView.leadingAnchor constant:14.0],
        [scroll.trailingAnchor constraintEqualToAnchor:card.contentView.trailingAnchor constant:-14.0],
        [scroll.bottomAnchor constraintEqualToAnchor:card.contentView.bottomAnchor constant:-16.0],
        [scroll.heightAnchor constraintEqualToConstant:maxScrollH],
        [rowsStack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [rowsStack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [rowsStack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [rowsStack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [rowsStack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor]
    ]];

    [bd bringSubviewToFront:card];
    [bd layoutIfNeeded];
    [self.view bringSubviewToFront:bd];
    bd.alpha = 0.0;
    card.transform = CGAffineTransformMakeScale(0.86, 0.86);
    [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.4 options:0 animations:^{
        bd.alpha = 1.0;
        card.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    // 双指长按恢复手势刚打开微珠设置时，同一组触摸抬起不能顺带
    // 点选/启动手指底下的应用（设置窗为 key window 时启动会让 LC
    // 把设置导航控制器当多任务窗口父控制器，containment 崩溃）。
    if ([LCOrbitHostSettings recoveryGestureRecentlyFired]) return;
    if (self.jiggleEditMode) return;
    LCATLayoutMode mode = [self effectiveLayoutMode];
    if (mode == LCATLayoutModeCollectionFolders) {
        if (indexPath.item >= 0 && indexPath.item < (NSInteger)self.folderBuckets.count) {
            [self openFolderModalWithBucket:self.folderBuckets[(NSUInteger)indexPath.item]];
        }
        return;
    }
    LCATAppEntry *entry = [self entryForIndexPath:indexPath];
    if (!entry) return;
    if (mode == LCATLayoutModeHorizontalCover && indexPath.item != self.focusedIndex) {
        self.focusedIndex = indexPath.item;
        [collectionView scrollToItemAtIndexPath:indexPath atScrollPosition:UICollectionViewScrollPositionCenteredHorizontally animated:YES];
        [self updateConsoleDockForFocusedIndex];
        [collectionView reloadData];
        return;
    }
    // 其他布局点选同样记为选中/聚焦，自动切换背景主题色随之生效；
    // focusedIndex 用 filtered 平坦索引（精选混合桌面分区内 item 会错位）。
    NSUInteger flatIdx = [self.filtered indexOfObject:entry];
    if (flatIdx != NSNotFound) self.focusedIndex = (NSInteger)flatIdx;
    [self updateConsoleDockForFocusedIndex];
    if ([LCATSettingsStore shared].openDetailOnTap) {
        [self openGameDetailSheetForEntry:entry];
    } else {
        [self launchEntry:entry containerUUID:nil forceJIT:nil];
    }
}

- (void)launchEntry:(LCATAppEntry *)entry
                       containerUUID:(nullable NSString *)containerUUID
                            forceJIT:(nullable NSNumber *)forceJIT {
    [self.view endEditing:YES];
    [[LCATSettingsStore shared] recordLaunchForStorageKey:entry.storageKey];

    // 点开直接启动：不播图标放大动画，也不为动画延迟启动。默认
    // 布局（iOS 桌面网格）普通点选对齐坞列表进入效果，走坞同款
    // 宿主窗口滑入展开；其他布局、指定容器/JIT 入口保持原路。
    BOOL preferDock = ([self effectiveLayoutMode] == LCATLayoutModeDesktopGrid &&
                       containerUUID.length == 0 && forceJIT == nil);
    __weak typeof(self) weakSelf = self;
    [LCATHostBridge launchEntry:entry containerUUID:containerUUID forceJIT:forceJIT
        preferDockWindowTransition:preferDock
        completion:^(BOOL accepted, NSString * _Nullable errorMessage) {
        if (!accepted && errorMessage.length) {
            [weakSelf resumeForForeground];
            [weakSelf showAlertTitle:@"无法启动" message:errorMessage];
        }
    }];
}

#pragma mark - Layout & Console Actions

- (void)returnFromNativeMode {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    s.layoutMode = LCATLayoutModeAnimeCard;
    LCATUpdateLayoutButtonIcon(self.layoutIconView, self.layoutButton, LCATLayoutModeAnimeCard);
    // 先把图标这一帧提交上屏，再广播整页刷新，避免刷新重活压住图标。
    [CATransaction flush];
    [s saveAndNotify];
    [self resumeForForeground];
    [self refreshApps];
}

- (UIMenu *)buildLayoutMenu {
    __weak typeof(self) weakSelf = self;
    // 勾选必须每次打开菜单时按当前 layoutMode 现算：UIMenu 是不可变
    // 快照，只建一次再原地改 UIAction.state，系统呈现的仍是建菜单
    // 那刻的勾选（真机：选了大型海报，√ 还打在建菜单时的桌面网格）。
    // 用不缓存的延迟元素，打开时现建全部动作，勾选与枚举值一一对应；
    // 关闭动画中途不替换菜单，图标覆盖层也不受影响。
    UIDeferredMenuElement *deferred =
        [UIDeferredMenuElement elementWithUncachedProvider:^(void (^completion)(NSArray<UIMenuElement *> *)) {
        NSMutableArray<UIAction *> *actions = [NSMutableArray array];
        NSInteger startIdx = LCATIsBuiltInHostManagedMode() ? 1 : 0;
        // 显示顺序倒过来（精选混合桌面在最上、原版列表在最下）；
        // 只改菜单排列，枚举值与已保存布局不变，勾选仍按枚举值对。
        for (NSInteger i = LCATLayoutModeFeaturedGrid; i >= startIdx; i--) {
            NSString *title = [LCATSettingsStore nameForLayoutMode:(LCATLayoutMode)i];
            NSString *iconName = LCATLayoutIconName((LCATLayoutMode)i);
            UIAction *act = [UIAction actionWithTitle:title
                                                image:[UIImage systemImageNamed:iconName]
                                           identifier:nil
                                              handler:^(UIAction *a) {
                LCATSettingsStore *st = [LCATSettingsStore shared];
                st.layoutMode = (LCATLayoutMode)i;
                // 先当帧换图标并提交上屏，再广播整页刷新：广播同步重排
                // 整页，若图标改动压在同一帧事务里等它跑完才呈现，
                // 就会先空圆、过几秒才出图标。
                LCATUpdateLayoutButtonIcon(weakSelf.layoutIconView, weakSelf.layoutButton, (LCATLayoutMode)i);
                [CATransaction flush];
                [st saveAndNotify];
                if (i != LCATLayoutModeNativeList) {
                    [LCATToastBannerView showInView:weakSelf.view symbolName:iconName message:[NSString stringWithFormat:@"已切换为%@", title]];
                }
            }];
            // 勾选按当前生效布局（宿主强制桌面/横屏主机不写回保存值时也对得上）
            act.state = (i == [weakSelf effectiveLayoutMode]) ? UIMenuElementStateOn : UIMenuElementStateOff;
            [actions addObject:act];
        }
        completion(actions);
    }];
    return [UIMenu menuWithTitle:@"启动器布局" children:@[deferred]];
}

- (UIMenu *)buildCategoryManageMenu {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    __weak typeof(self) weakSelf = self;
    UIAction *addAct = [UIAction actionWithTitle:@"新增分类标签…"
                                           image:[UIImage systemImageNamed:@"plus.circle"]
                                      identifier:nil
                                         handler:^(UIAction *a) {
        [weakSelf promptNewCategoryForEntry:nil];
    }];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray arrayWithObject:addAct];
    if (s.customCategories.count > 0) {
        NSMutableArray<UIAction *> *delActions = [NSMutableArray array];
        for (NSString *cat in s.customCategories) {
            UIAction *d = [UIAction actionWithTitle:[NSString stringWithFormat:@"删除「%@」", cat]
                                              image:[UIImage systemImageNamed:@"trash"]
                                         identifier:nil
                                            handler:^(UIAction *a) {
                // 删分类同时清各应用标签，重建同名分类不复活旧归属
                [s deleteCustomCategory:cat];
                [weakSelf filterApps];
                [LCATToastBannerView showInView:weakSelf.view symbolName:@"trash" message:[NSString stringWithFormat:@"已删除分类「%@」", cat]];
            }];
            d.attributes = UIMenuElementAttributesDestructive;
            [delActions addObject:d];
        }
        [items addObject:[UIMenu menuWithTitle:@"删除自定义分类"
                                         image:[UIImage systemImageNamed:@"trash"]
                                    identifier:nil
                                       options:0
                                      children:delActions]];
    }
    return [UIMenu menuWithTitle:@"管理游戏分类" children:items];
}

- (void)promptNewCategoryForEntry:(nullable LCATAppEntry *)assignEntry {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"新增游戏分类" message:nil preferredStyle:LCATGlassAlertStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"例如：Switch / 音游 / Galgame"; }];
    __weak typeof(self) weakSelf = self;
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"添加" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *ok) {
        NSString *name = [al.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (name.length == 0) return;
        if ([LCATSettingsStore isReservedCategoryName:name]) {
            [weakSelf showAlertTitle:@"分类名不可用" message:@"「全部 / 置顶」是内置分类，不能用作自定义分类名，请换一个。"];
            return;
        }
        if (![s.customCategories containsObject:name]) {
            NSMutableArray *arr = [s.customCategories mutableCopy];
            [arr addObject:name];
            s.customCategories = arr;
            [s saveAndNotify];
        }
        if (assignEntry) {
            LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:assignEntry.storageKey];
            cfg.categoryTag = name;
            [s saveGameConfig:cfg];
            [weakSelf filterApps];
        }
        [LCATToastBannerView showInView:weakSelf.view symbolName:@"tag.fill" message:[NSString stringWithFormat:@"已添加分类「%@」", name]];
    }]];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}


- (void)openThemeSettings {
    if (self.presentedViewController) return;

    LCATSettingsViewController *settingsVC = [LCATSettingsViewController new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settingsVC];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    if (nav.sheetPresentationController) {
        nav.sheetPresentationController.detents = @[
            [UISheetPresentationControllerDetent mediumDetent],
            [UISheetPresentationControllerDetent largeDetent]
        ];
        nav.sheetPresentationController.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
        nav.sheetPresentationController.prefersGrabberVisible = YES;
        nav.sheetPresentationController.largestUndimmedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium;
    }
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)launchFocusedConsoleApp {
    if (self.filtered.count == 0) return;
    NSUInteger idx = (NSUInteger)MAX(0, MIN(self.focusedIndex, (NSInteger)self.filtered.count - 1));
    [self launchEntry:self.filtered[idx] containerUUID:nil forceJIT:nil];
}

- (void)editFocusedConsoleApp {
    if (self.filtered.count == 0) return;
    NSUInteger idx = (NSUInteger)MAX(0, MIN(self.focusedIndex, (NSInteger)self.filtered.count - 1));
    [self openGameDetailSheetForEntry:self.filtered[idx]];
}

#pragma mark - Category Pills, Status Pill & Gamepad Navigation

- (NSArray<NSDictionary *> *)categoryDescriptorList {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithObjects:
        @{@"key": @"__all__", @"title": @"全部"},
        @{@"key": @"__pinned__", @"title": @"★ 置顶"},
        nil];
    for (NSString *cat in s.customCategories) {
        if ([cat isKindOfClass:NSString.class] && cat.length > 0) {
            [items addObject:@{@"key": cat, @"title": cat}];
        }
    }
    return items;
}

- (void)rebuildCategoryPills {
    for (UIView *v in [self.categoryStack.arrangedSubviews copy]) {
        [self.categoryStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATThemePreset *preset = [s activePreset];
    NSString *selected = s.selectedCategoryKey ?: @"__all__";

    NSArray<NSDictionary *> *items = [self categoryDescriptorList];
    for (NSUInteger i = 0; i < items.count; i++) {
        NSDictionary *it = items[i];
        BOOL active = [it[@"key"] isEqualToString:selected];
        UIButton *pill = [UIButton buttonWithType:UIButtonTypeSystem];
        [pill setTitle:it[@"title"] forState:UIControlStateNormal];
        pill.contentEdgeInsets = UIEdgeInsetsMake(0, 7, 0, 7);
        // 分类多了宁可横向滑动也不压缩胶囊，避免末尾被挤贴边
        [pill setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [pill setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        pill.titleLabel.font = [[LCATFontManager shared] fontOfSize:12.5 weight:active ? UIFontWeightSemibold : UIFontWeightRegular];
        pill.layer.cornerRadius = 13.0;
        pill.layer.cornerCurve = kCACornerCurveContinuous;
        pill.tag = (NSInteger)i;
        [pill.heightAnchor constraintEqualToConstant:26.0].active = YES;
        // 分类胶囊随主题「按钮样式」：液态玻璃（默认）为原样——选中
        // 玻璃蓝胶囊、未选中透明；其余三式选中/未选中同风格分强弱。
        UIColor *capsuleColor = [s resolvedPrimaryColor]; // 筛选导航跟主题色
        UIColor *pillText = [s resolvedAppInterfaceTextColor];
        pill.layer.shadowOpacity = 0;
        switch (s.buttonStyle) {
            case LCATButtonStyleAnimeRim:
                pill.backgroundColor = preset.isDark
                    ? [UIColor colorWithWhite:0.08 alpha:active ? 0.72 : 0.45]
                    : [UIColor colorWithWhite:1.0 alpha:active ? 0.82 : 0.55];
                pill.layer.borderWidth = active ? 1.5 : 1.0;
                pill.layer.borderColor = [capsuleColor colorWithAlphaComponent:active ? 0.95 : 0.45].CGColor;
                [pill setTitleColor:active ? capsuleColor
                                           : [pillText colorWithAlphaComponent:0.85]
                           forState:UIControlStateNormal];
                break;
            case LCATButtonStyleSoftPastel:
                pill.backgroundColor = [capsuleColor colorWithAlphaComponent:active ? 0.42 : 0.16];
                pill.layer.borderWidth = 0.5;
                pill.layer.borderColor = [capsuleColor colorWithAlphaComponent:active ? 0.55 : 0.28].CGColor;
                [pill setTitleColor:active ? pillText
                                           : [pillText colorWithAlphaComponent:0.85]
                           forState:UIControlStateNormal];
                break;
            case LCATButtonStyleMinimal:
                pill.backgroundColor = UIColor.clearColor;
                pill.layer.borderWidth = 0.0;
                [pill setTitleColor:active ? capsuleColor
                                           : [pillText colorWithAlphaComponent:0.70]
                           forState:UIControlStateNormal];
                break;
            default: // LCATButtonStyleLiquidPill
                if (active) {
                    // 选中分类胶囊液态玻璃，底色默认系统蓝；
                    // 用户设了全局主题主色则跟随主色，无灰底无阴影
                    pill.backgroundColor = UIColor.clearColor;
                    pill.clipsToBounds = YES;
                    LCATGlassView *glass = [[LCATGlassView alloc] initWithCornerRadius:13.0];
                    glass.interactiveGlass = YES;
                    glass.enhancedRim = YES;
                    glass.specularBoost = 1.25;
                    glass.userInteractionEnabled = NO;
                    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                    glass.preserveBorderColor = YES;
                    [glass applyThemeWithTint:capsuleColor borderColor:capsuleColor
                                      opacity:0.55 isDark:preset.isDark
                                 glassEnabled:s.liquidGlassEnabled preferNativeGlass:s.preferNativeLiquidGlass
                               glassIntensity:s.glassIntensity];
                    [pill insertSubview:glass atIndex:0];
                    glass.translatesAutoresizingMaskIntoConstraints = NO;
                    [NSLayoutConstraint activateConstraints:@[
                        [glass.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor],
                        [glass.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor],
                        [glass.topAnchor constraintEqualToAnchor:pill.topAnchor],
                        [glass.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor],
                    ]];
                    [pill bringSubviewToFront:pill.titleLabel];
                    [pill setTitleColor:pillText forState:UIControlStateNormal];
                    pill.layer.borderWidth = 0.0;
                } else {
                    pill.backgroundColor = UIColor.clearColor;
                    [pill setTitleColor:[pillText colorWithAlphaComponent:0.85] forState:UIControlStateNormal];
                    pill.layer.borderWidth = 0.0;
                }
                break;
        }
        [pill addTarget:self action:@selector(categoryPillTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.categoryStack addArrangedSubview:pill];
    }

    UIButton *manage = [UIButton buttonWithType:UIButtonTypeSystem];
    [manage setTitle:@"+ 分类" forState:UIControlStateNormal];
    manage.contentEdgeInsets = UIEdgeInsetsMake(0, 7, 0, 7);
    [manage setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [manage setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    manage.titleLabel.font = [[LCATFontManager shared] fontOfSize:11.5 weight:UIFontWeightRegular];
    manage.layer.cornerRadius = 13.0;
    manage.layer.cornerCurve = kCACornerCurveContinuous;
    // 「+ 分类」跟未选中分类胶囊同风格。
    UIColor *manageColor = [s resolvedPrimaryColor];
    switch (s.buttonStyle) {
        case LCATButtonStyleAnimeRim:
            manage.backgroundColor = preset.isDark ? [UIColor colorWithWhite:0.08 alpha:0.45]
                                                   : [UIColor colorWithWhite:1.0 alpha:0.55];
            manage.layer.borderWidth = 1.0;
            manage.layer.borderColor = [manageColor colorWithAlphaComponent:0.45].CGColor;
            break;
        case LCATButtonStyleSoftPastel:
            manage.backgroundColor = [manageColor colorWithAlphaComponent:0.16];
            manage.layer.borderWidth = 0.5;
            manage.layer.borderColor = [manageColor colorWithAlphaComponent:0.28].CGColor;
            break;
        default:
            manage.backgroundColor = UIColor.clearColor;
            manage.layer.borderWidth = 0.0;
            break;
    }
    [manage setTitleColor:[[s resolvedAppInterfaceTextColor] colorWithAlphaComponent:0.85] forState:UIControlStateNormal];
    [manage.heightAnchor constraintEqualToConstant:26.0].active = YES;
    manage.showsMenuAsPrimaryAction = YES;
    manage.menu = [self buildCategoryManageMenu];
    [self.categoryStack addArrangedSubview:manage];
}

- (void)categoryPillTapped:(UIButton *)btn {
    NSArray<NSDictionary *> *items = [self categoryDescriptorList];
    if (btn.tag < 0 || btn.tag >= (NSInteger)items.count) return;
    LCATSettingsStore *s = [LCATSettingsStore shared];
    s.selectedCategoryKey = items[(NSUInteger)btn.tag][@"key"];
    [s saveAndNotify];
    [self filterApps];
}

- (void)refreshStatusPillText {
    if (self.gamepadNavigator.hasConnectedController) {
        NSString *padName = self.gamepadNavigator.activeControllerName ?: @"手柄";
        self.statusPillLabel.text = [NSString stringWithFormat:@"🎮 %@ · A启动 X详情 Y布局 L1/R1分类", padName];
    } else {
        self.statusPillLabel.text = [LCATHostBridge compactStatusSummaryString];
    }
    [self.view setNeedsLayout];
}

- (void)handleGamepadAction:(LCATGamepadAction)action {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    if (!s.gameControllerEnabled || s.layoutMode == LCATLayoutModeNativeList) return;

    if (action == LCATGamepadActionBackB) {
        if (self.presentedViewController) {
            [self.presentedViewController dismissViewControllerAnimated:YES completion:nil];
        } else if (self.searchField.text.length > 0) {
            self.searchField.text = @"";
            [self filterApps];
        }
        return;
    }
    if (self.presentedViewController) return;

    if (action == LCATGamepadActionLayoutY) {
        NSInteger next = [self effectiveLayoutMode] + 1;
        if (next > LCATLayoutModeMinimalIcon) next = LCATLayoutModeDesktopGrid;
        s.layoutMode = (LCATLayoutMode)next;
        LCATUpdateLayoutButtonIcon(self.layoutIconView, self.layoutButton, (LCATLayoutMode)next);
        [CATransaction flush];
        [s saveAndNotify];
        return;
    }

    if (action == LCATGamepadActionPrevCategoryL1 || action == LCATGamepadActionNextCategoryR1) {
        if (!s.showCategoryBar) return; // 分类栏关时手柄也不切换过滤
        NSArray<NSDictionary *> *items = [self categoryDescriptorList];
        if (items.count == 0) return;
        NSInteger cur = 0;
        for (NSUInteger i = 0; i < items.count; i++) {
            if ([items[i][@"key"] isEqualToString:s.selectedCategoryKey]) { cur = (NSInteger)i; break; }
        }
        NSInteger next = (action == LCATGamepadActionNextCategoryR1) ? (cur + 1) % (NSInteger)items.count : (cur - 1 + (NSInteger)items.count) % (NSInteger)items.count;
        s.selectedCategoryKey = items[(NSUInteger)next][@"key"];
        [s saveAndNotify];
        [self filterApps];
        return;
    }

    if (self.filtered.count == 0) return;
    NSInteger count = (NSInteger)self.filtered.count;
    NSInteger cols = ([self effectiveLayoutMode] == LCATLayoutModeHorizontalCover)
        ? 1 : MAX(1, [s layoutConfigForMode:[self effectiveLayoutMode]].columnsPerRow);

    if (action == LCATGamepadActionLeft) self.focusedIndex = MAX(0, self.focusedIndex - 1);
    else if (action == LCATGamepadActionRight) self.focusedIndex = MIN(count - 1, self.focusedIndex + 1);
    else if (action == LCATGamepadActionUp) self.focusedIndex = MAX(0, self.focusedIndex - cols);
    else if (action == LCATGamepadActionDown) self.focusedIndex = MIN(count - 1, self.focusedIndex + cols);
    else if (action == LCATGamepadActionConfirmA) {
        [self launchEntry:self.filtered[(NSUInteger)self.focusedIndex] containerUUID:nil forceJIT:nil];
        return;
    } else if (action == LCATGamepadActionDetailX) {
        [self openGameDetailSheetForEntry:self.filtered[(NSUInteger)self.focusedIndex]];
        return;
    }

    NSIndexPath *ip = [NSIndexPath indexPathForItem:self.focusedIndex inSection:0];
    UICollectionViewScrollPosition pos = ([self effectiveLayoutMode] == LCATLayoutModeHorizontalCover)
        ? UICollectionViewScrollPositionCenteredHorizontally
        : UICollectionViewScrollPositionCenteredVertically;
    [self.collectionView scrollToItemAtIndexPath:ip atScrollPosition:pos animated:YES];
    [self updateConsoleDockForFocusedIndex];
    [self.collectionView reloadData];
}

- (void)openGameDetailSheetForEntry:(LCATAppEntry *)entry {
    if (self.presentedViewController) return;
    __weak typeof(self) weakSelf = self;
    UIImage *icon = [self resolvedIconForEntry:entry];
    LCATGameDetailSheetViewController *detail = [[LCATGameDetailSheetViewController alloc] initWithAppEntry:entry
                                                                                                 cachedIcon:icon
                                                                                                onLaunchApp:^(NSString * _Nullable cUUID, NSNumber * _Nullable jit) {
        [weakSelf launchEntry:entry containerUUID:cUUID forceJIT:jit];
    } onEditAppear:^{
        [weakSelf openGameDetailEditorForEntry:entry];
    } onQuickRename:^{
        [weakSelf quickRenameEntry:entry];
    } onQuickIcon:^{
        [weakSelf quickChangeIconForEntry:entry];
    } onPickCategory:^{
        [weakSelf assignCategoryForEntry:entry];
    }];
    detail.onStateChanged = ^{
        [weakSelf refreshApps];
    };
    detail.modalPresentationStyle = UIModalPresentationPageSheet;
    if (detail.sheetPresentationController) {
        detail.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent largeDetent]];
        detail.sheetPresentationController.prefersGrabberVisible = YES;
    }
    [self presentViewController:detail animated:YES completion:nil];
}

#pragma mark - iOS SpringBoard Jiggle Edit Mode

- (void)updateEditingButtonsVisibility {
    BOOL editing = self.jiggleEditMode;
    BOOL native = (!LCATIsBuiltInHostManagedMode() &&
                   [LCATSettingsStore shared].layoutMode == LCATLayoutModeNativeList);
    self.doneEditingButton.hidden = !editing;
    // 左下角主题圆按钮：编辑模式与原生列表模式都不显示
    self.settingsButton.hidden = editing || native;
    self.layoutButton.hidden = native;
    self.layoutIconView.hidden = native;
}

- (void)enterJiggleEditMode {
    if (self.jiggleEditMode) return;
    self.jiggleEditMode = YES;
    [self updateEditingButtonsVisibility];
    for (UICollectionViewCell *c in self.collectionView.visibleCells) {
        NSIndexPath *ip = [self.collectionView indexPathForCell:c];
        LCATAppEntry *entry = [self entryForIndexPath:ip];
        if ([c isKindOfClass:LCATBaseAppCell.class] && entry) {
            __weak typeof(self) weakSelf = self;
            [(LCATBaseAppCell *)c setJiggleEditing:YES
                                             phase:(CFTimeInterval)(ip.item % 5) * 0.055
                                   showDeleteBadge:(!entry.isShared)
                                    onDeleteTapped:^{
                [weakSelf confirmRemoveOrHideEntryInJiggle:entry];
            }];
        }
    }
    [LCATToastBannerView showInView:self.view symbolName:@"apps.iphone" message:@"主屏幕编辑模式 · 拖动图标排序，点右上角完成"];
}

- (void)exitJiggleEditMode {
    if (!self.jiggleEditMode) return;
    self.jiggleEditMode = NO;
    [self updateEditingButtonsVisibility];
    for (UICollectionViewCell *c in self.collectionView.visibleCells) {
        if ([c isKindOfClass:LCATBaseAppCell.class]) {
            [(LCATBaseAppCell *)c setJiggleEditing:NO phase:0 showDeleteBadge:NO onDeleteTapped:nil];
        }
    }
}

- (void)handleCollectionBackgroundTap:(UITapGestureRecognizer *)tap {
    if (!self.jiggleEditMode) return;
    CGPoint pt = [tap locationInView:self.collectionView];
    if (![self.collectionView indexPathForItemAtPoint:pt]) {
        [self exitJiggleEditMode];
    }
}

- (void)confirmRemoveOrHideEntryInJiggle:(LCATAppEntry *)entry {
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
    NSString *name = cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:[NSString stringWithFormat:@"移除「%@」？", name]
                                                                message:@"可选择仅从主屏幕隐藏（隐藏会同时锁定，取消隐藏会同时解锁），或彻底卸载应用。"
                                                         preferredStyle:LCATGlassAlertStyleAlert];
    __weak typeof(self) weakSelf = self;
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"从主屏幕隐藏" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        NSError *err = nil;
        if ([LCATHostBridge setEntry:entry hidden:YES error:&err]) {
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCAppHiddenStateChanged" object:@"launcher"];
            [weakSelf refreshApps];
            [LCATToastBannerView showInView:weakSelf.view symbolName:@"eye.slash.fill" message:[NSString stringWithFormat:@"已隐藏「%@」", name]];
        } else {
            [weakSelf showAlertTitle:@"隐藏失败" message:err.localizedDescription ?: @"无法写入 LCAppInfo.plist"];
        }
    }]];
    if (!entry.isShared) {
        [al addAction:[LCATGlassAlertAction actionWithTitle:@"卸载应用…" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
            [weakSelf confirmUninstallEntry:entry];
        }]];
    }
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

#pragma mark - Native iOS 26 Liquid Glass Context Menu (UIContextMenu)

- (nullable UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
               contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)indexPath
                                                    point:(CGPoint)point {
    if (self.jiggleEditMode) return nil;
    if ([self effectiveLayoutMode] == LCATLayoutModeCollectionFolders) return nil;
    // 长按索引必须以手指实际落点/ cell 实际显示为准，不能直接拿
    // indexPath.item 查 filtered：精选混合桌面 section 1 有分区偏移
    // （entryForIndexPath 已处理），且真机出现过长按选中上一个应用
    // 的错位。先按落点反查 indexPath，再用 cell 的 representedKey
    // 在 filtered 里对位，两者都对不上才回退 entryForIndexPath。
    NSIndexPath *pointIP = [collectionView indexPathForItemAtPoint:point];
    NSIndexPath *resolvedIP = pointIP ?: indexPath;
    LCATAppEntry *entry = nil;
    UICollectionViewCell *pressedCell = [collectionView cellForItemAtIndexPath:resolvedIP];
    if ([pressedCell isKindOfClass:LCATBaseAppCell.class]) {
        NSString *shownKey = ((LCATBaseAppCell *)pressedCell).representedKey;
        if (shownKey.length) {
            for (LCATAppEntry *candidate in self.filtered) {
                if ([candidate.storageKey isEqualToString:shownKey]) { entry = candidate; break; }
            }
        }
    }
    if (!entry) entry = [self entryForIndexPath:resolvedIP];
    if (!entry) return nil;
    // 长按聚焦同样触发选中游戏自动切换背景主题色（全部布局）；
    // focusedIndex 是 filtered 平坦索引，不能用分区内 item。
    NSUInteger flatIdx = [self.filtered indexOfObject:entry];
    if (flatIdx != NSNotFound) self.focusedIndex = (NSInteger)flatIdx;
    [self updateConsoleDockForFocusedIndex];
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:entry.storageKey
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu * _Nullable(NSArray<UIMenuElement *> *suggestedActions) {
        return [weakSelf buildContextMenuForEntry:entry inDock:NO];
    }];
}

- (nullable UITargetedPreview *)targetedContextPreviewForConfiguration:(UIContextMenuConfiguration *)configuration {
    id rawId = configuration.identifier;
    NSString *key = [rawId isKindOfClass:NSString.class] ? (NSString *)rawId : nil;
    if (key.length == 0) return nil;
    for (UICollectionViewCell *c in self.collectionView.visibleCells) {
        if ([c isKindOfClass:LCATBaseAppCell.class] && [((LCATBaseAppCell *)c).representedKey isEqualToString:key]) {
            LCATBaseAppCell *cell = (LCATBaseAppCell *)c;
            UIView *target = [cell contextMenuPreviewTargetView];
            if (!target.window) return nil;
            UIPreviewParameters *params = [UIPreviewParameters new];
            params.backgroundColor = UIColor.clearColor;
            params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:target.bounds
                                                            cornerRadius:[cell contextMenuPreviewCornerRadius]];
            return [[UITargetedPreview alloc] initWithView:target parameters:params];
        }
    }
    return nil;
}

- (nullable UITargetedPreview *)collectionView:(UICollectionView *)collectionView
    previewForHighlightingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration {
    return [self targetedContextPreviewForConfiguration:configuration];
}

- (nullable UITargetedPreview *)collectionView:(UICollectionView *)collectionView
      previewForDismissingContextMenuWithConfiguration:(UIContextMenuConfiguration *)configuration {
    return [self targetedContextPreviewForConfiguration:configuration];
}

- (void)confirmResetGameAppearanceForEntry:(LCATAppEntry *)entry {
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
    NSString *name = cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:[NSString stringWithFormat:@"恢复「%@」默认外观？", name]
        message:@"将删除该应用的全部自定义：自定义名称、图标/封面、主题色、简介，分类标签与置顶也会一并清除，游玩次数与最近游玩记录同样删除。此操作不可恢复（不影响应用本体与存档）。"
        preferredStyle:LCATGlassAlertStyleAlert];
    __weak typeof(self) weakSelf = self;
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"恢复默认外观" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
        [[LCATSettingsStore shared] resetGameConfigForStorageKey:entry.storageKey];
        [weakSelf filterApps];
        [LCATToastBannerView showInView:weakSelf.view symbolName:@"arrow.counterclockwise" message:@"已恢复默认外观"];
    }]];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

- (UIMenu *)buildContextMenuForEntry:(LCATAppEntry *)entry inDock:(BOOL)inDock {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:entry.storageKey];
    NSString *title = cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;
    __weak typeof(self) weakSelf = self;

    // Group 1: Quick Launch, Persistent JIT Toggle & Detail Sheet
    UIAction *launchAct = [UIAction actionWithTitle:@"立即启动"
                                              image:[UIImage systemImageNamed:@"play.fill"]
                                         identifier:nil
                                            handler:^(UIAction *a) {
        [weakSelf launchEntry:entry containerUUID:nil forceJIT:nil];
    }];
    NSString *jitToggleTitle = entry.is32Bit
        ? @"默认 JIT：已开启（32位必需）"
        : (entry.isJITNeeded ? @"关闭默认 JIT（当前已开）" : @"开启默认 JIT（当前已关）");
    UIAction *jitToggle = [UIAction actionWithTitle:jitToggleTitle
                                              image:[UIImage systemImageNamed:entry.isJITNeeded ? @"bolt.circle.fill" : @"bolt.slash.circle"]
                                         identifier:nil
                                            handler:^(UIAction *a) {
        NSError *err = nil;
        BOOL nextJIT = !entry.isJITNeeded;
        if ([LCATHostBridge setEntry:entry jitNeeded:nextJIT error:&err]) {
            [weakSelf refreshApps];
            [LCATToastBannerView showInView:weakSelf.view
                                 symbolName:nextJIT ? @"bolt.fill" : @"bolt.slash"
                                    message:nextJIT ? [NSString stringWithFormat:@"已开启「%@」默认 JIT（立即生效）", title]
                                                    : [NSString stringWithFormat:@"已关闭「%@」默认 JIT（立即生效）", title]];
        } else {
            [weakSelf showAlertTitle:@"无法切换 JIT" message:err.localizedDescription ?: @"写入 LCAppInfo.plist 失败"];
        }
    }];
    jitToggle.state = entry.isJITNeeded ? UIMenuElementStateOn : UIMenuElementStateOff;
    if (entry.is32Bit) {
        jitToggle.attributes = UIMenuElementAttributesDisabled;
    }
    UIAction *jitAct = [UIAction actionWithTitle:@"单次以 JIT 启动"
                                           image:[UIImage systemImageNamed:@"bolt.fill"]
                                      identifier:nil
                                         handler:^(UIAction *a) {
        [weakSelf launchEntry:entry containerUUID:nil forceJIT:@YES];
    }];
    UIAction *detailAct = [UIAction actionWithTitle:@"游戏详情与设置"
                                              image:[UIImage systemImageNamed:@"info.circle"]
                                         identifier:nil
                                            handler:^(UIAction *a) {
        [weakSelf openGameDetailSheetForEntry:entry];
    }];
    UIMenu *launchGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[launchAct, jitToggle, jitAct, detailAct]];

    // Group 2: SpringBoard Organize + Appearance + Categories
    NSMutableArray<UIMenuElement *> *orgItems = [NSMutableArray array];

    BOOL canEditHome = (self.searchField.text.length == 0 && (!s.showCategoryBar || [s.selectedCategoryKey isEqualToString:@"__all__"]) && [self effectiveLayoutMode] != LCATLayoutModeHorizontalCover);
    if (canEditHome) {
        [orgItems addObject:[UIAction actionWithTitle:@"编辑主屏幕"
                                                image:[UIImage systemImageNamed:@"apps.iphone"]
                                           identifier:nil
                                              handler:^(UIAction *a) {
            [weakSelf enterJiggleEditMode];
        }]];
    }

    NSString *pinTitle = cfg.isPinned ? @"取消置顶" : @"置顶常玩";
    [orgItems addObject:[UIAction actionWithTitle:pinTitle
                                            image:[UIImage systemImageNamed:cfg.isPinned ? @"pin.slash" : @"pin"]
                                       identifier:nil
                                          handler:^(UIAction *a) {
        LCATGameCustomConfig *fresh = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
        fresh.isPinned = !fresh.isPinned;
        [[LCATSettingsStore shared] saveGameConfig:fresh];
        [weakSelf filterApps];
        [LCATToastBannerView showInView:weakSelf.view
                             symbolName:fresh.isPinned ? @"pin.fill" : @"pin.slash"
                                message:fresh.isPinned ? [NSString stringWithFormat:@"已置顶「%@」", title] : [NSString stringWithFormat:@"已取消置顶「%@」", title]];
    }]];

    // Submenu: Appearance (Icon / Name / Full Cover Editor / Reset)
    UIAction *chgIcon = [UIAction actionWithTitle:@"更换图标" image:[UIImage systemImageNamed:@"app.badge"] identifier:nil handler:^(UIAction *a) {
        [weakSelf quickChangeIconForEntry:entry];
    }];
    UIAction *chgName = [UIAction actionWithTitle:@"更换名称" image:[UIImage systemImageNamed:@"pencil"] identifier:nil handler:^(UIAction *a) {
        [weakSelf quickRenameEntry:entry];
    }];
    UIAction *editFull = [UIAction actionWithTitle:@"专属封面 / 主题色 / 简介" image:[UIImage systemImageNamed:@"photo.on.rectangle.angled"] identifier:nil handler:^(UIAction *a) {
        [weakSelf openGameDetailEditorForEntry:entry];
    }];
    UIAction *resetApp = [UIAction actionWithTitle:@"恢复默认外观" image:[UIImage systemImageNamed:@"arrow.counterclockwise"] identifier:nil handler:^(UIAction *a) {
        [weakSelf confirmResetGameAppearanceForEntry:entry];
    }];
    resetApp.attributes = UIMenuElementAttributesDestructive;
    [orgItems addObject:[UIMenu menuWithTitle:@"外观与名称"
                                        image:[UIImage systemImageNamed:@"paintbrush"]
                                   identifier:nil
                                      options:0
                                     children:@[chgIcon, chgName, editFull, resetApp]]];

    // Submenu: Categories (inline selection with checkmarks!)
    NSMutableArray<UIMenuElement *> *catActions = [NSMutableArray array];
    for (NSString *cat in s.customCategories) {
        UIAction *ca = [UIAction actionWithTitle:cat image:[UIImage systemImageNamed:@"tag"] identifier:nil handler:^(UIAction *a) {
            LCATGameCustomConfig *fresh = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
            fresh.categoryTag = cat;
            [[LCATSettingsStore shared] saveGameConfig:fresh];
            [weakSelf filterApps];
            [LCATToastBannerView showInView:weakSelf.view symbolName:@"tag.fill" message:[NSString stringWithFormat:@"已归入「%@」", cat]];
        }];
        ca.state = [cat isEqualToString:cfg.categoryTag] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [catActions addObject:ca];
    }
    if (cfg.categoryTag.length) {
        UIAction *rmCat = [UIAction actionWithTitle:@"移出分类" image:[UIImage systemImageNamed:@"tag.slash"] identifier:nil handler:^(UIAction *a) {
            LCATGameCustomConfig *fresh = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
            fresh.categoryTag = nil;
            [[LCATSettingsStore shared] saveGameConfig:fresh];
            [weakSelf filterApps];
        }];
        rmCat.attributes = UIMenuElementAttributesDestructive;
        [catActions addObject:rmCat];
    }
    [catActions addObject:[UIAction actionWithTitle:@"新建分类…" image:[UIImage systemImageNamed:@"plus"] identifier:nil handler:^(UIAction *a) {
        [weakSelf promptNewCategoryForEntry:entry];
    }]];
    NSString *catMenuTitle = cfg.categoryTag.length ? [NSString stringWithFormat:@"分类：%@", cfg.categoryTag] : @"分配游戏分类";
    [orgItems addObject:[UIMenu menuWithTitle:catMenuTitle image:[UIImage systemImageNamed:@"tag"] identifier:nil options:0 children:catActions]];

    UIMenu *orgGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:orgItems];

    // Group 3: Tweak Folder, JIT Toggle, Containers & Files
    NSMutableArray<UIMenuElement *> *fileItems = [NSMutableArray array];

    // Direct Tweak Folder selector (no need to switch back to native list!)
    NSArray<NSString *> *tweakFolders = [LCATHostBridge availableTweakFolders];
    NSMutableArray<UIAction *> *tweakActions = [NSMutableArray array];
    UIAction *noneTweak = [UIAction actionWithTitle:@"None（不使用单游戏模块）"
                                              image:[UIImage systemImageNamed:@"nosign"]
                                         identifier:nil
                                            handler:^(UIAction *a) {
        NSError *err = nil;
        if ([LCATHostBridge setEntry:entry tweakFolder:nil error:&err]) {
            [weakSelf refreshApps];
            [LCATToastBannerView showInView:weakSelf.view symbolName:@"wrench" message:@"已设为不使用模块文件夹"];
        }
    }];
    noneTweak.state = (entry.tweakFolder.length == 0) ? UIMenuElementStateOn : UIMenuElementStateOff;
    [tweakActions addObject:noneTweak];
    for (NSString *tf in tweakFolders) {
        UIAction *ta = [UIAction actionWithTitle:tf
                                           image:[UIImage systemImageNamed:@"wrench.and.screwdriver"]
                                      identifier:nil
                                         handler:^(UIAction *a) {
            NSError *err = nil;
            if ([LCATHostBridge setEntry:entry tweakFolder:tf error:&err]) {
                [weakSelf refreshApps];
                [LCATToastBannerView showInView:weakSelf.view symbolName:@"wrench.and.screwdriver.fill" message:[NSString stringWithFormat:@"模块文件夹已设为「%@」", tf]];
            }
        }];
        ta.state = [tf isEqualToString:entry.tweakFolder] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [tweakActions addObject:ta];
    }
    NSString *tfMenuTitle = entry.tweakFolder.length ? [NSString stringWithFormat:@"模块文件夹：%@", entry.tweakFolder] : @"配置模块文件夹 (None)";
    [fileItems addObject:[UIMenu menuWithTitle:tfMenuTitle
                                         image:[UIImage systemImageNamed:@"wrench.and.screwdriver"]
                                    identifier:nil
                                       options:0
                                      children:tweakActions]];

    // Direct JIT Launch Script selector；32 位也可查看/清除当前脚本
    if (YES) {
        NSString *curScript = entry.jitLaunchScriptJs ?: @"";
        UIAction *defScript = [UIAction actionWithTitle:@"默认 (universal.js)"
                                                  image:[UIImage systemImageNamed:@"sparkles"]
                                             identifier:nil
                                                handler:^(UIAction *a) {
            if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:nil error:nil]) {
                [weakSelf refreshApps];
                [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.text.fill" message:@"JIT 脚本已设为默认 (universal.js)"];
            }
        }];
        defScript.state = (curScript.length == 0) ? UIMenuElementStateOn : UIMenuElementStateOff;

        UIAction *autoScript = [UIAction actionWithTitle:@"自动匹配 (StikDebug 规则)"
                                                  image:[UIImage systemImageNamed:@"wand.and.stars"]
                                             identifier:nil
                                                handler:^(UIAction *a) {
            if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:@"auto" error:nil]) {
                [weakSelf refreshApps];
                [LCATToastBannerView showInView:weakSelf.view symbolName:@"wand.and.stars" message:@"JIT 脚本已设为自动匹配 (StikDebug 规则)"];
            }
        }];
        autoScript.state = [curScript isEqualToString:@"auto"] ? UIMenuElementStateOn : UIMenuElementStateOff;

        UIAction *univScript = [UIAction actionWithTitle:@"universal.js"
                                                   image:[UIImage systemImageNamed:@"doc.text"]
                                              identifier:nil
                                                 handler:^(UIAction *a) {
            if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:@"/Frameworks/StikJIT.framework/universal.js" error:nil]) {
                [weakSelf refreshApps];
                [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.text.fill" message:@"JIT 脚本已设为 universal.js"];
            }
        }];
        univScript.state = [curScript isEqualToString:@"/Frameworks/StikJIT.framework/universal.js"] ? UIMenuElementStateOn : UIMenuElementStateOff;

        UIAction *legacyScript = [UIAction actionWithTitle:@"legacy.js"
                                                     image:[UIImage systemImageNamed:@"doc.text"]
                                                identifier:nil
                                                   handler:^(UIAction *a) {
            if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:@"/Frameworks/StikJIT.framework/legacy.js" error:nil]) {
                [weakSelf refreshApps];
                [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.text.fill" message:@"JIT 脚本已设为 legacy.js"];
            }
        }];
        legacyScript.state = [curScript isEqualToString:@"/Frameworks/StikJIT.framework/legacy.js"] ? UIMenuElementStateOn : UIMenuElementStateOff;

        UIAction *geodeScript = [UIAction actionWithTitle:@"Geode.js"
                                                   image:[UIImage systemImageNamed:@"doc.text"]
                                              identifier:nil
                                                 handler:^(UIAction *a) {
            if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:@"/Geode.js" error:nil]) {
                [weakSelf refreshApps];
                [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.text.fill" message:@"JIT 脚本已设为 Geode.js"];
            }
        }];
        geodeScript.state = [curScript isEqualToString:@"/Geode.js"] ? UIMenuElementStateOn : UIMenuElementStateOff;

        UIAction *maciOSScript = [UIAction actionWithTitle:@"maciOS.js"
                                                    image:[UIImage systemImageNamed:@"doc.text"]
                                               identifier:nil
                                                  handler:^(UIAction *a) {
            if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:@"/maciOS.js" error:nil]) {
                [weakSelf refreshApps];
                [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.text.fill" message:@"JIT 脚本已设为 maciOS.js"];
            }
        }];
        maciOSScript.state = [curScript isEqualToString:@"/maciOS.js"] ? UIMenuElementStateOn : UIMenuElementStateOff;

        UIAction *importScript = [UIAction actionWithTitle:@"从「文件」导入自定义 .js…"
                                                     image:[UIImage systemImageNamed:@"folder.badge.plus"]
                                                identifier:nil
                                                   handler:^(UIAction *a) {
            weakSelf.pendingJITScriptEntry = entry;
            UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJavaScript] asCopy:YES];
            doc.allowsMultipleSelection = NO;
            doc.delegate = weakSelf;
            [weakSelf presentViewController:doc animated:YES completion:nil];
        }];

        NSString *scriptMenuTitle = [NSString stringWithFormat:@"JIT 脚本：%@", [LCATHostBridge displayLabelForJITScript:entry.jitLaunchScriptJs]];
        NSArray<UIMenuElement *> *scriptChildren;
        if (entry.is32Bit) {
            // 32 位：可查看当前脚本、可清除回默认，不提供切换到其他脚本
            UIAction *viewScript = [UIAction actionWithTitle:[NSString stringWithFormat:@"当前脚本：%@", [LCATHostBridge displayLabelForJITScript:entry.jitLaunchScriptJs]]
                                                       image:[UIImage systemImageNamed:@"doc.text"]
                                                  identifier:nil
                                                     handler:^(UIAction *a) {}];
            viewScript.attributes = UIMenuElementAttributesDisabled;
            UIAction *clearScript = [UIAction actionWithTitle:@"清除脚本（恢复默认）"
                                                        image:[UIImage systemImageNamed:@"trash"]
                                                   identifier:nil
                                                      handler:^(UIAction *a) {
                if ([LCATHostBridge setEntry:entry jitLaunchScriptJs:nil error:nil]) {
                    [weakSelf refreshApps];
                    [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.text.fill" message:@"JIT 脚本已清除，恢复默认"];
                }
            }];
            clearScript.attributes = UIMenuElementAttributesDestructive;
            if (curScript.length == 0) clearScript.attributes |= UIMenuElementAttributesDisabled;
            scriptChildren = @[viewScript, clearScript];
        } else {
            scriptChildren = @[defScript, autoScript, univScript, legacyScript, geodeScript, maciOSScript, importScript];
        }
        [fileItems addObject:[UIMenu menuWithTitle:scriptMenuTitle
                                             image:[UIImage systemImageNamed:@"doc.text"]
                                        identifier:nil
                                           options:0
                                          children:scriptChildren]];
    }

    if (entry.containers.count > 1) {
        NSMutableArray<UIAction *> *cActs = [NSMutableArray array];
        for (NSDictionary *c in entry.containers) {
            if (![c isKindOfClass:NSDictionary.class]) continue;
            NSString *cname = [c[@"name"] isKindOfClass:NSString.class] ? c[@"name"] : @"容器";
            NSString *folder = [c[@"folderName"] isKindOfClass:NSString.class] ? c[@"folderName"] : nil;
            if (folder.length == 0) continue;
            UIAction *ca = [UIAction actionWithTitle:cname image:[UIImage systemImageNamed:@"shippingbox"] identifier:nil handler:^(UIAction *a) {
                [weakSelf launchEntry:entry containerUUID:folder forceJIT:nil];
            }];
            ca.state = [folder isEqualToString:entry.dataUUID] ? UIMenuElementStateOn : UIMenuElementStateOff;
            [cActs addObject:ca];
        }
        if (cActs.count > 0) {
            [fileItems addObject:[UIMenu menuWithTitle:@"切换数据容器启动"
                                                 image:[UIImage systemImageNamed:@"shippingbox"]
                                            identifier:nil
                                               options:0
                                              children:cActs]];
        }
    }

    UIAction *openData = [UIAction actionWithTitle:@"打开数据文件夹" image:[UIImage systemImageNamed:@"folder"] identifier:nil handler:^(UIAction *a) {
        [weakSelf openDataFolderForEntry:entry];
    }];
    UIAction *openBundle = [UIAction actionWithTitle:@"打开应用包目录 (.app)" image:[UIImage systemImageNamed:@"doc.zipper"] identifier:nil handler:^(UIAction *a) {
        [LCATHostBridge openAppBundleFolderForEntry:entry completion:^(BOOL opened, NSString * _Nullable msg, NSString * _Nullable path) {
            if (opened) return;
            LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"应用包目录" message:msg ?: @"无法跳转" preferredStyle:LCATGlassAlertStyleAlert];
            if (path.length) {
                [al addAction:[LCATGlassAlertAction actionWithTitle:@"复制路径" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *c) {
                    UIPasteboard.generalPasteboard.string = path;
                    [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.on.doc" message:@"已复制目录路径"];
                }]];
            }
            [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
            [weakSelf presentViewController:al animated:YES completion:nil];
        }];
    }];
    UIAction *copyURL = [UIAction actionWithTitle:[LCATHostBridge localizedHostStringForKey:@"lc.appBanner.copyLaunchUrl" fallback:@"复制启动 URL"]
                                            image:[UIImage systemImageNamed:@"link"]
                                       identifier:nil
                                          handler:^(UIAction *a) {
        NSString *u = [LCATHostBridge launchURLStringForEntry:entry containerUUID:nil forceJIT:nil];
        if (u.length) {
            UIPasteboard.generalPasteboard.string = u;
            [LCATToastBannerView showInView:weakSelf.view symbolName:@"link" message:@"已复制启动 URL"];
        }
    }];
    UIAction *saveIconAct = [UIAction actionWithTitle:[LCATHostBridge localizedHostStringForKey:@"lc.appBanner.saveAppIcon" fallback:@"保存应用图标"]
                                                image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                                           identifier:nil
                                              handler:^(UIAction *a) {
        [LCATHostBridge saveAppIconForEntry:entry fromViewController:weakSelf completionError:^(NSString * _Nullable errorMessage) {
            if (errorMessage.length) {
                [weakSelf showAlertTitle:@"保存应用图标失败" message:errorMessage];
            }
        }];
    }];
    UIAction *appClipAct = [UIAction actionWithTitle:[LCATHostBridge localizedHostStringForKey:@"lc.appBanner.createAppClip" fallback:@"创建应用剪辑"]
                                               image:[UIImage systemImageNamed:@"appclip"]
                                          identifier:nil
                                             handler:^(UIAction *a) {
        [LCATHostBridge createAppClipForEntry:entry containerUUID:nil fromViewController:weakSelf completionError:^(NSString * _Nullable errorMessage) {
            if (errorMessage.length) {
                [weakSelf showAlertTitle:@"创建应用剪辑失败" message:errorMessage];
            }
        }];
    }];
    [fileItems addObject:[UIMenu menuWithTitle:[LCATHostBridge localizedHostStringForKey:@"lc.appBanner.addToHomeScreen" fallback:@"添加到主屏幕"]
                                         image:[UIImage systemImageNamed:@"plus.app"]
                                    identifier:nil
                                       options:0
                                      children:@[copyURL, saveIconAct, appClipAct]]];
    [fileItems addObject:[UIMenu menuWithTitle:@"文件与链接"
                                         image:[UIImage systemImageNamed:@"folder"]
                                    identifier:nil
                                       options:0
                                      children:@[openData, openBundle]]];
    UIMenu *fileGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:fileItems];

    // Group 4: Hide / Uninstall
    NSMutableArray<UIAction *> *dangerItems = [NSMutableArray array];
    // 菜单按实时读盘状态显示：entry 是扫描时的旧值，坞里改过隐藏后
    // 旧值会让被误藏的应用仍显示「隐藏应用」而无处取消。
    BOOL currentlyHidden = [LCATHostBridge currentHiddenForEntry:entry];
    [dangerItems addObject:[UIAction actionWithTitle:currentlyHidden ? @"取消隐藏（同时解锁）" : @"隐藏应用（同时锁定）"
                                               image:[UIImage systemImageNamed:currentlyHidden ? @"eye" : @"eye.slash"]
                                          identifier:nil
                                             handler:^(UIAction *a) {
        NSError *err = nil;
        BOOL targetHidden = ![LCATHostBridge currentHiddenForEntry:entry];
        if ([LCATHostBridge setEntry:entry hidden:targetHidden error:&err]) {
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCAppHiddenStateChanged" object:@"launcher"];
            [weakSelf refreshApps];
            // setEntry 已把 entry.isHidden 改成新值，提示必须按目标状态写，
            // 以前按改后的值判断，隐藏提示“已取消隐藏”、恢复提示“已隐藏”。
            [LCATToastBannerView showInView:weakSelf.view symbolName:targetHidden ? @"eye.slash" : @"eye" message:targetHidden ? @"已隐藏并锁定应用" : @"已取消隐藏并解锁"];
        } else {
            [weakSelf showAlertTitle:@"操作失败" message:err.localizedDescription ?: @"无法写入 LCAppInfo.plist"];
        }
    }]];
    if (!entry.isShared) {
        UIAction *uninst = [UIAction actionWithTitle:@"卸载应用"
                                               image:[UIImage systemImageNamed:@"trash"]
                                          identifier:nil
                                             handler:^(UIAction *a) {
            [weakSelf confirmUninstallEntry:entry];
        }];
        uninst.attributes = UIMenuElementAttributesDestructive;
        [dangerItems addObject:uninst];
    }
    UIMenu *dangerGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:dangerItems];

    NSString *menuHeader = cfg.playCount > 0
        ? [NSString stringWithFormat:@"%@（已玩 %lu 次）", title, (unsigned long)cfg.playCount]
        : title;
    return [UIMenu menuWithTitle:menuHeader children:@[launchGroup, orgGroup, fileGroup, dangerGroup]];
}

#pragma mark - Native iOS SpringBoard Drag & Drop Reordering

- (BOOL)canDragReorderNow {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    return self.searchField.text.length == 0 &&
           (!s.showCategoryBar || [s.selectedCategoryKey isEqualToString:@"__all__"]) &&
           [self effectiveLayoutMode] != LCATLayoutModeHorizontalCover &&
           [self effectiveLayoutMode] != LCATLayoutModeCollectionFolders;
}

- (NSArray<UIDragItem *> *)collectionView:(UICollectionView *)collectionView
             itemsForBeginningDragSession:(id<UIDragSession>)session
                              atIndexPath:(NSIndexPath *)indexPath {
    if (![self canDragReorderNow]) return @[];
    LCATAppEntry *entry = [self entryForIndexPath:indexPath];
    if (!entry) return @[];
    NSItemProvider *provider = [[NSItemProvider alloc] initWithObject:entry.storageKey];
    UIDragItem *item = [[UIDragItem alloc] initWithItemProvider:provider];
    item.localObject = entry;
    return @[item];
}

- (nullable UIDragPreviewParameters *)collectionView:(UICollectionView *)collectionView
                 dragPreviewParametersForItemAtIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewCell *c = [collectionView cellForItemAtIndexPath:indexPath];
    if (![c isKindOfClass:LCATBaseAppCell.class]) return nil;
    LCATBaseAppCell *cell = (LCATBaseAppCell *)c;
    UIView *target = [cell contextMenuPreviewTargetView];
    CGRect targetRect = [target convertRect:target.bounds toView:cell];
    UIDragPreviewParameters *params = [UIDragPreviewParameters new];
    params.backgroundColor = UIColor.clearColor;
    params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:targetRect cornerRadius:[cell contextMenuPreviewCornerRadius]];
    return params;
}

- (UICollectionViewDropProposal *)collectionView:(UICollectionView *)collectionView
                            dropSessionDidUpdate:(id<UIDropSession>)session
                        withDestinationIndexPath:(nullable NSIndexPath *)destinationIndexPath {
    if (collectionView.hasActiveDrag && [self canDragReorderNow]) {
        return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationMove
                                                                    intent:UICollectionViewDropIntentInsertAtDestinationIndexPath];
    }
    return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationForbidden];
}

- (void)collectionView:(UICollectionView *)collectionView
    performDropWithCoordinator:(id<UICollectionViewDropCoordinator>)coordinator {
    if (![self canDragReorderNow]) return;
    id<UICollectionViewDropItem> dropItem = coordinator.items.firstObject;
    NSIndexPath *src = dropItem.sourceIndexPath;
    NSIndexPath *dst = coordinator.destinationIndexPath;
    if (!src || !dst || src.item == dst.item) return;
    if ((NSUInteger)src.item >= self.filtered.count) return;
    NSUInteger clampedDst = MIN((NSUInteger)dst.item, self.filtered.count - 1);
    NSIndexPath *finalDst = [NSIndexPath indexPathForItem:(NSInteger)clampedDst inSection:0];

    NSMutableArray<LCATAppEntry *> *mut = [self.filtered mutableCopy];
    LCATAppEntry *moved = mut[(NSUInteger)src.item];
    [mut removeObjectAtIndex:(NSUInteger)src.item];
    [mut insertObject:moved atIndex:clampedDst];
    self.filtered = mut;

    [collectionView performBatchUpdates:^{
        [collectionView deleteItemsAtIndexPaths:@[src]];
        [collectionView insertItemsAtIndexPaths:@[finalDst]];
    } completion:^(BOOL finished) {
        [self persistCurrentAppOrder];
    }];
    [coordinator dropItem:dropItem.dragItem toItemAtIndexPath:finalDst];
}

- (void)persistCurrentAppOrder {
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:self.filtered.count];
    for (LCATAppEntry *e in self.filtered) [keys addObject:e.folderName];
    LCATSettingsStore *s = [LCATSettingsStore shared];
    s.sortMode = LCATSortModeCustom;
    s.appSortOrder = keys;
    [s saveAndNotify];
    [LCATHostBridge syncCustomSortOrderToLiveContainerIfEnabled:self.filtered];
}

- (void)assignCategoryForEntry:(LCATAppEntry *)entry {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:entry.storageKey];
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"分配游戏分类" message:nil preferredStyle:LCATGlassAlertStyleActionSheet];
    for (NSString *cat in s.customCategories) {
        NSString *label = [cat isEqualToString:cfg.categoryTag] ? [@"✓ " stringByAppendingString:cat] : cat;
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:label style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
            cfg.categoryTag = cat;
            [s saveGameConfig:cfg];
            [self filterApps];
        }]];
    }
    if (cfg.categoryTag.length) {
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"移出分类" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
            cfg.categoryTag = nil;
            [s saveGameConfig:cfg];
            [self filterApps];
        }]];
    }
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}


#pragma mark - Quick Rename / Quick Icon Change / Open Data Folder

- (void)quickRenameEntry:(LCATAppEntry *)entry {
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"更换显示名称"
                                                                message:@"仅修改启动器显示名称，不会修改原 IPA 或 Bundle ID；\n留空可恢复原名。"
                                                         preferredStyle:LCATGlassAlertStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;
        tf.placeholder = entry.originalName;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"保存" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        NSString *val = [al.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
        cfg.customDisplayName = (val.length > 0 && ![val isEqualToString:entry.originalName]) ? val : nil;
        [[LCATSettingsStore shared] saveGameConfig:cfg];
    }]];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"恢复原名" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
        cfg.customDisplayName = nil;
        [[LCATSettingsStore shared] saveGameConfig:cfg];
    }]];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

- (void)quickChangeIconForEntry:(LCATAppEntry *)entry {
    self.pendingQuickIconEntry = entry;
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"更换应用图标"
                                                                   message:@"仅修改启动器图标显示，不改动原 IPA 签名。"
                                                            preferredStyle:LCATGlassAlertStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从相册选择图片" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        PHPickerConfiguration *pc = [[PHPickerConfiguration alloc] init];
        pc.filter = [PHPickerFilter imagesFilter];
        pc.selectionLimit = 1;
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:pc];
        picker.delegate = weakSelf;
        [weakSelf presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"从「文件」导入图片" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeImage] asCopy:YES];
        doc.delegate = weakSelf;
        [weakSelf presentViewController:doc animated:YES completion:nil];
    }]];
    if (cfg.customIconFile.length > 0) {
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"恢复原版图标" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
            cfg.customIconFile = nil;
            [[LCATSettingsStore shared] saveGameConfig:cfg];
            weakSelf.pendingQuickIconEntry = nil;
        }]];
    }
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:^(LCATGlassAlertAction *a) {
        weakSelf.pendingQuickIconEntry = nil;
    }]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)saveQuickCustomIconImage:(nullable UIImage *)image {
    LCATAppEntry *entry = self.pendingQuickIconEntry;
    self.pendingQuickIconEntry = nil;
    if (!entry || !image) return;
    CGFloat maxSide = 512.0;
    CGSize sz = image.size;
    CGFloat ratio = MIN(1.0, maxSide / MAX(1.0, MAX(sz.width, sz.height)));
    if (ratio < 1.0) {
        CGSize target = CGSizeMake(round(sz.width * ratio), round(sz.height * ratio));
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:target];
        image = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [image drawInRect:CGRectMake(0, 0, target.width, target.height)];
        }];
    }
    NSData *png = UIImagePNGRepresentation(image);
    if (!png) return;
    NSString *dir = [[LCATSettingsStore shared] directoryForGameStorageKey:entry.storageKey];
    NSString *fname = @"custom_icon.png";
    if ([png writeToFile:[dir stringByAppendingPathComponent:fname] atomically:YES]) {
        LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
        cfg.customIconFile = fname;
        [[LCATSettingsStore shared] saveGameConfig:cfg];
    }
}

- (void)presentQuickIconCropperForImage:(nullable UIImage *)image {
    if (!image) {
        self.pendingQuickIconEntry = nil;
        return;
    }
    LCATImageCropViewController *crop = [[LCATImageCropViewController alloc] initWithImage:image
                                                                                       title:@"裁剪应用图标"
                                                                                defaultRatio:LCATCropAspectPresetRatio1x1
                                                                             maxOutputPixels:512.0];
    __weak typeof(self) weakSelf = self;
    crop.onCropComplete = ^(UIImage *croppedImage) {
        [weakSelf saveQuickCustomIconImage:croppedImage];
    };
    crop.onCropCancel = ^{
        weakSelf.pendingQuickIconEntry = nil;
    };
    if (self.presentedViewController) {
        [self dismissViewControllerAnimated:YES completion:^{
            [weakSelf presentViewController:crop animated:YES completion:nil];
        }];
    } else {
        [self presentViewController:crop animated:YES completion:nil];
    }
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    NSItemProvider *prov = results.firstObject.itemProvider;
    if (!prov || ![prov canLoadObjectOfClass:UIImage.class]) {
        [picker dismissViewControllerAnimated:YES completion:nil];
        self.pendingQuickIconEntry = nil;
        return;
    }
    __weak typeof(self) weakSelf = self;
    [prov loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> obj, NSError *err) {
        UIImage *img = [obj isKindOfClass:UIImage.class] ? (UIImage *)obj : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            void (^afterDismiss)(void) = ^{
                [weakSelf presentQuickIconCropperForImage:img];
            };
            if (picker.presentingViewController) {
                [picker dismissViewControllerAnimated:YES completion:afterDismiss];
            } else {
                afterDismiss();
            }
        });
    }];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (self.pendingJITScriptEntry) {
        LCATAppEntry *scriptEntry = self.pendingJITScriptEntry;
        self.pendingJITScriptEntry = nil;
        if (!url) return;
        NSData *data = [NSData dataWithContentsOfURL:url];
        if (!data.length) return;
        NSString *b64 = [data base64EncodedStringWithOptions:0];
        if ([LCATHostBridge setEntry:scriptEntry jitLaunchScriptJs:b64 error:nil]) {
            [self refreshApps];
            [LCATToastBannerView showInView:self.view symbolName:@"doc.text.fill" message:[NSString stringWithFormat:@"已导入 JIT 脚本「%@」", url.lastPathComponent]];
        }
        return;
    }
    UIImage *img = url ? [UIImage imageWithContentsOfFile:url.path] : nil;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf presentQuickIconCropperForImage:img];
    });
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    self.pendingQuickIconEntry = nil;
    self.pendingJITScriptEntry = nil;
}

- (void)openDataFolderForEntry:(LCATAppEntry *)entry {
    if (!entry.isShared && entry.containers.count > 1) {
        LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"选择要打开的数据容器" message:nil preferredStyle:LCATGlassAlertStyleActionSheet];
        __weak typeof(self) weakSelf = self;
        for (NSDictionary *c in entry.containers) {
            if (![c isKindOfClass:NSDictionary.class]) continue;
            NSString *name = [c[@"name"] isKindOfClass:NSString.class] ? c[@"name"] : @"默认容器";
            NSString *folder = [c[@"folderName"] isKindOfClass:NSString.class] ? c[@"folderName"] : nil;
            if (folder.length == 0) continue;
            NSString *label = [folder isEqualToString:entry.dataUUID] ? [name stringByAppendingString:@"（当前默认）"] : name;
            [sheet addAction:[LCATGlassAlertAction actionWithTitle:label style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
                [weakSelf performOpenDataFolderForEntry:entry containerUUID:folder];
            }]];
        }
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
        sheet.popoverPresentationController.sourceView = self.view;
        [self presentViewController:sheet animated:YES completion:nil];
        return;
    }
    [self performOpenDataFolderForEntry:entry containerUUID:nil];
}

- (void)performOpenDataFolderForEntry:(LCATAppEntry *)entry containerUUID:(nullable NSString *)containerUUID {
    __weak typeof(self) weakSelf = self;
    [LCATHostBridge openDataFolderForEntry:entry containerUUID:containerUUID completion:^(BOOL opened, NSString * _Nullable message, NSString * _Nullable folderPath) {
        if (opened) return;
        LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:@"数据文件夹"
                                                                    message:message ?: @"无法打开数据文件夹"
                                                             preferredStyle:LCATGlassAlertStyleAlert];
        if (folderPath.length > 0) {
            [al addAction:[LCATGlassAlertAction actionWithTitle:@"复制目录路径" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
                UIPasteboard.generalPasteboard.string = folderPath;
            }]];
        }
        [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
        [weakSelf presentViewController:al animated:YES completion:nil];
    }];
}

- (void)openGameDetailEditorForEntry:(LCATAppEntry *)entry {
    __weak typeof(self) weakSelf = self;
    LCATGameDetailEditorViewController *ed = [[LCATGameDetailEditorViewController alloc] initWithAppEntry:entry onLaunchAction:^(NSString * _Nullable containerUUID, NSNumber * _Nullable forceJIT) {
        [weakSelf launchEntry:entry containerUUID:containerUUID forceJIT:forceJIT];
    }];
    ed.onStateChanged = ^{
        [weakSelf refreshApps];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:ed];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)confirmUninstallEntry:(LCATAppEntry *)entry {
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:[NSString stringWithFormat:@"卸载「%@」？", entry.originalName]
                                                                message:@"将删除该应用包。\n\n「仅卸载」保留存档与钥匙串；\n「卸载并删除数据容器」会同时删除数据容器并清理其钥匙串项。"
                                                         preferredStyle:LCATGlassAlertStyleAlert];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"仅卸载应用（保留存档）" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
        NSError *err = nil;
        if ([LCATHostBridge uninstallEntry:entry deleteContainers:NO error:&err]) {
            [self refreshApps];
            if (err) [self showAlertTitle:@"卸载完成" message:err.localizedDescription];
        } else {
            [self showAlertTitle:@"卸载失败" message:err.localizedDescription ?: @"删除失败"];
        }
    }]];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"卸载并删除数据容器" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *a) {
        NSError *err = nil;
        if ([LCATHostBridge uninstallEntry:entry deleteContainers:YES error:&err]) {
            [self refreshApps];
            if (err) [self showAlertTitle:@"卸载完成" message:err.localizedDescription];
        } else {
            [self showAlertTitle:@"卸载失败" message:err.localizedDescription ?: @"删除失败"];
        }
    }]];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

#pragma mark - Triple-Tap Hidden Apps Unlock

- (void)handleFooterTripleTap:(UITapGestureRecognizer *)tap {
    if (self.hiddenUnlocked) return;
    LAContext *ctx = [LAContext new];
    NSError *err = nil;
    if (![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&err]) {
        if (err.code == LAErrorPasscodeNotSet) {
            self.hiddenUnlocked = YES;
            [self refreshApps];
        } else {
            [self showAlertTitle:@"无法解锁" message:@"设备未启用面容 ID 或锁屏密码。"];
        }
        return;
    }
    [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:@"解锁隐藏应用" reply:^(BOOL ok, NSError *authErr) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok || authErr.code == LAErrorPasscodeNotSet) {
                self.hiddenUnlocked = YES;
                [self refreshApps];
            }
        });
    }];
}

#pragma mark - Performance & Memory Guards

- (void)suspendForBackgroundOrMultitask:(BOOL)purgeTextures {
    self.themeSuspended = YES;
    [self exitJiggleEditMode];
    [self.gamepadNavigator stopListeningAndUnbindAll];
    [self.backgroundEngine suspendForBackgroundOrGameLaunch:purgeTextures];
    if (purgeTextures) {
        [self.customAssetCache removeAllObjects];
        [LCATHostBridge purgeIconCache];
        LCATPurgeDominantColorCache();
    }
}

- (void)resumeForForeground {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    if (!LCATIsBuiltInHostManagedMode() && s.layoutMode == LCATLayoutModeNativeList) return;
    BOOL wasSuspended = self.themeSuspended;
    self.themeSuspended = NO;
    // Engine resume is self-guarding and also restores a missing background,
    // so it is safe (and necessary) to call on every visibility tick: in
    // multitask the launcher often never disappears/appears, so gating the
    // resume on wasAway left the background stripped after opening an app.
    [self.backgroundEngine resumeForForeground];
    if (!wasSuspended) return;
    [self refreshStatusPillText];
    if (s.gameControllerEnabled) [self.gamepadNavigator startListening];
}

- (void)handleMemoryWarningCleanup {
    LCATLog(@"Memory warning received; purging all texture & icon caches");
    [self.customAssetCache removeAllObjects];
    [LCATHostBridge purgeIconCache];
    LCATPurgeDominantColorCache();
    self.themeSuspended = YES;
    [self.backgroundEngine suspendForBackgroundOrGameLaunch:YES];
}

- (void)showAlertTitle:(NSString *)title message:(NSString *)msg {
    if (self.presentedViewController) return;
    LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:title message:msg preferredStyle:LCATGlassAlertStyleAlert];
    [al addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

@end
