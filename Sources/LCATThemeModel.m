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
                                 LCATNavBarStyle, LCATButtonStyle, LCATPopupStyle,
                                 LCATParticleType, LCATDecorMotif, CGFloat, CGFloat, CGFloat) =
        ^LCATThemePreset *(NSString *pid, NSString *name, NSString *sub, BOOL dark,
                           NSString *pri, NSString *sec, NSString *acc,
                           NSString *txt, NSString *subTxt,
                           NSString *cTop, NSString *cBot,
                           NSString *cardTint, NSString *border,
                           LCATNavBarStyle nav, LCATButtonStyle btn, LCATPopupStyle pop,
                           LCATParticleType pt, LCATDecorMotif motif,
                           CGFloat damp, CGFloat dur, CGFloat glow) {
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
            p.defaultNavStyle = nav;
            p.defaultButtonStyle = btn;
            p.defaultPopupStyle = pop;
            p.defaultParticle = pt;
            p.decorMotif = motif;
            p.defaultSpringDamping = damp;
            p.defaultAnimDuration = dur;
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
                 LCATNavBarStyleGlass, LCATButtonStyleLiquidPill, LCATPopupStyleLiquidGlass,
                 LCATParticleTypeRanaMatcha, LCATDecorMotifRanaCat, 0.72, 0.34, 10.0),

            // 1. 樱梦
            make(@"sakura_dream", @"樱梦", @"粉白色 · 樱花飘落 · 浅色液态玻璃", NO,
                 @"#F06E9C", @"#FFADC8", @"#FF85B3",
                 @"#3A1F2C", @"#7A5364",
                 @"#FFF6F9", @"#FFE2EC",
                 @"#FFFBFD", @"#FFC4D8",
                 LCATNavBarStyleGlass, LCATButtonStyleSoftPastel, LCATPopupStyleLiquidGlass,
                 LCATParticleTypeSakura, LCATDecorMotifSakura, 0.76, 0.36, 9.0),

            // 2. 星海
            make(@"star_sea", @"星海", @"深邃夜蓝 · 浩瀚星空 · 星光粒子", YES,
                 @"#5AA9FF", @"#7C8CFF", @"#A6DCFF",
                 @"#EEF5FF", @"#A9C0E2",
                 @"#091026", @"#142447",
                 @"#12203E", @"#5DA9FF",
                 LCATNavBarStyleFloatingPill, LCATButtonStyleAnimeRim, LCATPopupStyleFrostedDark,
                 LCATParticleTypeStarlight, LCATDecorMotifStar, 0.68, 0.30, 14.0),

            // 3. 月辉
            make(@"moon_glow", @"月辉", @"银白与淡紫 · 弯月流光 · 梦幻风格", NO,
                 @"#8C7AE6", @"#C5B8FF", @"#74B9FF",
                 @"#241F3D", @"#5E5782",
                 @"#F5F3FF", @"#E1DBFA",
                 @"#FAF9FF", @"#CFC4FF",
                 LCATNavBarStyleGlass, LCATButtonStyleLiquidPill, LCATPopupStyleLiquidGlass,
                 LCATParticleTypeMoonMist, LCATDecorMotifMoon, 0.78, 0.38, 12.0),

            // 4. 冰璃
            make(@"ice_crystal", @"冰璃", @"冰晶澄蓝 · 通透玻璃 · 飘雪特效", NO,
                 @"#38B6FF", @"#80D8FF", @"#5EEAD4",
                 @"#112D3E", @"#456E85",
                 @"#EDF9FF", @"#CBEBFF",
                 @"#F5FCFF", @"#9AE0FF",
                 LCATNavBarStyleGlass, LCATButtonStyleLiquidPill, LCATPopupStyleLiquidGlass,
                 LCATParticleTypeSnowflake, LCATDecorMotifCrystal, 0.74, 0.34, 11.0),

            // 5. 绯夜
            make(@"crimson_night", @"绯夜", @"曜黑猩红 · 彼岸花瓣 · 暗黑二次元", YES,
                 @"#E83A59", @"#FF6B81", @"#FFB142",
                 @"#FFF0F2", @"#D1A3AE",
                 @"#12080D", @"#280E18",
                 @"#220E16", @"#E83A59",
                 LCATNavBarStyleCompact, LCATButtonStyleAnimeRim, LCATPopupStyleAnimeFramed,
                 LCATParticleTypeSpiderLily, LCATDecorMotifSpiderLily, 0.64, 0.28, 15.0),

            // 6. 翡翠
            make(@"emerald_forest", @"翡翠", @"青翠林海 · 荧光流萤 · 清雅质感", YES,
                 @"#2ECC96", @"#6CE5B1", @"#F6D365",
                 @"#ECFFF8", @"#9AD4BF",
                 @"#0A1F1C", @"#143832",
                 @"#112E29", @"#45D9A8",
                 LCATNavBarStyleFloatingPill, LCATButtonStyleLiquidPill, LCATPopupStyleFrostedDark,
                 LCATParticleTypeEmeraldFirefly, LCATDecorMotifLeaf, 0.72, 0.35, 12.0),

            // 7. 晨曦
            make(@"morning_dawn", @"晨曦", @"金白暖阳 · 柔和光晕 · 治愈系风格", NO,
                 @"#E89D3C", @"#F8C96D", @"#FF9F7A",
                 @"#3B2814", @"#7A6043",
                 @"#FFFDF5", @"#FCECD1",
                 @"#FFFCF4", @"#F5D28E",
                 LCATNavBarStyleGlass, LCATButtonStyleSoftPastel, LCATPopupStyleCleanLight,
                 LCATParticleTypeDawnMotes, LCATDecorMotifSunHalo, 0.78, 0.36, 10.0),

            // 8. 幻蝶
            make(@"phantom_butterfly", @"幻蝶", @"紫蓝霓光 · 灵蝶漫舞 · 幻梦微光", YES,
                 @"#9B72FF", @"#54A0FF", @"#FF7EB6",
                 @"#F4F0FF", @"#BBB0DE",
                 @"#16102B", @"#241C47",
                 @"#211940", @"#9B72FF",
                 LCATNavBarStyleFloatingPill, LCATButtonStyleAnimeRim, LCATPopupStyleAnimeFramed,
                 LCATParticleTypeButterfly, LCATDecorMotifButterfly, 0.68, 0.32, 14.0),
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

