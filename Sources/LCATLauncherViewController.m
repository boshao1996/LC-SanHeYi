#import "LCATLauncherViewController.h"
#import "LCATCommon.h"
#import "LCATHostBridge.h"
#import "LCATThemeModel.h"
#import "LCATGlassAndDecor.h"
#import "LCATBackgroundEngine.h"
#import "LCATAppCells.h"
#import "LCATGameDetailEditor.h"
#import "LCATGameDetailSheet.h"
#import "LCATJITManagerViewController.h"
#import "LCATGameControllerNavigator.h"
#import "LCATSettingsViewController.h"
#import "LCATSpringBoardUI.h"
#import "LCATEmbeddedAssets.h"
#import "LCOrbit/LCOrbitStorage.h"
#import <LocalAuthentication/LocalAuthentication.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <QuartzCore/QuartzCore.h>

@interface LCATPassThroughView : UIView
@end
@implementation LCATPassThroughView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}
@end

static BOOL LCATIsBuiltInHostManagedMode(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"];
}

// APP 页左下角蓝色圆按钮：隐藏/恢复顶部四胶囊导航，状态保存
// （与源页右下角样式切换按钮同款外观，位置左右镜像）。
static NSString *const LCATHeaderCapsulesHiddenKey = @"LCATHeaderCapsulesHidden";
// 左下角按钮长按拖动后的位置（中心点占视图宽/高的比例，旋转后仍大致在原处）
static NSString *const LCATCapsuleToggleCenterXRatioKey = @"LCATCapsuleToggleCenterXRatio";
static NSString *const LCATCapsuleToggleCenterYRatioKey = @"LCATCapsuleToggleCenterYRatio";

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

@interface LCATLauncherViewController () <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UICollectionViewDragDelegate, UICollectionViewDropDelegate, UISearchBarDelegate, UIScrollViewDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) UIView *launcherPanel;
@property (nonatomic, strong) LCATBackgroundEngineView *backgroundEngine;

@property (nonatomic, strong) UILabel *appTitleLabel;
@property (nonatomic, strong) NSArray<LCATGlassView *> *headerCapsuleGlasses;
@property (nonatomic, strong) LCATGlassView *headerGlassBar;
@property (nonatomic, strong) UIScrollView *headerScrollView;
@property (nonatomic, strong) UIButton *nativeButton;
@property (nonatomic, strong) UIButton *layoutButton;
@property (nonatomic, strong) UIButton *beadButton;
@property (nonatomic, strong) UIButton *jitButton;
@property (nonatomic, strong) UIButton *sideStoreButton;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UIButton *doneEditingButton;
// 左下角蓝色圆按钮：点击隐藏四胶囊导航，再点恢复；长按可拖动位置
@property (nonatomic, strong) UIButton *capsuleToggleButton;
@property (nonatomic) BOOL headerCapsulesHidden;
// 拖动后的中心比例（x/y 均为 0~1）；x < 0 表示未拖过，用默认左下角位置
@property (nonatomic) CGPoint capsuleToggleCenterRatio;
// 长按拖动期间/刚结束时抑制按钮的点击，避免松手顺带切换胶囊显隐
@property (nonatomic) BOOL capsuleToggleSuppressTap;
@property (nonatomic) CGPoint capsuleToggleDragOffset;
// 微珠胶囊弹出面板（悬浮球大小/小圆点闪烁间隔/小圆点颜色 + 设置入口）
@property (nonatomic, strong) UIControl *beadPanelBackdrop;
@property (nonatomic, strong) LCATGlassView *beadPanel;
@property (nonatomic) NSTimeInterval beadPanelLastWrite;

@property (nonatomic, strong) LCATGlassView *searchGlassWrap;
@property (nonatomic, strong) UISearchBar *searchBar;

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
@property (nonatomic, strong) LCATScanStats *lastStats;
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
@property (nonatomic) BOOL lastDarkModeIconEnabled;
@property (nonatomic) NSUInteger geometrySyncToken;
@property (nonatomic) CGFloat lastTopInset;
@property (nonatomic) UIEdgeInsets lastSafeInsets;
@property (nonatomic) LCATLayoutMode lastEffectiveLayout;

@property (nonatomic, strong, nullable) LCATAppEntry *pendingQuickIconEntry;
@property (nonatomic, strong, nullable) LCATAppEntry *pendingJITScriptEntry;
@property (nonatomic, strong) NSMutableArray<id> *notificationTokens;
// Saved native host navigation title (small "App"), hidden while the big
// centered APP title is shown so the two don't duplicate.
@property (nonatomic, weak, nullable) UINavigationItem *hostNavTitleItem;
@property (nonatomic, copy, nullable) NSString *savedHostNavTitle;
@property (nonatomic) BOOL hostNavTitleHidden;
@property (nonatomic) BOOL themeSuspended;
@end

@implementation LCATLauncherViewController

- (void)loadView {
    self.view = [LCATPassThroughView new];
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
    [self.launcherPanel addSubview:self.backgroundEngine];


    // 桌面页顶部标题：APP（浅色主题黑字、深色主题白字，横向居中，安全区顶部下 20，导航胶囊上方）
    self.appTitleLabel = [UILabel new];
    self.appTitleLabel.text = @"APP";
    self.appTitleLabel.textColor = UIColor.whiteColor;
    self.appTitleLabel.font = [UIFont systemFontOfSize:28 weight:UIFontWeightBold];
    self.appTitleLabel.textAlignment = NSTextAlignmentCenter;
    self.appTitleLabel.backgroundColor = UIColor.clearColor;
    self.appTitleLabel.userInteractionEnabled = NO;
    [self.launcherPanel addSubview:self.appTitleLabel];

    // Top Minimal Header Bar
    self.headerGlassBar = [[LCATGlassView alloc] initWithCornerRadius:14.0];
    self.headerGlassBar.interactiveGlass = NO;
    self.headerGlassBar.borderless = YES;
    [self.launcherPanel addSubview:self.headerGlassBar];
    self.headerScrollView = [UIScrollView new];
    self.headerScrollView.showsHorizontalScrollIndicator = NO;
    // 四胶囊一排固定不滚动：关掉滚动与触摸延迟，点按立即落到按钮上，
    // 不被滚动容器的手势判定吞掉/延迟（时灵时不灵的来源之一）。
    self.headerScrollView.scrollEnabled = NO;
    self.headerScrollView.alwaysBounceHorizontal = NO;
    self.headerScrollView.delaysContentTouches = NO;
    self.headerScrollView.canCancelContentTouches = NO;
    self.headerScrollView.backgroundColor = UIColor.clearColor;
    [self.headerGlassBar.contentView addSubview:self.headerScrollView];

    self.nativeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.nativeButton setImage:[UIImage systemImageNamed:@"list.bullet"] forState:UIControlStateNormal];
    [self.nativeButton setTitle:@" 原版" forState:UIControlStateNormal];
    self.nativeButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [self.nativeButton addTarget:self action:@selector(switchToNativeMode) forControlEvents:UIControlEventTouchUpInside];
    [self.headerScrollView addSubview:self.nativeButton];

    self.layoutButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.layoutButton setImage:[UIImage systemImageNamed:@"square.grid.2x2.fill"] forState:UIControlStateNormal];
    [self.layoutButton setTitle:@" 布局" forState:UIControlStateNormal];
    self.layoutButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    self.layoutButton.showsMenuAsPrimaryAction = YES;
    [self.headerScrollView addSubview:self.layoutButton];

    // 排序胶囊先隐藏，此位置换「微珠」：齿轮图标在文字前面，
    // 样式跟随其他胶囊（液态玻璃底在下方统一设置）。
    self.beadButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.beadButton setImage:[UIImage systemImageNamed:@"gearshape.fill"] forState:UIControlStateNormal];
    [self.beadButton setTitle:@" 微珠" forState:UIControlStateNormal];
    self.beadButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    self.beadButton.accessibilityLabel = @"微珠";
    [self.beadButton addTarget:self action:@selector(toggleBeadPanel) forControlEvents:UIControlEventTouchUpInside];
    [self.headerScrollView addSubview:self.beadButton];

    self.jitButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.jitButton setImage:[UIImage systemImageNamed:@"bolt.fill"] forState:UIControlStateNormal];
    [self.jitButton setTitle:@" JIT" forState:UIControlStateNormal];
    self.jitButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    self.jitButton.accessibilityLabel = @"JIT 快捷开关";
    [self.jitButton addTarget:self action:@selector(openJITManager) forControlEvents:UIControlEventTouchUpInside];
    [self.headerScrollView addSubview:self.jitButton];

    self.sideStoreButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.sideStoreButton setImage:[UIImage systemImageNamed:@"arrow.triangle.2.circlepath.circle.fill"] forState:UIControlStateNormal];
    [self.sideStoreButton setTitle:@" 刷新" forState:UIControlStateNormal];
    self.sideStoreButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [self.sideStoreButton addTarget:self action:@selector(openSideStore) forControlEvents:UIControlEventTouchUpInside];
    self.sideStoreButton.hidden = ![LCATHostBridge isBuiltInSideStoreAvailable];
    [self.headerScrollView addSubview:self.sideStoreButton];

    self.settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.settingsButton setImage:[UIImage systemImageNamed:@"paintbrush.fill"] forState:UIControlStateNormal];
    [self.settingsButton setTitle:@" 主题" forState:UIControlStateNormal];
    self.settingsButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [self.settingsButton addTarget:self action:@selector(openThemeSettings) forControlEvents:UIControlEventTouchUpInside];
    [self.headerScrollView addSubview:self.settingsButton];

    // 导航四胶囊：液态玻璃按钮（Liquid Glass），底色跟随主题，样式在主题刷新时统一设置
    NSMutableArray<LCATGlassView *> *capsuleGlasses = [NSMutableArray array];
    for (UIButton *btn in @[self.settingsButton, self.layoutButton, self.beadButton, self.jitButton]) {
        btn.clipsToBounds = YES;
        btn.backgroundColor = UIColor.clearColor;
        btn.layer.cornerRadius = 22.0;
        btn.layer.cornerCurve = kCACornerCurveContinuous;
        btn.layer.borderWidth = 0;
        btn.layer.shadowOpacity = 0;
        LCATGlassView *glass = [[LCATGlassView alloc] initWithCornerRadius:22.0];
        glass.interactiveGlass = YES;
        glass.enhancedRim = YES;
        glass.specularBoost = 1.25;
        glass.userInteractionEnabled = NO;
        glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [btn insertSubview:glass atIndex:0];
        [capsuleGlasses addObject:glass];
        [btn addTarget:self action:@selector(headerCapsuleTouchDown:) forControlEvents:UIControlEventTouchDown];
        [btn addTarget:self action:@selector(headerCapsuleTouchEnd:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    }
    self.headerCapsuleGlasses = capsuleGlasses;

    self.doneEditingButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.doneEditingButton setTitle:@"完成" forState:UIControlStateNormal];
    self.doneEditingButton.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightBold];
    self.doneEditingButton.layer.cornerRadius = 15.0;
    self.doneEditingButton.layer.cornerCurve = kCACornerCurveContinuous;
    self.doneEditingButton.hidden = YES;
    [self.doneEditingButton addTarget:self action:@selector(exitJiggleEditMode) forControlEvents:UIControlEventTouchUpInside];
    [self.headerGlassBar.contentView addSubview:self.doneEditingButton];

    // Search Bar wrapped in clean capsule
    self.searchGlassWrap = [[LCATGlassView alloc] initWithCornerRadius:12.0];
    self.searchGlassWrap.borderless = YES;
    [self.launcherPanel addSubview:self.searchGlassWrap];
    self.searchBar = [UISearchBar new];
    self.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.searchBar.placeholder = @"搜索已安装游戏与应用";
    self.searchBar.delegate = self;
    [self.searchGlassWrap.contentView addSubview:self.searchBar];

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

    UIRefreshControl *rc = [UIRefreshControl new];
    [rc addTarget:self action:@selector(refreshApps) forControlEvents:UIControlEventValueChanged];
    self.collectionView.refreshControl = rc;

    self.emptyLabel = [UILabel new];
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.text = LCATIsBuiltInHostManagedMode()
        ? @"暂无可显示的应用\n可点击左上角「+」安装 IPA，或在「设置」中切回原版界面"
        : @"暂无可显示的应用\n可点击左上角「原版」安装 IPA 或管理隐藏应用";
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
    self.consoleLaunchBtn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightBold];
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
    self.returnButton.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightBold];
    [self.returnButton addTarget:self action:@selector(returnFromNativeMode) forControlEvents:UIControlEventTouchUpInside];
    [self.returnPillGlass.contentView addSubview:self.returnButton];

    // 左下角圆按钮（与源页右下角同款形状：48 圆、白图标、阴影），
    // 底色跟随主题色（resolvedPrimaryColor，含自定义主题色），主题切换时
    // 由 applyThemeAndSettings 同步刷新；点击隐藏顶部四胶囊导航，再点恢复；
    // 只在 APP 页主题桌面显示，原生列表模式下隐藏（见 applyThemeAndSettings）。
    self.headerCapsulesHidden = [NSUserDefaults.standardUserDefaults boolForKey:LCATHeaderCapsulesHiddenKey];
    self.headerGlassBar.hidden = self.headerCapsulesHidden;
    self.capsuleToggleButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.capsuleToggleButton.backgroundColor = [[LCATSettingsStore shared] resolvedPrimaryColor];
    self.capsuleToggleButton.tintColor = [UIColor whiteColor];
    self.capsuleToggleButton.layer.cornerRadius = 24;
    self.capsuleToggleButton.layer.shadowColor = [UIColor blackColor].CGColor;
    self.capsuleToggleButton.layer.shadowOpacity = 0.25;
    self.capsuleToggleButton.layer.shadowOffset = CGSizeMake(0, 3);
    self.capsuleToggleButton.layer.shadowRadius = 6;
    [self.capsuleToggleButton addTarget:self action:@selector(toggleHeaderCapsules) forControlEvents:UIControlEventTouchUpInside];
    // 长按拖动位置（普通点按仍是隐藏/恢复四胶囊）
    NSUserDefaults *toggleDefaults = NSUserDefaults.standardUserDefaults;
    if ([toggleDefaults objectForKey:LCATCapsuleToggleCenterXRatioKey] &&
        [toggleDefaults objectForKey:LCATCapsuleToggleCenterYRatioKey]) {
        self.capsuleToggleCenterRatio = CGPointMake(
            [toggleDefaults doubleForKey:LCATCapsuleToggleCenterXRatioKey],
            [toggleDefaults doubleForKey:LCATCapsuleToggleCenterYRatioKey]);
    } else {
        self.capsuleToggleCenterRatio = CGPointMake(-1, -1);
    }
    UILongPressGestureRecognizer *toggleDrag = [[UILongPressGestureRecognizer alloc]
        initWithTarget:self action:@selector(handleCapsuleToggleDrag:)];
    toggleDrag.minimumPressDuration = 0.35;
    toggleDrag.allowableMovement = CGFLOAT_MAX;
    [self.capsuleToggleButton addGestureRecognizer:toggleDrag];
    self.capsuleToggleButton.accessibilityHint = @"长按可拖动位置";
    [self.view addSubview:self.capsuleToggleButton];
    [self updateCapsuleToggleButtonIcon];

    // Observers
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(onSettingsChanged) name:LCATSettingsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onGameConfigsChanged) name:LCATGameConfigsDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(onPrepareForGameLaunch) name:LCATPrepareForGameLaunchNotification object:nil];
    __weak typeof(self) weakSelf = self;
    self.notificationTokens = [NSMutableArray array];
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
        // 自动日夜：生效预设变了会广播，onSettingsChanged 负责整页刷新。
        [[LCATSettingsStore shared] refreshAutoDayNightThemeIfNeeded];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.wasAway = NO;
    [self updateHostNavTitleHidden:!self.launcherPanel.hidden];
    [self updateHostSearchHidden:!self.launcherPanel.hidden];
    [self syncWithHostNavigationGeometry];
    // 回到 APP 界面才恢复主题导航文字色（离开时已还原系统色）
    [self applyGlobalNavigationAndTabBarAppearanceIfEnabled];
    [self resumeForForeground];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self syncWithHostNavigationGeometry];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    self.wasAway = YES;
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

