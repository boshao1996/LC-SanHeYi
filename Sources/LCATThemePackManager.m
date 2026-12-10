#import "LCATThemePackManager.h"
#import "LCATCommon.h"
#import "LCATZipArchive.h"
#import "LCATThemeModel.h"
#import "LCATGlassAndDecor.h"

@implementation LCATThemePackInspection
@end

static NSString *LCATPackStr(NSDictionary *d, NSString *key, NSString *fallback) {
    id v = d[key];
    return [v isKindOfClass:NSString.class] && [(NSString *)v length] > 0 ? (NSString *)v : fallback;
}

static LCATParticleType LCATParticleFromString(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return LCATParticleTypeNone;
    NSString *s = name.lowercaseString;
    if ([s isEqualToString:@"rana_matcha"]) return LCATParticleTypeRanaMatcha;
    if ([s isEqualToString:@"sakura"]) return LCATParticleTypeSakura;
    if ([s isEqualToString:@"starlight"]) return LCATParticleTypeStarlight;
    if ([s isEqualToString:@"moon_mist"]) return LCATParticleTypeMoonMist;
    if ([s isEqualToString:@"snowflake"]) return LCATParticleTypeSnowflake;
    if ([s isEqualToString:@"spider_lily"]) return LCATParticleTypeSpiderLily;
    if ([s isEqualToString:@"emerald_firefly"]) return LCATParticleTypeEmeraldFirefly;
    if ([s isEqualToString:@"dawn_motes"]) return LCATParticleTypeDawnMotes;
    if ([s isEqualToString:@"butterfly"]) return LCATParticleTypeButterfly;
    return LCATParticleTypeNone;
}

static NSString *LCATStringForParticle(LCATParticleType t) {
    switch (t) {
        case LCATParticleTypeRanaMatcha: return @"rana_matcha";
        case LCATParticleTypeSakura: return @"sakura";
        case LCATParticleTypeStarlight: return @"starlight";
        case LCATParticleTypeMoonMist: return @"moon_mist";
        case LCATParticleTypeSnowflake: return @"snowflake";
        case LCATParticleTypeSpiderLily: return @"spider_lily";
        case LCATParticleTypeEmeraldFirefly: return @"emerald_firefly";
        case LCATParticleTypeDawnMotes: return @"dawn_motes";
        case LCATParticleTypeButterfly: return @"butterfly";
        case LCATParticleTypeNone:
        default: return @"none";
    }
}

@implementation LCATThemePackManager

+ (nullable LCATThemePackInspection *)inspectThemePackAtURL:(NSURL *)fileURL error:(NSError **)error {
    BOOL accessed = [fileURL startAccessingSecurityScopedResource];
    LCATZipLimits *limits = [LCATZipLimits defaultThemePackLimits];
    NSDictionary<NSString *, NSData *> *entries = [LCATZipArchive readEntriesFromZipAtURL:fileURL limits:limits error:error];
    if (accessed) [fileURL stopAccessingSecurityScopedResource];
    if (!entries) return nil;

    NSData *manifestData = entries[@"manifest.json"];
    if (!manifestData) {
        if (error) *error = [NSError errorWithDomain:@"LCATThemePack" code:2001 userInfo:@{NSLocalizedDescriptionKey: @"主题包缺少 manifest.json 配置文件"}];
        return nil;
    }
    id parsed = [NSJSONSerialization JSONObjectWithData:manifestData options:0 error:error];
    if (![parsed isKindOfClass:NSDictionary.class]) {
        if (error && !*error) {
            *error = [NSError errorWithDomain:@"LCATThemePack" code:2002 userInfo:@{NSLocalizedDescriptionKey: @"manifest.json 格式无效"}];
        }
        return nil;
    }
    NSDictionary *manifest = (NSDictionary *)parsed;

    LCATThemePackInspection *info = [LCATThemePackInspection new];
    info.manifest = manifest;
    info.validatedEntries = entries;
    info.packName = LCATPackStr(manifest, @"name", fileURL.lastPathComponent.stringByDeletingPathExtension);
    info.author = LCATPackStr(manifest, @"author", @"未知作者");
    info.version = LCATPackStr(manifest, @"version", @"1.0");
    info.packDescription = LCATPackStr(manifest, @"description", @"无简介");

    NSString *prevFile = LCATPackStr(manifest, @"preview", @"preview.png");
    if (entries[prevFile]) {
        info.previewImage = [UIImage imageWithData:entries[prevFile]];
    }

    NSMutableArray<NSString *> *badges = [NSMutableArray array];
    NSDictionary *bg = [manifest[@"background"] isKindOfClass:NSDictionary.class] ? manifest[@"background"] : nil;
    if (bg[@"portrait"] || bg[@"landscape"]) [badges addObject:@"自定义壁纸"];
    if (manifest[@"font"]) [badges addObject:@"自定义字体"];
    NSDictionary *mascot = [manifest[@"mascot"] isKindOfClass:NSDictionary.class] ? manifest[@"mascot"] : nil;
    if (mascot[@"image"]) [badges addObject:@"看板娘立绘"];
    if ([manifest[@"bgm"] isKindOfClass:NSArray.class] && [manifest[@"bgm"] count] > 0) [badges addObject:@"背景音乐"];
    if ([manifest[@"voices"] isKindOfClass:NSArray.class] && [manifest[@"voices"] count] > 0) [badges addObject:@"角色语音"];
    if ([manifest[@"decor"] isKindOfClass:NSDictionary.class] && [manifest[@"decor"] count] > 0) [badges addObject:@"装饰素材"];
    info.summaryBadges = badges.count ? [badges componentsJoinedByString:@" · "] : @"纯配色主题配置";

    return info;
}

