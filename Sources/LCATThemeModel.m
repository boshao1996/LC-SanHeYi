#import "LCATThemeModel.h"
#import "LCATCommon.h"

@implementation LCATThemePreset

+ (NSArray<LCATThemePreset *> *)allPresets {
    static NSArray<LCATThemePreset *> *presets = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LCATThemePreset *(^make)(NSString *, NSString *, NSString *, BOOL,
                                 NSString *, NSString *, NSString *,
                                 NSString *, NSString *,
                                 NSString *, NSString *,
                                 NSString *, NSString *,
                                 LCATButtonStyle, LCATPopupStyle,
                                 LCATDecorMotif, CGFloat) =
        ^LCATThemePreset *(NSString *pid, NSString *name, NSString *sub, BOOL dark,
                           NSString *pri, NSString *sec, NSString *acc,
                           NSString *txt, NSString *subTxt,
                           NSString *cTop, NSString *cBot,
                           NSString *cardTint, NSString *border,
                           LCATButtonStyle btn, LCATPopupStyle pop,
                           LCATDecorMotif motif, CGFloat glow) {
            LCATThemePreset *p = [LCATThemePreset new];
            p.presetId = pid;
            p.displayName = name;
            p.subtitle = sub;
            p.isDark = dark;
            p.primaryHex = pri;
            p.secondaryHex = sec;
            p.accentHex = acc;
            p.textHex = txt;
            p.secondaryTextHex = subTxt;
            p.canvasTopHex = cTop;
            p.canvasBottomHex = cBot;
            p.cardTintHex = cardTint;
            p.cardBorderHex = border;
            p.defaultButtonStyle = btn;
            p.defaultPopupStyle = pop;
            p.decorMotif = motif;
            p.defaultGlowRadius = glow;
            return p;
        };

        presets = @[
            // 0. 默认限定：要乐奈 · 抹茶野猫 (Kaname Rāna Signature)
            make(@"rana_matcha", @"乐奈·抹茶", @"薄荷绿 · 琥珀/蓝异色瞳 · 猫爪星光", NO,
                 @"#45C476", @"#E5B442", @"#5A8DEE",
                 @"#143329", @"#44695D",
                 @"#E8FFF4", @"#B5EED4",
                 @"#F6FFFA", @"#8EE5B8",
                 LCATButtonStyleLiquidPill, LCATPopupStyleLiquidGlass,
                 LCATDecorMotifRanaCat, 10.0),

            // 1. 樱梦
            make(@"sakura_dream", @"樱梦", @"粉白色 · 樱花飘落 · 浅色液态玻璃", NO,
                 @"#F06E9C", @"#FFADC8", @"#FF85B3",
                 @"#3A1F2C", @"#7A5364",
                 @"#FFF6F9", @"#FFE2EC",
                 @"#FFFBFD", @"#FFC4D8",
                 LCATButtonStyleSoftPastel, LCATPopupStyleLiquidGlass,
                 LCATDecorMotifSakura, 9.0),

            // 2. 星海
            make(@"star_sea", @"星海", @"深邃夜蓝 · 浩瀚星空 · 星光", YES,
                 @"#5AA9FF", @"#7C8CFF", @"#A6DCFF",
                 @"#EEF5FF", @"#A9C0E2",
                 @"#091026", @"#142447",
                 @"#12203E", @"#5DA9FF",
                 LCATButtonStyleAnimeRim, LCATPopupStyleFrostedDark,
                 LCATDecorMotifStar, 14.0),

            // 3. 月辉
            make(@"moon_glow", @"月辉", @"银白与淡紫 · 弯月流光 · 梦幻风格", NO,
                 @"#8C7AE6", @"#C5B8FF", @"#74B9FF",
                 @"#241F3D", @"#5E5782",
                 @"#F5F3FF", @"#E1DBFA",
                 @"#FAF9FF", @"#CFC4FF",
                 LCATButtonStyleLiquidPill, LCATPopupStyleLiquidGlass,
                 LCATDecorMotifMoon, 12.0),

            // 4. 冰璃
            make(@"ice_crystal", @"冰璃", @"冰晶澄蓝 · 通透玻璃 · 飘雪特效", NO,
                 @"#38B6FF", @"#80D8FF", @"#5EEAD4",
                 @"#112D3E", @"#456E85",
                 @"#EDF9FF", @"#CBEBFF",
                 @"#F5FCFF", @"#9AE0FF",
                 LCATButtonStyleLiquidPill, LCATPopupStyleLiquidGlass,
                 LCATDecorMotifCrystal, 11.0),

            // 5. 绯夜
            make(@"crimson_night", @"绯夜", @"曜黑猩红 · 彼岸花瓣 · 暗黑二次元", YES,
                 @"#E83A59", @"#FF6B81", @"#FFB142",
                 @"#FFF0F2", @"#D1A3AE",
                 @"#12080D", @"#280E18",
                 @"#220E16", @"#E83A59",
                 LCATButtonStyleAnimeRim, LCATPopupStyleAnimeFramed,
                 LCATDecorMotifSpiderLily, 15.0),

            // 6. 翡翠
            make(@"emerald_forest", @"翡翠", @"青翠林海 · 荧光流萤 · 清雅质感", YES,
                 @"#2ECC96", @"#6CE5B1", @"#F6D365",
                 @"#ECFFF8", @"#9AD4BF",
                 @"#0A1F1C", @"#143832",
                 @"#112E29", @"#45D9A8",
                 LCATButtonStyleLiquidPill, LCATPopupStyleFrostedDark,
                 LCATDecorMotifLeaf, 12.0),

            // 7. 晨曦
            make(@"morning_dawn", @"晨曦", @"金白暖阳 · 柔和光晕 · 治愈系风格", NO,
                 @"#E89D3C", @"#F8C96D", @"#FF9F7A",
                 @"#3B2814", @"#7A6043",
                 @"#FFFDF5", @"#FCECD1",
                 @"#FFFCF4", @"#F5D28E",
                 LCATButtonStyleSoftPastel, LCATPopupStyleCleanLight,
                 LCATDecorMotifSunHalo, 10.0),

            // 8. 幻蝶
            make(@"phantom_butterfly", @"幻蝶", @"紫蓝霓光 · 灵蝶漫舞 · 幻梦微光", YES,
                 @"#9B72FF", @"#54A0FF", @"#FF7EB6",
                 @"#F4F0FF", @"#BBB0DE",
                 @"#16102B", @"#241C47",
                 @"#211940", @"#9B72FF",
                 LCATButtonStyleAnimeRim, LCATPopupStyleAnimeFramed,
                 LCATDecorMotifButterfly, 14.0),
        ];
    });
    return presets;
}

+ (LCATThemePreset *)presetForId:(nullable NSString *)presetId {
    NSArray<LCATThemePreset *> *all = [self allPresets];
    for (LCATThemePreset *p in all) {
        if ([p.presetId isEqualToString:presetId]) return p;
    }
    return all.firstObject;
}

- (UIColor *)primaryColor { return [LCATSettingsStore colorFromHex:self.primaryHex fallback:UIColor.systemGreenColor]; }
- (UIColor *)secondaryColor { return [LCATSettingsStore colorFromHex:self.secondaryHex fallback:UIColor.systemYellowColor]; }
- (UIColor *)accentColor { return [LCATSettingsStore colorFromHex:self.accentHex fallback:UIColor.systemBlueColor]; }
- (UIColor *)textColor { return [LCATSettingsStore colorFromHex:self.textHex fallback:UIColor.labelColor]; }
- (UIColor *)secondaryTextColor { return [LCATSettingsStore colorFromHex:self.secondaryTextHex fallback:UIColor.secondaryLabelColor]; }
- (UIColor *)canvasTopColor { return [LCATSettingsStore colorFromHex:self.canvasTopHex fallback:UIColor.systemBackgroundColor]; }
- (UIColor *)canvasBottomColor { return [LCATSettingsStore colorFromHex:self.canvasBottomHex fallback:UIColor.secondarySystemBackgroundColor]; }
- (UIColor *)cardTintColor { return [LCATSettingsStore colorFromHex:self.cardTintHex fallback:UIColor.secondarySystemGroupedBackgroundColor]; }
- (UIColor *)cardBorderColor { return [LCATSettingsStore colorFromHex:self.cardBorderHex fallback:UIColor.separatorColor]; }

