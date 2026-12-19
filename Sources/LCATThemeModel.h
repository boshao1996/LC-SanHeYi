#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCATLayoutMode) {
    LCATLayoutModeNativeList = 0,         // 原版列表模式
    LCATLayoutModeDesktopGrid = 1,        // iOS 桌面网格模式
    LCATLayoutModeAnimeCard = 2,          // 二次元游戏卡片模式
    LCATLayoutModeHorizontalCover = 3,    // 横向游戏封面模式
    LCATLayoutModeLargePoster = 4,        // 大型海报展示模式
    LCATLayoutModeMinimalIcon = 5,        // 极简图标模式
    LCATLayoutModeBannerTiles = 6,        // 横幅磁贴模式
    LCATLayoutModeCollectionFolders = 7,  // 聚合文件夹模式
    LCATLayoutModeFeaturedGrid = 8        // 精选混合桌面模式
};

typedef NS_ENUM(NSInteger, LCATLandscapePolicy) {
    LCATLandscapePolicyFollowMain = 0,    // 跟随当前布局（默认）
    LCATLandscapePolicyIndependent = 1,   // 横屏独立布局
    LCATLandscapePolicyConsole = 2        // 强制横向游戏封面
};

typedef NS_ENUM(NSInteger, LCATLayoutDensity) {
    LCATLayoutDensityStandard = 0,        // 标准
    LCATLayoutDensityCompact = 1,         // 紧凑
    LCATLayoutDensitySpacious = 2         // 宽松
};

typedef NS_ENUM(NSInteger, LCATCornerStyle) {
    LCATCornerStyleSystemSquircle = 0,    // 系统拟合 (0.2237 Continuous)
    LCATCornerStyleLight = 1,             // 轻圆角 (0.16)
    LCATCornerStyleSoft = 2,              // 柔和圆角 (0.26)
    LCATCornerStyleExtraRounded = 3,      // 超圆角 (0.32)
    LCATCornerStyleCircle = 4,            // 圆形 (0.50)
    LCATCornerStyleCustom = 5             // 自定义滑块
};

typedef NS_ENUM(NSInteger, LCATSortMode) {
    LCATSortModeCustom = 0,             // 自定义拖动排序
    LCATSortModeRecentPlayed = 1,       // 最近游玩优先
    LCATSortModeMostPlayed = 2,         // 游玩次数最多
    LCATSortModeName = 3                // 按名称排序
};

typedef NS_ENUM(NSInteger, LCATButtonStyle) {
    LCATButtonStyleLiquidPill = 0,
    LCATButtonStyleAnimeRim = 1,
    LCATButtonStyleSoftPastel = 2,
    LCATButtonStyleMinimal = 3
};

typedef NS_ENUM(NSInteger, LCATPopupStyle) {
    LCATPopupStyleLiquidGlass = 0,
    LCATPopupStyleFrostedDark = 1,
    LCATPopupStyleCleanLight = 2,
    LCATPopupStyleAnimeFramed = 3
};

typedef NS_ENUM(NSInteger, LCATCropMode) {
    LCATCropModeAspectFill = 0,
    LCATCropModeAspectFit = 1,
    LCATCropModeCustomTransform = 2
};

typedef NS_ENUM(NSInteger, LCATDecorMotif) {
    LCATDecorMotifRanaCat = 0,
    LCATDecorMotifSakura = 1,
    LCATDecorMotifStar = 2,
    LCATDecorMotifMoon = 3,
    LCATDecorMotifCrystal = 4,
    LCATDecorMotifSpiderLily = 5,
    LCATDecorMotifLeaf = 6,
    LCATDecorMotifSunHalo = 7,
    LCATDecorMotifButterfly = 8
};

@interface LCATThemePreset : NSObject
@property (nonatomic, copy) NSString *presetId;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic) BOOL isDark;
@property (nonatomic, copy) NSString *primaryHex;
@property (nonatomic, copy) NSString *secondaryHex;
@property (nonatomic, copy) NSString *accentHex;
@property (nonatomic, copy) NSString *textHex;
@property (nonatomic, copy) NSString *secondaryTextHex;
@property (nonatomic, copy) NSString *canvasTopHex;
@property (nonatomic, copy) NSString *canvasBottomHex;
@property (nonatomic, copy) NSString *cardTintHex;
@property (nonatomic, copy) NSString *cardBorderHex;
@property (nonatomic) LCATButtonStyle defaultButtonStyle;
@property (nonatomic) LCATPopupStyle defaultPopupStyle;
@property (nonatomic) LCATDecorMotif decorMotif;
@property (nonatomic) CGFloat defaultGlowRadius;

