#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCATLayoutMode) {
    LCATLayoutModeNativeList = 0,       // 原版列表模式
    LCATLayoutModeDesktopGrid = 1,      // iOS 桌面网格模式
    LCATLayoutModeAnimeCard = 2,        // 二次元游戏卡片模式
    LCATLayoutModeHorizontalCover = 3,  // 横向游戏封面模式 (含横屏主机风格)
    LCATLayoutModeLargePoster = 4,      // 大型海报展示模式
    LCATLayoutModeMinimalIcon = 5       // 极简图标模式
};

typedef NS_ENUM(NSInteger, LCATSortMode) {
    LCATSortModeCustom = 0,             // 自定义拖动排序
    LCATSortModeRecentPlayed = 1,       // 最近游玩优先
    LCATSortModeMostPlayed = 2,         // 游玩次数最多
    LCATSortModeName = 3                // 按名称排序
};

typedef NS_ENUM(NSInteger, LCATNavBarStyle) {
    LCATNavBarStyleGlass = 0,
    LCATNavBarStyleFloatingPill = 1,
    LCATNavBarStyleCompact = 2,
    LCATNavBarStyleStandard = 3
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
@property (nonatomic) LCATNavBarStyle defaultNavStyle;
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

// Per-layout-mode configuration: each of the 6 layout modes keeps its own
// columns / icon size / spacing / corner radius / card opacity / font size etc.
@interface LCATLayoutConfig : NSObject
@property (nonatomic) NSInteger columnsPerRow;        // 1..6
@property (nonatomic) CGFloat iconSize;               // 40..96
@property (nonatomic) CGFloat itemSpacing;            // 4..28
@property (nonatomic) CGFloat iconCornerRadius;       // 0..48 (0 = adaptive squircle)
@property (nonatomic) BOOL iconBorderEnabled;
@property (nonatomic) BOOL iconGlowEnabled;
@property (nonatomic) CGFloat cardOpacity;            // 0.12..1.0
@property (nonatomic) BOOL showAppNames;
@property (nonatomic, copy, nullable) NSString *appTextColorHex; // nil = 跟随主题/原样式
@property (nonatomic) CGFloat fontSize;               // 10..20
@property (nonatomic) BOOL showJITBadge;
+ (instancetype)defaultConfigForMode:(LCATLayoutMode)mode;
- (NSDictionary *)toDictionary;
- (void)applyDictionary:(NSDictionary *)dict;
@end

@interface LCATSettingsStore : NSObject

+ (instancetype)shared;

// Active Theme
@property (nonatomic, copy) NSString *activePresetId;
// 自动切换日夜间模式：开启后跟随系统深浅外观，
// 日间用 lightPresetId（浅色 5 套）、夜间用 darkPresetId（深色 4 套）。
@property (nonatomic) BOOL autoDayNightThemeEnabled;
@property (nonatomic, copy) NSString *lightPresetId;
@property (nonatomic, copy) NSString *darkPresetId;
@property (nonatomic, copy, nullable) NSString *customPrimaryColorHex;
@property (nonatomic, copy, nullable) NSString *customTextColorHex;
@property (nonatomic, copy, nullable) NSString *customCardBorderColorHex;

// Layout & Cards. The properties below delegate to the config of the
// currently selected layoutMode; use layoutConfigForMode: for a specific mode.
@property (nonatomic) LCATLayoutMode layoutMode;
- (LCATLayoutConfig *)layoutConfigForMode:(LCATLayoutMode)mode;
- (LCATLayoutConfig *)currentLayoutConfig;
@property (nonatomic) NSInteger columnsPerRow;        // 2..6 (default 4 for grid, 2 for cards/posters)
@property (nonatomic) CGFloat iconSize;               // 42..96
@property (nonatomic) CGFloat itemSpacing;            // 4..28
@property (nonatomic) CGFloat iconCornerRadius;       // 0..48 (0 = adaptive squircle)
@property (nonatomic) BOOL iconBorderEnabled;
@property (nonatomic) BOOL iconGlowEnabled;
@property (nonatomic) CGFloat cardOpacity;            // 0.12..1.0
@property (nonatomic) BOOL showAppNames;
@property (nonatomic, copy, nullable) NSString *appTextColorHex; // 当前模式应用文字颜色
@property (nonatomic) CGFloat fontSize;               // 10..20
@property (nonatomic) BOOL showJITBadge;
@property (nonatomic) BOOL autoSwitchThemePerGame;
@property (nonatomic) BOOL autoLandscapeConsoleMode;

// Font
@property (nonatomic, copy) NSString *fontStyleKey;   // @"system", @"rounded", @"serif", @"custom"
@property (nonatomic, copy, nullable) NSString *customFontPath; // relative inside Fonts/

// Glass & Controls
@property (nonatomic) BOOL liquidGlassEnabled;
@property (nonatomic) BOOL preferNativeLiquidGlass;   // iOS 26/27 UIGlassEffect
@property (nonatomic) CGFloat glassIntensity;         // 0.1..1.0
@property (nonatomic) LCATNavBarStyle navBarStyle;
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
- (BOOL)isSystemDarkAppearance;
// 开/关自动日夜：开启时把当前主题记入当前时段（日间/夜间）槽位，避免跳变；
// 关闭时停留在当前生效的主题。内部保存并广播。
- (void)applyAutoDayNightThemeEnabled:(BOOL)enabled;
// 系统深浅变化后调用：生效预设变了才广播刷新。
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

// Apply preset (keeps media unless overridden)
- (void)applyPresetWithId:(NSString *)presetId;
// 只改日间（darkSlot=NO，浅色 5 套）或夜间（darkSlot=YES，深色 4 套）槽位；
// 自动模式且正处该时段时立即生效，否则保存待系统深浅切换时生效，不动当前画面。
- (void)applyDayNightPresetWithId:(NSString *)presetId darkSlot:(BOOL)darkSlot;
- (void)saveAndNotify;
- (void)resetToDefaults;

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
+ (NSString *)nameForSortMode:(LCATSortMode)mode;

@end

NS_ASSUME_NONNULL_END