+ (nullable NSString *)writeEntryNamed:(NSString *)entryName
                           fromEntries:(NSDictionary<NSString *, NSData *> *)entries
                          toSubdirName:(NSString *)subdir
                           outFilename:(NSString *)destFilename {
    if (!LCATIsSafeRelativePath(entryName)) return nil;
    NSData *data = entries[entryName];
    if (!data) return nil;
    NSString *safeName = LCATSanitizeFolderKey(destFilename);
    if (!LCATIsSafeRelativePath(safeName)) return nil;
    NSString *destPath = [LCATSubdirectory(subdir) stringByAppendingPathComponent:safeName];
    if ([data writeToFile:destPath atomically:YES]) {
        return safeName;
    }
    return nil;
}

+ (BOOL)applyInspectedThemePack:(LCATThemePackInspection *)inspection error:(NSError **)error {
    if (!inspection || !inspection.manifest || !inspection.validatedEntries) {
        if (error) *error = [NSError errorWithDomain:@"LCATThemePack" code:2003 userInfo:@{NSLocalizedDescriptionKey: @"无效的主题包对象"}];
        return NO;
    }

    NSDictionary *m = inspection.manifest;
    NSDictionary<NSString *, NSData *> *entries = inspection.validatedEntries;
    LCATSettingsStore *store = [LCATSettingsStore shared];
    NSString *packSlug = LCATSanitizeFolderKey(LCATPackStr(m, @"id", @"imported_theme"));

    NSString *presetId = LCATPackStr(m, @"themePresetId", @"");
    if (presetId.length > 0) {
        [store applyPresetWithId:presetId];
    }

    if ([m[@"layoutMode"] respondsToSelector:@selector(integerValue)]) {
        NSInteger lm = [m[@"layoutMode"] integerValue];
        if (lm >= 1 && lm <= 5) store.layoutMode = (LCATLayoutMode)lm;
    }

    NSDictionary *colors = [m[@"colors"] isKindOfClass:NSDictionary.class] ? m[@"colors"] : nil;
    if (colors) {
        if ([colors[@"primary"] isKindOfClass:NSString.class]) store.customPrimaryColorHex = colors[@"primary"];
        if ([colors[@"text"] isKindOfClass:NSString.class]) store.customTextColorHex = colors[@"text"];
        if ([colors[@"cardBorder"] isKindOfClass:NSString.class]) store.customCardBorderColorHex = colors[@"cardBorder"];
    }

    // Backgrounds
    NSDictionary *bg = [m[@"background"] isKindOfClass:NSDictionary.class] ? m[@"background"] : nil;
    if (bg) {
        NSString *pEntry = LCATPackStr(bg, @"portrait", @"");
        if (pEntry.length > 0 && entries[pEntry]) {
            NSString *ext = pEntry.pathExtension.lowercaseString;
            NSString *saved = [self writeEntryNamed:pEntry fromEntries:entries toSubdirName:@"Backgrounds"
                                        outFilename:[NSString stringWithFormat:@"%@_portrait.%@", packSlug, ext]];
            if (saved) store.portraitBackgroundPath = saved;
        }
        NSString *lEntry = LCATPackStr(bg, @"landscape", @"");
        if (lEntry.length > 0 && entries[lEntry]) {
            NSString *ext = lEntry.pathExtension.lowercaseString;
            NSString *saved = [self writeEntryNamed:lEntry fromEntries:entries toSubdirName:@"Backgrounds"
                                        outFilename:[NSString stringWithFormat:@"%@_landscape.%@", packSlug, ext]];
            if (saved) store.landscapeBackgroundPath = saved;
        }
        if ([bg[@"blur"] respondsToSelector:@selector(doubleValue)]) store.backgroundBlur = (CGFloat)LCATClamp([bg[@"blur"] doubleValue], 0, 1);
        if ([bg[@"brightness"] respondsToSelector:@selector(doubleValue)]) store.backgroundBrightness = (CGFloat)LCATClamp([bg[@"brightness"] doubleValue], -0.5, 0.5);
        if ([bg[@"opacity"] respondsToSelector:@selector(doubleValue)]) store.backgroundOpacity = (CGFloat)LCATClamp([bg[@"opacity"] doubleValue], 0, 1);
        if ([bg[@"scale"] respondsToSelector:@selector(doubleValue)]) store.backgroundScale = (CGFloat)LCATClamp([bg[@"scale"] doubleValue], 1.0, 2.5);
        if ([bg[@"offsetX"] respondsToSelector:@selector(doubleValue)]) store.backgroundOffsetX = (CGFloat)LCATClamp([bg[@"offsetX"] doubleValue], -0.5, 0.5);
        if ([bg[@"offsetY"] respondsToSelector:@selector(doubleValue)]) store.backgroundOffsetY = (CGFloat)LCATClamp([bg[@"offsetY"] doubleValue], -0.5, 0.5);
        if ([bg[@"parallax"] respondsToSelector:@selector(boolValue)]) store.parallaxEnabled = [bg[@"parallax"] boolValue];
    }

    // Particles
    NSDictionary *pt = [m[@"particles"] isKindOfClass:NSDictionary.class] ? m[@"particles"] : nil;
    if (pt) {
        if ([pt[@"enabled"] respondsToSelector:@selector(boolValue)]) store.particlesEnabled = [pt[@"enabled"] boolValue];
        if ([pt[@"type"] isKindOfClass:NSString.class]) store.particleType = LCATParticleFromString(pt[@"type"]);
        if ([pt[@"density"] respondsToSelector:@selector(integerValue)]) store.particleDensity = (NSInteger)LCATClamp([pt[@"density"] integerValue], 4, 80);
        if ([pt[@"speed"] respondsToSelector:@selector(doubleValue)]) store.particleSpeed = (CGFloat)LCATClamp([pt[@"speed"] doubleValue], 0.3, 2.0);
    }

    // Glass
    NSDictionary *gl = [m[@"glass"] isKindOfClass:NSDictionary.class] ? m[@"glass"] : nil;
    if (gl) {
        if ([gl[@"enabled"] respondsToSelector:@selector(boolValue)]) store.liquidGlassEnabled = [gl[@"enabled"] boolValue];
        if ([gl[@"preferNativeLiquidGlass"] respondsToSelector:@selector(boolValue)]) store.preferNativeLiquidGlass = [gl[@"preferNativeLiquidGlass"] boolValue];
        if ([gl[@"intensity"] respondsToSelector:@selector(doubleValue)]) store.glassIntensity = (CGFloat)LCATClamp([gl[@"intensity"] doubleValue], 0.1, 1.0);
        if ([gl[@"cardOpacity"] respondsToSelector:@selector(doubleValue)]) store.cardOpacity = (CGFloat)LCATClamp([gl[@"cardOpacity"] doubleValue], 0.12, 1.0);
    }

    // Font
    NSString *fontEntry = LCATPackStr(m, @"font", @"");
    if (fontEntry.length > 0 && entries[fontEntry]) {
        NSString *ext = fontEntry.pathExtension.lowercaseString;
        if ([ext isEqualToString:@"ttf"] || [ext isEqualToString:@"otf"]) {
            NSString *saved = [self writeEntryNamed:fontEntry fromEntries:entries toSubdirName:@"Fonts"
                                        outFilename:[NSString stringWithFormat:@"%@_font.%@", packSlug, ext]];
            if (saved && [[LCATFontManager shared] registerCustomFontAtRelativePath:saved]) {
                store.customFontPath = saved;
                store.fontStyleKey = @"custom";
            }
        }
    }

    // Mascot
    NSDictionary *mascot = [m[@"mascot"] isKindOfClass:NSDictionary.class] ? m[@"mascot"] : nil;
    if (mascot) {
        if ([mascot[@"enabled"] respondsToSelector:@selector(boolValue)]) store.mascotEnabled = [mascot[@"enabled"] boolValue];
        NSString *mImg = LCATPackStr(mascot, @"image", @"");
        if (mImg.length > 0 && entries[mImg]) {
            NSString *ext = mImg.pathExtension.lowercaseString;
            NSString *saved = [self writeEntryNamed:mImg fromEntries:entries toSubdirName:@"Mascot"
                                        outFilename:[NSString stringWithFormat:@"%@_mascot.%@", packSlug, ext]];
            if (saved) store.mascotImagePath = saved;
        }
        if ([mascot[@"x"] respondsToSelector:@selector(doubleValue)]) store.mascotPosX = (CGFloat)LCATClamp([mascot[@"x"] doubleValue], 0.1, 0.9);
        if ([mascot[@"y"] respondsToSelector:@selector(doubleValue)]) store.mascotPosY = (CGFloat)LCATClamp([mascot[@"y"] doubleValue], 0.18, 0.88);
        if ([mascot[@"scale"] respondsToSelector:@selector(doubleValue)]) store.mascotScale = (CGFloat)LCATClamp([mascot[@"scale"] doubleValue], 0.35, 1.8);
        if ([mascot[@"opacity"] respondsToSelector:@selector(doubleValue)]) store.mascotOpacity = (CGFloat)LCATClamp([mascot[@"opacity"] doubleValue], 0.1, 1.0);
        if ([mascot[@"aboveApps"] respondsToSelector:@selector(boolValue)]) store.mascotAboveApps = [mascot[@"aboveApps"] boolValue];
        if ([mascot[@"breathing"] respondsToSelector:@selector(boolValue)]) store.mascotBreathingEnabled = [mascot[@"breathing"] boolValue];
        if ([mascot[@"dialogues"] isKindOfClass:NSArray.class] && [mascot[@"dialogues"] count] > 0) {
            store.mascotDialogues = mascot[@"dialogues"];
        }
        if ([mascot[@"timeGreetings"] isKindOfClass:NSDictionary.class] && [mascot[@"timeGreetings"] count] > 0) {
            store.mascotTimeGreetings = mascot[@"timeGreetings"];
        }
    }

    // Voices
    if ([m[@"voices"] isKindOfClass:NSArray.class]) {
        NSMutableArray<NSString *> *savedVoices = [NSMutableArray array];
        NSUInteger idx = 0;
        for (id item in (NSArray *)m[@"voices"]) {
            if (![item isKindOfClass:NSString.class]) continue;
            NSString *entryName = (NSString *)item;
            if (!entries[entryName]) continue;
            NSString *saved = [self writeEntryNamed:entryName fromEntries:entries toSubdirName:@"Mascot/Voices"
                                        outFilename:[NSString stringWithFormat:@"%@_v%lu.%@", packSlug, (unsigned long)idx++, entryName.pathExtension.lowercaseString]];
            if (saved) [savedVoices addObject:saved];
        }
        if (savedVoices.count > 0) store.mascotVoiceFiles = savedVoices;
    }

    // BGM
    if ([m[@"bgm"] isKindOfClass:NSArray.class]) {
        NSMutableArray<NSString *> *savedBgm = [NSMutableArray array];
        NSUInteger idx = 0;
        for (id item in (NSArray *)m[@"bgm"]) {
            if (![item isKindOfClass:NSString.class]) continue;
            NSString *entryName = (NSString *)item;
            if (!entries[entryName]) continue;
            NSString *saved = [self writeEntryNamed:entryName fromEntries:entries toSubdirName:@"BGM"
                                        outFilename:[NSString stringWithFormat:@"%@_bgm%lu.%@", packSlug, (unsigned long)idx++, entryName.pathExtension.lowercaseString]];
            if (saved) [savedBgm addObject:saved];
        }
        if (savedBgm.count > 0) {
            store.bgmTrackFiles = savedBgm;
            store.bgmEnabled = YES;
        }
    }

    // Save decor assets into Decor/
    if ([m[@"decor"] isKindOfClass:NSDictionary.class]) {
        NSDictionary *decor = m[@"decor"];
        for (NSString *k in decor) {
            NSString *entryName = [decor[k] isKindOfClass:NSString.class] ? decor[k] : nil;
            if (entryName && entries[entryName]) {
                [self writeEntryNamed:entryName fromEntries:entries toSubdirName:@"Decor"
                          outFilename:[NSString stringWithFormat:@"%@_%@.%@", packSlug, LCATSanitizeFolderKey(k), entryName.pathExtension.lowercaseString]];
            }
        }
    }

    [store saveAndNotify];
    LCATLog(@"Applied theme pack '%@' (v%@)", inspection.packName, inspection.version);
    return YES;
}