+ (NSArray<LCATThemePreset *> *)allPresets;
+ (LCATThemePreset *)presetForId:(nullable NSString *)presetId;

- (UIColor *)primaryColor;
- (UIColor *)secondaryColor;
- (UIColor *)accentColor;
- (UIColor *)textColor;
- (UIColor *)secondaryTextColor;
- (UIColor *)canvasTopColor;
- (UIColor *)canvasBottomColor;
- (UIColor *)cardTintColor;
- (UIColor *)cardBorderColor;
@end

@interface LCATGameCustomConfig : NSObject
@property (nonatomic, copy) NSString *storageKey;
@property (nonatomic, copy, nullable) NSString *customDisplayName;
@property (nonatomic, copy, nullable) NSString *customIconFile;         // relative inside game folder
@property (nonatomic, copy, nullable) NSString *portraitCoverFile;
@property (nonatomic, copy, nullable) NSString *landscapeCoverFile;
@property (nonatomic, copy, nullable) NSString *detailBackgroundFile;
@property (nonatomic, copy, nullable) NSString *themeColorHex;
@property (nonatomic, copy, nullable) NSString *gameBio;
@property (nonatomic, copy, nullable) NSString *categoryTag;            // 自定义分类名
@property (nonatomic) BOOL isPinned;                                    // 是否置顶常玩
@property (nonatomic) NSUInteger playCount;                             // 游玩启动次数
@property (nonatomic) NSTimeInterval lastPlayedTimestamp;               // 最后游玩时间戳

- (NSDictionary *)toDictionary;
+ (instancetype)fromDictionary:(NSDictionary *)dict storageKey:(NSString *)storageKey;
- (nullable NSString *)fullPathForRelativeFile:(nullable NSString *)rel;
@end

// Per-layout-mode configuration: only columns / icon size / spacing / font
// size are kept per layout mode. The remaining fields mirror the store's
// single global values (synced into every config) so existing consumers
// reading cfg.* always see the global value.
@interface LCATLayoutConfig : NSObject
@property (nonatomic) LCATLayoutMode layoutMode;     // 本配置所属布局（取自动值默认值用）
@property (nonatomic) NSInteger columnsPerRow;        // 0=自动（该布局默认值），1..6
@property (nonatomic) CGFloat iconSize;               // 0=自动，40..96
@property (nonatomic) CGFloat itemSpacing;            // 0=自动，4..28
@property (nonatomic) CGFloat iconCornerRadius;       // 0..48 (0 = adaptive squircle)
@property (nonatomic) BOOL iconBorderEnabled;
@property (nonatomic) BOOL iconGlowEnabled;
@property (nonatomic) CGFloat cardOpacity;            // 0.12..1.0
@property (nonatomic) BOOL showAppNames;
@property (nonatomic, copy, nullable) NSString *appTextColorHex; // nil = 跟随主题/原样式
@property (nonatomic) CGFloat fontSize;               // 10..20
@property (nonatomic) BOOL showJITBadge;
+ (instancetype)defaultConfigForMode:(LCATLayoutMode)mode;
// 自动值（0）解析为该布局的默认列数/图标大小/间距，消费方一律读这三个。
- (NSInteger)effectiveColumnsPerRow;
- (CGFloat)effectiveIconSize;
- (CGFloat)effectiveItemSpacing;
- (NSDictionary *)toDictionary;
- (void)applyDictionary:(NSDictionary *)dict;
@end

@interface LCATSettingsStore : NSObject

+ (instancetype)shared;

// Active Theme
@property (nonatomic, copy) NSString *activePresetId;
// 自动识别日夜：开启后按本机时间判断，06:00–18:00 为日间、
// 18:00–06:00 为夜间；日间用 lightPresetId（浅色 5 套）、
// 夜间用 darkPresetId（深色 4 套），不依赖系统深浅外观。
@property (nonatomic) BOOL autoDayNightThemeEnabled;
@property (nonatomic, copy) NSString *lightPresetId;
@property (nonatomic, copy) NSString *darkPresetId;
@property (nonatomic, copy, nullable) NSString *customPrimaryColorHex;
@property (nonatomic, copy, nullable) NSString *customTextColorHex;
@property (nonatomic, copy, nullable) NSString *customCardBorderColorHex;