@end

@implementation LCATGameCustomConfig

- (NSDictionary *)toDictionary {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (self.customDisplayName.length) d[@"customDisplayName"] = self.customDisplayName;
    if (self.customIconFile.length) d[@"customIconFile"] = self.customIconFile;
    if (self.portraitCoverFile.length) d[@"portraitCoverFile"] = self.portraitCoverFile;
    if (self.landscapeCoverFile.length) d[@"landscapeCoverFile"] = self.landscapeCoverFile;
    if (self.detailBackgroundFile.length) d[@"detailBackgroundFile"] = self.detailBackgroundFile;
    if (self.themeColorHex.length) d[@"themeColorHex"] = self.themeColorHex;
    if (self.gameBio.length) d[@"gameBio"] = self.gameBio;
    if (self.categoryTag.length) d[@"categoryTag"] = self.categoryTag;
    if (self.isPinned) d[@"isPinned"] = @YES;
    if (self.playCount > 0) d[@"playCount"] = @(self.playCount);
    if (self.lastPlayedTimestamp > 0) d[@"lastPlayedTimestamp"] = @(self.lastPlayedTimestamp);
    return d;
}

+ (instancetype)fromDictionary:(NSDictionary *)dict storageKey:(NSString *)storageKey {
    LCATGameCustomConfig *cfg = [LCATGameCustomConfig new];
    cfg.storageKey = storageKey;
    if ([dict isKindOfClass:NSDictionary.class]) {
        if ([dict[@"customDisplayName"] isKindOfClass:NSString.class]) cfg.customDisplayName = dict[@"customDisplayName"];
        if ([dict[@"customIconFile"] isKindOfClass:NSString.class]) cfg.customIconFile = dict[@"customIconFile"];
        if ([dict[@"portraitCoverFile"] isKindOfClass:NSString.class]) cfg.portraitCoverFile = dict[@"portraitCoverFile"];
        if ([dict[@"landscapeCoverFile"] isKindOfClass:NSString.class]) cfg.landscapeCoverFile = dict[@"landscapeCoverFile"];
        if ([dict[@"detailBackgroundFile"] isKindOfClass:NSString.class]) cfg.detailBackgroundFile = dict[@"detailBackgroundFile"];
        if ([dict[@"themeColorHex"] isKindOfClass:NSString.class]) cfg.themeColorHex = dict[@"themeColorHex"];
        if ([dict[@"gameBio"] isKindOfClass:NSString.class]) cfg.gameBio = dict[@"gameBio"];
        if ([dict[@"categoryTag"] isKindOfClass:NSString.class]) cfg.categoryTag = dict[@"categoryTag"];
        if ([dict[@"isPinned"] respondsToSelector:@selector(boolValue)]) cfg.isPinned = [dict[@"isPinned"] boolValue];
        if ([dict[@"playCount"] respondsToSelector:@selector(unsignedIntegerValue)]) cfg.playCount = [dict[@"playCount"] unsignedIntegerValue];
        if ([dict[@"lastPlayedTimestamp"] respondsToSelector:@selector(doubleValue)]) cfg.lastPlayedTimestamp = [dict[@"lastPlayedTimestamp"] doubleValue];
    }
    return cfg;
}

- (nullable NSString *)fullPathForRelativeFile:(nullable NSString *)rel {
    if (rel.length == 0 || !LCATIsSafeRelativePath(rel)) return nil;
    NSString *dir = [[LCATSettingsStore shared] directoryForGameStorageKey:self.storageKey];
    NSString *path = [dir stringByAppendingPathComponent:rel];
    return [NSFileManager.defaultManager fileExistsAtPath:path] ? path : nil;
}

@end


#pragma mark - LCATLayoutConfig (per layout mode)

@implementation LCATLayoutConfig

+ (instancetype)defaultConfigForMode:(LCATLayoutMode)mode {
    LCATLayoutConfig *c = [LCATLayoutConfig new];
    c.layoutMode = mode;
    // Defaults preserve each mode's previous hardcoded look.
    c.columnsPerRow = 2;
    c.iconSize = 58.0;
    c.itemSpacing = 14.0;
    c.iconCornerRadius = 0.0;
    c.iconBorderEnabled = NO;
    c.iconGlowEnabled = NO;
    c.cardOpacity = 0.78;
    c.showAppNames = YES;
    c.fontSize = 13.0;
    c.showJITBadge = YES;
    switch (mode) {
        case LCATLayoutModeDesktopGrid:
            c.columnsPerRow = 2; c.iconSize = 58.0; c.cardOpacity = 0.50;
            break;
        case LCATLayoutModeAnimeCard:
            c.columnsPerRow = 2; c.iconSize = 48.0;
            break;
        case LCATLayoutModeHorizontalCover:
            c.columnsPerRow = 1; c.iconSize = 52.0;
            break;
        case LCATLayoutModeLargePoster:
            c.columnsPerRow = 2; c.iconSize = 40.0;
            break;
        case LCATLayoutModeMinimalIcon:
            c.columnsPerRow = 4; c.iconSize = 58.0;
            break;
        case LCATLayoutModeBannerTiles:
        case LCATLayoutModeCollectionFolders:
        case LCATLayoutModeFeaturedGrid:
            // Previously these modes silently shared the DesktopGrid
            // config; seed from that look, then keep independent values.
            c.columnsPerRow = 2; c.iconSize = 58.0; c.cardOpacity = 0.50;
            break;
        case LCATLayoutModeNativeList:
        default:
            break;
    }
    return c;
}

- (NSInteger)effectiveColumnsPerRow {
    if (self.columnsPerRow >= 1) return MIN(6, self.columnsPerRow);
    return [LCATLayoutConfig defaultConfigForMode:self.layoutMode].columnsPerRow;
}
- (CGFloat)effectiveIconSize {
    if (self.iconSize >= 1.0) return self.iconSize;
    return [LCATLayoutConfig defaultConfigForMode:self.layoutMode].iconSize;
}
- (CGFloat)effectiveItemSpacing {
    if (self.itemSpacing >= 1.0) return self.itemSpacing;
    return [LCATLayoutConfig defaultConfigForMode:self.layoutMode].itemSpacing;
}

- (NSDictionary *)toDictionary {
    NSMutableDictionary *d = [@{
        @"columnsPerRow": @(self.columnsPerRow),
        @"iconSize": @(self.iconSize),
        @"itemSpacing": @(self.itemSpacing),
        @"iconCornerRadius": @(self.iconCornerRadius),
        @"iconBorderEnabled": @(self.iconBorderEnabled),
        @"iconGlowEnabled": @(self.iconGlowEnabled),
        @"cardOpacity": @(self.cardOpacity),
        @"showAppNames": @(self.showAppNames),
        @"fontSize": @(self.fontSize),
        @"showJITBadge": @(self.showJITBadge),
    } mutableCopy];
    if (self.appTextColorHex.length) d[@"appTextColorHex"] = self.appTextColorHex;
    return d;
}