+ (nullable NSURL *)exportCurrentThemePackWithName:(NSString *)packName
                                            author:(NSString *)author
                                      previewImage:(nullable UIImage *)previewImage
                                             error:(NSError **)error {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    NSString *safeName = LCATSanitizeFolderKey(packName.length ? packName : @"MyLCTheme");
    NSMutableDictionary<NSString *, NSData *> *entries = [NSMutableDictionary dictionary];
    NSMutableDictionary *manifest = [NSMutableDictionary dictionary];

    manifest[@"formatVersion"] = @1;
    manifest[@"id"] = safeName.lowercaseString;
    manifest[@"name"] = packName.length ? packName : @"自定义二次元主题";
    manifest[@"author"] = author.length ? author : @"LCAnimeTheme User";
    manifest[@"version"] = LCAT_VERSION;
    manifest[@"description"] = @"由 LCAnimeTheme 导出的主题包";
    manifest[@"themePresetId"] = store.activePresetId ?: @"rana_matcha";
    manifest[@"layoutMode"] = @(store.layoutMode == LCATLayoutModeNativeList ? LCATLayoutModeAnimeCard : store.layoutMode);

    manifest[@"colors"] = @{
        @"primary": [LCATSettingsStore hexFromColor:[store resolvedPrimaryColor]],
        @"text": [LCATSettingsStore hexFromColor:[store resolvedTextColor]],
        @"cardBorder": [LCATSettingsStore hexFromColor:[store resolvedCardBorderColor]]
    };

    NSMutableDictionary *bg = [NSMutableDictionary dictionaryWithDictionary:@{
        @"blur": @(store.backgroundBlur),
        @"brightness": @(store.backgroundBrightness),
        @"opacity": @(store.backgroundOpacity),
        @"scale": @(store.backgroundScale),
        @"offsetX": @(store.backgroundOffsetX),
        @"offsetY": @(store.backgroundOffsetY),
        @"parallax": @(store.parallaxEnabled)
    }];
    if (store.portraitBackgroundPath.length) {
        NSString *full = [LCATSubdirectory(@"Backgrounds") stringByAppendingPathComponent:store.portraitBackgroundPath];
        NSData *d = [NSData dataWithContentsOfFile:full];
        if (d) {
            NSString *rel = [@"portrait_bg." stringByAppendingString:store.portraitBackgroundPath.pathExtension.lowercaseString];
            entries[rel] = d;
            bg[@"portrait"] = rel;
        }
    }
    if (store.landscapeBackgroundPath.length) {
        NSString *full = [LCATSubdirectory(@"Backgrounds") stringByAppendingPathComponent:store.landscapeBackgroundPath];
        NSData *d = [NSData dataWithContentsOfFile:full];
        if (d) {
            NSString *rel = [@"landscape_bg." stringByAppendingString:store.landscapeBackgroundPath.pathExtension.lowercaseString];
            entries[rel] = d;
            bg[@"landscape"] = rel;
        }
    }
    manifest[@"background"] = bg;

    manifest[@"particles"] = @{
        @"enabled": @(store.particlesEnabled),
        @"type": LCATStringForParticle(store.particleType),
        @"density": @(store.particleDensity),
        @"speed": @(store.particleSpeed)
    };
    manifest[@"glass"] = @{
        @"enabled": @(store.liquidGlassEnabled),
        @"preferNativeLiquidGlass": @(store.preferNativeLiquidGlass),
        @"intensity": @(store.glassIntensity),
        @"cardOpacity": @(store.cardOpacity)
    };

    if (store.customFontPath.length) {
        NSString *full = [LCATSubdirectory(@"Fonts") stringByAppendingPathComponent:store.customFontPath];
        NSData *d = [NSData dataWithContentsOfFile:full];
        if (d) {
            NSString *rel = [@"font." stringByAppendingString:store.customFontPath.pathExtension.lowercaseString];
            entries[rel] = d;
            manifest[@"font"] = rel;
        }
    }

    NSMutableDictionary *mascot = [NSMutableDictionary dictionaryWithDictionary:@{
        @"enabled": @(store.mascotEnabled),
        @"x": @(store.mascotPosX),
        @"y": @(store.mascotPosY),
        @"scale": @(store.mascotScale),
        @"opacity": @(store.mascotOpacity),
        @"aboveApps": @(store.mascotAboveApps),
        @"breathing": @(store.mascotBreathingEnabled),
        @"dialogues": store.mascotDialogues ?: @[],
        @"timeGreetings": store.mascotTimeGreetings ?: @{}
    }];
    if (store.mascotImagePath.length) {
        NSString *full = [LCATSubdirectory(@"Mascot") stringByAppendingPathComponent:store.mascotImagePath];
        NSData *d = [NSData dataWithContentsOfFile:full];
        if (d) {
            NSString *rel = [@"mascot." stringByAppendingString:store.mascotImagePath.pathExtension.lowercaseString];
            entries[rel] = d;
            mascot[@"image"] = rel;
        }
    }
    manifest[@"mascot"] = mascot;

    NSMutableArray<NSString *> *voicesOut = [NSMutableArray array];
    NSUInteger vi = 0;
    for (NSString *vf in store.mascotVoiceFiles) {
        NSString *full = [LCATSubdirectory(@"Mascot/Voices") stringByAppendingPathComponent:vf];
        NSData *d = [NSData dataWithContentsOfFile:full];
        if (d) {
            NSString *rel = [NSString stringWithFormat:@"voices/voice_%lu.%@", (unsigned long)vi++, vf.pathExtension.lowercaseString];
            entries[rel] = d;
            [voicesOut addObject:rel];
        }
    }
    if (voicesOut.count > 0) manifest[@"voices"] = voicesOut;

    NSMutableArray<NSString *> *bgmOut = [NSMutableArray array];
    NSUInteger bi = 0;
    for (NSString *bf in store.bgmTrackFiles) {
        NSString *full = [LCATSubdirectory(@"BGM") stringByAppendingPathComponent:bf];
        NSData *d = [NSData dataWithContentsOfFile:full];
        if (d) {
            NSString *rel = [NSString stringWithFormat:@"bgm/track_%lu.%@", (unsigned long)bi++, bf.pathExtension.lowercaseString];
            entries[rel] = d;
            [bgmOut addObject:rel];
        }
    }
    if (bgmOut.count > 0) manifest[@"bgm"] = bgmOut;

    if (previewImage) {
        NSData *png = UIImagePNGRepresentation(previewImage);
        if (png) {
            entries[@"preview.png"] = png;
            manifest[@"preview"] = @"preview.png";
        }
    }

    NSData *manifestJSON = [NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingPrettyPrinted error:error];
    if (!manifestJSON) return nil;
    entries[@"manifest.json"] = manifestJSON;

    NSURL *outURL = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[safeName stringByAppendingString:@".lctheme"]];
    if (![LCATZipArchive createZipAtURL:outURL fromEntries:entries error:error]) {
        return nil;
    }
    LCATLog(@"Exported theme pack to %@", outURL.lastPathComponent);
    return outURL;
}