// Layout & Cards. columnsPerRow / iconSize / itemSpacing / fontSize delegate
// to the config of the currently selected layoutMode (per-layout values);
// iconCornerRadius / iconBorderEnabled / iconGlowEnabled / cardOpacity /
// showAppNames / appTextColorHex / showJITBadge are one global value each,
// synced into every layout config. Use layoutConfigForMode: for a mode.
@property (nonatomic) LCATLayoutMode layoutMode;
@property (nonatomic) LCATLayoutMode landscapeLayoutMode;
@property (nonatomic) LCATLandscapePolicy landscapePolicy;
@property (nonatomic) LCATLayoutDensity layoutDensity;
@property (nonatomic) BOOL smartIconNormalizeEnabled;
@property (nonatomic) LCATCornerStyle iconCornerStyle;
@property (nonatomic) BOOL iconHighlightEnabled;
@property (nonatomic) BOOL iconNaturalShadowEnabled;
@property (nonatomic) BOOL minimalDotBadgeEnabled;
@property (nonatomic) BOOL complexBgReadabilityEnabled;
- (LCATLayoutConfig *)layoutConfigForMode:(LCATLayoutMode)mode;
- (LCATLayoutConfig *)currentLayoutConfig;
@property (nonatomic) NSInteger columnsPerRow;        // 0=自动，1..6
@property (nonatomic) CGFloat iconSize;               // 0=自动，40..96
@property (nonatomic) CGFloat itemSpacing;            // 0=自动，4..28
@property (nonatomic) CGFloat iconCornerRadius;       // 全局一份，0..48 (0 = adaptive squircle)
@property (nonatomic) BOOL iconBorderEnabled;         // 全局一份
@property (nonatomic) BOOL iconGlowEnabled;           // 全局一份
@property (nonatomic) CGFloat cardOpacity;            // 全局一份，0.12..1.0
@property (nonatomic) BOOL showAppNames;              // 全局一份
@property (nonatomic, copy, nullable) NSString *appTextColorHex; // 全局一份，应用文字颜色
@property (nonatomic) CGFloat fontSize;               // 按布局分别保存，10..20
@property (nonatomic) BOOL showJITBadge;              // 全局一份，不按布局分别保存
@property (nonatomic) BOOL autoSwitchThemePerGame;
@property (nonatomic) BOOL autoLandscapeConsoleMode;

// Font
@property (nonatomic, copy) NSString *fontStyleKey;   // @"system", @"rounded", @"serif", @"custom"
@property (nonatomic, copy, nullable) NSString *customFontPath; // relative inside Fonts/

// Glass & Controls
@property (nonatomic) BOOL liquidGlassEnabled;
@property (nonatomic) BOOL preferNativeLiquidGlass;   // iOS 26/27 UIGlassEffect
@property (nonatomic) CGFloat glassIntensity;         // 0.1..1.0
@property (nonatomic) LCATButtonStyle buttonStyle;
@property (nonatomic) LCATPopupStyle popupStyle;
@property (nonatomic) BOOL applyGlobalBarTheming;
@property (nonatomic) BOOL beautifyOtherPages;        // 美化 源/模块/设置 等其他页面

// Background (Portrait & Landscape separate!)
@property (nonatomic, copy, nullable) NSString *portraitBackgroundPath;  // relative inside Backgrounds/
@property (nonatomic, copy, nullable) NSString *landscapeBackgroundPath; // relative inside Backgrounds/
@property (nonatomic) CGFloat backgroundBlur;         // 0.0..1.0
@property (nonatomic) CGFloat backgroundBrightness;   // -0.5..0.5
@property (nonatomic) CGFloat backgroundOpacity;      // 0.0..1.0
@property (nonatomic) CGFloat backgroundScale;        // 1.0..2.5
@property (nonatomic) CGFloat backgroundOffsetX;      // -0.5..0.5
@property (nonatomic) CGFloat backgroundOffsetY;      // -0.5..0.5
@property (nonatomic) LCATCropMode backgroundCropMode;
@property (nonatomic) BOOL parallaxEnabled;

// Performance & Compatibility
@property (nonatomic) BOOL lowPowerMode;
@property (nonatomic) BOOL ultraMinimalMode;          // zero dynamic media
@property (nonatomic) BOOL ranaDecorationsEnabled;    // 要乐奈装饰元素开关
@property (nonatomic, copy) NSArray<NSString *> *appSortOrder;