- (LCATLayoutMode)effectiveLayoutMode {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    if (s.layoutMode == LCATLayoutModeNativeList) {
        if (LCATIsBuiltInHostManagedMode()) {
            return LCATLayoutModeDesktopGrid;
        }
        return LCATLayoutModeNativeList;
    }
    BOOL isLandscape = self.view.bounds.size.width > self.view.bounds.size.height + 40.0;
    if (isLandscape && s.autoLandscapeConsoleMode) {
        return LCATLayoutModeHorizontalCover;
    }
    return s.layoutMode;
}

- (CGFloat)hostTopInset {
    UINavigationController *nav = self.navigationController;
    if (nav && !nav.navigationBarHidden && nav.navigationBar) {
        CGRect bar = [nav.navigationBar convertRect:nav.navigationBar.bounds toView:self.view];
        return MAX(0.0, CGRectGetMaxY(bar));
    }
    return self.view.safeAreaInsets.top;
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
    BOOL changed = !self.hostSearchHiddenByLauncher;
    self.hostSearchHiddenByLauncher = YES;

    // 主路径：摘掉宿主导航项上的 UISearchController，搜索框连同它在
    // 导航栏/底部工具栏预留的空间一起消失，胶囊不再压它、也不留空档。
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

    // 搜索已隐藏，清掉旧查询，避免应用列表被看不见的关键词过滤住。
    if (self.searchBar.text.length) {
        self.searchBar.text = @"";
        [self filterApps];
        changed = YES;
    }

    self.enforcingHostSearchHidden = NO;
    if (changed) {
        [self.navigationController.navigationBar setNeedsLayout];
        [self.parentViewController.view setNeedsLayout];
        [self.view setNeedsLayout];
    }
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

- (void)syncWithHostNavigationGeometry {
    // APP 页彻底隐藏 LC 原生搜索框（宿主重装时在此再次摘掉）。
    if (!self.launcherPanel.hidden) [self updateHostSearchHidden:YES];
    CGFloat top = [self hostTopInset];
    UIEdgeInsets safe = self.view.safeAreaInsets;
    BOOL headerOutOfBounds = (self.view.bounds.size.height > 200.0 &&
                              CGRectGetMinY(self.headerGlassBar.frame) > self.view.bounds.size.height * 0.40);
    if (headerOutOfBounds ||
        fabs(top - self.lastTopInset) > 0.5 ||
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
    }

    self.searchGlassWrap.hidden = YES; // 插件自己的搜索框去掉
    // LC 原生搜索框也彻底隐藏（顶部/底部都算），胶囊排版不再避让它。
    if (!self.launcherPanel.hidden) [self updateHostSearchHidden:YES];

    CGFloat winSafeTop = self.view.window ? self.view.window.safeAreaInsets.top : safe.top;
    CGFloat navBarY = winSafeTop;
    CGFloat navBarBottom = 0;
    if (self.navigationController && !self.navigationController.navigationBarHidden && self.navigationController.navigationBar) {
        CGRect nb = [self.navigationController.navigationBar convertRect:self.navigationController.navigationBar.bounds toView:self.view];
        if (!CGRectIsEmpty(nb) && nb.origin.y >= winSafeTop && nb.origin.y <= winSafeTop + 40.0) {
            navBarY = nb.origin.y;
            // 实际导航栏底边（iOS 26 浮动栏常高于假定的 50）：胶囊必须排在
            // 它下面，否则上沿被导航栏压住、点击被吃掉。异常高度不采信。
            if (nb.size.height >= 30.0 && nb.size.height <= 80.0) {
                navBarBottom = CGRectGetMaxY(nb);
            }
        }
    }
    CGFloat toolbarBottom = MAX(MAX(winSafeTop + 48.0, navBarY + 50.0), navBarBottom);
    CGFloat hostTop = [self hostTopInset];
    // 原生搜索框已隐藏、预留区已收起：胶囊排在 APP 标题行下方并与上方
    // 留出明确间距（紧凑样式 14、其余 20），分类条与应用区随之整体下移
    // （contentTop 由胶囊底边推导），不再贴着上方按钮行。
    CGFloat capsuleGap = (s.navBarStyle == LCATNavBarStyleCompact ? 14.0 : 20.0);
    CGFloat desiredTop = toolbarBottom + capsuleGap;
    CGFloat top = desiredTop;
    // Hard safety guard: never allow transient iOS 26/27 UISearchController overlays or bottom-docked bars to push launcher content off-screen
    CGFloat maxAllowedTop = MIN(h * 0.34, winSafeTop + 175.0);
    CGFloat minAllowedTop = toolbarBottom + capsuleGap;
    if (isnan(top) || isinf(top) || top > maxAllowedTop || top < minAllowedTop) {
        top = MIN(maxAllowedTop, toolbarBottom + 5.0);
    }

    self.lastTopInset = hostTop;
    self.lastSafeInsets = safe;

    self.launcherPanel.frame = b;
    self.backgroundEngine.frame = b;

    if (!self.launcherPanel.hidden) [self updateHostNavTitleHidden:YES];
    // APP 标题：与顶部左右按钮同一行、横向居中对称，不再单独占一行留间距
    CGFloat appTitleH = 50.0;
    CGFloat appTitleW = MIN(180.0, w * 0.4);
    self.appTitleLabel.frame = CGRectMake((w - appTitleW) * 0.5, navBarY, appTitleW, appTitleH);

    CGFloat sidePad = (s.navBarStyle == LCATNavBarStyleFloatingPill) ? 16.0 : 12.0;
    CGFloat barH = 52.0;
    self.headerGlassBar.frame = CGRectMake(sidePad, top, MAX(0, w - sidePad * 2.0), barH);
    // hidden 由 toggleHeaderCapsules 管理（淡出动画期间不能被布局提前隐藏）
    [self layoutHeaderButtons];
    // 胶囊行始终压在分类条/应用区之上（瞬时布局重叠时点击不被下层吃掉）；
    // 微珠面板打开时其遮罩与面板仍在胶囊之上，点外关闭行为不变。
    [self.launcherPanel bringSubviewToFront:self.headerGlassBar];
    if (self.beadPanelBackdrop) [self.launcherPanel bringSubviewToFront:self.beadPanelBackdrop];
    if (self.beadPanel) [self.launcherPanel bringSubviewToFront:self.beadPanel];
    if (self.beadPanelBackdrop) [self layoutBeadPanel];

    // 四胶囊隐藏时分类条/应用区整体上移补位，但分类条上方再多留 12 间距，
    // 不直接贴到上方按钮行（总间距 = 胶囊上方间距 + 12）。
    CGFloat contentTop = self.headerCapsulesHidden ? top + 12.0 : CGRectGetMaxY(self.headerGlassBar.frame) + 8.0;
    self.searchGlassWrap.frame = CGRectZero;

    self.categoryScrollView.hidden = !s.showCategoryBar;
    if (!self.categoryScrollView.hidden) {
        self.categoryScrollView.frame = CGRectMake(12, contentTop, MAX(0, w - 24), 32.0); // 固定区域：左右各留12，滑动内容在此裁剪不贴屏边
        contentTop = CGRectGetMaxY(self.categoryScrollView.frame) + 6.0;
    }

    CGFloat bottomSafe = safe.bottom + 8.0;
    CGFloat bottomCursorY = h - bottomSafe;

    CGFloat footerH = 20.0;
    self.footerLabel.hidden = NO;
    self.footerLabel.frame = CGRectMake(12, MAX(0, bottomCursorY - footerH), w - 24, footerH);
    bottomCursorY = CGRectGetMinY(self.footerLabel.frame) - 4.0;

    BOOL showStatus = (s.showStatusPill || self.gamepadNavigator.hasConnectedController) && s.layoutMode != LCATLayoutModeNativeList;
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
            [self filterApps];
        }
    }

    // Floating return pill when in Native List Mode
    CGFloat pillW = 142.0, pillH = 44.0;
    self.returnPillGlass.frame = CGRectMake(MAX(12, w - pillW - 14), MAX(60, h - safe.bottom - pillH - 14), pillW, pillH);
    self.returnButton.frame = self.returnPillGlass.bounds;

    // 左下角蓝色圆按钮：与源页右下角同尺寸，左右镜像（距左 18，
    // 底边在安全区上方 14，避开底部标签栏），始终压在应用区之上。
    // 长按拖动过则按保存的中心比例定位（并夹回安全区内），布局不再弹回左下角。
    CGFloat toggleD = 48.0;
    if (self.capsuleToggleSuppressTap) {
        // 长按拖动中（按钮带放大 transform）：位置由拖动处理，布局不写 frame
    } else if (self.capsuleToggleCenterRatio.x >= 0 && w > 0 && h > 0) {
        CGFloat cx = MIN(MAX(self.capsuleToggleCenterRatio.x * w, safe.left + toggleD * 0.5 + 4.0),
                         MAX(safe.left + toggleD * 0.5 + 4.0, w - safe.right - toggleD * 0.5 - 4.0));
        CGFloat cy = MIN(MAX(self.capsuleToggleCenterRatio.y * h, safe.top + toggleD * 0.5 + 4.0),
                         MAX(safe.top + toggleD * 0.5 + 4.0, h - safe.bottom - toggleD * 0.5 - 4.0));
        self.capsuleToggleButton.frame = CGRectMake(cx - toggleD * 0.5, cy - toggleD * 0.5, toggleD, toggleD);
    } else {
        self.capsuleToggleButton.frame = CGRectMake(safe.left + 18.0,
                                                    MAX(60, h - safe.bottom - toggleD - 14.0),
                                                    toggleD, toggleD);
    }
    [self.view bringSubviewToFront:self.capsuleToggleButton];
}