- (void)applyDictionary:(NSDictionary *)d {
    if (![d isKindOfClass:NSDictionary.class]) return;
    id v;
    // 0 是滑杆的「自动」存量值，不能被 clamp 钳成最小值；1..39 之类的
    // 半自动值同样归自动，其余按原范围钳。
    if ((v = d[@"columnsPerRow"]) && [v respondsToSelector:@selector(integerValue)])
        self.columnsPerRow = (NSInteger)LCATClamp([v integerValue], 0, 6);
    if ((v = d[@"iconSize"]) && [v respondsToSelector:@selector(doubleValue)])
        self.iconSize = [v doubleValue] < 40.0 ? 0.0 : (CGFloat)LCATClamp([v doubleValue], 40.0, 96.0);
    if ((v = d[@"itemSpacing"]) && [v respondsToSelector:@selector(doubleValue)])
        self.itemSpacing = [v doubleValue] < 4.0 ? 0.0 : (CGFloat)LCATClamp([v doubleValue], 4.0, 28.0);
    if ((v = d[@"iconCornerRadius"]) && [v respondsToSelector:@selector(doubleValue)])
        self.iconCornerRadius = (CGFloat)LCATClamp([v doubleValue], 0.0, 48.0);
    if ((v = d[@"iconBorderEnabled"]) && [v respondsToSelector:@selector(boolValue)])
        self.iconBorderEnabled = [v boolValue];
    if ((v = d[@"iconGlowEnabled"]) && [v respondsToSelector:@selector(boolValue)])
        self.iconGlowEnabled = [v boolValue];
    if ((v = d[@"cardOpacity"]) && [v respondsToSelector:@selector(doubleValue)])
        self.cardOpacity = (CGFloat)LCATClamp([v doubleValue], 0.12, 1.0);
    if ((v = d[@"showAppNames"]) && [v respondsToSelector:@selector(boolValue)])
        self.showAppNames = [v boolValue];
    if ((v = d[@"fontSize"]) && [v respondsToSelector:@selector(doubleValue)])
        self.fontSize = (CGFloat)LCATClamp([v doubleValue], 10.0, 20.0);
    if ((v = d[@"showJITBadge"]) && [v respondsToSelector:@selector(boolValue)])
        self.showJITBadge = [v boolValue];
    if ([d[@"appTextColorHex"] isKindOfClass:NSString.class] && [d[@"appTextColorHex"] length])
        self.appTextColorHex = d[@"appTextColorHex"];
}

@end

@interface LCATSettingsStore ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, LCATGameCustomConfig *> *gameConfigCache;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, LCATLayoutConfig *> *layoutConfigs;
@property (nonatomic, copy, nullable) NSString *lastEffectivePresetId;
@property (nonatomic, strong, nullable) NSTimer *dayNightBoundaryTimer;
- (void)scheduleDayNightBoundaryTimer;
- (void)syncGlobalLayoutStyleToConfigs;
@end

@implementation LCATSettingsStore
@synthesize showJITBadge = _showJITBadge;
@synthesize iconCornerRadius = _iconCornerRadius;
@synthesize iconBorderEnabled = _iconBorderEnabled;
@synthesize iconGlowEnabled = _iconGlowEnabled;
@synthesize cardOpacity = _cardOpacity;
@synthesize showAppNames = _showAppNames;
@synthesize appTextColorHex = _appTextColorHex;

+ (instancetype)shared {
    static LCATSettingsStore *instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [LCATSettingsStore new];
    });
    return instance;
}


- (LCATLayoutConfig *)layoutConfigForMode:(LCATLayoutMode)mode {
    if (mode < LCATLayoutModeNativeList || mode > LCATLayoutModeFeaturedGrid) mode = LCATLayoutModeDesktopGrid;
    if (!_layoutConfigs) _layoutConfigs = [NSMutableDictionary dictionary];
    LCATLayoutConfig *c = _layoutConfigs[@(mode)];
    if (!c) {
        c = [LCATLayoutConfig defaultConfigForMode:mode];
        _layoutConfigs[@(mode)] = c;
    }
    return c;
}
- (LCATLayoutConfig *)currentLayoutConfig { return [self layoutConfigForMode:self.layoutMode]; }

// Per-layout accessors delegate to the selected mode; the style accessors
// below are one global value each, synced into every layout config so
// consumers reading cfg.* see the same value in all 9 layouts.
- (void)syncGlobalLayoutStyleToConfigs {
    for (NSInteger m = LCATLayoutModeNativeList; m <= LCATLayoutModeFeaturedGrid; m++) {
        LCATLayoutConfig *c = [self layoutConfigForMode:(LCATLayoutMode)m];
        c.iconCornerRadius = _iconCornerRadius;
        c.iconBorderEnabled = _iconBorderEnabled;
        c.iconGlowEnabled = _iconGlowEnabled;
        c.cardOpacity = _cardOpacity;
        c.showAppNames = _showAppNames;
        c.appTextColorHex = _appTextColorHex;
    }
}
- (NSInteger)columnsPerRow { return self.currentLayoutConfig.columnsPerRow; }
- (void)setColumnsPerRow:(NSInteger)v { self.currentLayoutConfig.columnsPerRow = v; }
- (CGFloat)iconSize { return self.currentLayoutConfig.iconSize; }
- (void)setIconSize:(CGFloat)v { self.currentLayoutConfig.iconSize = v; }
- (CGFloat)itemSpacing { return self.currentLayoutConfig.itemSpacing; }
- (void)setItemSpacing:(CGFloat)v { self.currentLayoutConfig.itemSpacing = v; }
- (CGFloat)iconCornerRadius { return _iconCornerRadius; }
- (void)setIconCornerRadius:(CGFloat)v { _iconCornerRadius = v; [self syncGlobalLayoutStyleToConfigs]; }
- (BOOL)iconBorderEnabled { return _iconBorderEnabled; }
- (void)setIconBorderEnabled:(BOOL)v { _iconBorderEnabled = v; [self syncGlobalLayoutStyleToConfigs]; }
- (BOOL)iconGlowEnabled { return _iconGlowEnabled; }
- (void)setIconGlowEnabled:(BOOL)v { _iconGlowEnabled = v; [self syncGlobalLayoutStyleToConfigs]; }
- (CGFloat)cardOpacity { return _cardOpacity; }
- (void)setCardOpacity:(CGFloat)v { _cardOpacity = v; [self syncGlobalLayoutStyleToConfigs]; }
- (BOOL)showAppNames { return _showAppNames; }
- (void)setShowAppNames:(BOOL)v { _showAppNames = v; [self syncGlobalLayoutStyleToConfigs]; }
- (NSString *)appTextColorHex { return _appTextColorHex; }
- (void)setAppTextColorHex:(NSString *)v { _appTextColorHex = [v copy]; [self syncGlobalLayoutStyleToConfigs]; }
- (CGFloat)fontSize { return self.currentLayoutConfig.fontSize; }
- (void)setFontSize:(CGFloat)v { self.currentLayoutConfig.fontSize = v; }
// JIT 标记全局一份：不再按布局分别存。setter 同步到各布局配置，
// 旧的按布局读取（cfg.showJITBadge）拿到的始终是同一个全局值。
- (BOOL)showJITBadge { return _showJITBadge; }
- (void)setShowJITBadge:(BOOL)v {
    _showJITBadge = v;
    for (NSInteger m = LCATLayoutModeNativeList; m <= LCATLayoutModeFeaturedGrid; m++) {
        [self layoutConfigForMode:(LCATLayoutMode)m].showJITBadge = v;
    }
}

- (instancetype)init {
    if ((self = [super init])) {
        _gameConfigCache = [NSMutableDictionary dictionary];
        [self loadDefaultsInMemory];
        [self loadFromDisk];
        _lastEffectivePresetId = [self activePreset].presetId;
        [self scheduleDayNightBoundaryTimer];
        // 本机时间/时区被手动调整时立即重判，并重排下一次 06:00 / 18:00。
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(refreshAutoDayNightThemeIfNeeded)
                                                   name:NSSystemClockDidChangeNotification
                                                 object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(refreshAutoDayNightThemeIfNeeded)
                                                   name:UIApplicationSignificantTimeChangeNotification
                                                 object:nil];
    }
    return self;
}

