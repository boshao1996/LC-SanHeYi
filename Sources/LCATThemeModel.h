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

typedef NS_ENUM(NSInteger, LCATParticleType) {
    LCATParticleTypeNone = 0,
    LCATParticleTypeRanaMatcha = 1,     // 要乐奈·抹茶猫爪与异色星光
    LCATParticleTypeSakura = 2,         // 樱花花瓣
    LCATParticleTypeStarlight = 3,      // 星光闪烁
    LCATParticleTypeMoonMist = 4,       // 月辉流光
    LCATParticleTypeSnowflake = 5,      // 冰璃雪花
    LCATParticleTypeSpiderLily = 6,     // 绯夜彼岸花瓣
    LCATParticleTypeEmeraldFirefly = 7, // 翡翠光点
    LCATParticleTypeDawnMotes = 8,      // 晨曦暖光
    LCATParticleTypeButterfly = 9       // 幻蝶翩跹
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
@property (nonatomic) LCATParticleType defaultParticle;
@property (nonatomic) LCATDecorMotif decorMotif;
@property (nonatomic) CGFloat defaultSpringDamping;
@property (nonatomic) CGFloat defaultAnimDuration;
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

@interface LCATSettingsStore : NSObject

+ (instancetype)shared;

// Active Theme
@property (nonatomic, copy) NSString *activePresetId;
@property (nonatomic, copy, nullable) NSString *customPrimaryColorHex;
@property (nonatomic, copy, nullable) NSString *customTextColorHex;
@property (nonatomic, copy, nullable) NSString *customCardBorderColorHex;

// Layout & Cards
@property (nonatomic) LCATLayoutMode layoutMode;
@property (nonatomic) NSInteger columnsPerRow;        // 2..6 (default 4 for grid, 2 for cards/posters)
@property (nonatomic) CGFloat iconSize;               // 42..96
@property (nonatomic) CGFloat itemSpacing;            // 4..28
@property (nonatomic) CGFloat iconCornerRadius;       // 0..48 (0 = adaptive squircle)
@property (nonatomic) BOOL iconBorderEnabled;
@property (nonatomic) BOOL iconGlowEnabled;
@property (nonatomic) CGFloat cardOpacity;            // 0.12..1.0
@property (nonatomic) BOOL showAppNames;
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

// Particles
@property (nonatomic) BOOL particlesEnabled;
@property (nonatomic) LCATParticleType particleType;
@property (nonatomic) NSInteger particleDensity;      // 4..80
@property (nonatomic) CGFloat particleSpeed;          // 0.3..2.0

// Animations & Haptics
@property (nonatomic) BOOL animationsEnabled;
@property (nonatomic) CGFloat animationSpeed;         // 0.5..2.0
@property (nonatomic) BOOL animCardScaleEnabled;
@property (nonatomic) BOOL animIconBounceEnabled;
@property (nonatomic) BOOL animBgCrossfadeEnabled;
@property (nonatomic) BOOL animLaunchFlashEnabled;
@property (nonatomic) BOOL animMenuGlassEnabled;
@property (nonatomic) BOOL animButtonGlowEnabled;
@property (nonatomic) CGFloat hapticStrength;         // 0.0..1.0

// Mascot (看板娘)
@property (nonatomic) BOOL mascotEnabled;
@property (nonatomic, copy, nullable) NSString *mascotImagePath;     // relative inside Mascot/
@property (nonatomic, copy, nullable) NSString *mascotLive2DHTMLPath;// optional local Live2D package
@property (nonatomic) CGFloat mascotPosX;             // 0.0..1.0
@property (nonatomic) CGFloat mascotPosY;             // 0.0..1.0
@property (nonatomic) CGFloat mascotScale;            // 0.35..1.8
@property (nonatomic) CGFloat mascotOpacity;          // 0.1..1.0
@property (nonatomic) BOOL mascotAboveApps;
@property (nonatomic) BOOL mascotBreathingEnabled;
@property (nonatomic, copy) NSArray<NSString *> *mascotVoiceFiles;   // relative inside Mascot/Voices/
@property (nonatomic, copy) NSArray<NSString *> *mascotDialogues;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *mascotTimeGreetings;

// BGM
@property (nonatomic) BOOL bgmEnabled;
@property (nonatomic) CGFloat bgmVolume;              // 0.0..1.0
@property (nonatomic) BOOL bgmShuffle;
@property (nonatomic) BOOL bgmSingleLoop;
@property (nonatomic) BOOL bgmFadeEnabled;
@property (nonatomic, copy) NSArray<NSString *> *bgmTrackFiles;      // relative inside BGM/

// Performance & Compatibility
@property (nonatomic) BOOL lowPowerMode;
@property (nonatomic) BOOL ultraMinimalMode;          // zero animations / particles / dynamic media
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
@property (nonatomic) BOOL showMiniBGMController;

// Computed resolved styling
- (LCATThemePreset *)activePreset;
- (UIColor *)resolvedPrimaryColor;
- (UIColor *)resolvedSecondaryColor;
- (UIColor *)resolvedAccentColor;
- (UIColor *)resolvedTextColor;
- (UIColor *)resolvedSecondaryTextColor;
- (UIColor *)resolvedCardBorderColor;
- (BOOL)effectiveAnimationsEnabled;
- (BOOL)effectiveParticlesEnabled;
- (CGFloat)effectiveDuration:(CGFloat)baseDuration;

// Apply preset (keeps media unless overridden)
- (void)applyPresetWithId:(NSString *)presetId;
- (void)saveAndNotify;
- (void)resetToDefaults;

// Per-game customization
- (LCATGameCustomConfig *)gameConfigForStorageKey:(NSString *)storageKey;
- (void)saveGameConfig:(LCATGameCustomConfig *)config;
- (void)recordLaunchForStorageKey:(NSString *)storageKey;
- (void)resetGameConfigForStorageKey:(NSString *)storageKey;
- (void)invalidateGameConfigCache;
- (NSString *)directoryForGameStorageKey:(NSString *)storageKey;

// Utility
+ (UIColor *)colorFromHex:(nullable NSString *)hex fallback:(UIColor *)fallback;
+ (NSString *)hexFromColor:(UIColor *)color;
+ (NSString *)nameForLayoutMode:(LCATLayoutMode)mode;
+ (NSString *)nameForSortMode:(LCATSortMode)mode;
+ (NSString *)nameForParticleType:(LCATParticleType)type;

@end

NS_ASSUME_NONNULL_END