- (void)layoutHeaderButtons {
    CGFloat w = self.headerGlassBar.bounds.size.width;
    CGFloat h = self.headerGlassBar.bounds.size.height;
    self.headerScrollView.frame = self.headerGlassBar.bounds;
    self.nativeButton.hidden = YES;
    self.sideStoreButton.hidden = YES;
    [self.jitButton setTitle:@" JIT" forState:UIControlStateNormal];
    [self.settingsButton setTitle:@" 主题" forState:UIControlStateNormal];
    NSMutableArray<UIButton *> *btns = [NSMutableArray array];
    [btns addObjectsFromArray:@[self.settingsButton, self.layoutButton, self.beadButton, self.jitButton]];
    CGFloat gap = 10.0;
    CGFloat btnW = floor((w - gap * 3.0) / 4.0);
    CGFloat btnH = h - 8.0;
    CGFloat x = 0.0;
    for (NSUInteger i = 0; i < btns.count; i++) {
        UIButton *btn = btns[i];
        btn.hidden = NO;
        btn.frame = CGRectMake(x, 4.0, btnW, btnH);
        if (i < self.headerCapsuleGlasses.count) {
            self.headerCapsuleGlasses[i].frame = btn.bounds;
            [btn sendSubviewToBack:self.headerCapsuleGlasses[i]];
        }
        x += btnW + gap;
    }
    self.headerScrollView.contentSize = CGSizeMake(MAX(w, x - gap), h);
    self.doneEditingButton.frame = CGRectMake(MAX(0, w - 70.0), 4.0, 66.0, btnH);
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

- (void)headerCapsuleTouchDown:(UIButton *)sender {
    NSArray<UIButton *> *btns = @[self.settingsButton, self.layoutButton, self.beadButton, self.jitButton];
    NSUInteger i = [btns indexOfObject:sender];
    if (i != NSNotFound && i < self.headerCapsuleGlasses.count) {
        [self.headerCapsuleGlasses[i] setGlassPressed:YES animated:YES];
    }
    [UIView animateWithDuration:0.18 delay:0 usingSpringWithDamping:0.7 initialSpringVelocity:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        sender.transform = CGAffineTransformMakeScale(0.96, 0.96);
    } completion:nil];
}

- (void)headerCapsuleTouchEnd:(UIButton *)sender {
    NSArray<UIButton *> *btns = @[self.settingsButton, self.layoutButton, self.beadButton, self.jitButton];
    NSUInteger i = [btns indexOfObject:sender];
    if (i != NSNotFound && i < self.headerCapsuleGlasses.count) {
        [self.headerCapsuleGlasses[i] setGlassPressed:NO animated:YES];
    }
    [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.48 initialSpringVelocity:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        sender.transform = CGAffineTransformIdentity;
    } completion:nil];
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
    if (hostManaged && s.layoutMode == LCATLayoutModeNativeList) {
        s.layoutMode = LCATLayoutModeDesktopGrid;
    }
    BOOL native = (!hostManaged && s.layoutMode == LCATLayoutModeNativeList);
    self.launcherPanel.hidden = native;
    self.returnPillGlass.hidden = !native;
    // 原生列表模式没有四胶囊，左下角切换按钮一并隐藏；底色跟随主题色同步刷新
    self.capsuleToggleButton.hidden = native;
    self.capsuleToggleButton.backgroundColor = primary;
    [self updateHostNavTitleHidden:!native];
    [self updateHostSearchHidden:!native];

    [self.backgroundEngine reloadFromSettings];
    // 头部 APP 与筛选分类文字随主题深浅：浅色黑字、深色白字；
    // 设置了自定义图片背景（透明压图）时一律白字
    self.appTitleLabel.textColor = ([s hasCustomBackgroundImage] || preset.isDark) ? UIColor.whiteColor : UIColor.blackColor;

    // Header & Search & Dock & Return Pill Liquid Glass
    [self.headerGlassBar applyThemeWithTint:UIColor.clearColor borderColor:UIColor.clearColor opacity:0
                                     isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
                          preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];
    [self.searchGlassWrap applyThemeWithTint:preset.cardTintColor borderColor:border opacity:s.cardOpacity * 0.85
                                      isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
                           preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];
    [self.consoleActionDock applyThemeWithTint:preset.cardTintColor borderColor:primary opacity:MIN(0.90, s.cardOpacity + 0.12)
                                        isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
                             preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];
    [self.returnPillGlass applyThemeWithTint:preset.cardTintColor borderColor:primary opacity:0.86
                                      isDark:preset.isDark glassEnabled:s.liquidGlassEnabled
                           preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];

    LCATStyleButton(self.nativeButton, s.buttonStyle, primary, textColor, preset.isDark);
    LCATStyleButton(self.layoutButton, s.buttonStyle, primary, textColor, preset.isDark);
    LCATStyleButton(self.beadButton, s.buttonStyle, primary, textColor, preset.isDark);
    LCATStyleButton(self.jitButton, s.buttonStyle, [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:1.0], textColor, preset.isDark);
    LCATStyleButton(self.sideStoreButton, s.buttonStyle, primary, textColor, preset.isDark);
    LCATStyleButton(self.settingsButton, s.buttonStyle, primary, textColor, preset.isDark);
    // 顶部按钮彩色胶囊样式，整条灰色底色去掉
    self.headerGlassBar.backgroundColor = UIColor.clearColor;
    self.headerGlassBar.layer.shadowOpacity = 0;
    for (UIView *sub in self.headerGlassBar.subviews) {
        if (sub != self.headerGlassBar.contentView) sub.hidden = YES;
    }
    self.headerGlassBar.contentView.backgroundColor = UIColor.clearColor;
    self.headerGlassBar.layer.borderWidth = 0;
    for (CALayer *layer in self.headerGlassBar.layer.sublayers) {
        if (layer != self.headerGlassBar.contentView.layer) layer.hidden = YES;
    }
    self.headerScrollView.scrollEnabled = NO;
    self.headerScrollView.alwaysBounceHorizontal = NO;
    // 导航四胶囊底色跟随主题背景色：主题背景色（canvasTop）与主题强调色（primary）混合，
    // 既随主题切换同步变化，又与背景拉开层次不至于融为一体；液态玻璃底、无灰底无阴影
    UIColor *capsuleColor = primary;
    {
        CGFloat br = 0, bg = 0, bb = 0, ba = 0, pr = 0, pg = 0, pb = 0, pa = 0;
        if ([preset.canvasTopColor getRed:&br green:&bg blue:&bb alpha:&ba] &&
            [primary getRed:&pr green:&pg blue:&pb alpha:&pa]) {
            capsuleColor = [UIColor colorWithRed:br * 0.45 + pr * 0.55
                                           green:bg * 0.45 + pg * 0.55
                                            blue:bb * 0.45 + pb * 0.55
                                           alpha:1.0];
        }
    }
    NSArray<UIButton *> *capsuleButtons = @[self.settingsButton, self.layoutButton, self.beadButton, self.jitButton];
    for (NSUInteger i = 0; i < capsuleButtons.count; i++) {
        UIButton *btn = capsuleButtons[i];
        btn.backgroundColor = UIColor.clearColor;
        if (i < self.headerCapsuleGlasses.count) {
            [self.headerCapsuleGlasses[i] applyThemeWithTint:capsuleColor borderColor:primary
                                                      opacity:0.55 isDark:preset.isDark
                                                 glassEnabled:YES preferNativeGlass:s.preferNativeLiquidGlass
                                               glassIntensity:MAX(0.8, s.glassIntensity)];
            self.headerCapsuleGlasses[i].frame = btn.bounds;
            [btn sendSubviewToBack:self.headerCapsuleGlasses[i]];
        }
        btn.layer.cornerRadius = 22.0;
        btn.layer.cornerCurve = kCACornerCurveContinuous;
        btn.layer.borderWidth = 0;
        btn.layer.shadowOpacity = 0;
        // 四胶囊图标与文字为主题前景色（浅色深字、深色白字）；JIT 图标保持橙色
        [btn setTitleColor:textColor forState:UIControlStateNormal];
        [btn setTitleColor:textColor forState:UIControlStateHighlighted];
        btn.tintColor = (btn == self.jitButton)
            ? [UIColor colorWithRed:0.94 green:0.55 blue:0.18 alpha:1.0]
            : textColor;
    }
    self.searchBar.backgroundImage = [UIImage new];
    self.searchBar.layer.borderWidth = 0.0;
    self.searchBar.layer.borderColor = nil;
    self.searchBar.searchTextField.backgroundColor = UIColor.clearColor;
    self.searchBar.searchTextField.background = nil;
    self.searchBar.searchTextField.borderStyle = UITextBorderStyleNone;
    self.searchBar.searchTextField.layer.borderWidth = 0.0;
    self.searchBar.searchTextField.layer.borderColor = nil;
    self.searchBar.searchTextField.layer.shadowOpacity = 0.0;
    if (s.ranaDecorationsEnabled) {
        UIImage *pawImg = [LCATRanaPawIcon() imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        if (pawImg) {
            UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(18, 18)];
            pawImg = [[r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [pawImg drawInRect:CGRectMake(0, 0, 18, 18)];
            }] imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        }
        [self.settingsButton setImage:pawImg ?: [UIImage systemImageNamed:@"paintbrush.fill"] forState:UIControlStateNormal];
        [self.settingsButton setTitle:@" 主题" forState:UIControlStateNormal];
    } else {
        [self.settingsButton setImage:[UIImage systemImageNamed:@"paintbrush.fill"] forState:UIControlStateNormal];
        [self.settingsButton setTitle:@" 主题" forState:UIControlStateNormal];
    }
    LCATStyleButton(self.consoleLaunchBtn, s.buttonStyle, primary, textColor, preset.isDark);
    LCATStyleButton(self.consoleEditBtn, s.buttonStyle, primary, textColor, preset.isDark);

    self.doneEditingButton.backgroundColor = [primary colorWithAlphaComponent:0.92];
    [self.doneEditingButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.layoutButton.menu = [self buildLayoutMenu];
    [self updateHeaderEditingButtonsVisibility];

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

    self.searchBar.searchTextField.textColor = textColor;
    self.searchBar.searchTextField.font = [[LCATFontManager shared] fontOfSize:14.0 weight:UIFontWeightRegular];
    self.emptyLabel.textColor = [s resolvedAppInterfaceSecondaryTextColor];
    self.emptyLabel.font = [[LCATFontManager shared] fontOfSize:14.0 weight:UIFontWeightMedium];
    self.footerLabel.textColor = [s resolvedAppInterfaceSecondaryTextColor];
    self.footerLabel.font = [[LCATFontManager shared] fontOfSize:12.5 weight:UIFontWeightMedium];

    self.consoleTitleLabel.font = [[LCATFontManager shared] fontOfSize:15.5 weight:UIFontWeightBold];
    self.consoleTitleLabel.textColor = textColor;
    self.consoleBioLabel.font = [[LCATFontManager shared] fontOfSize:12.0 weight:UIFontWeightRegular];
    self.consoleBioLabel.textColor = [s resolvedAppInterfaceSecondaryTextColor];

    [self applyGlobalNavigationAndTabBarAppearanceIfEnabled];
    [self.view setNeedsLayout];
}