- (void)loadDefaultsInMemory {
    self.activePresetId = @"rana_matcha";
    self.autoDayNightThemeEnabled = YES; // 默认开启
    self.lightPresetId = @"rana_matcha";
    self.darkPresetId = @"star_sea";
    self.customPrimaryColorHex = nil;
    self.customTextColorHex = nil;
    self.customCardBorderColorHex = nil;

    self.layoutMode = LCATLayoutModeDesktopGrid;
    self.landscapeLayoutMode = LCATLayoutModeDesktopGrid;
    self.landscapePolicy = LCATLandscapePolicyFollowMain;
    self.layoutDensity = LCATLayoutDensityStandard;
    self.iconCornerStyle = LCATCornerStyleSystemSquircle;
    self.minimalDotBadgeEnabled = NO;
    self.smartIconNormalizeEnabled = YES;
    self.iconNaturalShadowEnabled = YES;
    self.iconHighlightEnabled = YES;
    self.complexBgReadabilityEnabled = YES;
    self.layoutConfigs = [NSMutableDictionary dictionary];
    for (NSInteger m = LCATLayoutModeNativeList; m <= LCATLayoutModeFeaturedGrid; m++) {
        self.layoutConfigs[@(m)] = [LCATLayoutConfig defaultConfigForMode:(LCATLayoutMode)m];
    }
    // 全局样式默认值取默认布局（桌面网格）那份，同步覆盖各布局配置。
    self.iconCornerRadius = 0.0;
    self.iconBorderEnabled = NO;
    self.iconGlowEnabled = NO;
    self.cardOpacity = 0.50;
    self.showAppNames = YES;
    self.appTextColorHex = nil;
    self.showJITBadge = YES;
    self.autoSwitchThemePerGame = NO;
    self.autoLandscapeConsoleMode = NO;

    self.fontStyleKey = @"rounded";
    self.customFontPath = nil;

    self.liquidGlassEnabled = NO;
    self.preferNativeLiquidGlass = NO;
    self.glassIntensity = 0.35;
    self.buttonStyle = LCATButtonStyleLiquidPill;
    self.popupStyle = LCATPopupStyleLiquidGlass;
    self.applyGlobalBarTheming = YES;
    self.beautifyOtherPages = YES;

    self.portraitBackgroundPath = nil;
    self.landscapeBackgroundPath = nil;
    self.backgroundBlur = 0.0;
    self.backgroundBrightness = 0.0;
    self.backgroundOpacity = 0.88;
    self.backgroundScale = 1.0;
    self.backgroundOffsetX = 0.0;
    self.backgroundOffsetY = 0.0;
    self.backgroundCropMode = LCATCropModeAspectFill;
    self.parallaxEnabled = NO;

    self.lowPowerMode = NO;
    self.ultraMinimalMode = NO;
    self.ranaDecorationsEnabled = NO;
    self.appSortOrder = @[];

    self.sortMode = LCATSortModeCustom;
    self.customCategories = @[@"大型游戏", @"模拟器", @"工具"];
    self.selectedCategoryKey = @"__all__";
    self.showCategoryBar = YES;
    self.showStatusPill = YES;
    self.autoGameAccentColor = NO;
    self.openDetailOnTap = NO;
    self.gameControllerEnabled = YES;
}

- (NSString *)settingsFilePath {
    return [LCATSupportDirectory() stringByAppendingPathComponent:@"settings.json"];
}

static NSString *LCATOptStr(NSDictionary *d, NSString *k, NSString *def) {
    id v = d[k];
    return [v isKindOfClass:NSString.class] ? (NSString *)v : def;
}
static BOOL LCATOptBool(NSDictionary *d, NSString *k, BOOL def) {
    id v = d[k];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : def;
}
static NSInteger LCATOptInt(NSDictionary *d, NSString *k, NSInteger def, NSInteger lo, NSInteger hi) {
    id v = d[k];
    if (![v respondsToSelector:@selector(integerValue)]) return def;
    NSInteger val = [v integerValue];
    return val < lo ? lo : (val > hi ? hi : val);
}
// 旧版 settings.json 可能存绝对路径（目录迁移改写后仍是绝对路径），
// 读取端只认 Backgrounds/Fonts 内的相对文件名，绝对路径会被安全
// 检查拒掉导致背景/字体静默丢失；归一化只取文件名恢复。
static NSString *LCATOptRelativeFile(NSDictionary *d, NSString *k) {
    NSString *v = LCATOptStr(d, k, nil);
    if (v.length == 0 || LCATIsSafeRelativePath(v)) return v;
    NSString *name = v.lastPathComponent;
    return LCATIsSafeRelativePath(name) ? name : nil;
}
static CGFloat LCATOptFloat(NSDictionary *d, NSString *k, CGFloat def, CGFloat lo, CGFloat hi) {
    id v = d[k];
    if (![v respondsToSelector:@selector(doubleValue)]) return def;
    return (CGFloat)LCATClamp([v doubleValue], lo, hi);
}