@interface LCATSettingsStore ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, LCATGameCustomConfig *> *gameConfigCache;
@end

@implementation LCATSettingsStore

+ (instancetype)shared {
    static LCATSettingsStore *instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [LCATSettingsStore new];
    });
    return instance;
}

- (instancetype)init {
    if ((self = [super init])) {
        _gameConfigCache = [NSMutableDictionary dictionary];
        [self loadDefaultsInMemory];
        [self loadFromDisk];
    }
    return self;
}

- (void)loadDefaultsInMemory {
    self.activePresetId = @"rana_matcha";
    self.customPrimaryColorHex = nil;
    self.customTextColorHex = nil;
    self.customCardBorderColorHex = nil;

    self.layoutMode = LCATLayoutModeDesktopGrid;
    self.columnsPerRow = 4;
    self.iconSize = 58.0;
    self.itemSpacing = 14.0;
    self.iconCornerRadius = 0.0; // 0 = adaptive squircle
    self.iconBorderEnabled = NO;
    self.iconGlowEnabled = NO;
    self.cardOpacity = 0.78;
    self.showAppNames = YES;
    self.fontSize = 13.0;
    self.showJITBadge = YES;
    self.autoSwitchThemePerGame = NO;
    self.autoLandscapeConsoleMode = YES;

    self.fontStyleKey = @"rounded";
    self.customFontPath = nil;

    self.liquidGlassEnabled = NO;
    self.preferNativeLiquidGlass = NO;
    self.glassIntensity = 0.35;
    self.navBarStyle = LCATNavBarStyleFloatingPill;
    self.buttonStyle = LCATButtonStyleMinimal;
    self.popupStyle = LCATPopupStyleCleanLight;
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

    self.particlesEnabled = NO;
    self.particleType = LCATParticleTypeNone;
    self.particleDensity = 14;
    self.particleSpeed = 0.75;

    self.animationsEnabled = YES;
    self.animationSpeed = 1.0;
    self.animCardScaleEnabled = NO;
    self.animIconBounceEnabled = NO;
    self.animBgCrossfadeEnabled = NO;
    self.animLaunchFlashEnabled = NO;
    self.animMenuGlassEnabled = NO;
    self.animButtonGlowEnabled = NO;
    self.hapticStrength = 0.55;

    self.mascotEnabled = NO;
    self.mascotImagePath = nil;
    self.mascotLive2DHTMLPath = nil;
    self.mascotPosX = 0.82;
    self.mascotPosY = 0.76;
    self.mascotScale = 0.90;
    self.mascotOpacity = 0.95;
    self.mascotAboveApps = NO;
    self.mascotBreathingEnabled = NO;
    self.mascotVoiceFiles = @[];
    self.mascotDialogues = @[
        @"抹茶芭菲……还有吗？",
        @"おもしれーやつ，今天想玩哪款游戏？",
        @"喵～吉他已经调好音了，随时出发！",
        @"长按游戏卡片可以单独设置专属封面与主题色哦～",
        @"可以在「主题美化」里导入 .lctheme 主题包！"
    ];
    self.mascotTimeGreetings = @{
        @"dawn": @"清晨的薄荷露珠……早安，今天也要元气满满！",
        @"morning": @"上午好！吉他练完了，现在轮到玩游戏啦～",
        @"afternoon": @"午后时光，最适合来一份冰凉的抹茶芭菲！",
        @"evening": @"傍晚的风很舒服，去 RiNG 还是开一局游戏？",
        @"night": @"夜深了喵，别太熬夜，记得早点休息哦～"
    };

    self.bgmEnabled = NO;
    self.bgmVolume = 0.45;
    self.bgmShuffle = NO;
    self.bgmSingleLoop = YES;
    self.bgmFadeEnabled = YES;
    self.bgmTrackFiles = @[];

    self.lowPowerMode = NO;
    self.ultraMinimalMode = NO;
    self.ranaDecorationsEnabled = NO;
    self.appSortOrder = @[];

    self.sortMode = LCATSortModeCustom;
    self.customCategories = @[@"大型游戏", @"模拟器", @"工具"];
    self.selectedCategoryKey = @"__all__";
    self.showCategoryBar = YES;
    self.showStatusPill = NO;
    self.autoGameAccentColor = NO;
    self.openDetailOnTap = NO;
    self.gameControllerEnabled = YES;
    self.showMiniBGMController = NO;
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
    self.customPrimaryColorHex = LCATOptStr(d, @"customPrimaryColorHex", nil);
    self.customTextColorHex = LCATOptStr(d, @"customTextColorHex", nil);
    self.customCardBorderColorHex = LCATOptStr(d, @"customCardBorderColorHex", nil);

    self.layoutMode = (LCATLayoutMode)LCATOptInt(d, @"layoutMode", self.layoutMode, 0, 5);
    self.columnsPerRow = LCATOptInt(d, @"columnsPerRow", self.columnsPerRow, 2, 6);
    self.iconSize = LCATOptFloat(d, @"iconSize", self.iconSize, 40.0, 96.0);
    self.itemSpacing = LCATOptFloat(d, @"itemSpacing", self.itemSpacing, 4.0, 28.0);
    self.iconCornerRadius = LCATOptFloat(d, @"iconCornerRadius", self.iconCornerRadius, 0.0, 48.0);
    self.iconBorderEnabled = LCATOptBool(d, @"iconBorderEnabled", self.iconBorderEnabled);
    self.iconGlowEnabled = LCATOptBool(d, @"iconGlowEnabled", self.iconGlowEnabled);
    self.cardOpacity = LCATOptFloat(d, @"cardOpacity", self.cardOpacity, 0.12, 1.0);
    self.showAppNames = LCATOptBool(d, @"showAppNames", self.showAppNames);
    self.fontSize = LCATOptFloat(d, @"fontSize", self.fontSize, 10.0, 20.0);
    self.showJITBadge = LCATOptBool(d, @"showJITBadge", self.showJITBadge);
    self.autoSwitchThemePerGame = LCATOptBool(d, @"autoSwitchThemePerGame", self.autoSwitchThemePerGame);
    self.autoLandscapeConsoleMode = LCATOptBool(d, @"autoLandscapeConsoleMode", self.autoLandscapeConsoleMode);

    self.fontStyleKey = LCATOptStr(d, @"fontStyleKey", self.fontStyleKey);
    self.customFontPath = LCATOptStr(d, @"customFontPath", nil);

    self.liquidGlassEnabled = LCATOptBool(d, @"liquidGlassEnabled", self.liquidGlassEnabled);
    self.preferNativeLiquidGlass = LCATOptBool(d, @"preferNativeLiquidGlass", self.preferNativeLiquidGlass);
    self.glassIntensity = LCATOptFloat(d, @"glassIntensity", self.glassIntensity, 0.1, 1.0);
    self.navBarStyle = (LCATNavBarStyle)LCATOptInt(d, @"navBarStyle", self.navBarStyle, 0, 3);
    self.buttonStyle = (LCATButtonStyle)LCATOptInt(d, @"buttonStyle", self.buttonStyle, 0, 3);
    self.popupStyle = (LCATPopupStyle)LCATOptInt(d, @"popupStyle", self.popupStyle, 0, 3);
    self.applyGlobalBarTheming = LCATOptBool(d, @"applyGlobalBarTheming", self.applyGlobalBarTheming);
    self.beautifyOtherPages = LCATOptBool(d, @"beautifyOtherPages", self.beautifyOtherPages);

    self.portraitBackgroundPath = LCATOptStr(d, @"portraitBackgroundPath", nil);
    self.landscapeBackgroundPath = LCATOptStr(d, @"landscapeBackgroundPath", nil);
    self.backgroundBlur = LCATOptFloat(d, @"backgroundBlur", self.backgroundBlur, 0.0, 1.0);
    self.backgroundBrightness = LCATOptFloat(d, @"backgroundBrightness", self.backgroundBrightness, -0.5, 0.5);
    self.backgroundOpacity = LCATOptFloat(d, @"backgroundOpacity", self.backgroundOpacity, 0.0, 1.0);
    self.backgroundScale = LCATOptFloat(d, @"backgroundScale", self.backgroundScale, 1.0, 2.5);
    self.backgroundOffsetX = LCATOptFloat(d, @"backgroundOffsetX", self.backgroundOffsetX, -0.5, 0.5);
    self.backgroundOffsetY = LCATOptFloat(d, @"backgroundOffsetY", self.backgroundOffsetY, -0.5, 0.5);
    self.backgroundCropMode = (LCATCropMode)LCATOptInt(d, @"backgroundCropMode", self.backgroundCropMode, 0, 2);
    self.parallaxEnabled = LCATOptBool(d, @"parallaxEnabled", self.parallaxEnabled);

    self.particlesEnabled = LCATOptBool(d, @"particlesEnabled", self.particlesEnabled);
    self.particleType = (LCATParticleType)LCATOptInt(d, @"particleType", self.particleType, 0, 9);
    self.particleDensity = LCATOptInt(d, @"particleDensity", self.particleDensity, 4, 80);
    self.particleSpeed = LCATOptFloat(d, @"particleSpeed", self.particleSpeed, 0.3, 2.0);

    self.animationsEnabled = LCATOptBool(d, @"animationsEnabled", self.animationsEnabled);
    self.animationSpeed = LCATOptFloat(d, @"animationSpeed", self.animationSpeed, 0.5, 2.0);
    self.animCardScaleEnabled = LCATOptBool(d, @"animCardScaleEnabled", self.animCardScaleEnabled);
    self.animIconBounceEnabled = LCATOptBool(d, @"animIconBounceEnabled", self.animIconBounceEnabled);
    self.animBgCrossfadeEnabled = LCATOptBool(d, @"animBgCrossfadeEnabled", self.animBgCrossfadeEnabled);
    self.animLaunchFlashEnabled = LCATOptBool(d, @"animLaunchFlashEnabled", self.animLaunchFlashEnabled);
    self.animMenuGlassEnabled = LCATOptBool(d, @"animMenuGlassEnabled", self.animMenuGlassEnabled);
    self.animButtonGlowEnabled = LCATOptBool(d, @"animButtonGlowEnabled", self.animButtonGlowEnabled);
    self.hapticStrength = LCATOptFloat(d, @"hapticStrength", self.hapticStrength, 0.0, 1.0);

    self.mascotEnabled = LCATOptBool(d, @"mascotEnabled", self.mascotEnabled);
    self.mascotImagePath = LCATOptStr(d, @"mascotImagePath", nil);
    self.mascotLive2DHTMLPath = LCATOptStr(d, @"mascotLive2DHTMLPath", nil);
    self.mascotPosX = LCATOptFloat(d, @"mascotPosX", self.mascotPosX, 0.0, 1.0);
    self.mascotPosY = LCATOptFloat(d, @"mascotPosY", self.mascotPosY, 0.0, 1.0);
    self.mascotScale = LCATOptFloat(d, @"mascotScale", self.mascotScale, 0.35, 1.8);
    self.mascotOpacity = LCATOptFloat(d, @"mascotOpacity", self.mascotOpacity, 0.1, 1.0);
    self.mascotAboveApps = LCATOptBool(d, @"mascotAboveApps", self.mascotAboveApps);
    self.mascotBreathingEnabled = LCATOptBool(d, @"mascotBreathingEnabled", self.mascotBreathingEnabled);
    if ([d[@"mascotVoiceFiles"] isKindOfClass:NSArray.class]) self.mascotVoiceFiles = d[@"mascotVoiceFiles"];
    if ([d[@"mascotDialogues"] isKindOfClass:NSArray.class] && [d[@"mascotDialogues"] count] > 0) self.mascotDialogues = d[@"mascotDialogues"];
    if ([d[@"mascotTimeGreetings"] isKindOfClass:NSDictionary.class] && [d[@"mascotTimeGreetings"] count] > 0) self.mascotTimeGreetings = d[@"mascotTimeGreetings"];

    self.bgmEnabled = LCATOptBool(d, @"bgmEnabled", self.bgmEnabled);
    self.bgmVolume = LCATOptFloat(d, @"bgmVolume", self.bgmVolume, 0.0, 1.0);
    self.bgmShuffle = LCATOptBool(d, @"bgmShuffle", self.bgmShuffle);
    self.bgmSingleLoop = LCATOptBool(d, @"bgmSingleLoop", self.bgmSingleLoop);
    self.bgmFadeEnabled = LCATOptBool(d, @"bgmFadeEnabled", self.bgmFadeEnabled);
    if ([d[@"bgmTrackFiles"] isKindOfClass:NSArray.class]) self.bgmTrackFiles = d[@"bgmTrackFiles"];

    self.lowPowerMode = LCATOptBool(d, @"lowPowerMode", self.lowPowerMode);
    self.ultraMinimalMode = LCATOptBool(d, @"ultraMinimalMode", self.ultraMinimalMode);
    self.ranaDecorationsEnabled = LCATOptBool(d, @"ranaDecorationsEnabled", self.ranaDecorationsEnabled);
    if ([d[@"appSortOrder"] isKindOfClass:NSArray.class]) self.appSortOrder = d[@"appSortOrder"];

    self.sortMode = (LCATSortMode)LCATOptInt(d, @"sortMode", self.sortMode, 0, 3);
    if ([d[@"customCategories"] isKindOfClass:NSArray.class]) self.customCategories = d[@"customCategories"];
    self.selectedCategoryKey = LCATOptStr(d, @"selectedCategoryKey", @"__all__");
    self.showCategoryBar = LCATOptBool(d, @"showCategoryBar", self.showCategoryBar);
    NSInteger cfgRev = LCATOptInt(d, @"configRevision", 1, 1, 100);
    self.showStatusPill = (cfgRev >= 2) ? LCATOptBool(d, @"showStatusPill", NO) : NO;
    self.autoGameAccentColor = LCATOptBool(d, @"autoGameAccentColor", self.autoGameAccentColor);
    self.openDetailOnTap = LCATOptBool(d, @"openDetailOnTap", self.openDetailOnTap);
    self.gameControllerEnabled = LCATOptBool(d, @"gameControllerEnabled", self.gameControllerEnabled);
    self.showMiniBGMController = LCATOptBool(d, @"showMiniBGMController", self.showMiniBGMController);

    // One-time migration from v1/v2 heavy-FX defaults to cool minimalist defaults
    if (cfgRev < 3) {
        if (self.layoutMode == LCATLayoutModeAnimeCard) {
            self.layoutMode = LCATLayoutModeDesktopGrid;
        }
        self.iconBorderEnabled = NO;
        self.iconGlowEnabled = NO;
        self.autoGameAccentColor = NO;
        self.autoSwitchThemePerGame = NO;
        self.liquidGlassEnabled = NO;
        self.preferNativeLiquidGlass = NO;
        self.glassIntensity = 0.35;
        self.navBarStyle = LCATNavBarStyleFloatingPill;
        self.buttonStyle = LCATButtonStyleMinimal;
        self.popupStyle = LCATPopupStyleCleanLight;
        self.backgroundBlur = 0.0;
        self.backgroundOpacity = MIN(self.backgroundOpacity, 0.88);
        self.parallaxEnabled = NO;
        self.particlesEnabled = NO;
        self.particleType = LCATParticleTypeNone;
        self.animCardScaleEnabled = NO;
        self.animIconBounceEnabled = NO;
        self.animBgCrossfadeEnabled = NO;
        self.animLaunchFlashEnabled = NO;
        self.animMenuGlassEnabled = NO;
        self.animButtonGlowEnabled = NO;
        self.mascotEnabled = NO;
        self.mascotBreathingEnabled = NO;
        self.ranaDecorationsEnabled = NO;
        self.showMiniBGMController = NO;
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
    if (self.customPrimaryColorHex.length) d[@"customPrimaryColorHex"] = self.customPrimaryColorHex;
    if (self.customTextColorHex.length) d[@"customTextColorHex"] = self.customTextColorHex;
    if (self.customCardBorderColorHex.length) d[@"customCardBorderColorHex"] = self.customCardBorderColorHex;

    d[@"layoutMode"] = @(self.layoutMode);
    d[@"columnsPerRow"] = @(self.columnsPerRow);
    d[@"iconSize"] = @(self.iconSize);
    d[@"itemSpacing"] = @(self.itemSpacing);
    d[@"iconCornerRadius"] = @(self.iconCornerRadius);
    d[@"iconBorderEnabled"] = @(self.iconBorderEnabled);
    d[@"iconGlowEnabled"] = @(self.iconGlowEnabled);
    d[@"cardOpacity"] = @(self.cardOpacity);
    d[@"showAppNames"] = @(self.showAppNames);
    d[@"fontSize"] = @(self.fontSize);
    d[@"showJITBadge"] = @(self.showJITBadge);
    d[@"autoSwitchThemePerGame"] = @(self.autoSwitchThemePerGame);
    d[@"autoLandscapeConsoleMode"] = @(self.autoLandscapeConsoleMode);

    d[@"fontStyleKey"] = self.fontStyleKey ?: @"rounded";
    if (self.customFontPath.length) d[@"customFontPath"] = self.customFontPath;

    d[@"liquidGlassEnabled"] = @(self.liquidGlassEnabled);
    d[@"preferNativeLiquidGlass"] = @(self.preferNativeLiquidGlass);
    d[@"glassIntensity"] = @(self.glassIntensity);
    d[@"navBarStyle"] = @(self.navBarStyle);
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

    d[@"particlesEnabled"] = @(self.particlesEnabled);
    d[@"particleType"] = @(self.particleType);
    d[@"particleDensity"] = @(self.particleDensity);
    d[@"particleSpeed"] = @(self.particleSpeed);

    d[@"animationsEnabled"] = @(self.animationsEnabled);
    d[@"animationSpeed"] = @(self.animationSpeed);
    d[@"animCardScaleEnabled"] = @(self.animCardScaleEnabled);
    d[@"animIconBounceEnabled"] = @(self.animIconBounceEnabled);
    d[@"animBgCrossfadeEnabled"] = @(self.animBgCrossfadeEnabled);
    d[@"animLaunchFlashEnabled"] = @(self.animLaunchFlashEnabled);
    d[@"animMenuGlassEnabled"] = @(self.animMenuGlassEnabled);
    d[@"animButtonGlowEnabled"] = @(self.animButtonGlowEnabled);
    d[@"hapticStrength"] = @(self.hapticStrength);

    d[@"mascotEnabled"] = @(self.mascotEnabled);
    if (self.mascotImagePath.length) d[@"mascotImagePath"] = self.mascotImagePath;
    if (self.mascotLive2DHTMLPath.length) d[@"mascotLive2DHTMLPath"] = self.mascotLive2DHTMLPath;
    d[@"mascotPosX"] = @(self.mascotPosX);
    d[@"mascotPosY"] = @(self.mascotPosY);
    d[@"mascotScale"] = @(self.mascotScale);
    d[@"mascotOpacity"] = @(self.mascotOpacity);
    d[@"mascotAboveApps"] = @(self.mascotAboveApps);
    d[@"mascotBreathingEnabled"] = @(self.mascotBreathingEnabled);
    d[@"mascotVoiceFiles"] = self.mascotVoiceFiles ?: @[];
    d[@"mascotDialogues"] = self.mascotDialogues ?: @[];
    d[@"mascotTimeGreetings"] = self.mascotTimeGreetings ?: @{};

    d[@"bgmEnabled"] = @(self.bgmEnabled);
    d[@"bgmVolume"] = @(self.bgmVolume);
    d[@"bgmShuffle"] = @(self.bgmShuffle);
    d[@"bgmSingleLoop"] = @(self.bgmSingleLoop);
    d[@"bgmFadeEnabled"] = @(self.bgmFadeEnabled);
    d[@"bgmTrackFiles"] = self.bgmTrackFiles ?: @[];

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
    d[@"configRevision"] = @3;
    d[@"gameControllerEnabled"] = @(self.gameControllerEnabled);
    d[@"showMiniBGMController"] = @(self.showMiniBGMController);
    return d;
}

- (void)saveAndNotify {
    NSData *data = [NSJSONSerialization dataWithJSONObject:[self serializedDictionary]
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:nil];
    if (data) {
        [data writeToFile:[self settingsFilePath] atomically:YES];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:LCATSettingsDidChangeNotification object:self];
}

- (void)resetToDefaults {
    NSArray<NSString *> *order = self.appSortOrder;
    [self loadDefaultsInMemory];
    self.appSortOrder = order;
    [self saveAndNotify];
    LCATLog(@"Settings reset to defaults");
}

- (void)applyPresetWithId:(NSString *)presetId {
    LCATThemePreset *p = [LCATThemePreset presetForId:presetId];
    self.activePresetId = p.presetId;
    self.customPrimaryColorHex = nil;
    self.customTextColorHex = nil;
    self.customCardBorderColorHex = nil;
    if (self.particlesEnabled) {
        self.particleType = p.defaultParticle;
    }
    [self saveAndNotify];
}

- (LCATThemePreset *)activePreset {
    return [LCATThemePreset presetForId:self.activePresetId];
}

- (UIColor *)resolvedPrimaryColor {
    if (self.customPrimaryColorHex.length) {
        return [LCATSettingsStore colorFromHex:self.customPrimaryColorHex fallback:self.activePreset.primaryColor];
    }
    return self.activePreset.primaryColor;
}

- (UIColor *)resolvedSecondaryColor { return self.activePreset.secondaryColor; }
- (UIColor *)resolvedAccentColor { return self.activePreset.accentColor; }

- (UIColor *)resolvedTextColor {
    if (self.customTextColorHex.length) {
        return [LCATSettingsStore colorFromHex:self.customTextColorHex fallback:self.activePreset.textColor];
    }
    return self.activePreset.textColor;
}

- (UIColor *)resolvedSecondaryTextColor { return self.activePreset.secondaryTextColor; }

- (UIColor *)resolvedCardBorderColor {
    if (self.customCardBorderColorHex.length) {
        return [LCATSettingsStore colorFromHex:self.customCardBorderColorHex fallback:self.activePreset.cardBorderColor];
    }
    return self.activePreset.cardBorderColor;
}

- (BOOL)effectiveAnimationsEnabled {
    if (self.ultraMinimalMode) return NO;
    return self.animationsEnabled;
}

- (BOOL)effectiveParticlesEnabled {
    if (self.ultraMinimalMode || self.lowPowerMode || NSProcessInfo.processInfo.isLowPowerModeEnabled) return NO;
    return self.particlesEnabled && self.particleType != LCATParticleTypeNone;
}

- (CGFloat)effectiveDuration:(CGFloat)baseDuration {
    if (![self effectiveAnimationsEnabled]) return 0.0;
    CGFloat speed = (CGFloat)LCATClamp(self.animationSpeed, 0.5, 2.0);
    return baseDuration / speed;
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

- (void)invalidateGameConfigCache {
    [self.gameConfigCache removeAllObjects];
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
    }
    return @"二次元游戏卡片";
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

+ (NSString *)nameForParticleType:(LCATParticleType)type {
    switch (type) {
        case LCATParticleTypeNone: return @"关闭粒子";
        case LCATParticleTypeRanaMatcha: return @"乐奈·抹茶星光";
        case LCATParticleTypeSakura: return @"樱花花瓣";
        case LCATParticleTypeStarlight: return @"星海微光";
        case LCATParticleTypeMoonMist: return @"月辉流萤";
        case LCATParticleTypeSnowflake: return @"冰璃雪花";
        case LCATParticleTypeSpiderLily: return @"绯夜彼岸花";
        case LCATParticleTypeEmeraldFirefly: return @"翡翠萤火";
        case LCATParticleTypeDawnMotes: return @"晨曦光尘";
        case LCATParticleTypeButterfly: return @"幻蝶翩跹";
    }
    return @"关闭粒子";
}

@end