#pragma mark - Per-Game Customizations Backup & Restore (.lcbackup)

+ (nullable NSURL *)exportGamesCustomizationBackupWithError:(NSError **)error {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *gamesRoot = LCATSubdirectory(@"Games");

    NSMutableDictionary<NSString *, NSData *> *entries = [NSMutableDictionary dictionary];
    NSDirectoryEnumerator<NSString *> *enumerator = [fm enumeratorAtPath:gamesRoot];
    NSUInteger gameDirs = 0;
    for (NSString *subpath in enumerator) {
        NSString *full = [gamesRoot stringByAppendingPathComponent:subpath];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:full isDirectory:&isDir] || isDir) continue;
        NSString *relEntry = [@"Games/" stringByAppendingString:subpath];
        if (!LCATIsSafeRelativePath(relEntry) || !LCATIsAllowedThemePackExtension(subpath.pathExtension)) continue;
        NSData *data = [NSData dataWithContentsOfFile:full];
        if (data) {
            entries[relEntry] = data;
            if ([subpath.lastPathComponent isEqualToString:@"game.json"]) gameDirs++;
        }
    }

    NSDictionary *meta = @{
        @"formatVersion": @1,
        @"type": @"lcanimetheme-games-backup",
        @"appVersion": LCAT_VERSION,
        @"createdAt": @(NSDate.date.timeIntervalSince1970),
        @"gameCount": @(gameDirs),
        @"customCategories": store.customCategories ?: @[],
        @"appSortOrder": store.appSortOrder ?: @[],
        @"sortMode": @(store.sortMode)
    };
    NSData *metaData = [NSJSONSerialization dataWithJSONObject:meta options:NSJSONWritingPrettyPrinted error:error];
    if (!metaData) return nil;
    entries[@"backup_meta.json"] = metaData;

    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"yyyyMMdd_HHmm";
    NSString *fname = [NSString stringWithFormat:@"LCAnimeTheme_Backup_%@.lcbackup", [df stringFromDate:NSDate.date]];
    NSURL *outURL = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:fname];
    if (![LCATZipArchive createZipAtURL:outURL fromEntries:entries error:error]) return nil;
    LCATLog(@"Exported games customization backup (%lu games, %lu files)", (unsigned long)gameDirs, (unsigned long)entries.count);
    return outURL;
}