- (void)loadFromDisk {
    NSData *data = [NSData dataWithContentsOfFile:[self settingsFilePath]];
    if (!data) return;
    NSDictionary *d = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![d isKindOfClass:NSDictionary.class]) return;

    self.activePresetId = LCATOptStr(d, @"activePresetId", self.activePresetId);
    self.autoDayNightThemeEnabled = LCATOptBool(d, @"autoDayNightThemeEnabled", self.autoDayNightThemeEnabled);
    // 旧配置没有日/夜槽位时，把当前主题记入对应槽位，另一槽位用默认。
    LCATThemePreset *storedPreset = [LCATThemePreset presetForId:self.activePresetId];
    self.lightPresetId = LCATOptStr(d, @"lightPresetId",
        storedPreset.isDark ? self.lightPresetId : storedPreset.presetId);
    self.darkPresetId = LCATOptStr(d, @"darkPresetId",
        storedPreset.isDark ? storedPreset.presetId : self.darkPresetId);
    self.customPrimaryColorHex = LCATOptStr(d, @"customPrimaryColorHex", nil);
    self.customTextColorHex = LCATOptStr(d, @"customTextColorHex", nil);
    self.customCardBorderColorHex = LCATOptStr(d, @"customCardBorderColorHex", nil);

    self.layoutMode = (LCATLayoutMode)LCATOptInt(d, @"layoutMode", self.layoutMode, 0, 8);
    self.landscapeLayoutMode = (LCATLayoutMode)LCATOptInt(d, @"landscapeLayoutMode", self.layoutMode, 0, 8);
    self.landscapePolicy = (LCATLandscapePolicy)LCATOptInt(d, @"landscapePolicy", self.landscapePolicy, 0, 2);
    self.layoutDensity = (LCATLayoutDensity)LCATOptInt(d, @"layoutDensity", self.layoutDensity, 0, 2);
    self.smartIconNormalizeEnabled = LCATOptBool(d, @"smartIconNormalizeEnabled", self.smartIconNormalizeEnabled);
    self.iconNaturalShadowEnabled = LCATOptBool(d, @"iconNaturalShadowEnabled", self.iconNaturalShadowEnabled);
    self.iconHighlightEnabled = LCATOptBool(d, @"iconHighlightEnabled", self.iconHighlightEnabled);
    self.complexBgReadabilityEnabled = LCATOptBool(d, @"complexBgReadabilityEnabled", self.complexBgReadabilityEnabled);
    self.minimalDotBadgeEnabled = LCATOptBool(d, @"minimalDotBadgeEnabled", self.minimalDotBadgeEnabled);
    if ([d[@"layoutConfigs"] isKindOfClass:NSDictionary.class]) {
        NSDictionary *all = d[@"layoutConfigs"];
        for (NSInteger m = LCATLayoutModeNativeList; m <= LCATLayoutModeFeaturedGrid; m++) {
            NSDictionary *cfg = all[[NSString stringWithFormat:@"%ld", (long)m]];
            if (![cfg isKindOfClass:NSDictionary.class] &&
                m >= LCATLayoutModeBannerTiles) {
                // Modes 6-8 used to share DesktopGrid: inherit its saved
                // values once so upgrading does not change their look.
                cfg = all[[NSString stringWithFormat:@"%ld", (long)LCATLayoutModeDesktopGrid]];
            }
            [[self layoutConfigForMode:(LCATLayoutMode)m] applyDictionary:cfg];
        }
    } else {
        // Legacy shared config: migrate it into the currently selected mode;
        // the other five modes start from their own defaults.
        [[self layoutConfigForMode:self.layoutMode] applyDictionary:d];
    }
    // JIT 标记改全局一份：顶层键优先；旧配置只有按布局的值时取当前布局那份。
    if (d[@"showJITBadge"]) self.showJITBadge = LCATOptBool(d, @"showJITBadge", YES);
    else self.showJITBadge = [self layoutConfigForMode:self.layoutMode].showJITBadge;
    // 圆角/描边/发光/卡片透明度/显示名称/应用文字色改全局一份：
    // 新格式读 globalLayoutStyle；旧配置只有按布局的值时，统一值取
    // 当前布局那份（不丢当前外观），再同步到所有布局。
    if ([d[@"globalLayoutStyle"] isKindOfClass:NSDictionary.class]) {
        LCATLayoutConfig *g = [LCATLayoutConfig defaultConfigForMode:LCATLayoutModeDesktopGrid];
        [g applyDictionary:d[@"globalLayoutStyle"]];
        self.iconCornerRadius = g.iconCornerRadius;
        self.iconBorderEnabled = g.iconBorderEnabled;
        self.iconGlowEnabled = g.iconGlowEnabled;
        self.cardOpacity = g.cardOpacity;
        self.showAppNames = g.showAppNames;
        self.appTextColorHex = g.appTextColorHex;
    } else {
        LCATLayoutConfig *cur = [self layoutConfigForMode:self.layoutMode];
        CGFloat radius = cur.iconCornerRadius;
        BOOL border = cur.iconBorderEnabled, glow = cur.iconGlowEnabled;
        CGFloat opacity = cur.cardOpacity;
        BOOL names = cur.showAppNames;
        NSString *textHex = cur.appTextColorHex;
        self.iconCornerRadius = radius;
        self.iconBorderEnabled = border;
        self.iconGlowEnabled = glow;
        self.cardOpacity = opacity;
        self.showAppNames = names;
        self.appTextColorHex = textHex;
    }
    // iconCornerStyle was serialized but never read back. Old files
    // without it derive from the saved radius (slider semantics).
    self.iconCornerStyle = (LCATCornerStyle)LCATOptInt(d, @"iconCornerStyle",
        self.iconCornerRadius > 0.5 ? LCATCornerStyleCustom
                                    : LCATCornerStyleSystemSquircle, 0, 5);
    self.autoSwitchThemePerGame = LCATOptBool(d, @"autoSwitchThemePerGame", self.autoSwitchThemePerGame);
    self.autoLandscapeConsoleMode = LCATOptBool(d, @"autoLandscapeConsoleMode", self.autoLandscapeConsoleMode);

    self.fontStyleKey = LCATOptStr(d, @"fontStyleKey", self.fontStyleKey);
    self.customFontPath = LCATOptRelativeFile(d, @"customFontPath");

    self.liquidGlassEnabled = LCATOptBool(d, @"liquidGlassEnabled", self.liquidGlassEnabled);
    self.preferNativeLiquidGlass = LCATOptBool(d, @"preferNativeLiquidGlass", self.preferNativeLiquidGlass);
    self.glassIntensity = LCATOptFloat(d, @"glassIntensity", self.glassIntensity, 0.1, 1.0);
    self.buttonStyle = (LCATButtonStyle)LCATOptInt(d, @"buttonStyle", self.buttonStyle, 0, 3);
    self.popupStyle = (LCATPopupStyle)LCATOptInt(d, @"popupStyle", self.popupStyle, 0, 3);
    self.applyGlobalBarTheming = LCATOptBool(d, @"applyGlobalBarTheming", self.applyGlobalBarTheming);
    self.beautifyOtherPages = LCATOptBool(d, @"beautifyOtherPages", self.beautifyOtherPages);

    self.portraitBackgroundPath = LCATOptRelativeFile(d, @"portraitBackgroundPath");
    self.landscapeBackgroundPath = LCATOptRelativeFile(d, @"landscapeBackgroundPath");
    self.backgroundBlur = LCATOptFloat(d, @"backgroundBlur", self.backgroundBlur, 0.0, 1.0);
    self.backgroundBrightness = LCATOptFloat(d, @"backgroundBrightness", self.backgroundBrightness, -0.5, 0.5);
    self.backgroundOpacity = LCATOptFloat(d, @"backgroundOpacity", self.backgroundOpacity, 0.0, 1.0);
    self.backgroundScale = LCATOptFloat(d, @"backgroundScale", self.backgroundScale, 1.0, 2.5);
    self.backgroundOffsetX = LCATOptFloat(d, @"backgroundOffsetX", self.backgroundOffsetX, -0.5, 0.5);
    self.backgroundOffsetY = LCATOptFloat(d, @"backgroundOffsetY", self.backgroundOffsetY, -0.5, 0.5);
    self.backgroundCropMode = (LCATCropMode)LCATOptInt(d, @"backgroundCropMode", self.backgroundCropMode, 0, 2);
    self.parallaxEnabled = LCATOptBool(d, @"parallaxEnabled", self.parallaxEnabled);

    self.lowPowerMode = LCATOptBool(d, @"lowPowerMode", self.lowPowerMode);
    self.ultraMinimalMode = LCATOptBool(d, @"ultraMinimalMode", self.ultraMinimalMode);
    self.ranaDecorationsEnabled = LCATOptBool(d, @"ranaDecorationsEnabled", self.ranaDecorationsEnabled);
    if ([d[@"appSortOrder"] isKindOfClass:NSArray.class]) self.appSortOrder = d[@"appSortOrder"];

    self.sortMode = (LCATSortMode)LCATOptInt(d, @"sortMode", self.sortMode, 0, 3);
    if ([d[@"customCategories"] isKindOfClass:NSArray.class]) {
        NSMutableArray<NSString *> *cats = [NSMutableArray array];
        for (id c in (NSArray *)d[@"customCategories"]) {
            if ([c isKindOfClass:NSString.class] && [(NSString *)c length] > 0 &&
                ![LCATSettingsStore isReservedCategoryName:c] && ![cats containsObject:c]) {
                [cats addObject:c];
            }
        }
        self.customCategories = cats;
    }
    self.selectedCategoryKey = LCATOptStr(d, @"selectedCategoryKey", @"__all__");
    self.showCategoryBar = LCATOptBool(d, @"showCategoryBar", self.showCategoryBar);
    NSInteger cfgRev = LCATOptInt(d, @"configRevision", 1, 1, 100);
    // 自动识别日夜改为默认开启：旧配置里存的关闭值（此前默认关时写入）
    // 只迁移一次强制开启，之后用户手动关闭会被 configRevision 4 记住。
    if (cfgRev < 4) self.autoDayNightThemeEnabled = YES;
    // 底部状态小胶囊改为默认开启：旧配置存的关闭值一次性迁移开启，
    // 之后用户手动关闭由 configRevision 6 记住。
    self.showStatusPill = (cfgRev >= 6) ? LCATOptBool(d, @"showStatusPill", YES) : YES;
    self.autoGameAccentColor = LCATOptBool(d, @"autoGameAccentColor", self.autoGameAccentColor);
    self.openDetailOnTap = LCATOptBool(d, @"openDetailOnTap", self.openDetailOnTap);
    self.gameControllerEnabled = LCATOptBool(d, @"gameControllerEnabled", self.gameControllerEnabled);

    // One-time migration from v1/v2 heavy-FX defaults to cool minimalist defaults
    if (cfgRev < 3) {
        if (self.layoutMode == LCATLayoutModeAnimeCard) {
            // Legacy config was migrated into AnimeCard above; carry it to
            // the mode the user actually lands on.
            if (![d[@"layoutConfigs"] isKindOfClass:NSDictionary.class]) {
                [[self layoutConfigForMode:LCATLayoutModeDesktopGrid]
                    applyDictionary:[[self layoutConfigForMode:LCATLayoutModeAnimeCard] toDictionary]];
            }
            self.layoutMode = LCATLayoutModeDesktopGrid;
        }
        self.iconBorderEnabled = NO;
        self.iconGlowEnabled = NO;
        self.autoGameAccentColor = NO;
        self.autoSwitchThemePerGame = NO;
        self.liquidGlassEnabled = NO;
        self.preferNativeLiquidGlass = NO;
        self.glassIntensity = 0.35;
        self.buttonStyle = LCATButtonStyleLiquidPill;
        self.popupStyle = LCATPopupStyleLiquidGlass;
        self.backgroundBlur = 0.0;
        self.backgroundOpacity = MIN(self.backgroundOpacity, 0.88);
        self.parallaxEnabled = NO;
        self.ranaDecorationsEnabled = NO;
        NSData *migrated = [NSJSONSerialization dataWithJSONObject:[self serializedDictionary]
                                                           options:NSJSONWritingPrettyPrinted
                                                             error:nil];
        if (migrated) {
            [migrated writeToFile:[self settingsFilePath] atomically:YES];
        }
    }
    // 按钮/弹窗样式接回生效：旧默认存的是极简无框/浅色清透，
    // 此前基本不生效；一次性迁回液态玻璃，保持当前外观，
    // 之后用户手动选择由 configRevision 5 记住。
    if (cfgRev < 5) {
        self.buttonStyle = LCATButtonStyleLiquidPill;
        self.popupStyle = LCATPopupStyleLiquidGlass;
        NSData *migrated = [NSJSONSerialization dataWithJSONObject:[self serializedDictionary]
                                                           options:NSJSONWritingPrettyPrinted
                                                             error:nil];
        if (migrated) {
            [migrated writeToFile:[self settingsFilePath] atomically:YES];
        }
    }
}