// v1.2.0 Library, Categories, Smart Color, Gamepad & Mini HUD
@property (nonatomic) LCATSortMode sortMode;
@property (nonatomic, copy) NSArray<NSString *> *customCategories;
@property (nonatomic, copy) NSString *selectedCategoryKey; // @"__all__", @"__pinned__", or category name
@property (nonatomic) BOOL showCategoryBar;
@property (nonatomic) BOOL showStatusPill;
@property (nonatomic) BOOL autoGameAccentColor;
@property (nonatomic) BOOL openDetailOnTap;
@property (nonatomic) BOOL gameControllerEnabled;

// Computed resolved styling
- (LCATThemePreset *)activePreset;
- (LCATThemePreset *)lightPreset;
- (LCATThemePreset *)darkPreset;
- (BOOL)isNightPeriod;
// 开/关自动识别日夜：开启时把当前主题记入当前时段（日间/夜间）槽位，避免跳变；
// 关闭时停留在当前生效的主题。内部保存并广播。
- (void)applyAutoDayNightThemeEnabled:(BOOL)enabled;
// 日夜时段变化后调用：生效预设变了才广播刷新。
- (void)refreshAutoDayNightThemeIfNeeded;
- (UIColor *)resolvedPrimaryColor;
- (UIColor *)resolvedTextColor;
- (UIColor *)resolvedSecondaryTextColor;
// APP 界面专用：设置了自定义图片背景（透明压图）时文字用白色；
// 手动全局文字颜色仍优先。源/模块/设置不使用这两个入口。
- (BOOL)hasCustomBackgroundImage;
- (UIColor *)resolvedAppInterfaceTextColor;
- (UIColor *)resolvedAppInterfaceSecondaryTextColor;
- (UIColor *)resolvedAppTextColorForMode:(LCATLayoutMode)mode fallback:(UIColor *)fallback;
- (UIColor *)resolvedCardBorderColor;

// 只改日间（darkSlot=NO，浅色 5 套）或夜间（darkSlot=YES，深色 4 套）槽位；
// 自动模式且正处该时段时立即生效，改另一时段保存待进入时生效；
// 自动模式关闭时选槽位即立即应用对应主题。
- (void)applyDayNightPresetWithId:(NSString *)presetId darkSlot:(BOOL)darkSlot;
- (void)saveAndNotify;
- (void)resetToDefaults;
// 分类：内置键/内置标题不可用作自定义分类名；删除分类时清掉各应用标签，
// 重建同名分类不会让旧应用自动复活归入。
+ (BOOL)isReservedCategoryName:(NSString *)name;
- (void)deleteCustomCategory:(NSString *)name;

// Per-game customization
- (LCATGameCustomConfig *)gameConfigForStorageKey:(NSString *)storageKey;
- (void)saveGameConfig:(LCATGameCustomConfig *)config;
- (void)recordLaunchForStorageKey:(NSString *)storageKey;
- (void)resetGameConfigForStorageKey:(NSString *)storageKey;
- (NSString *)directoryForGameStorageKey:(NSString *)storageKey;

// Utility
+ (UIColor *)colorFromHex:(nullable NSString *)hex fallback:(UIColor *)fallback;
+ (NSString *)hexFromColor:(UIColor *)color;
+ (NSString *)nameForLayoutMode:(LCATLayoutMode)mode;
// 右下角 UIMenu 喂入顺序：代码倒序喂（精选混合桌面→原版列表），
// 真机菜单显示为正序（原版列表在最上、精选混合桌面在最下）。
// 勿改成正序喂，否则真机显示就反了。宿主托管不含原版列表。
+ (NSArray<NSNumber *> *)layoutModesInDisplayOrderHostManaged:(BOOL)hostManaged;
// 主题管理选择器显示顺序：action sheet 按数组顺序自上而下显示，
// 故正序喂（原版列表在最上、精选混合桌面在最下），与右下角菜单
// 真机显示一致。宿主托管不含原版列表（iOS 桌面网格在最上）。
// 主题管理主布局与横屏独立布局共用此顺序，枚举值不变。
+ (NSArray<NSNumber *> *)layoutModesInSettingsDisplayOrderHostManaged:(BOOL)hostManaged;
+ (NSString *)nameForLandscapePolicy:(LCATLandscapePolicy)policy;
+ (NSString *)nameForLayoutDensity:(LCATLayoutDensity)density;
+ (NSString *)nameForCornerStyle:(LCATCornerStyle)style;
+ (NSString *)nameForSortMode:(LCATSortMode)mode;

@end

NS_ASSUME_NONNULL_END