- (void)applyGlobalNavigationAndTabBarAppearanceIfEnabled {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    BOOL active = s.applyGlobalBarTheming && (LCATIsBuiltInHostManagedMode() || s.layoutMode != LCATLayoutModeNativeList);
    UITabBarController *tbc = self.tabBarController;
    UINavigationController *nav = self.navigationController;
    LCATThemePreset *preset = [s activePreset];

    if (tbc && tbc.tabBar) {
        if (active) {
            // 主题文字变色只针对 APP 界面：标签栏四页共享，保持系统色不染源/模块/设置标签
            tbc.tabBar.tintColor = nil;
            // On iOS 26/27, keep native floating Liquid Glass tab bar intact (no legacy UIBlurEffect band)
            if (!LCATIsNativeLiquidGlassAvailable()) {
                UITabBarAppearance *ap = [UITabBarAppearance new];
                [ap configureWithTransparentBackground];
                ap.backgroundEffect = [UIBlurEffect effectWithStyle:preset.isDark ? UIBlurEffectStyleSystemUltraThinMaterialDark : UIBlurEffectStyleSystemUltraThinMaterialLight];
                ap.backgroundColor = [preset.cardTintColor colorWithAlphaComponent:preset.isDark ? 0.25 : 0.30];
                tbc.tabBar.standardAppearance = ap;
                tbc.tabBar.scrollEdgeAppearance = ap;
            }
        } else {
            tbc.tabBar.tintColor = nil;
            if (!LCATIsNativeLiquidGlassAvailable()) {
                UITabBarAppearance *def = [UITabBarAppearance new];
                [def configureWithDefaultBackground];
                tbc.tabBar.standardAppearance = def;
                tbc.tabBar.scrollEdgeAppearance = nil;
            }
        }
    }
    if (nav && nav.navigationBar) {
        if (active) {
            UINavigationBarAppearance *nap = [UINavigationBarAppearance new];
            [nap configureWithTransparentBackground];
            nap.titleTextAttributes = @{NSForegroundColorAttributeName: [s resolvedAppInterfaceTextColor]};
            nap.largeTitleTextAttributes = @{NSForegroundColorAttributeName: [s resolvedAppInterfaceTextColor]};
            nav.navigationBar.standardAppearance = nap;
            nav.navigationBar.scrollEdgeAppearance = nap;
            nav.navigationBar.tintColor = [s resolvedPrimaryColor];
        } else {
            UINavigationBarAppearance *def = [UINavigationBarAppearance new];
            [def configureWithDefaultBackground];
            nav.navigationBar.standardAppearance = def;
            nav.navigationBar.scrollEdgeAppearance = nil;
            nav.navigationBar.tintColor = nil;
        }
    }
}

- (void)restoreHostBarsIfNeeded {
    [self updateHostNavTitleHidden:NO];
    [self updateHostSearchHidden:NO];
    UITabBarController *tbc = self.tabBarController;
    UINavigationController *nav = self.navigationController;
    if (tbc && tbc.tabBar) {
        tbc.tabBar.tintColor = nil;
        if (!LCATIsNativeLiquidGlassAvailable()) {
            UITabBarAppearance *def = [UITabBarAppearance new];
            [def configureWithDefaultBackground];
            tbc.tabBar.standardAppearance = def;
            tbc.tabBar.scrollEdgeAppearance = nil;
        }
    }
    if (nav && nav.navigationBar) {
        UINavigationBarAppearance *def = [UINavigationBarAppearance new];
        [def configureWithDefaultBackground];
        nav.navigationBar.standardAppearance = def;
        nav.navigationBar.scrollEdgeAppearance = nil;
        nav.navigationBar.tintColor = nil;
        if (nav.overrideUserInterfaceStyle != UIUserInterfaceStyleUnspecified) {
            nav.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
        }
    }
}

#pragma mark - App Scanning & Filtering

- (void)refreshApps {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATScanStats *stats = nil;
    self.entries = [LCATHostBridge scanInstalledAppsIncludingHidden:self.hiddenUnlocked
                                                         savedOrder:s.appSortOrder
                                                           statsOut:&stats];
    self.lastStats = stats;
    [self filterApps];
    [self.collectionView.refreshControl endRefreshing];
}

- (void)filterApps {
    NSString *q = [self.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSString *catKey = s.selectedCategoryKey ?: @"__all__";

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
    self.emptyLabel.hidden = self.filtered.count > 0;
    self.footerLabel.text = [LCATHostBridge localizedAppCounterForCount:self.filtered.count];
    if (self.focusedIndex >= (NSInteger)self.filtered.count) self.focusedIndex = MAX(0, (NSInteger)self.filtered.count - 1);
    [self refreshStatusPillText];
    [self.collectionView reloadData];
    [self updateConsoleDockForFocusedIndex];
    [self.view setNeedsLayout];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText { [self filterApps]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar { [searchBar resignFirstResponder]; }

#pragma mark - UICollectionView DataSource & Layout

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return (NSInteger)self.filtered.count;
}

- (NSString *)reuseIdForLayout:(LCATLayoutMode)layout {
    switch (layout) {
        case LCATLayoutModeDesktopGrid: return @"grid";
        case LCATLayoutModeAnimeCard: return @"card";
        case LCATLayoutModeHorizontalCover: return @"cover";
        case LCATLayoutModeLargePoster: return @"poster";
        case LCATLayoutModeMinimalIcon: return @"minimal";
        case LCATLayoutModeNativeList:
        default: return @"grid";
    }
}

- (nullable NSString *)preferredCoverPathForConfig:(LCATGameCustomConfig *)cfg layout:(LCATLayoutMode)layout {
    if (layout == LCATLayoutModeHorizontalCover || layout == LCATLayoutModeAnimeCard) {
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
    LCATBaseAppCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:[self reuseIdForLayout:layout] forIndexPath:indexPath];
    LCATAppEntry *entry = self.filtered[(NSUInteger)indexPath.item];
    LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:entry.storageKey];

    // Resolve icon (custom override > cached native > fast bundle PNG + async upgrade)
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
            [LCATHostBridge loadNativeIconForEntry:entry darkMode:darkIcon completion:^(UIImage * _Nullable nativeImg) {
                if (!nativeImg) return;
                for (UICollectionViewCell *vis in self.collectionView.visibleCells) {
                    if ([vis isKindOfClass:LCATBaseAppCell.class] && [((LCATBaseAppCell *)vis).representedKey isEqualToString:expectedKey]) {
                        if (!customIconPath) [(LCATBaseAppCell *)vis updateIconImage:nativeImg];
                    }
                }
            }];
        }
    }

    // Resolve cover if layout uses covers
    NSString *coverPath = [self preferredCoverPathForConfig:cfg layout:layout];
    UIImage *cover = nil;
    if (coverPath) {
        cover = [self.customAssetCache objectForKey:coverPath];
        if (!cover) [self loadCustomImageAtPath:coverPath maxPx:900.0 forStorageKey:entry.storageKey isCover:YES];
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
        for (UICollectionViewCell *vis in strongSelf.collectionView.visibleCells) {
            if ([vis isKindOfClass:LCATBaseAppCell.class] && [((LCATBaseAppCell *)vis).representedKey isEqualToString:storageKey]) {
                if (isCover) [(LCATBaseAppCell *)vis updateCoverImage:img];
                else [(LCATBaseAppCell *)vis updateIconImage:img];
            }
        }
    });
}