- (NSDictionary *)serializedDictionary {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"activePresetId"] = self.activePresetId ?: @"rana_matcha";
    d[@"autoDayNightThemeEnabled"] = @(self.autoDayNightThemeEnabled);
    d[@"lightPresetId"] = [self lightPreset].presetId;
    d[@"darkPresetId"] = [self darkPreset].presetId;
    if (self.customPrimaryColorHex.length) d[@"customPrimaryColorHex"] = self.customPrimaryColorHex;
    if (self.customTextColorHex.length) d[@"customTextColorHex"] = self.customTextColorHex;
    if (self.customCardBorderColorHex.length) d[@"customCardBorderColorHex"] = self.customCardBorderColorHex;

    d[@"layoutMode"] = @(self.layoutMode);
    d[@"landscapeLayoutMode"] = @(self.landscapeLayoutMode);
    d[@"landscapePolicy"] = @(self.landscapePolicy);
    d[@"layoutDensity"] = @(self.layoutDensity);
    d[@"columnsPerRow"] = @(self.columnsPerRow);
    d[@"iconSize"] = @(self.iconSize);
    d[@"itemSpacing"] = @(self.itemSpacing);
    d[@"iconCornerStyle"] = @(self.iconCornerStyle);
    d[@"iconCornerRadius"] = @(self.iconCornerRadius);
    d[@"iconBorderEnabled"] = @(self.iconBorderEnabled);
    d[@"iconNaturalShadowEnabled"] = @(self.iconNaturalShadowEnabled);
    d[@"iconHighlightEnabled"] = @(self.iconHighlightEnabled);
    d[@"smartIconNormalizeEnabled"] = @(self.smartIconNormalizeEnabled);
    d[@"minimalDotBadgeEnabled"] = @(self.minimalDotBadgeEnabled);
    d[@"complexBgReadabilityEnabled"] = @(self.complexBgReadabilityEnabled);
    d[@"iconGlowEnabled"] = @(self.iconGlowEnabled);
    d[@"cardOpacity"] = @(self.cardOpacity);
    d[@"showAppNames"] = @(self.showAppNames);
    d[@"fontSize"] = @(self.fontSize);
    d[@"showJITBadge"] = @(self.showJITBadge);
    NSMutableDictionary *globalStyle = [@{
        @"iconCornerRadius": @(self.iconCornerRadius),
        @"iconBorderEnabled": @(self.iconBorderEnabled),
        @"iconGlowEnabled": @(self.iconGlowEnabled),
        @"cardOpacity": @(self.cardOpacity),
        @"showAppNames": @(self.showAppNames),
    } mutableCopy];
    if (self.appTextColorHex.length) globalStyle[@"appTextColorHex"] = self.appTextColorHex;
    d[@"globalLayoutStyle"] = globalStyle;
    NSMutableDictionary *layoutConfigs = [NSMutableDictionary dictionary];
    for (NSInteger m = LCATLayoutModeNativeList; m <= LCATLayoutModeFeaturedGrid; m++) {
        layoutConfigs[[NSString stringWithFormat:@"%ld", (long)m]] =
            [[self layoutConfigForMode:(LCATLayoutMode)m] toDictionary];
    }
    d[@"layoutConfigs"] = layoutConfigs;
    d[@"autoSwitchThemePerGame"] = @(self.autoSwitchThemePerGame);
    d[@"autoLandscapeConsoleMode"] = @(self.autoLandscapeConsoleMode);

    d[@"fontStyleKey"] = self.fontStyleKey ?: @"rounded";
    if (self.customFontPath.length) d[@"customFontPath"] = self.customFontPath;

    d[@"liquidGlassEnabled"] = @(self.liquidGlassEnabled);
    d[@"preferNativeLiquidGlass"] = @(self.preferNativeLiquidGlass);
    d[@"glassIntensity"] = @(self.glassIntensity);
    d[@"buttonStyle"] = @(self.buttonStyle);
    d[@"popupStyle"] = @(self.popupStyle);
    d[@"applyGlobalBarTheming"] = @(self.applyGlobalBarTheming);
    d[@"beautifyOtherPages"] = @(self.beautifyOtherPages);

    if (self.portraitBackgroundPath.length) d[@"portraitBackgroundPath"] = self.portraitBackgroundPath;
    if (self.landscapeBackgroundPath.length) d[@"landscapeBackgroundPath"] = self.landscapeBackgroundPath;
    d[@"backgroundBlur"] = @(self.backgroundBlur);
    d[@"backgroundBrightness"] = @(self.backgroundBrightness);
    d[@"backgroundOpacity"] = @(self.backgroundOpacity);
    d[@"backgroundScale"] = @(self.backgroundScale);
    d[@"backgroundOffsetX"] = @(self.backgroundOffsetX);
    d[@"backgroundOffsetY"] = @(self.backgroundOffsetY);
    d[@"backgroundCropMode"] = @(self.backgroundCropMode);
    d[@"parallaxEnabled"] = @(self.parallaxEnabled);

    d[@"lowPowerMode"] = @(self.lowPowerMode);
    d[@"ultraMinimalMode"] = @(self.ultraMinimalMode);
    d[@"ranaDecorationsEnabled"] = @(self.ranaDecorationsEnabled);
    d[@"appSortOrder"] = self.appSortOrder ?: @[];

    d[@"sortMode"] = @(self.sortMode);
    d[@"customCategories"] = self.customCategories ?: @[];
    d[@"selectedCategoryKey"] = self.selectedCategoryKey ?: @"__all__";
    d[@"showCategoryBar"] = @(self.showCategoryBar);
    d[@"showStatusPill"] = @(self.showStatusPill);
    d[@"autoGameAccentColor"] = @(self.autoGameAccentColor);
    d[@"openDetailOnTap"] = @(self.openDetailOnTap);
    d[@"configRevision"] = @6;
    d[@"gameControllerEnabled"] = @(self.gameControllerEnabled);
    return d;
}

- (void)syncHostThemeDefaults {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    LCATThemePreset *p = [self activePreset];
    [ud setObject:[LCATSettingsStore hexFromColor:[self resolvedPrimaryColor]] forKey:@"LCATMirrorPrimaryHex"];
    [ud setBool:p.isDark forKey:@"LCATMirrorPresetIsDark"];
    [ud setBool:self.applyGlobalBarTheming forKey:@"LCATMirrorApplyGlobalBars"];
    [ud setBool:self.beautifyOtherPages forKey:@"LCATMirrorBeautifyOtherPages"];
    [ud setBool:(self.layoutMode == LCATLayoutModeNativeList) forKey:@"LCATMirrorNativeListMode"];
}

- (void)saveAndNotify {
    [self syncHostThemeDefaults];
    NSData *data = [NSJSONSerialization dataWithJSONObject:[self serializedDictionary]
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:nil];
    if (data) {
        [data writeToFile:[self settingsFilePath] atomically:YES];
    }
    self.lastEffectivePresetId = [self activePreset].presetId;
    [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:self];
}

- (void)resetToDefaults {
    NSArray<NSString *> *order = self.appSortOrder;
    [self loadDefaultsInMemory];
    self.appSortOrder = order;
    [self saveAndNotify];
    LCATLog(@"Settings reset to defaults");
}