+ (BOOL)importGamesCustomizationBackupAtURL:(NSURL *)fileURL
                           restoredCountOut:(NSUInteger *)restoredCountOut
                                      error:(NSError **)error {
    BOOL accessed = [fileURL startAccessingSecurityScopedResource];
    LCATZipLimits *limits = [LCATZipLimits defaultThemePackLimits];
    limits.maxEntries = 1000;
    limits.maxTotalUncompressedBytes = 220ULL * 1024ULL * 1024ULL;
    NSDictionary<NSString *, NSData *> *entries = [LCATZipArchive readEntriesFromZipAtURL:fileURL limits:limits error:error];
    if (accessed) [fileURL stopAccessingSecurityScopedResource];
    if (!entries) return NO;

    NSData *metaData = entries[@"backup_meta.json"];
    NSDictionary *meta = metaData ? [NSJSONSerialization JSONObjectWithData:metaData options:0 error:nil] : nil;
    if (![meta isKindOfClass:NSDictionary.class] || ![meta[@"type"] isEqualToString:@"lcanimetheme-games-backup"]) {
        if (error) *error = [NSError errorWithDomain:@"LCATBackup" code:3001 userInfo:@{NSLocalizedDescriptionKey: @"无效的 .lcbackup 备份文件（缺少有效的 backup_meta.json）"}];
        return NO;
    }

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *baseRoot = LCATSupportDirectory();
    NSUInteger restoredGames = 0;
    for (NSString *rel in entries) {
        if (![rel hasPrefix:@"Games/"] || !LCATIsSafeRelativePath(rel) || !LCATIsAllowedThemePackExtension(rel.pathExtension)) continue;
        NSString *dst = [baseRoot stringByAppendingPathComponent:rel];
        [fm createDirectoryAtPath:dst.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        if ([entries[rel] writeToFile:dst atomically:YES]) {
            if ([rel.lastPathComponent isEqualToString:@"game.json"]) restoredGames++;
        }
    }

    LCATSettingsStore *store = [LCATSettingsStore shared];
    if ([meta[@"customCategories"] isKindOfClass:NSArray.class]) store.customCategories = meta[@"customCategories"];
    if ([meta[@"appSortOrder"] isKindOfClass:NSArray.class]) store.appSortOrder = meta[@"appSortOrder"];
    if ([meta[@"sortMode"] respondsToSelector:@selector(integerValue)]) {
        NSInteger sm = [meta[@"sortMode"] integerValue];
        if (sm >= 0 && sm <= 3) store.sortMode = (LCATSortMode)sm;
    }
    [store invalidateGameConfigCache];
    [store saveAndNotify];
    [NSNotificationCenter.defaultCenter postNotificationName:LCATGameConfigsDidChangeNotification object:nil];
    if (restoredCountOut) *restoredCountOut = restoredGames;
    LCATLog(@"Restored games backup (%lu games)", (unsigned long)restoredGames);
    return YES;
}

@end