- (UIEdgeInsets)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout insetForSectionAtIndex:(NSInteger)section {
    LCATLayoutMode mode = [self effectiveLayoutMode];
    if (mode == LCATLayoutModeHorizontalCover) {
        return UIEdgeInsetsMake(10, 16, 10, 16);
    }
    if (mode == LCATLayoutModeDesktopGrid) {
        return UIEdgeInsetsMake(12, 16, 22, 16);
    }
    return UIEdgeInsetsMake(8, 12, 20, 12);
}

- (CGFloat)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout minimumInteritemSpacingForSectionAtIndex:(NSInteger)section {
    return [[LCATSettingsStore shared] layoutConfigForMode:[self effectiveLayoutMode]].itemSpacing;
}

- (CGFloat)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)layout minimumLineSpacingForSectionAtIndex:(NSInteger)section {
    LCATLayoutMode mode = [self effectiveLayoutMode];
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
    BOOL landscape = collectionView.bounds.size.width > collectionView.bounds.size.height;

    switch (mode) {
        case LCATLayoutModeDesktopGrid: {
            CGFloat deskW = MAX(100.0, collectionView.bounds.size.width - 32.0);
            NSInteger cols = MAX(1, MIN(6, cfg.columnsPerRow + (landscape ? 1 : 0)));
            CGFloat w = floor((deskW - sp * (cols - 1)) / cols);
            return CGSizeMake(w, 92.0);
        }
        case LCATLayoutModeAnimeCard: {
            NSInteger cols = MAX(1, MIN(6, cfg.columnsPerRow + (landscape ? 1 : 0)));
            CGFloat w = floor((availW - sp * (cols - 1)) / cols);
            return CGSizeMake(MAX(140.0, w), 144.0);
        }
        case LCATLayoutModeHorizontalCover: {
            CGFloat w = [self horizontalCoverWidthForBounds:collectionView.bounds];
            CGFloat h = MAX(120.0, floor((collectionView.bounds.size.height - 20.0 - sp) * 0.5));
            return CGSizeMake(w, h);
        }
        case LCATLayoutModeLargePoster: {
            NSInteger cols = MAX(1, MIN(6, cfg.columnsPerRow + (landscape ? 1 : 0)));
            CGFloat w = floor((availW - sp * (cols - 1)) / cols);
            return CGSizeMake(MAX(140.0, w), MIN(360.0, w * 1.38));
        }
        case LCATLayoutModeMinimalIcon: {
            NSInteger cols = MAX(1, MIN(6, cfg.columnsPerRow + (landscape ? 2 : 0)));
            CGFloat w = floor((availW - sp * (cols - 1)) / cols);
            return CGSizeMake(MAX(50.0, w), MAX(52.0, MIN(w, cfg.iconSize + 10.0)));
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
    if ([self effectiveLayoutMode] != LCATLayoutModeHorizontalCover || self.filtered.count == 0) {
        [self.backgroundEngine clearTemporaryGameBackgroundAnimated:YES];
        return;
    }
    NSUInteger idx = (NSUInteger)MAX(0, MIN(self.focusedIndex, (NSInteger)self.filtered.count - 1));
    LCATAppEntry *entry = self.filtered[idx];
    LCATGameCustomConfig *cfg = [s gameConfigForStorageKey:entry.storageKey];
    self.consoleTitleLabel.text = cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;
    self.consoleBioLabel.text = cfg.gameBio.length ? cfg.gameBio : (entry.remark.length ? entry.remark : entry.bundleId);

    if (s.autoSwitchThemePerGame) {
        NSString *bg = [cfg fullPathForRelativeFile:cfg.detailBackgroundFile]
                    ?: [cfg fullPathForRelativeFile:cfg.landscapeCoverFile]
                    ?: [cfg fullPathForRelativeFile:cfg.portraitCoverFile];
        UIColor *accent = nil;
        if (cfg.themeColorHex.length) {
            accent = [LCATSettingsStore colorFromHex:cfg.themeColorHex fallback:[s resolvedPrimaryColor]];
        } else if (s.autoGameAccentColor) {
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

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (self.jiggleEditMode) return;
    if (indexPath.item < 0 || indexPath.item >= (NSInteger)self.filtered.count) return;
    LCATAppEntry *entry = self.filtered[(NSUInteger)indexPath.item];
    if ([self effectiveLayoutMode] == LCATLayoutModeHorizontalCover && indexPath.item != self.focusedIndex) {
        self.focusedIndex = indexPath.item;
        [collectionView scrollToItemAtIndexPath:indexPath atScrollPosition:UICollectionViewScrollPositionCenteredHorizontally animated:YES];
        [self updateConsoleDockForFocusedIndex];
        [collectionView reloadData];
        return;
    }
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

    // Immediate launch (LCATHostBridge posts LCATPrepareForGameLaunchNotification before openURL!)
    __weak typeof(self) weakSelf = self;
    [LCATHostBridge launchEntry:entry containerUUID:containerUUID forceJIT:forceJIT completion:^(BOOL accepted, NSString * _Nullable errorMessage) {
        if (!accepted && errorMessage.length) {
            [weakSelf resumeForForeground];
            [weakSelf showAlertTitle:@"无法启动" message:errorMessage];
        }
    }];
}

#pragma mark - Header & Console Actions

- (void)switchToNativeMode {
    [self.view endEditing:YES];
    if (LCATIsBuiltInHostManagedMode()) {
        [self suspendForBackgroundOrMultitask:NO];
        [self restoreHostBarsIfNeeded];
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"LCUltimateBuiltInAnimeThemeEnabled"];
        [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:[LCATSettingsStore shared]];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCUltimateBuiltInThemeModeDidChange" object:nil];
        return;
    }
    LCATSettingsStore *s = [LCATSettingsStore shared];
    s.layoutMode = LCATLayoutModeNativeList;
    [s saveAndNotify];
    [self suspendForBackgroundOrMultitask:NO];
}

- (void)returnFromNativeMode {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    s.layoutMode = LCATLayoutModeAnimeCard;
    [s saveAndNotify];
    [self resumeForForeground];
    [self refreshApps];
}

- (UIMenu *)buildLayoutMenu {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    NSArray<NSString *> *icons = @[@"list.bullet", @"square.grid.3x3.fill", @"rectangle.grid.2x2.fill", @"rectangle.split.3x1.fill", @"photo.fill", @"circle.grid.3x3.fill"];
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    NSInteger startIdx = LCATIsBuiltInHostManagedMode() ? 1 : 0;
    for (NSInteger i = startIdx; i <= 5; i++) {
        NSString *title = [LCATSettingsStore nameForLayoutMode:(LCATLayoutMode)i];
        UIAction *act = [UIAction actionWithTitle:title
                                            image:[UIImage systemImageNamed:icons[(NSUInteger)i]]
                                       identifier:nil
                                          handler:^(UIAction *a) {
            LCATSettingsStore *st = [LCATSettingsStore shared];
            st.layoutMode = (LCATLayoutMode)i;
            [st saveAndNotify];
            if (i != LCATLayoutModeNativeList) {
                [LCATToastBannerView showInView:weakSelf.view symbolName:icons[(NSUInteger)i] message:[NSString stringWithFormat:@"已切换为%@", title]];
            }
        }];
        act.state = (i == s.layoutMode) ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:act];
    }
    return [UIMenu menuWithTitle:@"启动器布局" children:actions];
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
                NSMutableArray *arr = [s.customCategories mutableCopy];
                [arr removeObject:cat];
                s.customCategories = arr;
                if ([s.selectedCategoryKey isEqualToString:cat]) s.selectedCategoryKey = @"__all__";
                [s saveAndNotify];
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
    UIAlertController *al = [UIAlertController alertControllerWithTitle:@"新增游戏分类" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"例如：Switch / 音游 / Galgame"; }];
    __weak typeof(self) weakSelf = self;
    [al addAction:[UIAlertAction actionWithTitle:@"添加" style:UIAlertActionStyleDefault handler:^(UIAlertAction *ok) {
        NSString *name = [al.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (name.length == 0) return;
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
    [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}


#pragma mark - 微珠胶囊弹出面板

// 悬浮球大小/小圆点闪烁间隔/小圆点颜色与微珠模块共用同一份偏好
// （外层为原玻璃球，颜色与闪烁只作用于中心小圆点）
// （LCFloatingMenu.*，经 LCOrbitStorage 读写），改完发通知让微珠实时刷新。
// 这三项只放在这里，微珠设置里不再重复。
static CGFloat LCATBeadPref(NSString *key, CGFloat def) {
    id v = [LCOrbitStorage objectForKey:key module:@"LCFloatingMenu"];
    return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : def;
}
static void LCATBeadSetPref(NSString *key, CGFloat value) {
    [LCOrbitStorage setObject:@(value) forKey:key module:@"LCFloatingMenu"];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCBeadAppearanceChanged" object:nil];
}
static CGFloat LCATBeadDiameter(void) {
    CGFloat fallback = MIN(1.90, MAX(0.70, LCATBeadPref(@"orbWidth", 12) / 12.0));
    CGFloat scale = MIN(1.90, MAX(0.70, LCATBeadPref(@"orbScale", fallback)));
    return MIN(72.0, MAX(40.0, 54.0 * scale));
}
static NSString *LCATBeadBlinkText(CGFloat value) {
    if (value < 0.1) return @"关闭";
    NSString *text = [NSString stringWithFormat:@"%.2f", value];
    while ([text hasSuffix:@"0"]) text = [text substringToIndex:text.length - 1];
    if ([text hasSuffix:@"."]) text = [text substringToIndex:text.length - 1];
    return [text stringByAppendingString:@"s"];
}
static NSArray<UIColor *> *LCATBeadColors(void) {
    return @[UIColor.whiteColor,
             [UIColor colorWithRed:.10 green:.10 blue:.12 alpha:1],
             [UIColor colorWithRed:.04 green:.52 blue:1 alpha:1],
             [UIColor colorWithRed:.20 green:.78 blue:.35 alpha:1],
             [UIColor colorWithRed:1 green:.58 blue:0 alpha:1],
             [UIColor colorWithRed:1 green:.23 blue:.19 alpha:1],
             [UIColor colorWithRed:.62 green:.36 blue:1 alpha:1]];
}

- (void)toggleBeadPanel {
    if (self.beadPanel) { [self dismissBeadPanel]; return; }
    [self showBeadPanel];
}

#pragma mark - 左下角按钮隐藏/恢复四胶囊导航

- (void)updateCapsuleToggleButtonIcon {
    // 胶囊显示时图标为隐藏（eye.slash），隐藏后为列表（点它恢复导航）
    NSString *iconName = self.headerCapsulesHidden ? @"list.bullet" : @"eye.slash.fill";
    [self.capsuleToggleButton setImage:[UIImage systemImageNamed:iconName] forState:UIControlStateNormal];
    self.capsuleToggleButton.accessibilityLabel = self.headerCapsulesHidden ? @"显示导航按钮" : @"隐藏导航按钮";
}

- (void)handleCapsuleToggleDrag:(UILongPressGestureRecognizer *)gesture {
    UIView *host = self.view;
    if (!host || host.bounds.size.width <= 0 || host.bounds.size.height <= 0) return;
    CGPoint touch = [gesture locationInView:host];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        // 长按成立：抑制松手时的点击切换，记住手指与按钮中心的偏移避免跳位
        self.capsuleToggleSuppressTap = YES;
        self.capsuleToggleDragOffset = CGPointMake(self.capsuleToggleButton.center.x - touch.x,
                                                   self.capsuleToggleButton.center.y - touch.y);
        UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [haptic impactOccurred];
        [UIView animateWithDuration:.15 animations:^{
            self.capsuleToggleButton.transform = CGAffineTransformMakeScale(1.12, 1.12);
        }];
        [host bringSubviewToFront:self.capsuleToggleButton];
    } else if (gesture.state == UIGestureRecognizerStateChanged) {
        UIEdgeInsets safe = host.safeAreaInsets;
        CGFloat half = self.capsuleToggleButton.bounds.size.width * 0.5;
        CGFloat cx = MIN(MAX(touch.x + self.capsuleToggleDragOffset.x, safe.left + half + 4.0),
                         MAX(safe.left + half + 4.0, host.bounds.size.width - safe.right - half - 4.0));
        CGFloat cy = MIN(MAX(touch.y + self.capsuleToggleDragOffset.y, safe.top + half + 4.0),
                         MAX(safe.top + half + 4.0, host.bounds.size.height - safe.bottom - half - 4.0));
        self.capsuleToggleButton.center = CGPointMake(cx, cy);
        // 实时更新比例，拖动中触发的布局也按当前位置排，不弹回
        self.capsuleToggleCenterRatio = CGPointMake(cx / host.bounds.size.width,
                                                    cy / host.bounds.size.height);
    } else if (gesture.state == UIGestureRecognizerStateEnded ||
               gesture.state == UIGestureRecognizerStateCancelled ||
               gesture.state == UIGestureRecognizerStateFailed) {
        [UIView animateWithDuration:.15 animations:^{
            self.capsuleToggleButton.transform = CGAffineTransformIdentity;
        }];
        if (self.capsuleToggleCenterRatio.x >= 0) {
            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
            [defaults setDouble:self.capsuleToggleCenterRatio.x forKey:LCATCapsuleToggleCenterXRatioKey];
            [defaults setDouble:self.capsuleToggleCenterRatio.y forKey:LCATCapsuleToggleCenterYRatioKey];
            [defaults synchronize];
        }
        // 松手若顺带触发 TouchUpInside 会在紧接着的瞬间发生，先挡住再解除抑制，
        // 之后正常点按不受影响。
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            weakSelf.capsuleToggleSuppressTap = NO;
            [weakSelf.view setNeedsLayout];
        });
    }
}

- (void)toggleHeaderCapsules {
    if (self.capsuleToggleSuppressTap) return; // 长按拖动松手，不切换显隐
    self.headerCapsulesHidden = !self.headerCapsulesHidden;
    [NSUserDefaults.standardUserDefaults setBool:self.headerCapsulesHidden forKey:LCATHeaderCapsulesHiddenKey];
    [NSUserDefaults.standardUserDefaults synchronize];

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];

    // 隐藏胶囊时微珠面板一并关闭（它的入口就在胶囊里）；
    // 编辑模式的「完成」也在胶囊行里，先退出编辑再隐藏。
    if (self.headerCapsulesHidden && self.beadPanel) [self dismissBeadPanel];
    if (self.headerCapsulesHidden && self.jiggleEditMode) [self exitJiggleEditMode];
    [self updateCapsuleToggleButtonIcon];

    if (self.headerCapsulesHidden) {
        // 胶囊淡出，分类条/应用区同时上移补位
        [UIView animateWithDuration:.25 animations:^{
            self.headerGlassBar.alpha = 0;
            [self.view setNeedsLayout];
            [self.view layoutIfNeeded];
        } completion:^(BOOL done) {
            if (self.headerCapsulesHidden) self.headerGlassBar.hidden = YES;
            self.headerGlassBar.alpha = 1;
        }];
    } else {
        self.headerGlassBar.hidden = NO;
        self.headerGlassBar.alpha = 0;
        [UIView animateWithDuration:.25 animations:^{
            self.headerGlassBar.alpha = 1;
            [self.view setNeedsLayout];
            [self.view layoutIfNeeded];
        }];
    }
}

- (UIView *)beadPanelSliderRow:(NSString *)title value:(NSString *)value tag:(NSInteger)tag
                           min:(float)min max:(float)max current:(float)current
                     textColor:(UIColor *)textColor secondary:(UIColor *)secondary
                       primary:(UIColor *)primary {
    UIView *row = [UIView new];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row.heightAnchor constraintEqualToConstant:66].active = YES;
    UILabel *name = [UILabel new];
    name.text = title;
    name.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    name.textColor = textColor;
    name.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:name];
    UILabel *val = [UILabel new];
    val.text = value;
    val.tag = tag + 1000;
    val.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    val.textAlignment = NSTextAlignmentRight;
    val.textColor = secondary;
    val.translatesAutoresizingMaskIntoConstraints = NO;
    [val setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
    [val setContentCompressionResistancePriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
    [row addSubview:val];
    UISlider *slider = [UISlider new];
    slider.minimumValue = min; slider.maximumValue = max; slider.value = current;
    slider.tag = tag; slider.continuous = YES;
    slider.tintColor = primary;
    slider.maximumTrackTintColor = [secondary colorWithAlphaComponent:.35];
    slider.accessibilityLabel = title;
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    [slider addTarget:self action:@selector(beadPanelSliderChanged:) forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self action:@selector(beadPanelSliderReleased:)
     forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [row addSubview:slider];
    [NSLayoutConstraint activateConstraints:@[
        [name.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:16],
        [name.topAnchor constraintEqualToAnchor:row.topAnchor constant:10],
        [val.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16],
        [val.firstBaselineAnchor constraintEqualToAnchor:name.firstBaselineAnchor],
        [val.leadingAnchor constraintGreaterThanOrEqualToAnchor:name.trailingAnchor constant:8],
        [slider.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:16],
        [slider.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16],
        [slider.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:6]
    ]];
    return row;
}

- (void)showBeadPanel {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATThemePreset *preset = [s activePreset];
    UIColor *primary = [s resolvedPrimaryColor];
    UIColor *textColor = [s resolvedAppInterfaceTextColor];
    UIColor *secondary = [s resolvedAppInterfaceSecondaryTextColor];

    UIControl *backdrop = [UIControl new];
    backdrop.backgroundColor = UIColor.clearColor;
    [backdrop addTarget:self action:@selector(dismissBeadPanel) forControlEvents:UIControlEventTouchUpInside];
    [self.launcherPanel addSubview:backdrop];
    self.beadPanelBackdrop = backdrop;

    // 液态玻璃面板，底色与上方四胶囊同算法跟随主题
    LCATGlassView *panel = [[LCATGlassView alloc] initWithCornerRadius:24.0];
    panel.interactiveGlass = YES;
    panel.enhancedRim = YES;
    panel.specularBoost = 1.25;
    UIColor *capsuleColor = primary;
    CGFloat br = 0, bg = 0, bb = 0, ba = 0, pr = 0, pg = 0, pb = 0, pa = 0;
    if ([preset.canvasTopColor getRed:&br green:&bg blue:&bb alpha:&ba] &&
        [primary getRed:&pr green:&pg blue:&pb alpha:&pa]) {
        capsuleColor = [UIColor colorWithRed:br * 0.45 + pr * 0.55
                                       green:bg * 0.45 + pg * 0.55
                                        blue:bb * 0.45 + pb * 0.55 alpha:1.0];
    }
    [panel applyThemeWithTint:capsuleColor borderColor:primary opacity:0.72
                       isDark:preset.isDark glassEnabled:YES
            preferNativeGlass:s.preferNativeLiquidGlass
               glassIntensity:MAX(0.8, s.glassIntensity)];
    [self.launcherPanel addSubview:panel];
    self.beadPanel = panel;

    UIStackView *stack = [UIStackView new];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 2;
    [panel.contentView addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:panel.contentView.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:panel.contentView.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:panel.contentView.topAnchor constant:6],
        [stack.bottomAnchor constraintEqualToAnchor:panel.contentView.bottomAnchor constant:-12]
    ]];

    CGFloat diameter = LCATBeadDiameter();
    [stack addArrangedSubview:[self beadPanelSliderRow:@"悬浮球大小"
        value:[NSString stringWithFormat:@"%d", (int)lround(diameter)]
        tag:116 min:40 max:72 current:diameter
        textColor:textColor secondary:secondary primary:primary]];
    CGFloat blink = MIN(3.0, MAX(0.0, LCATBeadPref(@"fmOrbBlinkInterval", 0)));
    [stack addArrangedSubview:[self beadPanelSliderRow:@"小圆点闪烁间隔"
        value:LCATBeadBlinkText(blink) tag:117 min:0 max:3 current:blink
        textColor:textColor secondary:secondary primary:primary]];

    UIView *colorRow = [UIView new];
    colorRow.translatesAutoresizingMaskIntoConstraints = NO;
    [colorRow.heightAnchor constraintEqualToConstant:76].active = YES;
    UILabel *colorName = [UILabel new];
    colorName.text = @"小圆点颜色";
    colorName.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    colorName.textColor = textColor;
    colorName.translatesAutoresizingMaskIntoConstraints = NO;
    [colorRow addSubview:colorName];
    UIStackView *dots = [UIStackView new];
    dots.translatesAutoresizingMaskIntoConstraints = NO;
    dots.axis = UILayoutConstraintAxisHorizontal;
    dots.alignment = UIStackViewAlignmentCenter;
    dots.distribution = UIStackViewDistributionEqualSpacing;
    [colorRow addSubview:dots];
    NSArray<NSString *> *names = @[@"白色", @"黑色", @"蓝色", @"绿色", @"橙色", @"红色", @"紫色"];
    NSInteger selected = (NSInteger)MIN(6, MAX(0, LCATBeadPref(@"fmOrbColor", 5)));
    for (NSInteger i = 0; i < 7; i++) {
        UIButton *dot = [UIButton buttonWithType:UIButtonTypeCustom];
        dot.tag = 2100 + i;
        dot.backgroundColor = LCATBeadColors()[i];
        dot.layer.cornerRadius = 17;
        dot.layer.borderWidth = i == selected ? 3 : .8;
        dot.layer.borderColor = (i == selected ? textColor
            : [secondary colorWithAlphaComponent:.45]).CGColor;
        dot.accessibilityLabel = names[i];
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        [dot.widthAnchor constraintEqualToConstant:34].active = YES;
        [dot.heightAnchor constraintEqualToConstant:34].active = YES;
        [dot addTarget:self action:@selector(beadPanelColorTapped:) forControlEvents:UIControlEventTouchUpInside];
        [dots addArrangedSubview:dot];
    }
    [NSLayoutConstraint activateConstraints:@[
        [colorName.leadingAnchor constraintEqualToAnchor:colorRow.leadingAnchor constant:16],
        [colorName.topAnchor constraintEqualToAnchor:colorRow.topAnchor constant:10],
        [dots.leadingAnchor constraintEqualToAnchor:colorRow.leadingAnchor constant:16],
        [dots.trailingAnchor constraintEqualToAnchor:colorRow.trailingAnchor constant:-16],
        [dots.topAnchor constraintEqualToAnchor:colorName.bottomAnchor constant:8],
        [dots.heightAnchor constraintEqualToConstant:34]
    ]];
    [stack addArrangedSubview:colorRow];

    // 三个功能下面再加「设置」按钮，点击进入微珠设置
    UIView *settingsRow = [UIView new];
    settingsRow.translatesAutoresizingMaskIntoConstraints = NO;
    [settingsRow.heightAnchor constraintEqualToConstant:56].active = YES;
    UIButton *settings = [UIButton buttonWithType:UIButtonTypeSystem];
    [settings setImage:[UIImage systemImageNamed:@"gearshape.fill"] forState:UIControlStateNormal];
    [settings setTitle:@" 设置" forState:UIControlStateNormal];
    settings.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    settings.backgroundColor = [primary colorWithAlphaComponent:.92];
    settings.tintColor = UIColor.whiteColor;
    [settings setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    settings.layer.cornerRadius = 14;
    settings.layer.cornerCurve = kCACornerCurveContinuous;
    settings.accessibilityLabel = @"设置";
    settings.translatesAutoresizingMaskIntoConstraints = NO;
    [settings addTarget:self action:@selector(beadPanelOpenSettings) forControlEvents:UIControlEventTouchUpInside];
    [settingsRow addSubview:settings];
    [NSLayoutConstraint activateConstraints:@[
        [settings.leadingAnchor constraintEqualToAnchor:settingsRow.leadingAnchor constant:16],
        [settings.trailingAnchor constraintEqualToAnchor:settingsRow.trailingAnchor constant:-16],
        [settings.topAnchor constraintEqualToAnchor:settingsRow.topAnchor constant:6],
        [settings.heightAnchor constraintEqualToConstant:44]
    ]];
    [stack addArrangedSubview:settingsRow];

    [self layoutBeadPanel];
    panel.alpha = 0;
    panel.transform = CGAffineTransformMakeScale(.92, .92);
    [UIView animateWithDuration:.28 delay:0 usingSpringWithDamping:.72 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{
        panel.alpha = 1;
        panel.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)layoutBeadPanel {
    if (!self.beadPanel) return;
    CGRect b = self.launcherPanel.bounds;
    self.beadPanelBackdrop.frame = b;
    CGFloat panelW = MIN(340.0, MAX(260.0, b.size.width - 24.0));
    CGFloat panelH = 288.0;
    CGRect bead = [self.beadButton convertRect:self.beadButton.bounds toView:self.launcherPanel];
    CGFloat x = CGRectGetMidX(bead) - panelW * .5;
    x = MIN(MAX(12.0, x), MAX(12.0, b.size.width - panelW - 12.0));
    CGFloat y = CGRectGetMaxY(self.headerGlassBar.frame) + 8.0;
    y = MIN(y, MAX(12.0, b.size.height - panelH - 12.0));
    self.beadPanel.frame = CGRectMake(x, y, panelW, panelH);
}

- (void)dismissBeadPanel {
    if (!self.beadPanel) return;
    UIView *panel = self.beadPanel;
    UIControl *backdrop = self.beadPanelBackdrop;
    self.beadPanel = nil;
    self.beadPanelBackdrop = nil;
    [UIView animateWithDuration:.18 animations:^{
        panel.alpha = 0;
        panel.transform = CGAffineTransformMakeScale(.95, .95);
    } completion:^(BOOL done) {
        [panel removeFromSuperview];
        [backdrop removeFromSuperview];
    }];
}

- (void)beadPanelSliderChanged:(UISlider *)slider {
    // 拖动时节流写配置（每写一次都是整份配置的加锁读改写），松手必写
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    BOOL due = now - self.beadPanelLastWrite >= .12;
    if (slider.tag == 116) {
        CGFloat diameter = round(MIN(72.0, MAX(40.0, slider.value)));
        slider.value = diameter;
        ((UILabel *)[slider.superview viewWithTag:1116]).text =
            [NSString stringWithFormat:@"%d", (int)diameter];
        if (due) { self.beadPanelLastWrite = now; LCATBeadSetPref(@"orbScale", diameter / 54.0); }
    } else if (slider.tag == 117) {
        CGFloat blink = round(MIN(3.0, MAX(0.0, slider.value)) * 20) / 20;
        if (blink < .1) blink = 0;
        slider.value = blink;
        ((UILabel *)[slider.superview viewWithTag:1117]).text = LCATBeadBlinkText(blink);
        if (due) { self.beadPanelLastWrite = now; LCATBeadSetPref(@"fmOrbBlinkInterval", blink); }
    }
}
- (void)beadPanelSliderReleased:(UISlider *)slider {
    self.beadPanelLastWrite = NSDate.timeIntervalSinceReferenceDate;
    if (slider.tag == 116) LCATBeadSetPref(@"orbScale", slider.value / 54.0);
    else if (slider.tag == 117) LCATBeadSetPref(@"fmOrbBlinkInterval", slider.value);
}
- (void)beadPanelColorTapped:(UIButton *)dot {
    NSInteger index = dot.tag - 2100;
    if (index < 0 || index > 6) return;
    LCATBeadSetPref(@"fmOrbColor", index);
    UIColor *textColor = [[LCATSettingsStore shared] resolvedAppInterfaceTextColor];
    UIColor *secondary = [[LCATSettingsStore shared] resolvedAppInterfaceSecondaryTextColor];
    for (UIView *view in dot.superview.subviews) {
        if (![view isKindOfClass:UIButton.class]) continue;
        BOOL selected = view.tag == dot.tag;
        view.layer.borderWidth = selected ? 3 : .8;
        view.layer.borderColor = (selected ? textColor
            : [secondary colorWithAlphaComponent:.45]).CGColor;
    }
}
- (void)beadPanelOpenSettings {
    [self dismissBeadPanel];
    // 走微珠模块已装好的宿主设置入口（与长按悬浮球进设置同一条路）
    NSMutableDictionary *reply = [NSMutableDictionary dictionary];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCOrbitOpenHostSettings"
                                                      object:nil userInfo:@{@"reply": reply}];
    if (![reply[@"handled"] boolValue]) {
        [LCATToastBannerView showInView:self.view symbolName:@"gearshape.fill"
                                message:@"微珠设置未就绪"];
    }
}

- (void)openJITManager {
    if (self.presentedViewController) return;
    [self refreshApps];

    LCATJITManagerViewController *jitVC = [[LCATJITManagerViewController alloc] initWithEntries:self.entries];
    __weak typeof(self) weakSelf = self;
    jitVC.onJITStateChanged = ^{
        [weakSelf refreshApps];
    };
    jitVC.onLaunchApp = ^(LCATAppEntry *entry, NSNumber * _Nullable forceJIT) {
        [weakSelf launchEntry:entry containerUUID:nil forceJIT:forceJIT];
    };

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:jitVC];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    if (nav.sheetPresentationController) {
        nav.sheetPresentationController.detents = @[
            [UISheetPresentationControllerDetent mediumDetent],
            [UISheetPresentationControllerDetent largeDetent]
        ];
        nav.sheetPresentationController.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
        nav.sheetPresentationController.prefersGrabberVisible = YES;
    }
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)openSideStore {
    [LCATHostBridge launchBuiltInSideStoreWithCompletion:^(BOOL accepted, NSString * _Nullable errorMessage) {
        if (!accepted && errorMessage.length) {
            [self resumeForForeground];
            [self showAlertTitle:@"SideStore 启动失败" message:errorMessage];
        }
    }];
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
    UIColor *primary = [s resolvedPrimaryColor];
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
        if (active) {
            // 选中胶囊与上方导航四胶囊同款液态玻璃，底色跟随主题
            // （canvasTop 与 primary 同比例混合），无灰底无阴影
            pill.backgroundColor = UIColor.clearColor;
            pill.clipsToBounds = YES;
            pill.layer.shadowOpacity = 0;
            UIColor *capsuleColor = primary;
            CGFloat br = 0, bg = 0, bb = 0, ba = 0, pr = 0, pg = 0, pb = 0, pa = 0;
            if ([preset.canvasTopColor getRed:&br green:&bg blue:&bb alpha:&ba] &&
                [primary getRed:&pr green:&pg blue:&pb alpha:&pa]) {
                capsuleColor = [UIColor colorWithRed:br * 0.45 + pr * 0.55
                                               green:bg * 0.45 + pg * 0.55
                                                blue:bb * 0.45 + pb * 0.55
                                               alpha:1.0];
            }
            LCATGlassView *glass = [[LCATGlassView alloc] initWithCornerRadius:13.0];
            glass.interactiveGlass = YES;
            glass.enhancedRim = YES;
            glass.specularBoost = 1.25;
            glass.userInteractionEnabled = NO;
            glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [glass applyThemeWithTint:capsuleColor borderColor:primary
                              opacity:0.55 isDark:preset.isDark
                         glassEnabled:YES preferNativeGlass:s.preferNativeLiquidGlass
                       glassIntensity:MAX(0.8, s.glassIntensity)];
            [pill insertSubview:glass atIndex:0];
            glass.translatesAutoresizingMaskIntoConstraints = NO;
            [NSLayoutConstraint activateConstraints:@[
                [glass.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor],
                [glass.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor],
                [glass.topAnchor constraintEqualToAnchor:pill.topAnchor],
                [glass.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor],
            ]];
            [pill bringSubviewToFront:pill.titleLabel];
            [pill setTitleColor:(([s hasCustomBackgroundImage] || preset.isDark) ? UIColor.whiteColor : UIColor.blackColor) forState:UIControlStateNormal];
            pill.layer.borderWidth = 0.0;
        } else {
            pill.backgroundColor = UIColor.clearColor;
            [pill setTitleColor:[(([s hasCustomBackgroundImage] || preset.isDark) ? UIColor.whiteColor : UIColor.blackColor) colorWithAlphaComponent:0.85] forState:UIControlStateNormal];
            pill.layer.borderWidth = 0.0;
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
    manage.backgroundColor = UIColor.clearColor;
    [manage setTitleColor:[(([s hasCustomBackgroundImage] || preset.isDark) ? UIColor.whiteColor : UIColor.blackColor) colorWithAlphaComponent:0.85] forState:UIControlStateNormal];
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
        } else if (self.searchBar.text.length > 0) {
            self.searchBar.text = @"";
            [self filterApps];
        }
        return;
    }
    if (self.presentedViewController) return;

    if (action == LCATGamepadActionLayoutY) {
        NSInteger next = s.layoutMode + 1;
        if (next > LCATLayoutModeMinimalIcon) next = LCATLayoutModeDesktopGrid;
        s.layoutMode = (LCATLayoutMode)next;
        [s saveAndNotify];
        return;
    }

    if (action == LCATGamepadActionPrevCategoryL1 || action == LCATGamepadActionNextCategoryR1) {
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

- (void)updateHeaderEditingButtonsVisibility {
    BOOL editing = self.jiggleEditMode;
    self.doneEditingButton.hidden = !editing;
    self.settingsButton.hidden = editing;
    self.jitButton.hidden = editing;
    self.sideStoreButton.hidden = editing || ![LCATHostBridge isBuiltInSideStoreAvailable];
}

- (void)enterJiggleEditMode {
    if (self.jiggleEditMode) return;
    self.jiggleEditMode = YES;
    [self updateHeaderEditingButtonsVisibility];
    for (UICollectionViewCell *c in self.collectionView.visibleCells) {
        NSIndexPath *ip = [self.collectionView indexPathForCell:c];
        if ([c isKindOfClass:LCATBaseAppCell.class] && ip && ip.item < (NSInteger)self.filtered.count) {
            LCATAppEntry *entry = self.filtered[(NSUInteger)ip.item];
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
    [self updateHeaderEditingButtonsVisibility];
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
    UIAlertController *al = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"移除「%@」？", name]
                                                                message:@"可选择仅从主屏幕隐藏，或彻底卸载应用。"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [al addAction:[UIAlertAction actionWithTitle:@"从主屏幕隐藏" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSError *err = nil;
        if ([LCATHostBridge setEntry:entry hidden:YES error:&err]) {
            [weakSelf refreshApps];
            [LCATToastBannerView showInView:weakSelf.view symbolName:@"eye.slash.fill" message:[NSString stringWithFormat:@"已隐藏「%@」", name]];
        } else {
            [weakSelf showAlertTitle:@"隐藏失败" message:err.localizedDescription ?: @"无法写入 LCAppInfo.plist"];
        }
    }]];
    if (!entry.isShared) {
        [al addAction:[UIAlertAction actionWithTitle:@"卸载应用…" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            [weakSelf confirmUninstallEntry:entry];
        }]];
    }
    [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

#pragma mark - Native iOS 26 Liquid Glass Context Menu (UIContextMenu)

- (nullable UIContextMenuConfiguration *)collectionView:(UICollectionView *)collectionView
               contextMenuConfigurationForItemAtIndexPath:(NSIndexPath *)indexPath
                                                    point:(CGPoint)point {
    if (self.jiggleEditMode) return nil;
    if (indexPath.item < 0 || indexPath.item >= (NSInteger)self.filtered.count) return nil;
    LCATAppEntry *entry = self.filtered[(NSUInteger)indexPath.item];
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

    BOOL canEditHome = (self.searchBar.text.length == 0 && [s.selectedCategoryKey isEqualToString:@"__all__"] && [self effectiveLayoutMode] != LCATLayoutModeHorizontalCover);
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
        [[LCATSettingsStore shared] resetGameConfigForStorageKey:entry.storageKey];
        [weakSelf filterApps];
        [LCATToastBannerView showInView:weakSelf.view symbolName:@"arrow.counterclockwise" message:@"已恢复默认外观"];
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

    // Direct JIT Launch Script selector (for non-32-bit apps)
    if (!entry.is32Bit) {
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
        [fileItems addObject:[UIMenu menuWithTitle:scriptMenuTitle
                                             image:[UIImage systemImageNamed:@"doc.text"]
                                        identifier:nil
                                           options:0
                                          children:@[defScript, univScript, legacyScript, importScript]]];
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
            UIAlertController *al = [UIAlertController alertControllerWithTitle:@"应用包目录" message:msg ?: @"无法跳转" preferredStyle:UIAlertControllerStyleAlert];
            if (path.length) {
                [al addAction:[UIAlertAction actionWithTitle:@"复制路径" style:UIAlertActionStyleDefault handler:^(UIAlertAction *c) {
                    UIPasteboard.generalPasteboard.string = path;
                    [LCATToastBannerView showInView:weakSelf.view symbolName:@"doc.on.doc" message:@"已复制目录路径"];
                }]];
            }
            [al addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
            [weakSelf presentViewController:al animated:YES completion:nil];
        }];
    }];
    UIAction *copyURL = [UIAction actionWithTitle:@"复制启动 URL" image:[UIImage systemImageNamed:@"link"] identifier:nil handler:^(UIAction *a) {
        NSString *u = [LCATHostBridge launchURLStringForEntry:entry containerUUID:nil forceJIT:nil];
        if (u.length) {
            UIPasteboard.generalPasteboard.string = u;
            [LCATToastBannerView showInView:weakSelf.view symbolName:@"link" message:@"已复制启动 URL"];
        }
    }];
    [fileItems addObject:[UIMenu menuWithTitle:@"文件与链接"
                                         image:[UIImage systemImageNamed:@"folder"]
                                    identifier:nil
                                       options:0
                                      children:@[openData, openBundle, copyURL]]];
    UIMenu *fileGroup = [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:fileItems];

    // Group 4: Hide / Uninstall
    NSMutableArray<UIAction *> *dangerItems = [NSMutableArray array];
    [dangerItems addObject:[UIAction actionWithTitle:entry.isHidden ? @"取消隐藏" : @"隐藏应用"
                                               image:[UIImage systemImageNamed:entry.isHidden ? @"eye" : @"eye.slash"]
                                          identifier:nil
                                             handler:^(UIAction *a) {
        NSError *err = nil;
        if ([LCATHostBridge setEntry:entry hidden:!entry.isHidden error:&err]) {
            [weakSelf refreshApps];
            [LCATToastBannerView showInView:weakSelf.view symbolName:entry.isHidden ? @"eye" : @"eye.slash" message:entry.isHidden ? @"已取消隐藏" : @"已隐藏应用"];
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
    return self.searchBar.text.length == 0 &&
           [s.selectedCategoryKey isEqualToString:@"__all__"] &&
           [self effectiveLayoutMode] != LCATLayoutModeHorizontalCover;
}

- (NSArray<UIDragItem *> *)collectionView:(UICollectionView *)collectionView
             itemsForBeginningDragSession:(id<UIDragSession>)session
                              atIndexPath:(NSIndexPath *)indexPath {
    if (![self canDragReorderNow] || indexPath.item < 0 || indexPath.item >= (NSInteger)self.filtered.count) return @[];
    LCATAppEntry *entry = self.filtered[(NSUInteger)indexPath.item];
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
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"分配游戏分类" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSString *cat in s.customCategories) {
        NSString *label = [cat isEqualToString:cfg.categoryTag] ? [@"✓ " stringByAppendingString:cat] : cat;
        [sheet addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            cfg.categoryTag = cat;
            [s saveGameConfig:cfg];
            [self filterApps];
        }]];
    }
    if (cfg.categoryTag.length) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"移出分类" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            cfg.categoryTag = nil;
            [s saveGameConfig:cfg];
            [self filterApps];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}


#pragma mark - Quick Rename / Quick Icon Change / Open Data Folder

- (void)quickRenameEntry:(LCATAppEntry *)entry {
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
    UIAlertController *al = [UIAlertController alertControllerWithTitle:@"更换显示名称"
                                                                message:@"仅修改启动器显示名称，不会修改原 IPA 或 Bundle ID；留空可恢复原名。"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = cfg.customDisplayName.length ? cfg.customDisplayName : entry.originalName;
        tf.placeholder = entry.originalName;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [al addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *val = [al.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
        cfg.customDisplayName = (val.length > 0 && ![val isEqualToString:entry.originalName]) ? val : nil;
        [[LCATSettingsStore shared] saveGameConfig:cfg];
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"恢复原名" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        cfg.customDisplayName = nil;
        [[LCATSettingsStore shared] saveGameConfig:cfg];
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

- (void)quickChangeIconForEntry:(LCATAppEntry *)entry {
    self.pendingQuickIconEntry = entry;
    LCATGameCustomConfig *cfg = [[LCATSettingsStore shared] gameConfigForStorageKey:entry.storageKey];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"更换应用图标"
                                                                   message:@"仅修改启动器图标显示，不改动原 IPA 签名。"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"从相册选择图片" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        PHPickerConfiguration *pc = [[PHPickerConfiguration alloc] init];
        pc.filter = [PHPickerFilter imagesFilter];
        pc.selectionLimit = 1;
        PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:pc];
        picker.delegate = weakSelf;
        [weakSelf presentViewController:picker animated:YES completion:nil];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"从「文件」导入图片" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIDocumentPickerViewController *doc = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeImage] asCopy:YES];
        doc.delegate = weakSelf;
        [weakSelf presentViewController:doc animated:YES completion:nil];
    }]];
    if (cfg.customIconFile.length > 0) {
        [sheet addAction:[UIAlertAction actionWithTitle:@"恢复原版图标" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            cfg.customIconFile = nil;
            [[LCATSettingsStore shared] saveGameConfig:cfg];
            weakSelf.pendingQuickIconEntry = nil;
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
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

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    NSItemProvider *prov = results.firstObject.itemProvider;
    if (!prov || ![prov canLoadObjectOfClass:UIImage.class]) {
        self.pendingQuickIconEntry = nil;
        return;
    }
    __weak typeof(self) weakSelf = self;
    [prov loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> obj, NSError *err) {
        UIImage *img = [obj isKindOfClass:UIImage.class] ? (UIImage *)obj : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf saveQuickCustomIconImage:img]; });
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
    [self saveQuickCustomIconImage:img];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    self.pendingQuickIconEntry = nil;
    self.pendingJITScriptEntry = nil;
}

- (void)openDataFolderForEntry:(LCATAppEntry *)entry {
    if (!entry.isShared && entry.containers.count > 1) {
        UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"选择要打开的数据容器" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
        __weak typeof(self) weakSelf = self;
        for (NSDictionary *c in entry.containers) {
            if (![c isKindOfClass:NSDictionary.class]) continue;
            NSString *name = [c[@"name"] isKindOfClass:NSString.class] ? c[@"name"] : @"默认容器";
            NSString *folder = [c[@"folderName"] isKindOfClass:NSString.class] ? c[@"folderName"] : nil;
            if (folder.length == 0) continue;
            NSString *label = [folder isEqualToString:entry.dataUUID] ? [name stringByAppendingString:@"（当前默认）"] : name;
            [sheet addAction:[UIAlertAction actionWithTitle:label style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                [weakSelf performOpenDataFolderForEntry:entry containerUUID:folder];
            }]];
        }
        [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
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
        UIAlertController *al = [UIAlertController alertControllerWithTitle:@"数据文件夹"
                                                                    message:message ?: @"无法打开数据文件夹"
                                                             preferredStyle:UIAlertControllerStyleAlert];
        if (folderPath.length > 0) {
            [al addAction:[UIAlertAction actionWithTitle:@"复制目录路径" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                UIPasteboard.generalPasteboard.string = folderPath;
            }]];
        }
        [al addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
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
    UIAlertController *al = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"卸载「%@」？", entry.originalName]
                                                                message:@"将删除该应用包。如需彻底清理钥匙串或管理多容器，建议使用原版列表。"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [al addAction:[UIAlertAction actionWithTitle:@"仅卸载应用（保留存档）" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        NSError *err = nil;
        if ([LCATHostBridge uninstallEntry:entry deleteContainers:NO error:&err]) {
            [self refreshApps];
        } else {
            [self showAlertTitle:@"卸载失败" message:err.localizedDescription ?: @"删除失败"];
        }
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"卸载并删除数据容器" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        NSError *err = nil;
        if ([LCATHostBridge uninstallEntry:entry deleteContainers:YES error:&err]) {
            [self refreshApps];
        } else {
            [self showAlertTitle:@"卸载失败" message:err.localizedDescription ?: @"删除失败"];
        }
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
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
    UIAlertController *al = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [al addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}

@end