- (void)applyDayNightPresetWithId:(NSString *)presetId darkSlot:(BOOL)darkSlot {
    LCATThemePreset *p = [LCATThemePreset presetForId:presetId];
    // 日间只接受浅色、夜间只接受深色，不对应则忽略。
    if (p.isDark != darkSlot) return;
    if (darkSlot) self.darkPresetId = p.presetId;
    else self.lightPresetId = p.presetId;
    // 自动模式开启且正处该时段时立即生效；改另一时段只保存，
    // 不改当前主题，避免改夜间却把日间画面也动了。
    // 自动模式关闭时选哪个槽位就立即应用哪个主题（直选当前主题），
    // 不再选了没反应。自定义全局颜色同样保留，不强制跟随主题色。
    if (!self.autoDayNightThemeEnabled ||
        (self.autoDayNightThemeEnabled && darkSlot == [self isNightPeriod])) {
        self.activePresetId = p.presetId;
    }
    [self saveAndNotify];
}

- (LCATThemePreset *)lightPreset {
    LCATThemePreset *p = [LCATThemePreset presetForId:self.lightPresetId];
    return p.isDark ? [LCATThemePreset presetForId:@"rana_matcha"] : p;
}

- (LCATThemePreset *)darkPreset {
    LCATThemePreset *p = [LCATThemePreset presetForId:self.darkPresetId];
    return p.isDark ? p : [LCATThemePreset presetForId:@"star_sea"];
}

- (BOOL)isNightPeriod {
    // 自动识别日夜按本机时间判断，不看系统深浅外观：
    // 06:00–18:00 日间，18:00–06:00 夜间。晚上系统仍是浅色时，
    // 也必须执行夜间槽位选好的主题（如绯夜）。
    NSInteger hour = [NSCalendar.autoupdatingCurrentCalendar
        component:NSCalendarUnitHour fromDate:NSDate.date];
    return hour >= 18 || hour < 6;
}

- (NSDate *)nextDayNightBoundaryDate {
    NSCalendar *calendar = NSCalendar.autoupdatingCurrentCalendar;
    NSDate *now = NSDate.date;
    NSDateComponents *parts = [calendar components:(NSCalendarUnitYear |
                                                    NSCalendarUnitMonth |
                                                    NSCalendarUnitDay |
                                                    NSCalendarUnitHour)
                                          fromDate:now];
    NSDateComponents *target = [NSDateComponents new];
    target.year = parts.year;
    target.month = parts.month;
    target.day = parts.day;
    target.hour = (parts.hour >= 18 || parts.hour < 6) ? 6 : 18;
    target.minute = 0;
    target.second = 0;
    NSDate *date = [calendar dateFromComponents:target];
    if ([date compare:now] != NSOrderedDescending) {
        date = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:date options:0];
    }
    return date;
}

- (void)scheduleDayNightBoundaryTimer {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf scheduleDayNightBoundaryTimer];
        });
        return;
    }
    NSDate *fireDate = [self nextDayNightBoundaryDate];
    if (self.dayNightBoundaryTimer.isValid &&
        fabs([self.dayNightBoundaryTimer.fireDate timeIntervalSinceDate:fireDate]) < 1.0) {
        return;
    }
    [self.dayNightBoundaryTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.dayNightBoundaryTimer = [[NSTimer alloc] initWithFireDate:fireDate
                                                            interval:0
                                                             repeats:NO
                                                               block:^(NSTimer *timer) {
        [weakSelf refreshAutoDayNightThemeIfNeeded];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.dayNightBoundaryTimer
                            forMode:NSRunLoopCommonModes];
}

- (LCATThemePreset *)activePreset {
    if (self.autoDayNightThemeEnabled) {
        return [self isNightPeriod] ? [self darkPreset] : [self lightPreset];
    }
    return [LCATThemePreset presetForId:self.activePresetId];
}

- (void)applyAutoDayNightThemeEnabled:(BOOL)enabled {
    if (enabled == self.autoDayNightThemeEnabled) return;
    if (enabled) {
        // 当前主题与当前时段深浅对应时记入该槽位，开启瞬间画面不跳变；
        // 不对应则用该时段此前选好的那套。
        LCATThemePreset *current = [LCATThemePreset presetForId:self.activePresetId];
        BOOL night = [self isNightPeriod];
        if (night && current.isDark) self.darkPresetId = current.presetId;
        else if (!night && !current.isDark) self.lightPresetId = current.presetId;
        self.autoDayNightThemeEnabled = YES;
    } else {
        // 关闭后停留在当前生效主题，不跳回开启前的那套。
        self.activePresetId = [self activePreset].presetId;
        self.autoDayNightThemeEnabled = NO;
    }
    [self saveAndNotify];
}

- (void)refreshAutoDayNightThemeIfNeeded {
    // 先排下一次 06:00 / 18:00；应用一直开着跨时段也能自动换主题。
    [self scheduleDayNightBoundaryTimer];
    if (!self.autoDayNightThemeEnabled) return;
    NSString *effectiveId = [self activePreset].presetId;
    if ([effectiveId isEqualToString:self.lastEffectivePresetId]) return;
    self.lastEffectivePresetId = effectiveId;
    [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:self];
}

- (UIColor *)resolvedPrimaryColor {
    if (self.customPrimaryColorHex.length) {
        return [LCATSettingsStore colorFromHex:self.customPrimaryColorHex fallback:self.activePreset.primaryColor];
    }
    return self.activePreset.primaryColor;
}


- (UIColor *)resolvedTextColor {
    if (self.customTextColorHex.length) {
        return [LCATSettingsStore colorFromHex:self.customTextColorHex fallback:self.activePreset.textColor];
    }
    return self.activePreset.textColor;
}

- (UIColor *)resolvedSecondaryTextColor { return self.activePreset.secondaryTextColor; }

- (BOOL)hasCustomBackgroundImage {
    return self.portraitBackgroundPath.length > 0 || self.landscapeBackgroundPath.length > 0;
}

- (UIColor *)resolvedAppInterfaceTextColor {
    if (!self.customTextColorHex.length && [self hasCustomBackgroundImage]) return UIColor.whiteColor;
    return [self resolvedTextColor];
}

- (UIColor *)resolvedAppInterfaceSecondaryTextColor {
    if (self.customTextColorHex.length) return [[self resolvedTextColor] colorWithAlphaComponent:0.75];
    if ([self hasCustomBackgroundImage]) return [UIColor.whiteColor colorWithAlphaComponent:0.75];
    return [self resolvedSecondaryTextColor];
}

- (UIColor *)resolvedAppTextColorForMode:(LCATLayoutMode)mode fallback:(UIColor *)fallback {
    (void)mode; // 应用文字颜色已全局一份，不再按布局区分
    NSString *hex = self.appTextColorHex;
    if (hex.length) return [LCATSettingsStore colorFromHex:hex fallback:fallback];
    // 全局文字颜色盖过各布局写死 fallback（桌面近黑/横向白字等）；
    // 未设全局色时保持原 fallback 外观不变。应用文字色仍优先（上方）。
    if (self.customTextColorHex.length) return [self resolvedTextColor];
    return fallback;
}

- (UIColor *)resolvedCardBorderColor {
    if (self.customCardBorderColorHex.length) {
        return [LCATSettingsStore colorFromHex:self.customCardBorderColorHex fallback:self.activePreset.cardBorderColor];
    }
    return self.activePreset.cardBorderColor;
}

+ (BOOL)isReservedCategoryName:(NSString *)name {
    NSString *n = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [n isEqualToString:@"__all__"] || [n isEqualToString:@"__pinned__"] ||
           [n isEqualToString:@"全部"] || [n isEqualToString:@"★ 置顶"] || [n isEqualToString:@"置顶"];
}

- (void)deleteCustomCategory:(NSString *)name {
    if (name.length == 0) return;
    NSMutableArray<NSString *> *arr = [self.customCategories mutableCopy] ?: [NSMutableArray array];
    [arr removeObject:name];
    self.customCategories = arr;
    if ([self.selectedCategoryKey isEqualToString:name]) self.selectedCategoryKey = @"__all__";
    // 清掉所有应用身上的该分类标签（含未加载进缓存的）：逐个读 Games/*/game.json，
    // 否则重建同名分类时旧应用会自己复活归入。
    for (LCATGameCustomConfig *cfg in self.gameConfigCache.allValues) {
        if ([cfg.categoryTag isEqualToString:name]) cfg.categoryTag = nil;
    }
    NSString *gamesDir = LCATSubdirectory(@"Games");
    NSArray<NSString *> *subs = [NSFileManager.defaultManager contentsOfDirectoryAtPath:gamesDir error:nil];
    for (NSString *sub in subs) {
        NSString *path = [[gamesDir stringByAppendingPathComponent:sub] stringByAppendingPathComponent:@"game.json"];
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data) continue;
        NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![dict isKindOfClass:NSDictionary.class]) continue;
        if (![dict[@"categoryTag"] isEqualToString:name]) continue;
        NSMutableDictionary *mut = [dict mutableCopy];
        [mut removeObjectForKey:@"categoryTag"];
        NSData *out = [NSJSONSerialization dataWithJSONObject:mut options:NSJSONWritingPrettyPrinted error:nil];
        if (out) [out writeToFile:path atomically:YES];
    }
    [self saveAndNotify];
    [NSNotificationCenter.defaultCenter postNotificationName:LCATGameConfigsDidChangeNotification object:nil];
}

#pragma mark - Per-Game Config

- (NSString *)directoryForGameStorageKey:(NSString *)storageKey {
    return LCATSubdirectory([@"Games" stringByAppendingPathComponent:LCATSanitizeFolderKey(storageKey)]);
}

- (LCATGameCustomConfig *)gameConfigForStorageKey:(NSString *)storageKey {
    if (storageKey.length == 0) return [LCATGameCustomConfig new];
    LCATGameCustomConfig *cached = self.gameConfigCache[storageKey];
    if (cached) return cached;
    NSString *path = [[self directoryForGameStorageKey:storageKey] stringByAppendingPathComponent:@"game.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSDictionary *dict = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    LCATGameCustomConfig *cfg = [LCATGameCustomConfig fromDictionary:dict ?: @{} storageKey:storageKey];
    self.gameConfigCache[storageKey] = cfg;
    return cfg;
}

- (void)saveGameConfig:(LCATGameCustomConfig *)config {
    if (!config || config.storageKey.length == 0) return;
    self.gameConfigCache[config.storageKey] = config;
    NSString *path = [[self directoryForGameStorageKey:config.storageKey] stringByAppendingPathComponent:@"game.json"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:[config toDictionary] options:NSJSONWritingPrettyPrinted error:nil];
    if (data) [data writeToFile:path atomically:YES];
    [NSNotificationCenter.defaultCenter postNotificationName:LCATGameConfigsDidChangeNotification object:config.storageKey];
}

- (void)recordLaunchForStorageKey:(NSString *)storageKey {
    if (storageKey.length == 0) return;
    LCATGameCustomConfig *cfg = [self gameConfigForStorageKey:storageKey];
    cfg.playCount += 1;
    cfg.lastPlayedTimestamp = NSDate.date.timeIntervalSince1970;
    self.gameConfigCache[storageKey] = cfg;
    NSString *path = [[self directoryForGameStorageKey:storageKey] stringByAppendingPathComponent:@"game.json"];
    NSData *data = [NSJSONSerialization dataWithJSONObject:[cfg toDictionary] options:NSJSONWritingPrettyPrinted error:nil];
    if (data) [data writeToFile:path atomically:YES];
}

- (void)resetGameConfigForStorageKey:(NSString *)storageKey {
    if (storageKey.length == 0) return;
    [self.gameConfigCache removeObjectForKey:storageKey];
    NSString *dir = [self directoryForGameStorageKey:storageKey];
    [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
    [NSNotificationCenter.defaultCenter postNotificationName:LCATGameConfigsDidChangeNotification object:storageKey];
}


#pragma mark - Helpers

+ (UIColor *)colorFromHex:(nullable NSString *)hex fallback:(UIColor *)fallback {
    double r = 0, g = 0, b = 0, a = 1;
    if (hex && LCATParseHexRGB(hex, &r, &g, &b, &a)) {
        return [UIColor colorWithRed:r green:g blue:b alpha:a];
    }
    return fallback ?: UIColor.labelColor;
}

+ (NSString *)hexFromColor:(UIColor *)color {
    if (!color) return @"#45C476";
    CGFloat r = 0, g = 0, b = 0, a = 1;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        return LCATFormatHexRGB(r, g, b);
    }
    CGFloat w = 0;
    if ([color getWhite:&w alpha:&a]) {
        return LCATFormatHexRGB(w, w, w);
    }
    return @"#45C476";
}

+ (NSString *)nameForLayoutMode:(LCATLayoutMode)mode {
    switch (mode) {
        case LCATLayoutModeNativeList: return @"原版列表模式";
        case LCATLayoutModeDesktopGrid: return @"iOS 桌面网格";
        case LCATLayoutModeAnimeCard: return @"二次元游戏卡片";
        case LCATLayoutModeHorizontalCover: return @"横向游戏封面";
        case LCATLayoutModeLargePoster: return @"大型海报展示";
        case LCATLayoutModeMinimalIcon: return @"极简图标模式";
        case LCATLayoutModeBannerTiles: return @"横幅磁贴";
        case LCATLayoutModeCollectionFolders: return @"聚合文件夹";
        case LCATLayoutModeFeaturedGrid: return @"精选混合桌面";
    }
    return @"iOS 桌面网格";
}

+ (NSArray<NSNumber *> *)layoutModesInDisplayOrderHostManaged:(BOOL)hostManaged {
    // 仅供右下角 UIMenu：倒序喂，真机显示正序（原版最上、精选最下）。
    NSMutableArray<NSNumber *> *order = [NSMutableArray array];
    NSInteger startIdx = hostManaged ? LCATLayoutModeDesktopGrid : LCATLayoutModeNativeList;
    for (NSInteger i = LCATLayoutModeFeaturedGrid; i >= startIdx; i--) {
        [order addObject:@(i)];
    }
    return [order copy];
}

+ (NSArray<NSNumber *> *)layoutModesInSettingsDisplayOrderHostManaged:(BOOL)hostManaged {
    // 仅供主题管理选择器：action sheet 按数组顺序显示，故正序喂
    // （原版列表→精选混合桌面），与右下角菜单真机显示一致。
    NSMutableArray<NSNumber *> *order = [NSMutableArray array];
    NSInteger startIdx = hostManaged ? LCATLayoutModeDesktopGrid : LCATLayoutModeNativeList;
    for (NSInteger i = startIdx; i <= LCATLayoutModeFeaturedGrid; i++) {
        [order addObject:@(i)];
    }
    return [order copy];
}

+ (NSString *)nameForLandscapePolicy:(LCATLandscapePolicy)policy {
    switch (policy) {
        case LCATLandscapePolicyFollowMain: return @"跟随当前布局";
        case LCATLandscapePolicyIndependent: return @"横屏独立布局";
        case LCATLandscapePolicyConsole: return @"横屏游戏主机模式";
    }
    return @"跟随当前布局";
}

+ (NSString *)nameForLayoutDensity:(LCATLayoutDensity)density {
    switch (density) {
        case LCATLayoutDensityStandard: return @"标准";
        case LCATLayoutDensityCompact: return @"紧凑";
        case LCATLayoutDensitySpacious: return @"宽松";
    }
    return @"标准";
}

+ (NSString *)nameForCornerStyle:(LCATCornerStyle)style {
    switch (style) {
        case LCATCornerStyleSystemSquircle: return @"系统拟合 (iOS Squircle)";
        case LCATCornerStyleLight: return @"轻圆角";
        case LCATCornerStyleSoft: return @"柔和圆角";
        case LCATCornerStyleExtraRounded: return @"超圆角";
        case LCATCornerStyleCircle: return @"圆形图标";
        case LCATCornerStyleCustom: return @"自定义滑块";
    }
    return @"系统拟合 (iOS Squircle)";
}

+ (NSString *)nameForSortMode:(LCATSortMode)mode {
    switch (mode) {
        case LCATSortModeCustom: return @"自定义排序";
        case LCATSortModeRecentPlayed: return @"最近游玩";
        case LCATSortModeMostPlayed: return @"游玩最多";
        case LCATSortModeName: return @"名称排序";
    }
    return @"自定义排序";
}

@end
