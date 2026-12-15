// LCAppUpdater — installed apps, JSON / GitHub sources, and install trigger.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterService.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterLocalization.h"
#import "LCDownloadProgressUI.h"
#import "LCATSpringBoardUI.h"
#import <Security/Security.h>
#import <UIKit/UIKit.h>

@interface LCUpdaterService ()
@property (atomic, strong, nullable, readwrite) LCUpdaterSnapshot *latestSnapshot;

// Declared here because the cache fast path (defined near the top) uses
// helpers that are defined further down the file.
- (NSArray<LCSourceApp *> *)appsFromCachedJSONSourceData:(NSData *)data
                                                     url:(NSURL *)url
                                                  status:(LCSourceStatus *)status;
- (void)prepareStatus:(LCSourceStatus *)status forGitHubRepo:(LCGitHubRepo *)repo;
- (NSArray<LCSourceApp *> *)applyGitHubReleases:(NSArray *)releases
                                           repo:(LCGitHubRepo *)repo
                                      installed:(NSArray<LCInstalledApp *> *)installed
                                         status:(LCSourceStatus *)status;
- (LCUpdaterSnapshot *)buildSnapshotForced:(BOOL)forced;
- (void)prepareStatusForDisplay:(LCSourceStatus *)status;
- (void)prepareSnapshotForDisplay:(LCUpdaterSnapshot *)snapshot;
- (NSArray<LCSourceApp *> *)mergedLibraryForSnapshot:(LCUpdaterSnapshot *)snapshot;
- (BOOL)loadParsedStatus:(LCSourceStatus *)status key:(NSString *)key rawData:(NSData *)rawData;
- (NSURL *)parsedCacheFileURLForKey:(NSString *)key suffix:(NSString *)suffix;
- (void)saveParsedStatus:(LCSourceStatus *)status key:(NSString *)key rawData:(NSData *)rawData;
- (NSDictionary<NSString *, NSString *> *)validatorsForKey:(NSString *)key;
- (void)saveValidatorsFromResponse:(NSHTTPURLResponse *)response key:(NSString *)key;
- (void)runBuildForced:(BOOL)forced;
- (NSArray<LCInstalledApp *> *)scanInstalledApps;
- (LCSourceStatus *)cachedStatusForJSONSource:(NSURL *)url;
- (LCSourceStatus *)cachedStatusForGitHubRepo:(LCGitHubRepo *)repo
                                    installed:(NSArray<LCInstalledApp *> *)installed;
- (NSURL *)cacheFileURLForGitHubRepo:(LCGitHubRepo *)repo;
@end

NSString * const LCUpdaterSnapshotDidRefreshNotification = @"LCUpdaterSnapshotDidRefresh";

static NSString * const kUserAgent = @"LCAppUpdater/1.0 (LiveContainer; iOS)";
static const NSTimeInterval kRequestTimeout = 25.0;
/// 1.5.17: a source whose cache file is younger than this is not re-fetched
/// unless the user explicitly refreshes. The cache file is shared with
/// LiveContainer's own Sources page (same directory, same file name), so a
/// refresh done on either side counts for both.
static const NSTimeInterval kSourceCacheTTL = 15 * 60;
/// Bump whenever source parsing learns a new format. Parsed caches written
/// by an older parser (e.g. a 全能签/LCSign source previewed before that
/// format was supported, which parsed to a correct name and zero apps)
/// must miss and re-parse the raw bytes instead of pinning the empty
/// result for the whole TTL window. Version 1 was implicit (no key).
static const NSInteger kParsedCacheVersion = 2;

/// Latest = first non-prerelease version (versions arrive newest-first).
/// A GitHub pre-release is never promoted to "latest" — same rule as the
/// plugin self-update channel, which only checks stable releases. The
/// pre-release stays in the version history, labelled as such. A source
/// with only pre-releases has no latest (nil), so nothing is pushed.
static LCSourceVersion *LCStableLatestVersion(NSArray<LCSourceVersion *> *versions) {
#if (LC_BATCH_MASK & 16)
    // Highest stable version wins, not the newest-dated entry: sources do
    // not always list versions in version order, and a re-dated older
    // build must not hide a real update.
    LCSourceVersion *best = nil;
    for (LCSourceVersion *version in versions ?: @[]) {
        if (version.prerelease) continue;
        if (!best) { best = version; continue; }
        if (LCVersionsAreComparable(version.version, best.version)) {
            if (LCCompareVersions(version.version, version.buildVersion,
                                  best.version, best.buildVersion) == NSOrderedDescending) {
                best = version;
            }
        } else if (version.releaseDate && best.releaseDate &&
                   [version.releaseDate compare:best.releaseDate] == NSOrderedDescending) {
            best = version;
        }
    }
    return best;
#else
    // Baseline: first non-prerelease entry (versions arrive newest-first).
    for (LCSourceVersion *version in versions ?: @[]) {
        if (!version.prerelease) {
            return version;
        }
    }
    return nil;
#endif
}

// Rearrange the visible entries into their existing stored slots;
// hidden/disabled entries keep their positions.
static NSMutableArray *LCReorderedStored(NSArray *stored, NSArray *ordered,
                                        NSString *(^key)(id)) {
    NSMutableArray *result = [stored mutableCopy];
    NSMutableSet<NSString *> *visible = [NSMutableSet set];
    for (id item in ordered) [visible addObject:key(item) ?: @""];
    NSUInteger next = 0;
    for (NSUInteger i = 0; i < result.count; i++) {
        if ([visible containsObject:key(result[i])] &&
            next < ordered.count) {
            result[i] = ordered[next++];
        }
    }
    return result;
}

@implementation LCUpdaterService {
    NSURLSession *_session;
    NSObject *_persistLock;
    dispatch_queue_t _refreshStateQueue;
    BOOL _refreshing;
    // 1.5.17: a forced refresh requested while a cache-respecting build runs.
    BOOL _refreshingForced;
    BOOL _pendingForced;
    NSMutableArray *_refreshWaiters;
    // Coalesced disk-cache snapshot load (see loadCachedSnapshotWithCompletion).
    BOOL _cachedSnapshotLoading;
    NSMutableArray *_cachedSnapshotWaiters;
}

+ (instancetype)sharedService {
    static LCUpdaterService *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterService alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
        config.timeoutIntervalForRequest = kRequestTimeout;
        config.timeoutIntervalForResource = 60.0;
        config.HTTPAdditionalHeaders = @{@"User-Agent": kUserAgent};
        _session = [NSURLSession sessionWithConfiguration:config];
        _persistLock = [[NSObject alloc] init];
        _refreshStateQueue = dispatch_queue_create("com.lcappupdater.refresh", DISPATCH_QUEUE_SERIAL);
        _refreshWaiters = [NSMutableArray array];
        _cachedSnapshotWaiters = [NSMutableArray array];
    }
    return self;
}

#pragma mark - Icons

static UIImage *LCIconFromInfo(NSString *bundlePath, NSDictionary *info) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSDictionary *icons = LCSafeDictionary(info[@"CFBundleIcons"]);
    NSDictionary *primary = LCSafeDictionary(icons[@"CFBundlePrimaryIcon"]);
    NSArray *files = LCSafeArray(primary[@"CFBundleIconFiles"]);
    for (id file in files) {
        NSString *name = LCSafeString(file);
        if (name.length) {
            [candidates addObject:name];
        }
    }
    NSArray *legacy = LCSafeArray(info[@"CFBundleIconFiles"]);
    for (id file in legacy) {
        NSString *name = LCSafeString(file);
        if (name.length) {
            [candidates addObject:name];
        }
    }
    NSString *iconFile = LCSafeString(info[@"CFBundleIconFile"]);
    if (iconFile.length) {
        [candidates addObject:iconFile];
    }
    [candidates addObjectsFromArray:@[@"AppIcon60x60", @"AppIcon", @"Icon"]];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *suffixes = @[@"@2x.png", @"@3x.png", @".png", @"@2x~iphone.png", @""];
    for (NSString *name in candidates) {
        for (NSString *suffix in suffixes) {
            NSString *fileName = name;
            if (suffix.length && ![name.pathExtension isEqualToString:@"png"]) {
                fileName = [name stringByAppendingString:suffix];
            }
            NSString *path = [bundlePath stringByAppendingPathComponent:fileName];
            if ([fm fileExistsAtPath:path]) {
                UIImage *image = [UIImage imageWithContentsOfFile:path];
                if (image) {
                    return image;
                }
            }
        }
    }
    return nil;
}

static UIImage *LCLoadAppIcon(NSString *bundlePath, NSDictionary *info) {
    BOOL dark = NO;
    if (@available(iOS 13.0, *)) {
        dark = UITraitCollection.currentTraitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    }
    NSString *preferred = [bundlePath stringByAppendingPathComponent:dark ? @"LCAppIconDark.png" : @"LCAppIconLight.png"];
    UIImage *image = [UIImage imageWithContentsOfFile:preferred];
    if (image) {
        return image;
    }
    NSString *other = [bundlePath stringByAppendingPathComponent:dark ? @"LCAppIconLight.png" : @"LCAppIconDark.png"];
    image = [UIImage imageWithContentsOfFile:other];
    if (image) {
        return image;
    }
    return LCIconFromInfo(bundlePath, info);
}

#pragma mark - Installed apps

- (NSArray<LCInstalledApp *> *)scanInstalledApps {
    NSMutableArray<LCInstalledApp *> *list = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSString *home = LCUpdaterHomePath();
    NSMutableArray<NSDictionary *> *roots = [NSMutableArray array];
    [roots addObject:@{@"path": [home stringByAppendingPathComponent:@"Documents/Applications"], @"shared": @NO}];
    NSString *group = LCUpdaterAppGroupPath();
    if (group.length) {
        NSString *shared = [[group stringByAppendingPathComponent:@"LiveContainer"] stringByAppendingPathComponent:@"Applications"];
        [roots addObject:@{@"path": shared, @"shared": @YES}];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSDictionary *rootInfo in roots) {
        NSString *root = LCSafeString(rootInfo[@"path"]);
        BOOL shared = [rootInfo[@"shared"] boolValue];
        NSArray *entries = [fm contentsOfDirectoryAtPath:root error:nil];
        if (![entries isKindOfClass:[NSArray class]]) {
            continue;
        }
        for (NSString *entry in entries) {
            if (![entry isKindOfClass:[NSString class]] || ![entry hasSuffix:@".app"]) {
                continue;
            }
            if ([entry hasPrefix:@"."] || [entry containsString:@"/"]) {
                continue;
            }
            NSString *folder = [root stringByAppendingPathComponent:entry];
            NSString *canonical = folder.stringByStandardizingPath.stringByResolvingSymlinksInPath;
            if ([seen containsObject:canonical]) {
                continue;
            }
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"Info.plist"]];
            NSDictionary *lc = [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"LCAppInfo.plist"]];
            if (!LCSafeDictionary(info)) {
                continue;
            }
            [seen addObject:canonical];
            NSDictionary *lcInfo = LCSafeDictionary(lc) ?: @{};
            NSString *bundle = nil;
            if ([lcInfo[@"doUseLCBundleId"] respondsToSelector:@selector(boolValue)] && [lcInfo[@"doUseLCBundleId"] boolValue]) {
                bundle = LCSafeString(lcInfo[@"LCOrignalBundleIdentifier"]);
            }
            if (bundle.length == 0) {
                bundle = LCSafeString(info[@"CFBundleIdentifier"]);
            }
            if (bundle.length == 0) {
                continue;
            }
            NSString *version = LCSafeString(info[@"CFBundleShortVersionString"]);
            if (version.length == 0) {
                version = LCSafeString(info[@"CFBundleVersion"]);
            }
            if (version.length == 0) {
                version = @"Unknown";
            }
            NSString *name = LCSafeString(info[@"CFBundleDisplayName"]);
            if (name.length == 0) {
                name = LCSafeString(info[@"CFBundleName"]);
            }
            if (name.length == 0) {
                name = entry.stringByDeletingPathExtension;
            }
            LCInstalledApp *app = [[LCInstalledApp alloc] init];
            app.displayName = name;
            app.bundleIdentifier = bundle;
            app.version = version;
            app.buildVersion = LCSafeString(info[@"CFBundleVersion"]);
            app.folderName = entry;
            app.bundlePath = folder;
            app.remark = LCSafeString(lcInfo[@"remark"]);
            app.isShared = shared;
            app.isHidden = [lcInfo[@"isHidden"] respondsToSelector:@selector(boolValue)] ? [lcInfo[@"isHidden"] boolValue] : NO;
            app.isLocked = [lcInfo[@"isLocked"] respondsToSelector:@selector(boolValue)] ? [lcInfo[@"isLocked"] boolValue] : NO;
            app.icon = LCLoadAppIcon(folder, info);
            [list addObject:app];
        }
    }
    [list sortUsingComparator:^NSComparisonResult(LCInstalledApp *a, LCInstalledApp *b) {
        NSComparisonResult r = [a.displayName localizedStandardCompare:b.displayName];
        if (r != NSOrderedSame) {
            return r;
        }
        return [a.folderName compare:b.folderName];
    }];
    return list;
}

/// Roots that hold per-app data containers (UUID-named folders).
- (NSArray<NSString *> *)dataContainerRoots {
    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    NSString *home = LCUpdaterHomePath();
    [roots addObject:[home stringByAppendingPathComponent:@"Documents/Data/Application"]];
    NSString *group = LCUpdaterAppGroupPath();
    if (group.length) {
        [roots addObject:[[group stringByAppendingPathComponent:@"LiveContainer"] stringByAppendingPathComponent:@"Data/Application"]];
    }
    return roots;
}

- (NSArray<NSString *> *)dataContainerPathsForApp:(LCInstalledApp *)app {
    if (!app.bundleIdentifier.length) {
        return @[];
    }
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    // The app's own data UUID, from LCAppInfo.plist in the .app folder.
    NSDictionary *lc = [NSDictionary dictionaryWithContentsOfFile:[app.bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
    NSString *dataUUID = LCSafeString(LCSafeDictionary(lc)[@"LCDataUUID"]);
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *root in [self dataContainerRoots]) {
        NSArray *entries = [fm contentsOfDirectoryAtPath:root error:nil];
        if (![entries isKindOfClass:[NSArray class]]) {
            continue;
        }
        for (NSString *entry in entries) {
            if (![entry isKindOfClass:[NSString class]] || [entry hasPrefix:@"."] || [entry containsString:@"/"]) {
                continue;
            }
            NSString *folder = [root stringByAppendingPathComponent:entry];
            NSString *canonical = folder.stringByStandardizingPath.stringByResolvingSymlinksInPath;
            if ([seen containsObject:canonical]) {
                continue;
            }
            BOOL match = NO;
            if (dataUUID.length && [entry isEqualToString:dataUUID]) {
                match = YES;
            } else {
                NSDictionary *container = [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"LCContainerInfo.plist"]];
                if ([LCSafeString(LCSafeDictionary(container)[@"appIdentifier"]) isEqualToString:app.bundleIdentifier]) {
                    match = YES;
                }
            }
            if (match) {
                [seen addObject:canonical];
                [found addObject:folder];
            }
        }
    }
    return found;
}

- (void)uninstallInstalledApp:(LCInstalledApp *)app deleteData:(BOOL)deleteData completion:(void (^)(BOOL success, NSString *message))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *error = nil;
        if (![fm removeItemAtPath:app.bundlePath error:&error]) {
            NSString *message = error.localizedDescription ?: LCLocalized(@"无法删除应用文件。");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, message); });
            return;
        }
        NSMutableArray<NSString *> *failed = [NSMutableArray array];
        if (deleteData) {
            for (NSString *path in [self dataContainerPathsForApp:app]) {
                NSError *dataError = nil;
                if (![fm removeItemAtPath:path error:&dataError]) {
                    [failed addObject:path.lastPathComponent];
                }
                // Keychain items are labelled with the container folder
                // name in the alias attribute (LiveContainer's own
                // labelling); clear all five classes for this container.
                // kSecAttrAlias is macOS-only, so use the raw "alis" key
                // exactly like LCUtils.removeAppKeychain does.
                NSString *label = path.lastPathComponent;
                if (label.length > 0) {
                    NSArray *classes = @[
                        (__bridge id)kSecClassGenericPassword,
                        (__bridge id)kSecClassInternetPassword,
                        (__bridge id)kSecClassCertificate,
                        (__bridge id)kSecClassKey,
                        (__bridge id)kSecClassIdentity,
                    ];
                    for (id secClass in classes) {
                        NSDictionary *query = @{
                            (__bridge id)kSecClass: secClass,
                            @"alis": label,
                        };
                        (void)SecItemDelete((__bridge CFDictionaryRef)query);
                    }
                }
            }
        }
        // Refresh the snapshot so the list no longer shows the app; LC's
        // own app list still refreshes on next open.
        [self refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            (void)snapshot;
        }];
        NSString *message;
        if (failed.count) {
            message = LCLocalizedFormat(@"应用已卸载，但以下数据目录删除失败：%@。对应容器的钥匙串项已清理。", [failed componentsJoinedByString:@"、"]);
            dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, message); });
            return;
        }
        message = deleteData
            ? LCLocalized(@"应用及数据已卸载，钥匙串项已清理；LiveContainer 的应用列表在下次打开时刷新。")
            : LCLocalized(@"应用已卸载，数据已保留。LiveContainer 的应用列表在下次打开时刷新。");
        dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, message); });
    });
}

#pragma mark - Persistence

- (NSUserDefaults *)defaults {
    return [NSUserDefaults standardUserDefaults];
}

- (NSArray<NSURL *> *)jsonSourceURLs {
    NSArray *stored = LCSafeArray([[self defaults] arrayForKey:LCUpdaterJSONSourceDefaultsKey]);
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in stored ?: @[]) {
        NSString *text = LCSafeString(item);
        NSURL *url = LCSafeURL(text, nil);
        if (!url) {
            continue;
        }
        NSString *key = url.absoluteString;
        if ([seen containsObject:key]) {
            continue;
        }
        [seen addObject:key];
        [urls addObject:url];
    }
    return urls;
}

- (void)persistJSONSourceURLs:(NSArray<NSURL *> *)urls {
    @synchronized (_persistLock) {
        NSMutableArray<NSString *> *strings = [NSMutableArray array];
        for (NSURL *url in urls) {
            if ([url isKindOfClass:[NSURL class]] && url.absoluteString.length) {
                [strings addObject:url.absoluteString];
            }
        }
        [[self defaults] setObject:strings forKey:LCUpdaterJSONSourceDefaultsKey];
        [[self defaults] synchronize];
    }
}

- (NSArray<LCGitHubRepo *> *)gitHubRepos {
    NSArray *stored = LCSafeArray([[self defaults] arrayForKey:LCUpdaterGitHubReposDefaultsKey]);
    NSMutableArray<LCGitHubRepo *> *repos = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in stored ?: @[]) {
        LCGitHubRepo *repo = [LCGitHubRepo fromDictionary:item];
        if (!repo) {
            continue;
        }
        NSString *key = repo.fullName.lowercaseString;
        if ([seen containsObject:key]) {
            continue;
        }
        [seen addObject:key];
        [repos addObject:repo];
    }
    return repos;
}

- (void)persistGitHubRepos:(NSArray<LCGitHubRepo *> *)repos {
    @synchronized (_persistLock) {
        NSMutableArray *list = [NSMutableArray array];
        for (LCGitHubRepo *repo in repos) {
            if ([repo isKindOfClass:[LCGitHubRepo class]]) {
                [list addObject:[repo dictionaryValue]];
            }
        }
        [[self defaults] setObject:list forKey:LCUpdaterGitHubReposDefaultsKey];
        [[self defaults] synchronize];
    }
}

- (void)reorderJSONSourceURLs:(NSArray<NSURL *> *)ordered {
    [self persistJSONSourceURLs:LCReorderedStored(
        [self jsonSourceURLs], ordered,
        ^NSString *(NSURL *url) { return url.absoluteString; })];
}

- (void)reorderGitHubRepos:(NSArray<LCGitHubRepo *> *)ordered {
    [self persistGitHubRepos:LCReorderedStored(
        [self gitHubRepos], ordered,
        ^NSString *(LCGitHubRepo *repo) {
            return repo.fullName.lowercaseString;
        })];
}

#pragma mark - Source enable/disable

- (NSMutableSet<NSString *> *)disabledKeysForDefaultsKey:(NSString *)defaultsKey {
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (id item in LCSafeArray([[self defaults] arrayForKey:defaultsKey]) ?: @[]) {
        NSString *text = LCSafeString(item);
        if (text.length) {
            [keys addObject:text];
        }
    }
    return keys;
}

- (void)setDisabled:(BOOL)disabled key:(NSString *)key defaultsKey:(NSString *)defaultsKey {
    if (!key.length) {
        return;
    }
    @synchronized (_persistLock) {
        NSMutableSet<NSString *> *keys = [self disabledKeysForDefaultsKey:defaultsKey];
        if (disabled) {
            [keys addObject:key];
        } else {
            [keys removeObject:key];
        }
        [[self defaults] setObject:keys.allObjects forKey:defaultsKey];
        [[self defaults] synchronize];
    }
}

- (BOOL)isJSONSourceEnabled:(NSURL *)url {
    if (!url.absoluteString.length) {
        return NO;
    }
    return ![[self disabledKeysForDefaultsKey:LCUpdaterDisabledJSONSourcesDefaultsKey]
        containsObject:url.absoluteString];
}

- (void)setJSONSource:(NSURL *)url enabled:(BOOL)enabled {
    [self setDisabled:!enabled
                  key:url.absoluteString
          defaultsKey:LCUpdaterDisabledJSONSourcesDefaultsKey];
}

- (BOOL)isGitHubRepoEnabled:(LCGitHubRepo *)repo {
    if (!repo.fullName.length) {
        return NO;
    }
    return ![[self disabledKeysForDefaultsKey:LCUpdaterDisabledGitHubReposDefaultsKey]
        containsObject:repo.fullName.lowercaseString];
}

- (void)setGitHubRepo:(LCGitHubRepo *)repo enabled:(BOOL)enabled {
    [self setDisabled:!enabled
                  key:repo.fullName.lowercaseString
          defaultsKey:LCUpdaterDisabledGitHubReposDefaultsKey];
}

- (LCSourceStatus *)cachedDisplayStatusForJSONSourceURL:(NSURL *)url {
    return url ? [self cachedStatusForJSONSource:url] : nil;
}

- (LCSourceStatus *)cachedDisplayStatusForGitHubRepo:(LCGitHubRepo *)repo {
    if (!repo) {
        return nil;
    }
    NSArray<LCInstalledApp *> *installed =
        self.latestSnapshot.installedApps.count ? self.latestSnapshot.installedApps
                                               : [self scanInstalledApps];
    return [self cachedStatusForGitHubRepo:repo installed:installed];
}

+ (BOOL)inputLooksLikeGitHubRepo:(NSString *)input {
    NSString *owner = nil;
    NSString *repo = nil;
    return [LCGitHubRepo parseInput:input owner:&owner repo:&repo];
}

- (NSError *)errorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:@"LCAppUpdater" code:code userInfo:@{NSLocalizedDescriptionKey: message ?: LCLocalized(@"未知错误")}];
}

- (NSError *)addJSONSourceURLString:(NSString *)raw {
    NSString *text = [LCSafeString(raw) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return [self errorWithCode:1 message:LCLocalized(@"请输入源地址。")];
    }
    if ([text hasPrefix:@"/"]) {
        text = [NSURL fileURLWithPath:text].absoluteString;
    }
    NSURL *url = LCSafeURL(text, nil);
    if (!url && ![text containsString:@"://"]) {
        url = LCSafeURL([@"https://" stringByAppendingString:text], nil);
    }
    if (!url) {
        return [self errorWithCode:2 message:LCLocalized(@"不是有效的 URL。")];
    }
    NSArray<NSURL *> *existing = [self jsonSourceURLs];
    for (NSURL *item in existing) {
        if ([item.absoluteString isEqualToString:url.absoluteString]) {
            return [self errorWithCode:3 message:LCLocalized(@"这个 JSON 源已经添加过了。")];
        }
    }
    NSMutableArray<NSURL *> *next = [existing mutableCopy];
    [next addObject:url];
    [self persistJSONSourceURLs:next];
    return nil;
}

- (void)removeJSONSourceURL:(NSURL *)url {
    if (!url) {
        return;
    }
    NSMutableArray<NSURL *> *next = [NSMutableArray array];
    for (NSURL *item in [self jsonSourceURLs]) {
        if (![item.absoluteString isEqualToString:url.absoluteString]) {
            [next addObject:item];
        }
    }
    [self persistJSONSourceURLs:next];
    [self setJSONSource:url enabled:YES];
    NSURL *cache = [self cacheFileURLForJSONSource:url];
    if (cache) {
        [[NSFileManager defaultManager] removeItemAtURL:cache error:nil];
    }
    // The parsed-model cache and HTTP validators are keyed by the same URL;
    // leaving them behind resurrects the old (possibly empty) parse and a
    // 304 revalidation when the source is re-added.
    NSString *parsedKey = [@"json:" stringByAppendingString:url.absoluteString ?: @""];
    for (NSString *suffix in @[@"plist", @"meta"]) {
        NSURL *file = [self parsedCacheFileURLForKey:parsedKey suffix:suffix];
        if (file) {
            [[NSFileManager defaultManager] removeItemAtURL:file error:nil];
        }
    }
}

- (NSError *)addGitHubRepoFromInput:(NSString *)input {
    NSString *owner = nil;
    NSString *repoName = nil;
    if (![LCGitHubRepo parseInput:input owner:&owner repo:&repoName]) {
        return [self errorWithCode:4 message:LCLocalized(@"无法识别为 GitHub 仓库链接，请使用 https://github.com/owner/repo 或 owner/repo。")];
    }
    for (LCGitHubRepo *existing in [self gitHubRepos]) {
        if ([existing.owner.lowercaseString isEqualToString:owner.lowercaseString] &&
            [existing.repo.lowercaseString isEqualToString:repoName.lowercaseString]) {
            return [self errorWithCode:5 message:LCLocalized(@"这个 GitHub 仓库已经添加过了。")];
        }
    }
    LCGitHubRepo *repo = [[LCGitHubRepo alloc] init];
    repo.owner = owner;
    repo.repo = repoName;
    NSMutableArray<LCGitHubRepo *> *next = [[self gitHubRepos] mutableCopy];
    [next addObject:repo];
    [self persistGitHubRepos:next];
    return nil;
}

- (void)removeGitHubRepo:(LCGitHubRepo *)repo {
    if (!repo) {
        return;
    }
    NSMutableArray<LCGitHubRepo *> *next = [NSMutableArray array];
    for (LCGitHubRepo *item in [self gitHubRepos]) {
        if (![item.fullName.lowercaseString isEqualToString:repo.fullName.lowercaseString]) {
            [next addObject:item];
        }
    }
    [self persistGitHubRepos:next];
    [self setGitHubRepo:repo enabled:YES];
    // Drop the repo's raw + parsed caches and validators as well, same as
    // JSON source removal, so re-adding starts clean.
    NSURL *cache = [self cacheFileURLForGitHubRepo:repo];
    if (cache) {
        [[NSFileManager defaultManager] removeItemAtURL:cache error:nil];
    }
    NSString *parsedKey = [@"gh:" stringByAppendingString:repo.fullName.lowercaseString ?: @""];
    for (NSString *suffix in @[@"plist", @"meta"]) {
        NSURL *file = [self parsedCacheFileURLForKey:parsedKey suffix:suffix];
        if (file) {
            [[NSFileManager defaultManager] removeItemAtURL:file error:nil];
        }
    }
}

- (void)saveGitHubRepo:(LCGitHubRepo *)repo {
    if (!repo) {
        return;
    }
    NSMutableArray<LCGitHubRepo *> *next = [[self gitHubRepos] mutableCopy];
    BOOL found = NO;
    for (NSUInteger i = 0; i < next.count; i++) {
        if ([next[i].fullName.lowercaseString isEqualToString:repo.fullName.lowercaseString]) {
            next[i] = repo;
            found = YES;
            break;
        }
    }
    if (!found) {
        [next addObject:repo];
    }
    [self persistGitHubRepos:next];
}

#pragma mark - Manual app bindings (1.5.1)

- (nullable NSDictionary *)appBindingForBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCSafeString(bundleIdentifier).lowercaseString;
    if (key.length == 0) {
        return nil;
    }
    NSDictionary *all = LCSafeDictionary([[self defaults] dictionaryForKey:LCUpdaterAppBindingsDefaultsKey]);
    return LCSafeDictionary(all[key]);
}

- (void)saveAppBinding:(NSDictionary *)binding forBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCSafeString(bundleIdentifier).lowercaseString;
    if (key.length == 0 || ![binding isKindOfClass:[NSDictionary class]]) {
        return;
    }
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    NSDictionary *stored = LCSafeDictionary([[self defaults] dictionaryForKey:LCUpdaterAppBindingsDefaultsKey]);
    if (stored) {
        [all addEntriesFromDictionary:stored];
    }
    all[key] = binding;
    [[self defaults] setObject:all forKey:LCUpdaterAppBindingsDefaultsKey];
}

- (void)removeAppBindingForBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCSafeString(bundleIdentifier).lowercaseString;
    if (key.length == 0) {
        return;
    }
    NSDictionary *stored = LCSafeDictionary([[self defaults] dictionaryForKey:LCUpdaterAppBindingsDefaultsKey]);
    if (!stored[key]) {
        return;
    }
    NSMutableDictionary *all = [stored mutableCopy];
    [all removeObjectForKey:key];
    [[self defaults] setObject:all forKey:LCUpdaterAppBindingsDefaultsKey];
}

- (NSError *)addSourceFromInput:(NSString *)input {
    if ([LCUpdaterService inputLooksLikeGitHubRepo:input]) {
        return [self addGitHubRepoFromInput:input];
    }
    return [self addJSONSourceURLString:input];
}

#pragma mark - Caches

- (NSURL *)jsonCacheDirectory {
    NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    if (!caches) {
        return nil;
    }
    NSURL *dir = [caches URLByAppendingPathComponent:LCUpdaterJSONCacheDirectoryName isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

- (NSURL *)cacheFileURLForJSONSource:(NSURL *)url {
    if (!url.absoluteString.length) {
        return nil;
    }
    NSURL *dir = [self jsonCacheDirectory];
    if (!dir) {
        return nil;
    }
    NSString *name = [NSString stringWithFormat:@"%@.json", LCSHA256Hex(url.absoluteString)];
    return [dir URLByAppendingPathComponent:name];
}

- (NSURL *)gitHubCacheDirectory {
    NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    if (!caches) {
        return nil;
    }
    NSURL *dir = [[caches URLByAppendingPathComponent:@"LCAppUpdater" isDirectory:YES] URLByAppendingPathComponent:@"github" isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

- (NSURL *)cacheFileURLForGitHubRepo:(LCGitHubRepo *)repo {
    NSURL *dir = [self gitHubCacheDirectory];
    if (!dir) {
        return nil;
    }
    NSString *name = [NSString stringWithFormat:@"%@.json", LCSHA256Hex(repo.fullName.lowercaseString)];
    return [dir URLByAppendingPathComponent:name];
}

#pragma mark - Cached snapshot (1.5.17)

/// Modification date of a cache file: the time this source was last
/// successfully fetched by either LiveContainer or this plugin.
- (NSDate *)modificationDateOfFileAtURL:(NSURL *)url {
    if (!url.path.length) {
        return nil;
    }
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
    return LCSafeDate(attributes[NSFileModificationDate]);
}

/// Parses one source's cache file without the network. Returns nil when the
/// file is missing or unusable, so the caller falls back to fetching.
- (LCSourceStatus *)cachedStatusForJSONSource:(NSURL *)url {
    NSURL *cacheURL = [self cacheFileURLForJSONSource:url];
    if (!cacheURL) {
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfURL:cacheURL];
    if (!data.length) {
        return nil;
    }
    LCSourceStatus *status = [[LCSourceStatus alloc] init];
    status.url = url;
    status.isGitHub = NO;
    NSString *parsedKey = [@"json:" stringByAppendingString:url.absoluteString ?: @""];
    if (![self loadParsedStatus:status key:parsedKey rawData:data]) {
        if (![self appsFromCachedJSONSourceData:data url:url status:status]) {
            return nil;
        }
        [self saveParsedStatus:status key:parsedKey rawData:data];
    }
    status.usedCache = NO;
    status.lastRefresh = [self modificationDateOfFileAtURL:cacheURL] ?: [NSDate date];
    return status;
}

- (LCSourceStatus *)cachedStatusForGitHubRepo:(LCGitHubRepo *)repo
                                    installed:(NSArray<LCInstalledApp *> *)installed {
    NSURL *cacheURL = [self cacheFileURLForGitHubRepo:repo];
    if (!cacheURL) {
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfURL:cacheURL];
    if (!data.length) {
        return nil;
    }
    LCSourceStatus *status = [[LCSourceStatus alloc] init];
    [self prepareStatus:status forGitHubRepo:repo];
    NSString *parsedKey = [@"gh:" stringByAppendingString:repo.fullName.lowercaseString ?: @""];
    if ([self loadParsedStatus:status key:parsedKey rawData:data] && status.apps.count) {
        // Bundle-ID suggestion depends on what is installed right now.
        for (LCSourceApp *app in status.apps) {
            if (!app.bundleIdentifier.length) {
                app.bundleIdentifier = repo.bundleIdentifier.length
                    ? repo.bundleIdentifier
                    : [self suggestedBundleIdentifierForRepo:repo installed:installed];
            }
        }
        status.usedCache = NO;
        status.lastRefresh = [self modificationDateOfFileAtURL:cacheURL] ?: [NSDate date];
        return status;
    }
    NSArray *releases = LCSafeArray([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
    if (!releases) {
        return nil;
    }
    if ([self applyGitHubReleases:releases repo:repo installed:installed status:status].count == 0) {
        // The cached payload has no installable .ipa; let the network retry
        // instead of pinning an empty source for the whole TTL window.
        return nil;
    }
    [self saveParsedStatus:status key:parsedKey rawData:data];
    status.usedCache = NO;
    status.lastRefresh = [self modificationDateOfFileAtURL:cacheURL] ?: [NSDate date];
    return status;
}

- (BOOL)cacheIsFresh:(NSURL *)cacheURL {
    NSDate *date = [self modificationDateOfFileAtURL:cacheURL];
    return date && [[NSDate date] timeIntervalSinceDate:date] < kSourceCacheTTL;
}

/// Builds a snapshot purely from the caches already on disk — no network.
/// Used for the first paint after a relaunch and when the persisted
/// snapshot is gone. Returns nil when nothing usable is cached yet.
- (LCUpdaterSnapshot *)snapshotFromDiskCaches {
    NSArray<LCInstalledApp *> *installed = [self scanInstalledApps];
    NSMutableArray<LCSourceStatus *> *jsonStatuses = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *gitHubStatuses = [NSMutableArray array];
    NSDate *latest = nil;
    for (NSURL *url in [self jsonSourceURLs]) {
        if (![self isJSONSourceEnabled:url]) {
            continue;
        }
        LCSourceStatus *status = [self cachedStatusForJSONSource:url];
        if (!status) {
            continue;
        }
        [jsonStatuses addObject:status];
        if (!latest || [status.lastRefresh compare:latest] == NSOrderedDescending) {
            latest = status.lastRefresh;
        }
    }
    for (LCGitHubRepo *repo in [self gitHubRepos]) {
        if (![self isGitHubRepoEnabled:repo]) {
            continue;
        }
        LCSourceStatus *status = [self cachedStatusForGitHubRepo:repo installed:installed];
        if (!status) {
            continue;
        }
        [gitHubStatuses addObject:status];
        if (!latest || [status.lastRefresh compare:latest] == NSOrderedDescending) {
            latest = status.lastRefresh;
        }
    }
    if (jsonStatuses.count == 0 && gitHubStatuses.count == 0) {
        return nil;
    }
    // Stored (user-arranged) order, not name order: drag-reorder in
    // source management persists into the stored lists.
    LCUpdaterSnapshot *snapshot = [[LCUpdaterSnapshot alloc] init];
    snapshot.installedApps = installed;
    snapshot.jsonStatuses = jsonStatuses;
    snapshot.gitHubStatuses = gitHubStatuses;
    snapshot.refreshedAt = latest ?: [NSDate date];
    [self prepareSnapshotForDisplay:snapshot];
    NSArray<LCSourceApp *> *library = [self mergedLibraryForSnapshot:snapshot];
    snapshot.library = library;
    [self fillMatchesForSnapshot:snapshot installed:installed library:library];
    return snapshot;
}

/// Installs the disk-cache snapshot if nothing has been loaded yet. Runs off
/// the main thread; a network refresh that lands first wins.
/// Perf: with a big source (~23k apps) building the disk snapshot means
/// re-parsing the parsed-model cache + sorting + matching, so never redo
/// it when a snapshot already exists, and coalesce concurrent callers
/// (source overlay entry + manager entry used to each trigger a build).
- (void)loadCachedSnapshotWithCompletion:(void (^)(LCUpdaterSnapshot * _Nullable snapshot))completion {
    LCUpdaterSnapshot *existing = self.latestSnapshot;
    if (existing) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(existing); });
        }
        return;
    }
    @synchronized (self) {
        // Re-check under the lock: a build may have landed meanwhile.
        existing = self.latestSnapshot;
        if (!existing && self->_cachedSnapshotLoading) {
            if (completion) {
                [self->_cachedSnapshotWaiters addObject:[completion copy]];
            }
            return;
        }
        if (!existing) {
            self->_cachedSnapshotLoading = YES;
            if (completion) {
                [self->_cachedSnapshotWaiters addObject:[completion copy]];
            }
        }
    }
    if (existing) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(existing); });
        }
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterSnapshot *snapshot = [self snapshotFromDiskCaches];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (snapshot && !self.latestSnapshot) {
                self.latestSnapshot = snapshot;
            }
            LCUpdaterSnapshot *result = self.latestSnapshot ?: snapshot;
            NSArray *waiters;
            @synchronized (self) {
                waiters = [self->_cachedSnapshotWaiters copy];
                [self->_cachedSnapshotWaiters removeAllObjects];
                self->_cachedSnapshotLoading = NO;
            }
            for (void (^block)(LCUpdaterSnapshot *) in waiters) {
                block(result);
            }
        });
    });
}


#pragma mark - Display preparation (sort + search index, once, off main)

/// Sorts one source's apps and builds each app's lowercase search index.
/// Runs on whatever background queue built the snapshot; the source page
/// then only reads `sortedApps` / `searchIndexText`. Reused statuses
/// (TTL hit / previous snapshot) already carry both, so this is a no-op.
- (void)prepareStatusForDisplay:(LCSourceStatus *)status {
    if (!status) {
        return;
    }
#if (LC_BATCH_MASK & 64)
    @synchronized (status) {
#endif
        if (status.sortedApps) {
            return;
        }
        NSArray<LCSourceApp *> *apps = status.apps ?: @[];
        for (LCSourceApp *app in apps) {
            if (!app.searchIndexText) {
                app.searchIndexText = [[@[app.name ?: @"", app.bundleIdentifier ?: @"",
                                          app.sourceName ?: @"", app.gitHubFullName ?: @"",
                                          app.developerName ?: @"", app.subtitle ?: @"",
                                          app.category ?: @""]
                                        componentsJoinedByString:@"\n"] lowercaseString];
            }
        }
        status.sortedApps = [apps sortedArrayUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
            return [a.name localizedStandardCompare:b.name];
        }];
#if (LC_BATCH_MASK & 64)
    }
#endif
}

- (void)prepareSnapshotForDisplay:(LCUpdaterSnapshot *)snapshot {
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        [self prepareStatusForDisplay:status];
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        [self prepareStatusForDisplay:status];
    }
    // Browse order follows the user-arranged stored order.
    snapshot.browseStatuses = [(snapshot.jsonStatuses ?: @[])
        arrayByAddingObjectsFromArray:snapshot.gitHubStatuses ?: @[]];
}

/// Name-sorted union of every source's apps. Each status already carries
/// `sortedApps` (prepareSnapshotForDisplay), so this is a k-way merge
/// (k = source count, usually a handful) instead of a fresh
/// localizedStandardCompare sort over the whole library — with a ~23k-app
/// source that sort was hundreds of thousands of localized comparisons
/// on every snapshot build. Same resulting order as the old full sort.
/// Must be called after prepareSnapshotForDisplay:.
- (NSArray<LCSourceApp *> *)mergedLibraryForSnapshot:(LCUpdaterSnapshot *)snapshot {
    NSMutableArray<NSArray<LCSourceApp *> *> *lists = [NSMutableArray array];
    NSUInteger total = 0;
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        NSArray<LCSourceApp *> *apps = status.sortedApps ?: status.apps ?: @[];
        if (apps.count) { [lists addObject:apps]; total += apps.count; }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        NSArray<LCSourceApp *> *apps = status.sortedApps ?: status.apps ?: @[];
        if (apps.count) { [lists addObject:apps]; total += apps.count; }
    }
    if (lists.count == 0) return @[];
    if (lists.count == 1) return lists.firstObject;
    NSMutableArray<LCSourceApp *> *library = [NSMutableArray arrayWithCapacity:total];
    NSUInteger *heads = calloc(lists.count, sizeof(NSUInteger));
    if (!heads) {
        for (NSArray<LCSourceApp *> *apps in lists) [library addObjectsFromArray:apps];
        return [library sortedArrayUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
            return [a.name localizedStandardCompare:b.name];
        }];
    }
    while (library.count < total) {
        NSInteger best = -1;
        for (NSUInteger i = 0; i < lists.count; i++) {
            if (heads[i] >= lists[i].count) continue;
            if (best < 0 ||
                [lists[i][heads[i]].name localizedStandardCompare:lists[(NSUInteger)best][heads[best]].name] == NSOrderedAscending) {
                best = (NSInteger)i;
            }
        }
        if (best < 0) break;
        [library addObject:lists[(NSUInteger)best][heads[best]++]];
    }
    free(heads);
    return library;
}

#pragma mark - Parsed-model cache + HTTP validators

/// Parsed models live beside (not inside) the raw JSON cache LiveContainer
/// shares: Caches/LCAppUpdater/parsed/<sha>.plist, keyed by source identity
/// and validated against the SHA-256 of the raw cache bytes, so a cache
/// refreshed by LiveContainer itself simply misses and re-parses once.
/// Cold start then skips NSJSONSerialization + model building for the
/// (potentially tens of thousands of) apps in a big source.
- (NSURL *)parsedCacheDirectory {
    NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    if (!caches) {
        return nil;
    }
    NSURL *dir = [[caches URLByAppendingPathComponent:@"LCAppUpdater" isDirectory:YES]
                  URLByAppendingPathComponent:@"parsed" isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

- (NSURL *)parsedCacheFileURLForKey:(NSString *)key suffix:(NSString *)suffix {
    NSURL *dir = [self parsedCacheDirectory];
    if (!dir || !key.length) {
        return nil;
    }
    return [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.%@", LCSHA256Hex(key), suffix]];
}

static NSDictionary *LCParsedDictFromVersion(LCSourceVersion *v) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (v.version) d[@"version"] = v.version;
    if (v.buildVersion) d[@"buildVersion"] = v.buildVersion;
    if (v.releaseDate) d[@"releaseDate"] = v.releaseDate;
    if (v.localizedDescription) d[@"localizedDescription"] = v.localizedDescription;
    if (v.downloadURL.absoluteString) d[@"downloadURL"] = v.downloadURL.absoluteString;
    if (v.size) d[@"size"] = v.size;
    if (v.sourceName) d[@"sourceName"] = v.sourceName;
    if (v.sourceURL.absoluteString) d[@"sourceURL"] = v.sourceURL.absoluteString;
    if (v.assetName) d[@"assetName"] = v.assetName;
    d[@"prerelease"] = @(v.prerelease);
    return d;
}

static LCSourceVersion *LCParsedVersionFromDict(NSDictionary *d) {
    LCSourceVersion *v = [[LCSourceVersion alloc] init];
    v.version = LCSafeString(d[@"version"]);
    v.buildVersion = LCSafeString(d[@"buildVersion"]);
    v.releaseDate = LCSafeDate(d[@"releaseDate"]);
    v.localizedDescription = LCSafeString(d[@"localizedDescription"]);
    v.downloadURL = LCSafeURL(d[@"downloadURL"], nil);
    v.size = LCSafeNumber(d[@"size"]);
    v.sourceName = LCSafeString(d[@"sourceName"]);
    v.sourceURL = LCSafeURL(d[@"sourceURL"], nil);
    v.assetName = LCSafeString(d[@"assetName"]);
    v.prerelease = [d[@"prerelease"] boolValue];
    return v.version.length && v.downloadURL ? v : nil;
}

static NSDictionary *LCParsedDictFromApp(LCSourceApp *app) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    if (app.name) d[@"name"] = app.name;
    if (app.bundleIdentifier) d[@"bundleIdentifier"] = app.bundleIdentifier;
    if (app.developerName) d[@"developerName"] = app.developerName;
    if (app.subtitle) d[@"subtitle"] = app.subtitle;
    if (app.category) d[@"category"] = app.category;
    if (app.tintColorHex) d[@"tintColorHex"] = app.tintColorHex;
    if (app.iconURL.absoluteString) d[@"iconURL"] = app.iconURL.absoluteString;
    if (app.sourceName) d[@"sourceName"] = app.sourceName;
    if (app.sourceURL.absoluteString) d[@"sourceURL"] = app.sourceURL.absoluteString;
    if (app.gitHubFullName) d[@"gitHubFullName"] = app.gitHubFullName;
    d[@"isGitHub"] = @(app.isGitHub);
    NSMutableArray *versions = [NSMutableArray array];
    for (LCSourceVersion *v in app.versions) {
        [versions addObject:LCParsedDictFromVersion(v)];
    }
    d[@"versions"] = versions;
    return d;
}

static LCSourceApp *LCParsedAppFromDict(NSDictionary *d) {
    LCSourceApp *app = [[LCSourceApp alloc] init];
    app.name = LCSafeString(d[@"name"]);
    app.bundleIdentifier = LCSafeString(d[@"bundleIdentifier"]);
    app.developerName = LCSafeString(d[@"developerName"]);
    app.subtitle = LCSafeString(d[@"subtitle"]);
    app.category = LCSafeString(d[@"category"]);
    app.tintColorHex = LCSafeString(d[@"tintColorHex"]);
    app.iconURL = LCSafeURL(d[@"iconURL"], nil);
    app.sourceName = LCSafeString(d[@"sourceName"]);
    app.sourceURL = LCSafeURL(d[@"sourceURL"], nil);
    app.gitHubFullName = LCSafeString(d[@"gitHubFullName"]);
    app.isGitHub = [d[@"isGitHub"] boolValue];
    NSMutableArray<LCSourceVersion *> *versions = [NSMutableArray array];
    for (id item in LCSafeArray(d[@"versions"]) ?: @[]) {
        NSDictionary *vd = LCSafeDictionary(item);
        LCSourceVersion *v = vd ? LCParsedVersionFromDict(vd) : nil;
        if (v) {
            [versions addObject:v];
        }
    }
    if (!app.name.length || versions.count == 0) {
        return nil;
    }
    app.versions = versions;
    app.latestVersion = LCStableLatestVersion(versions);
    return app;
}

- (void)saveParsedStatus:(LCSourceStatus *)status key:(NSString *)key rawData:(NSData *)rawData {
    NSURL *file = [self parsedCacheFileURLForKey:key suffix:@"plist"];
    // Never cache an empty parse: it is indistinguishable from "this parser
    // does not understand the format yet", and caching it pins zero apps
    // until the raw bytes change. A genuinely empty source simply
    // re-parses its (small) raw cache on cold start.
    if (!file || !rawData.length || !status || status.apps.count == 0) {
        return;
    }
    NSMutableArray *apps = [NSMutableArray array];
    for (LCSourceApp *app in status.apps ?: @[]) {
        [apps addObject:LCParsedDictFromApp(app)];
    }
    NSMutableDictionary *root = [@{@"rawHash": LCSHA256HexOfData(rawData),
                                   @"parserVersion": @(kParsedCacheVersion),
                                   @"name": status.name ?: @"",
                                   @"apps": apps} mutableCopy];
    if (status.boundBundleIdentifier) root[@"boundBundleIdentifier"] = status.boundBundleIdentifier;
    if (status.gitHubFullName) root[@"gitHubFullName"] = status.gitHubFullName;
    if (status.iconURL.absoluteString) root[@"iconURL"] = status.iconURL.absoluteString;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:root
                                                                format:NSPropertyListBinaryFormat_v1_0
                                                               options:0
                                                                 error:nil];
    if (data.length) {
        [data writeToURL:file atomically:YES];
    }
}

/// Returns YES and fills `status` when a parsed cache matches the raw
/// cache bytes currently on disk.
- (BOOL)loadParsedStatus:(LCSourceStatus *)status key:(NSString *)key rawData:(NSData *)rawData {
    NSURL *file = [self parsedCacheFileURLForKey:key suffix:@"plist"];
    if (!file || !rawData.length || !status) {
        return NO;
    }
    NSData *data = [NSData dataWithContentsOfURL:file];
    if (!data.length) {
        return NO;
    }
    id plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    NSDictionary *root = LCSafeDictionary(plist);
    if (!root || ![LCSafeString(root[@"rawHash"]) isEqualToString:LCSHA256HexOfData(rawData)] ||
        [root[@"parserVersion"] integerValue] != kParsedCacheVersion) {
        return NO;
    }
    NSMutableArray<LCSourceApp *> *apps = [NSMutableArray array];
    for (id item in LCSafeArray(root[@"apps"]) ?: @[]) {
        NSDictionary *ad = LCSafeDictionary(item);
        LCSourceApp *app = ad ? LCParsedAppFromDict(ad) : nil;
        if (app) {
            [apps addObject:app];
        }
    }
    if (apps.count == 0) {
        // Empty parsed cache (written before the empty-save guard, or by a
        // parser that did not know this format): miss, so the caller
        // re-parses the raw bytes with the current parser.
        return NO;
    }
    NSString *name = LCSafeString(root[@"name"]);
    if (name.length) {
        status.name = name;
    }
    status.boundBundleIdentifier = LCSafeString(root[@"boundBundleIdentifier"]) ?: status.boundBundleIdentifier;
    status.iconURL = LCSafeURL(root[@"iconURL"], nil) ?: status.iconURL;
    status.apps = apps;
    status.appCount = apps.count;
    return YES;
}

/// ETag / Last-Modified remembered per source so a TTL-expired refresh can
/// revalidate with If-None-Match / If-Modified-Since and take the 304
/// instead of re-downloading and re-parsing a multi-MB source.
- (NSDictionary<NSString *, NSString *> *)validatorsForKey:(NSString *)key {
    NSURL *file = [self parsedCacheFileURLForKey:key suffix:@"meta"];
    NSData *data = file ? [NSData dataWithContentsOfURL:file] : nil;
    NSDictionary *dict = data.length
        ? LCSafeDictionary([NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil])
        : nil;
    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    NSString *etag = LCSafeString(dict[@"etag"]);
    NSString *modified = LCSafeString(dict[@"lastModified"]);
    if (etag.length) headers[@"If-None-Match"] = etag;
    if (modified.length) headers[@"If-Modified-Since"] = modified;
    return headers;
}

- (void)saveValidatorsFromResponse:(NSHTTPURLResponse *)response key:(NSString *)key {
    if (!response || !key.length) {
        return;
    }
    NSString *etag = LCSafeString(response.allHeaderFields[@"Etag"]) ?: LCSafeString(response.allHeaderFields[@"ETag"]);
    NSString *modified = LCSafeString(response.allHeaderFields[@"Last-Modified"]);
    if (!etag.length && !modified.length) {
        return;
    }
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    if (etag.length) dict[@"etag"] = etag;
    if (modified.length) dict[@"lastModified"] = modified;
    NSURL *file = [self parsedCacheFileURLForKey:key suffix:@"meta"];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:dict
                                                                format:NSPropertyListBinaryFormat_v1_0
                                                               options:0
                                                                 error:nil];
    if (file && data.length) {
        [data writeToURL:file atomically:YES];
    }
}

#pragma mark - Networking

- (NSData *)sendRequest:(NSURLRequest *)request returningResponse:(NSHTTPURLResponse **)outResponse error:(NSError **)outError {
    __block NSData *data = nil;
    __block NSURLResponse *response = nil;
    __block NSError *error = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        data = d;
        response = r;
        error = e;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kRequestTimeout + 10) * NSEC_PER_SEC)));
    if (outResponse && [response isKindOfClass:[NSHTTPURLResponse class]]) {
        *outResponse = (NSHTTPURLResponse *)response;
    } else if (outResponse) {
        *outResponse = nil;
    }
    if (error && outError) {
        *outError = error;
    }
    return data;
}

- (NSData *)fetchURL:(NSURL *)url headers:(NSDictionary<NSString *, NSString *> *)headers response:(NSHTTPURLResponse **)response error:(NSError **)error {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = kRequestTimeout;
    [request setValue:kUserAgent forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        if (LCSafeString(key).length && LCSafeString(value).length) {
            [request setValue:value forHTTPHeaderField:key];
        }
    }];
    return [self sendRequest:request returningResponse:response error:error];
}

#pragma mark - JSON source parsing

- (NSArray<LCSourceVersion *> *)versionsFromAppResponse:(NSDictionary *)response baseURL:(NSURL *)baseURL sourceName:(NSString *)sourceName sourceURL:(NSURL *)sourceURL {
    NSMutableArray<LCSourceVersion *> *versions = [NSMutableArray array];
    NSArray *raw = LCSafeArray(response[@"versions"]);
    for (id item in raw ?: @[]) {
        NSDictionary *dict = LCSafeDictionary(item);
        if (!dict) {
            continue;
        }
        NSString *version = LCSafeString(dict[@"version"]);
        NSURL *download = LCSafeURL(dict[@"downloadURL"], baseURL);
        if (version.length == 0 || !download) {
            continue;
        }
        LCSourceVersion *entry = [[LCSourceVersion alloc] init];
        entry.version = version;
        entry.buildVersion = LCSafeString(dict[@"buildVersion"]);
        entry.releaseDate = LCSafeDate(dict[@"date"]);
        entry.localizedDescription = LCSafeString(dict[@"localizedDescription"]);
        entry.downloadURL = download;
        entry.size = LCSafeNumber(dict[@"size"]);
        entry.sourceName = sourceName;
        entry.sourceURL = sourceURL;
        [versions addObject:entry];
    }
    if (versions.count == 0) {
        NSString *version = LCSafeString(response[@"version"]);
        NSURL *download = LCSafeURL(response[@"downloadURL"], baseURL);
        if (version.length && download) {
            LCSourceVersion *entry = [[LCSourceVersion alloc] init];
            entry.version = version;
            entry.releaseDate = LCSafeDate(response[@"versionDate"]) ?: LCSafeDate(response[@"date"]);
            NSString *desc = LCSafeString(response[@"versionDescription"]);
            if (desc.length == 0) {
                desc = LCSafeString(response[@"localizedDescription"]);
            }
            entry.localizedDescription = desc;
            entry.downloadURL = download;
            entry.size = LCSafeNumber(response[@"size"]);
            entry.sourceName = sourceName;
            entry.sourceURL = sourceURL;
            [versions addObject:entry];
        }
    }
    [versions sortUsingComparator:^NSComparisonResult(LCSourceVersion *a, LCSourceVersion *b) {
        if (a.releaseDate && b.releaseDate) {
            NSComparisonResult date = [b.releaseDate compare:a.releaseDate];
            if (date != NSOrderedSame) {
                return date;
            }
        }
        return LCCompareVersions(b.version, b.buildVersion, a.version, a.buildVersion);
    }];
    return versions;
}

- (NSArray<LCSourceApp *> *)appsFromSourceJSON:(NSDictionary *)json baseURL:(NSURL *)baseURL status:(LCSourceStatus *)status {
    NSString *name = LCSafeString(json[@"name"]);
    if (name.length == 0) {
        name = baseURL.host.length ? baseURL.host : (baseURL.absoluteString ?: LCLocalized(@"未命名源"));
    }
    status.name = name;
    // AltStore sources use iconURL; 全能签/LCSign uses sourceicon.
    status.iconURL = LCSafeURL(json[@"iconURL"], baseURL)
        ?: LCSafeURL(json[@"sourceicon"], baseURL);
    NSArray *rawApps = LCSafeArray(json[@"apps"]);
    // Aggregated sources run to tens of thousands of entries; size once.
    NSMutableArray<LCSourceApp *> *apps =
        [NSMutableArray arrayWithCapacity:rawApps.count];
    for (id item in rawApps ?: @[]) {
        NSDictionary *dict = LCSafeDictionary(item);
        if (!dict) {
            continue;
        }
        NSString *appName = LCSafeString(dict[@"name"]);
        if (appName.length == 0) {
            continue;
        }
        NSString *bundle = LCSafeString(dict[@"bundleIdentifier"]);
        // 全能签/LCSign sources ship flat entries (version + downloadURL on
        // the app itself) with no bundleIdentifier/developerName/versions.
        // Synthesize a deterministic bundle ID so the entry flows through
        // the existing model, cache and install paths unchanged. Entries
        // that have neither a bundle ID nor a flat version stay skipped,
        // exactly as before.
        BOOL converted = NO;
        if (bundle.length == 0) {
            if (LCSafeString(dict[@"version"]).length == 0 ||
                !LCSafeURL(dict[@"downloadURL"], baseURL)) {
                continue;
            }
            NSString *seed = [NSString stringWithFormat:@"%@\n%@",
                              appName, LCSafeString(dict[@"version"]) ?: @""];
            bundle = [@"com.converted." stringByAppendingString:
                      [LCSHA256Hex(seed) substringToIndex:12]];
            converted = YES;
        }
        NSArray<LCSourceVersion *> *versions = [self versionsFromAppResponse:dict baseURL:baseURL sourceName:name sourceURL:baseURL];
        if (versions.count == 0) {
            continue;
        }
        LCSourceApp *app = [[LCSourceApp alloc] init];
        app.name = appName;
        app.bundleIdentifier = bundle;
        app.developerName = LCSafeString(dict[@"developerName"]) ?: (converted ? name : nil);
        app.subtitle = LCSafeString(dict[@"subtitle"]) ?: LCSafeString(dict[@"localizedDescription"]);
        app.category = LCSafeString(dict[@"type"]);
        app.tintColorHex = LCSafeString(dict[@"tintColor"]);
        app.iconURL = LCSafeURL(dict[@"iconURL"], baseURL);
        app.versions = versions;
        app.latestVersion = LCStableLatestVersion(versions);
        app.sourceName = name;
        app.sourceURL = baseURL;
        app.isGitHub = NO;
        [apps addObject:app];
    }
    status.appCount = apps.count;
    status.apps = apps;
    return apps;
}

- (NSArray<LCSourceApp *> *)loadJSONSource:(NSURL *)url status:(LCSourceStatus *)status forceNetwork:(BOOL)forceNetwork {
#if !(LC_BATCH_MASK & 8)
    // Baseline: validators always sent when a cache exists; a forced
    // refresh never bypasses ETag/304 revalidation.
    forceNetwork = NO;
#endif
    status.url = url;
    status.name = url.host.length ? url.host : (url.absoluteString ?: LCLocalized(@"JSON 源"));
    status.isGitHub = NO;
    status.apps = @[];
    NSURL *cacheURL = [self cacheFileURLForJSONSource:url];
    NSString *parsedKey = [@"json:" stringByAppendingString:url.absoluteString ?: @""];
    BOOL haveCache = cacheURL && [[NSFileManager defaultManager] fileExistsAtPath:cacheURL.path];
    NSHTTPURLResponse *response = nil;
    NSError *error = nil;
    NSData *data = [self fetchURL:url
                          headers:(haveCache && !forceNetwork) ? [self validatorsForKey:parsedKey] : nil
                         response:&response error:&error];
    BOOL fromCache = NO;
    BOOL revalidated = NO;
    BOOL notModified = response && response.statusCode == 304 && haveCache;
    if (notModified) {
        data = [NSData dataWithContentsOfURL:cacheURL];
        fromCache = data.length > 0;
#if (LC_BATCH_MASK & 8)
        revalidated = fromCache;
#endif
        error = nil;
        if (fromCache) {
            // Revalidated: restart the TTL clock without re-downloading.
            [[NSFileManager defaultManager] setAttributes:@{NSFileModificationDate: [NSDate date]}
                                             ofItemAtPath:cacheURL.path error:nil];
        }
    }
    if (response && response.statusCode >= 400) {
        error = [self errorWithCode:response.statusCode message:[NSString stringWithFormat:@"HTTP %ld", (long)response.statusCode]];
        data = nil;
    }
    if (!data.length || error) {
        NSData *cached = cacheURL ? [NSData dataWithContentsOfURL:cacheURL] : nil;
        if (cached.length) {
            data = cached;
            fromCache = YES;
        } else {
            status.errorMessage = error.localizedDescription ?: LCLocalized(@"无法下载软件源。");
            return @[];
        }
    }
    if (fromCache && [self loadParsedStatus:status key:parsedKey rawData:data]) {
        status.usedCache = !revalidated;
        status.lastRefresh = [NSDate date];
        if (error) {
            status.errorMessage = LCLocalizedFormat(@"网络失败，已使用缓存。%@", error.localizedDescription ?: @"");
        }
        return status.apps;
    }
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    NSDictionary *dict = LCSafeDictionary(json);
    if (!dict) {
        if (!fromCache) {
            // Don't clobber a good cache with a malformed download; try cache.
            NSData *cached = cacheURL ? [NSData dataWithContentsOfURL:cacheURL] : nil;
            if (cached.length) {
                json = [NSJSONSerialization JSONObjectWithData:cached options:0 error:nil];
                dict = LCSafeDictionary(json);
                fromCache = YES;
            }
        }
        if (!dict) {
            status.errorMessage = LCLocalized(@"源不是有效的 AltStore JSON。");
            return @[];
        }
    }
    if (!fromCache && cacheURL && data.length) {
        [data writeToURL:cacheURL atomically:YES];
        [self saveValidatorsFromResponse:response key:parsedKey];
    }
    status.usedCache = fromCache && !revalidated;
    status.lastRefresh = [NSDate date];
    if (fromCache && error) {
        status.errorMessage = LCLocalizedFormat(@"网络失败，已使用缓存。%@", error.localizedDescription ?: @"");
    }
    NSArray<LCSourceApp *> *apps = [self appsFromSourceJSON:dict baseURL:url status:status];
    [self saveParsedStatus:status key:parsedKey rawData:data];
    return apps;
}

/// Parses cached source bytes without touching the network (1.5.17).
/// Returns nil when the bytes are not a usable AltStore JSON source. The
/// caller decides `lastRefresh` from the cache file's modification date.
- (NSArray<LCSourceApp *> *)appsFromCachedJSONSourceData:(NSData *)data
                                                     url:(NSURL *)url
                                                  status:(LCSourceStatus *)status {
    if (!data.length) {
        return nil;
    }
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSDictionary *dict = LCSafeDictionary(json);
    if (!dict) {
        return nil;
    }
    status.url = url;
    status.isGitHub = NO;
    if (!status.name.length) {
        status.name = url.host.length ? url.host : (url.absoluteString ?: LCLocalized(@"JSON 源"));
    }
    return [self appsFromSourceJSON:dict baseURL:url status:status];
}

#pragma mark - GitHub

- (void)prepareStatus:(LCSourceStatus *)status forGitHubRepo:(LCGitHubRepo *)repo {
    status.url = repo.pageURL;
    status.name = repo.displayName.length ? repo.displayName : repo.fullName;
    status.isGitHub = YES;
    status.gitHubFullName = repo.fullName;
    status.boundBundleIdentifier = repo.bundleIdentifier;
    status.apps = @[];
}

- (NSArray<LCSourceApp *> *)loadGitHubRepo:(LCGitHubRepo *)repo
                                  installed:(NSArray<LCInstalledApp *> *)installed
                                    status:(LCSourceStatus *)status
                              forceNetwork:(BOOL)forceNetwork {
#if !(LC_BATCH_MASK & 8)
    forceNetwork = NO; // baseline: always send validators (see above)
#endif
    [self prepareStatus:status forGitHubRepo:repo];
    NSURL *api = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/%@/releases?per_page=20",
                                       [repo.owner stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]],
                                       [repo.repo stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]]]];
    NSMutableDictionary *headers = [@{
        @"Accept": @"application/vnd.github+json",
        @"X-GitHub-Api-Version": @"2022-11-28"
    } mutableCopy];
    // Anonymous access: never carry an Authorization header.
    NSURL *cacheURL = [self cacheFileURLForGitHubRepo:repo];
    NSString *parsedKey = [@"gh:" stringByAppendingString:repo.fullName.lowercaseString ?: @""];
    if (!forceNetwork && cacheURL && [[NSFileManager defaultManager] fileExistsAtPath:cacheURL.path]) {
        [headers addEntriesFromDictionary:[self validatorsForKey:parsedKey]];
    }
    NSHTTPURLResponse *response = nil;
    NSError *error = nil;
    NSData *data = api ? [self fetchURL:api headers:headers response:&response error:&error] : nil;
    BOOL fromCache = NO;
    BOOL revalidated = NO;
    if (response && response.statusCode == 304 && cacheURL) {
        data = [NSData dataWithContentsOfURL:cacheURL];
        fromCache = data.length > 0;
#if (LC_BATCH_MASK & 8)
        revalidated = fromCache;
#endif
        error = nil;
        if (fromCache) {
            [[NSFileManager defaultManager] setAttributes:@{NSFileModificationDate: [NSDate date]}
                                             ofItemAtPath:cacheURL.path error:nil];
        }
    }
    if (response.statusCode >= 400) {
        NSString *message = [NSString stringWithFormat:@"GitHub HTTP %ld", (long)response.statusCode];
        if (response.statusCode == 404) {
            message = LCLocalized(@"找不到这个仓库，或 Releases 未公开。");
        } else if (response.statusCode == 401 || response.statusCode == 403) {
            message = LCLocalized(@"GitHub API 频率受限（未登录每小时 60 次），请稍后再试。");
        }
        error = [self errorWithCode:response.statusCode message:message];
        data = nil;
    }
    if (!data.length || error) {
        NSData *cached = cacheURL ? [NSData dataWithContentsOfURL:cacheURL] : nil;
        if (cached.length) {
            data = cached;
            fromCache = YES;
        } else {
            status.errorMessage = error.localizedDescription ?: LCLocalized(@"无法获取 GitHub Releases。");
            return @[];
        }
    }
    if (fromCache && [self loadParsedStatus:status key:parsedKey rawData:data] && status.apps.count) {
        for (LCSourceApp *app in status.apps) {
            if (!app.bundleIdentifier.length) {
                app.bundleIdentifier = repo.bundleIdentifier.length
                    ? repo.bundleIdentifier
                    : [self suggestedBundleIdentifierForRepo:repo installed:installed];
            }
        }
        status.usedCache = !revalidated;
        status.lastRefresh = [NSDate date];
        if (error) {
            status.errorMessage = LCLocalizedFormat(@"网络失败，已使用缓存。%@", error.localizedDescription ?: @"");
        }
        return status.apps;
    }
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSArray *releases = LCSafeArray(json);
    if (!releases) {
        status.errorMessage = LCLocalized(@"无法解析 GitHub Releases。");
        return @[];
    }
    if (!fromCache && cacheURL && data.length) {
        [data writeToURL:cacheURL atomically:YES];
        [self saveValidatorsFromResponse:response key:parsedKey];
    }
    status.usedCache = fromCache && !revalidated;
    status.lastRefresh = [NSDate date];
    if (fromCache && error) {
        status.errorMessage = LCLocalizedFormat(@"网络失败，已使用缓存。%@", error.localizedDescription ?: @"");
    }
    NSArray<LCSourceApp *> *apps = [self applyGitHubReleases:releases repo:repo installed:installed status:status];
    if (apps.count) {
        [self saveParsedStatus:status key:parsedKey rawData:data];
    }
    return apps;
}

/// Turns a raw `releases` array into the single source app for this repo.
/// Shared by the network path and the disk-cache fast path (1.5.17).
- (NSArray<LCSourceApp *> *)applyGitHubReleases:(NSArray *)releases
                                           repo:(LCGitHubRepo *)repo
                                      installed:(NSArray<LCInstalledApp *> *)installed
                                         status:(LCSourceStatus *)status {
    NSMutableArray<LCSourceVersion *> *versions = [NSMutableArray array];
    for (id item in releases) {
        NSDictionary *release = LCSafeDictionary(item);
        if (!release) {
            continue;
        }
        if ([release[@"draft"] respondsToSelector:@selector(boolValue)] && [release[@"draft"] boolValue]) {
            continue;
        }
        BOOL prerelease = [release[@"prerelease"] respondsToSelector:@selector(boolValue)] && [release[@"prerelease"] boolValue];
        NSString *tag = LCSafeString(release[@"tag_name"]);
        if (tag.length == 0) {
            tag = LCSafeString(release[@"name"]);
        }
        if (tag.length == 0) {
            continue;
        }
        NSString *body = LCSafeString(release[@"body"]);
        NSDate *date = LCSafeDate(release[@"published_at"]);
        NSMutableArray<NSDictionary *> *ipas = [NSMutableArray array];
        for (id assetObj in LCSafeArray(release[@"assets"]) ?: @[]) {
            NSDictionary *asset = LCSafeDictionary(assetObj);
            if (!asset) {
                continue;
            }
            NSString *assetName = LCSafeString(asset[@"name"]);
            NSString *lower = assetName.lowercaseString;
            if (![lower hasSuffix:@".ipa"] && ![lower hasSuffix:@".tipa"]) {
                continue;
            }
            NSURL *download = LCSafeURL(asset[@"browser_download_url"], nil);
            if (!download) {
                continue;
            }
            [ipas addObject:@{@"name": assetName, @"url": download, @"size": LCSafeNumber(asset[@"size"]) ?: [NSNull null]}];
        }
        if (ipas.count == 0) {
            continue;
        }
        BOOL multiple = ipas.count > 1;
        for (NSDictionary *ipa in ipas) {
            LCSourceVersion *entry = [[LCSourceVersion alloc] init];
            entry.version = tag;
            entry.releaseDate = date;
            entry.localizedDescription = body;
            entry.downloadURL = ipa[@"url"];
            entry.size = LCSafeNumber(ipa[@"size"]);
            entry.sourceName = status.name;
            entry.sourceURL = repo.pageURL;
            entry.prerelease = prerelease;
            if (multiple) {
                entry.assetName = LCSafeString(ipa[@"name"]);
            }
            [versions addObject:entry];
        }
    }
    if (versions.count == 0) {
        if (!status.errorMessage.length) {
            status.errorMessage = LCLocalized(@"这个仓库的 Releases 里没有 .ipa 文件。");
        }
        status.appCount = 0;
        return @[];
    }
    LCSourceApp *app = [[LCSourceApp alloc] init];
    app.name = repo.displayName.length ? repo.displayName : repo.repo;
    NSString *bound = LCSafeString(repo.bundleIdentifier);
    if (bound.length == 0) {
        bound = [self suggestedBundleIdentifierForRepo:repo installed:installed];
    }
    app.bundleIdentifier = bound;
    app.developerName = repo.owner;
    app.versions = versions;
    app.latestVersion = LCStableLatestVersion(versions);
    app.sourceName = [NSString stringWithFormat:@"GitHub · %@", repo.fullName];
    app.sourceURL = repo.pageURL;
    app.isGitHub = YES;
    app.gitHubFullName = repo.fullName;
    status.appCount = 1;
    status.apps = @[app];
    return status.apps;
}

- (NSString *)normalizedName:(NSString *)name {
    NSString *text = LCSafeString(name).lowercaseString;
    if (text.length == 0) {
        return @"";
    }
    NSCharacterSet *keep = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

- (NSString *)suggestedBundleIdentifierForRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed {
    NSString *target = [self normalizedName:repo.displayName.length ? repo.displayName : repo.repo];
    if (target.length == 0) {
        return nil;
    }
    LCInstalledApp *exact = nil;
    NSMutableArray<LCInstalledApp *> *fuzzy = [NSMutableArray array];
    for (LCInstalledApp *app in installed) {
        NSString *name = [self normalizedName:app.displayName];
        NSString *lastComponent = [[app.bundleIdentifier componentsSeparatedByString:@"."] lastObject];
        NSString *last = [self normalizedName:lastComponent];
        if ([name isEqualToString:target] || [last isEqualToString:target]) {
            if (exact && ![exact.bundleIdentifier.lowercaseString isEqualToString:app.bundleIdentifier.lowercaseString]) {
                // Ambiguous exact matches.
                return nil;
            }
            exact = app;
        } else if ((name.length && ([name containsString:target] || [target containsString:name])) ||
                   (last.length && ([last containsString:target] || [target containsString:last]))) {
            [fuzzy addObject:app];
        }
    }
    if (exact) {
        return exact.bundleIdentifier;
    }
    NSMutableSet *ids = [NSMutableSet set];
    for (LCInstalledApp *app in fuzzy) {
        [ids addObject:app.bundleIdentifier.lowercaseString];
    }
    if (ids.count == 1) {
        return fuzzy.firstObject.bundleIdentifier;
    }
    return nil;
}

#pragma mark - Matching

- (void)refreshAllWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    [self refreshAllForced:YES completion:completion];
}

- (void)refreshAllIfNeededWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    [self refreshAllForced:NO completion:completion];
}

/// Single entry point for both policies. A forced request that arrives while
/// a cache-respecting build is running schedules one more build instead of
/// handing the caller the possibly-cached result.
- (void)refreshAllForced:(BOOL)forced completion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    dispatch_async(_refreshStateQueue, ^{
        if (completion) {
            [self->_refreshWaiters addObject:[completion copy]];
        }
        if (self->_refreshing) {
            if (forced && !self->_refreshingForced) {
                self->_pendingForced = YES;
            }
            return;
        }
        self->_refreshing = YES;
        self->_refreshingForced = forced;
        self->_pendingForced = NO;
        [self runBuildForced:forced];
    });
}

- (void)runBuildForced:(BOOL)forced {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterSnapshot *snapshot = [self buildSnapshotForced:forced];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.latestSnapshot = snapshot;
            dispatch_async(self->_refreshStateQueue, ^{
                self->_refreshing = NO;
                self->_refreshingForced = NO;
                if (self->_pendingForced) {
                    self->_pendingForced = NO;
                    self->_refreshing = YES;
                    self->_refreshingForced = YES;
                    [self runBuildForced:YES];
                    return;
                }
                NSArray *waiters = [self->_refreshWaiters copy];
                [self->_refreshWaiters removeAllObjects];
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (void (^block)(LCUpdaterSnapshot *) in waiters) {
                        block(snapshot);
                    }
                });
            });
        });
    });
}


#pragma mark - Matching (shared by full + single-source refresh)

- (void)fillMatchesForSnapshot:(LCUpdaterSnapshot *)snapshot
                        installed:(NSArray<LCInstalledApp *> *)installed
                          library:(NSArray<LCSourceApp *> *)library {
    NSMutableArray<LCAppUpdateMatch *> *updates = [NSMutableArray array];
    NSMutableArray<LCAppUpdateMatch *> *upToDate = [NSMutableArray array];
    NSMutableArray<LCInstalledApp *> *unmatched = [NSMutableArray array];

    // Index the library once: bundle ID -> apps, plus the two bound-source
    // lookups. The old installed x library double loop was quadratic in
    // source size (tens of thousands of apps x every installed app).
    NSMutableDictionary<NSString *, NSMutableArray<LCSourceApp *> *> *byBundleID = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, LCSourceApp *> *gitHubByFullName = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, LCSourceApp *> *jsonByURLAndName = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<LCSourceApp *> *> *jsonAppsByURL = [NSMutableDictionary dictionary];
    for (LCSourceApp *sourceApp in library) {
        if (sourceApp.bundleIdentifier.length) {
            NSString *key = sourceApp.bundleIdentifier.lowercaseString;
            NSMutableArray *bucket = byBundleID[key];
            if (!bucket) {
                bucket = [NSMutableArray array];
                byBundleID[key] = bucket;
            }
            [bucket addObject:sourceApp];
        }
        if (sourceApp.isGitHub) {
            NSString *key = sourceApp.gitHubFullName.lowercaseString;
            if (key.length && !gitHubByFullName[key]) {
                gitHubByFullName[key] = sourceApp;
            }
        } else if (sourceApp.sourceURL.absoluteString.length) {
            NSString *url = sourceApp.sourceURL.absoluteString;
            NSMutableArray<LCSourceApp *> *bucket = jsonAppsByURL[url];
            if (!bucket) {
                bucket = [NSMutableArray array];
                jsonAppsByURL[url] = bucket;
            }
            [bucket addObject:sourceApp];
            NSString *key = [NSString stringWithFormat:@"%@\n%@", url, sourceApp.name.lowercaseString ?: @""];
            if (!jsonByURLAndName[key]) {
                jsonByURLAndName[key] = sourceApp;
            }
        }
    }

    for (LCInstalledApp *app in installed) {
        NSMutableArray<LCSourceApp *> *matches = [byBundleID[app.bundleIdentifier.lowercaseString ?: @""] mutableCopy]
            ?: [NSMutableArray array];
        // Manual app binding wins over bundle-ID auto-matching: the user
        // explicitly bound this app, so the binding must not be silently
        // ignored just because some source also matches by bundle ID.
        // Only an unresolvable binding (source gone / app not in it)
        // falls back to the auto-match. JSON binds match by the
        // source-internal name (appName), the installed name
        // (installedName; older manual binds stored it in appName), the
        // bundle ID inside that source, or a single-app source.
        BOOL boundDerived = NO;
        {
            LCSourceApp *bound = nil;
            NSDictionary *binding = app.bundleIdentifier.length
                ? [self appBindingForBundleIdentifier:app.bundleIdentifier] : nil;
            if ([LCSafeString(binding[@"kind"]) isEqualToString:@"github"]) {
                bound = gitHubByFullName[LCSafeString(binding[@"repo"]).lowercaseString ?: @""];
            } else if ([LCSafeString(binding[@"kind"]) isEqualToString:@"json"]) {
                NSString *url = LCSafeString(binding[@"url"]);
                if (url.length) {
                    NSArray<LCSourceApp *> *inSource = jsonAppsByURL[url] ?: @[];
                    for (NSString *wanted in @[LCSafeString(binding[@"appName"]) ?: @"",
                                               LCSafeString(binding[@"installedName"]) ?: @"",
                                               app.displayName ?: @""]) {
                        if (!wanted.length || bound) {
                            continue;
                        }
                        bound = jsonByURLAndName[[NSString stringWithFormat:@"%@\n%@", url, wanted.lowercaseString]];
                    }
                    if (!bound) {
                        for (LCSourceApp *candidate in inSource) {
                            if (candidate.bundleIdentifier.length &&
                                [candidate.bundleIdentifier caseInsensitiveCompare:app.bundleIdentifier] == NSOrderedSame) {
                                bound = candidate;
                                break;
                            }
                        }
                    }
                    if (!bound && inSource.count == 1) {
                        bound = inSource.firstObject;
                    }
                }
            }
            if (bound) {
                matches = [NSMutableArray arrayWithObject:bound];
                boundDerived = YES;
            }
        }
        if (matches.count == 0) {
            [unmatched addObject:app];
            continue;
        }
        NSMutableArray<LCSourceVersion *> *allVersions = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        for (LCSourceApp *sourceApp in matches) {
            for (LCSourceVersion *version in sourceApp.versions) {
                NSString *key = [NSString stringWithFormat:@"%@|%@|%@",
                                 version.version ?: @"",
                                 version.buildVersion ?: @"",
                                 version.downloadURL.absoluteString ?: @""];
                if ([seen containsObject:key]) {
                    continue;
                }
                [seen addObject:key];
                [allVersions addObject:version];
            }
        }
        [allVersions sortUsingComparator:^NSComparisonResult(LCSourceVersion *a, LCSourceVersion *b) {
            if (a.releaseDate && b.releaseDate) {
                NSComparisonResult date = [b.releaseDate compare:a.releaseDate];
                if (date != NSOrderedSame) {
                    return date;
                }
            }
            if (LCVersionsAreComparable(a.version, b.version)) {
                return LCCompareVersions(b.version, b.buildVersion, a.version, a.buildVersion);
            }
            return NSOrderedSame;
        }];
        LCSourceApp *primary = matches.firstObject;
        // Latest is picked only from each source's stable latestVersion;
        // a pre-release in the merged history never becomes the update.
        LCSourceVersion *bestLatest = nil;
        for (LCSourceApp *sourceApp in matches) {
            if (!sourceApp.latestVersion || sourceApp.latestVersion.prerelease) {
                continue;
            }
            if (!bestLatest) {
                bestLatest = sourceApp.latestVersion;
                primary = sourceApp;
                continue;
            }
#if (LC_BATCH_MASK & 16)
            // Version first across sources: a newer-dated older build in
            // one source must not override a higher version in another
            // (that made updates appear/disappear between refreshes).
            if (LCVersionsAreComparable(sourceApp.latestVersion.version, bestLatest.version)) {
                if (LCCompareVersions(sourceApp.latestVersion.version, sourceApp.latestVersion.buildVersion,
                                      bestLatest.version, bestLatest.buildVersion) == NSOrderedDescending) {
                    bestLatest = sourceApp.latestVersion;
                    primary = sourceApp;
                }
            } else if (sourceApp.latestVersion.releaseDate && bestLatest.releaseDate &&
                       [sourceApp.latestVersion.releaseDate compare:bestLatest.releaseDate] == NSOrderedDescending) {
                bestLatest = sourceApp.latestVersion;
                primary = sourceApp;
            }
#else
            // Baseline: release date first, version only as tie-break
            // when the dates do not already decide.
            if (sourceApp.latestVersion.releaseDate && bestLatest.releaseDate &&
                [sourceApp.latestVersion.releaseDate compare:bestLatest.releaseDate] == NSOrderedDescending) {
                bestLatest = sourceApp.latestVersion;
                primary = sourceApp;
            } else if (LCVersionsAreComparable(sourceApp.latestVersion.version, bestLatest.version) &&
                       LCCompareVersions(sourceApp.latestVersion.version, sourceApp.latestVersion.buildVersion,
                                         bestLatest.version, bestLatest.buildVersion) == NSOrderedDescending) {
                bestLatest = sourceApp.latestVersion;
                primary = sourceApp;
            }
#endif
        }
        LCSourceApp *display = [[LCSourceApp alloc] init];
        display.name = primary.name;
        display.bundleIdentifier = app.bundleIdentifier;
        display.developerName = primary.developerName;
        display.category = primary.category;
        display.iconURL = primary.iconURL;
        display.versions = allVersions;
        display.latestVersion = bestLatest;
        display.sourceName = primary.sourceName;
        display.sourceURL = primary.sourceURL;
        display.isGitHub = primary.isGitHub;
        display.gitHubFullName = primary.gitHubFullName;

        LCAppUpdateMatch *match = [[LCAppUpdateMatch alloc] init];
        match.installed = app;
        match.sourceApp = display;
        match.allVersions = allVersions;
        match.bound = boundDerived;
        BOOL newer = bestLatest && LCVersionIsOlder(app.version, app.buildVersion, bestLatest.version, bestLatest.buildVersion);
        if (!newer && bestLatest && !LCVersionsAreComparable(app.version, bestLatest.version) &&
            bestLatest.releaseDate && ![bestLatest matchesInstalled:app]) {
            // Incomparable tags: treat a strictly newer release date as an update
            // only when the installed tag/version string is not already this release.
            newer = YES;
        }
        if (bestLatest && [bestLatest matchesInstalled:app]) {
            newer = NO;
        }
        match.hasUpdate = newer;
        if (newer) {
            [updates addObject:match];
        } else {
            [upToDate addObject:match];
        }
    }
    snapshot.updates = updates;
    snapshot.upToDate = upToDate;
    snapshot.unmatchedApps = unmatched;
    snapshot.updateCount = updates.count;
}

- (BOOL)statusIsFresh:(LCSourceStatus *)status {
    if (!status || status.errorMessage.length || !status.lastRefresh) {
        return NO;
    }
    return [[NSDate date] timeIntervalSinceDate:status.lastRefresh] < kSourceCacheTTL;
}

/// Previous statuses keyed by source identity, so an unchanged source can be
/// reused instead of re-fetched.
- (NSDictionary<NSString *, LCSourceStatus *> *)statusMapForSnapshot:(LCUpdaterSnapshot *)snapshot {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        NSString *key = status.url.absoluteString;
        if (key.length) {
            map[key] = status;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        NSString *name = status.gitHubFullName.lowercaseString;
        if (name.length) {
            map[[@"gh:" stringByAppendingString:name]] = status;
        }
    }
    return map;
}

/// `forced` = the user asked for a refresh: every source is re-fetched.
/// Otherwise a source younger than kSourceCacheTTL is taken from the
/// previous snapshot, then from its (shared) cache file, and only then
/// fetched. 1.5.17.
- (LCUpdaterSnapshot *)buildSnapshotForced:(BOOL)forced {
    NSArray<LCInstalledApp *> *installed = [self scanInstalledApps];
    // Disabled sources are excluded wholesale: no fetch, no library
    // entries, no update matches. They stay in the stored lists so the
    // manage-sources page can show and re-enable them.
    NSMutableArray<NSURL *> *enabledJSON = [NSMutableArray array];
    for (NSURL *url in [self jsonSourceURLs]) {
        if ([self isJSONSourceEnabled:url]) {
            [enabledJSON addObject:url];
        }
    }
    NSArray<NSURL *> *jsonURLs = enabledJSON;
    NSMutableArray<LCGitHubRepo *> *enabledRepos = [NSMutableArray array];
    for (LCGitHubRepo *repo in [self gitHubRepos]) {
        if ([self isGitHubRepoEnabled:repo]) {
            [enabledRepos addObject:repo];
        }
    }
    NSArray<LCGitHubRepo *> *repos = enabledRepos;
    NSDictionary<NSString *, LCSourceStatus *> *previous = [self statusMapForSnapshot:self.latestSnapshot];

    // Statuses keyed by source identity. Seeded with the previous snapshot
    // so an intermediate publish (below) still shows every source: the
    // stale ones keep their old data until their own refresh lands, then
    // only that one source is swapped in.
    NSMutableDictionary<NSString *, LCSourceStatus *> *jsonByKey = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, LCSourceStatus *> *gitHubByKey = [NSMutableDictionary dictionary];
    for (NSURL *url in jsonURLs) {
        LCSourceStatus *old = previous[url.absoluteString];
        if (old) jsonByKey[url.absoluteString] = old;
    }
    for (LCGitHubRepo *repo in repos) {
        NSString *key = [@"gh:" stringByAppendingString:repo.fullName.lowercaseString];
        LCSourceStatus *old = previous[key];
        if (old) gitHubByKey[key] = old;
    }

    dispatch_group_t group = dispatch_group_create();
    NSObject *lock = [[NSObject alloc] init];
    __block NSDate *lastPublish = nil;
    __block NSUInteger pendingFetches = 0;

    // Publishes the current keyed state as the latest snapshot and tells
    // open pages. Throttled: assembling a snapshot is O(library), so a
    // burst of finishing sources publishes at most ~3x/sec, and the final
    // snapshot below always publishes. Library stays unsorted here (the
    // source page reads per-source sortedApps); final build sorts it.
    void (^publishIntermediate)(void) = ^{
        NSArray<LCSourceStatus *> *jsonNow;
        NSArray<LCSourceStatus *> *githubNow;
        @synchronized (lock) {
            if (lastPublish && [[NSDate date] timeIntervalSinceDate:lastPublish] < 0.35) {
                return;
            }
            lastPublish = [NSDate date];
            jsonNow = jsonByKey.allValues;
            githubNow = gitHubByKey.allValues;
        }
#if (LC_BATCH_MASK & 32)
        // Never publish an intermediate set at all. A partial set makes
        // updates vanish/reappear (count jumping 0/1/2), and the first
        // complete intermediate lands exactly when the final snapshot
        // assembly starts on the build thread: two assemblies then
        // prepare/fill the same status and app objects concurrently
        // and race the grid rebuild. The final snapshot below always
        // publishes the complete set, so intermediate is redundant.
        (void)jsonNow; (void)githubNow;
        return;
#else
        // Baseline: publish as soon as any source has landed.
        if (jsonNow.count == 0 && githubNow.count == 0) {
            return;
        }
#endif
        NSMutableArray<LCSourceApp *> *libraryNow = [NSMutableArray array];
        for (LCSourceStatus *status in jsonNow) [libraryNow addObjectsFromArray:status.apps ?: @[]];
        for (LCSourceStatus *status in githubNow) [libraryNow addObjectsFromArray:status.apps ?: @[]];
        LCUpdaterSnapshot *intermediate = [[LCUpdaterSnapshot alloc] init];
        intermediate.installedApps = installed;
        intermediate.library = libraryNow;
        intermediate.jsonStatuses = jsonNow;
        intermediate.gitHubStatuses = githubNow;
        intermediate.refreshedAt = self.latestSnapshot.refreshedAt ?: [NSDate date];
        [self prepareSnapshotForDisplay:intermediate];
        [self fillMatchesForSnapshot:intermediate installed:installed library:libraryNow];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.latestSnapshot = intermediate;
            [[NSNotificationCenter defaultCenter]
                postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:intermediate];
        });
    };

    for (NSURL *url in jsonURLs) {
        if (!forced) {
            LCSourceStatus *cached = previous[url.absoluteString];
            if (![self statusIsFresh:cached]) {
                NSURL *cacheURL = [self cacheFileURLForJSONSource:url];
                cached = [self cacheIsFresh:cacheURL] ? [self cachedStatusForJSONSource:url] : nil;
            }
            if (cached && cached.apps.count == 0 && !cached.errorMessage.length) {
                // A fresh-but-empty cached status must not satisfy the TTL:
                // it is how a source previewed before its format was
                // supported stayed at zero apps after being added. Fetch.
                cached = nil;
            }
            if (cached) {
                @synchronized (lock) { jsonByKey[url.absoluteString] = cached; }
                continue;
            }
        }
        pendingFetches++;
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            LCSourceStatus *status = [[LCSourceStatus alloc] init];
            [self loadJSONSource:url status:status forceNetwork:forced];
            @synchronized (lock) { jsonByKey[url.absoluteString] = status; }
            publishIntermediate();
        });
    }
    for (LCGitHubRepo *repo in repos) {
        NSString *key = [@"gh:" stringByAppendingString:repo.fullName.lowercaseString];
        if (!forced) {
            LCSourceStatus *cached = previous[key];
            if (![self statusIsFresh:cached]) {
                NSURL *cacheURL = [self cacheFileURLForGitHubRepo:repo];
                cached = [self cacheIsFresh:cacheURL] ? [self cachedStatusForGitHubRepo:repo installed:installed] : nil;
            }
            if (cached) {
                @synchronized (lock) { gitHubByKey[key] = cached; }
                continue;
            }
        }
        pendingFetches++;
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            LCSourceStatus *status = [[LCSourceStatus alloc] init];
            [self loadGitHubRepo:repo installed:installed status:status forceNetwork:forced];
            @synchronized (lock) { gitHubByKey[key] = status; }
            publishIntermediate();
        });
    }
    (void)pendingFetches;
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);

    // Stored (user-arranged) order: drag-reorder persists there.
    NSMutableArray<LCSourceStatus *> *jsonStatuses = [NSMutableArray array];
    for (NSURL *url in jsonURLs) {
        LCSourceStatus *status = jsonByKey[url.absoluteString];
        if (status) [jsonStatuses addObject:status];
    }
    NSMutableArray<LCSourceStatus *> *gitHubStatuses = [NSMutableArray array];
    for (LCGitHubRepo *repo in repos) {
        NSString *key = [@"gh:" stringByAppendingString:repo.fullName.lowercaseString];
        LCSourceStatus *status = gitHubByKey[key];
        if (status) [gitHubStatuses addObject:status];
    }

    // "Last refreshed" is the newest source actually fetched, not the time
    // this snapshot was assembled: with the TTL most sources are reused.
    NSDate *latest = nil;
    for (LCSourceStatus *status in jsonStatuses) {
        if (status.lastRefresh && (!latest || [status.lastRefresh compare:latest] == NSOrderedDescending)) {
            latest = status.lastRefresh;
        }
    }
    for (LCSourceStatus *status in gitHubStatuses) {
        if (status.lastRefresh && (!latest || [status.lastRefresh compare:latest] == NSOrderedDescending)) {
            latest = status.lastRefresh;
        }
    }
    LCUpdaterSnapshot *snapshot = [[LCUpdaterSnapshot alloc] init];
    snapshot.installedApps = installed;
    snapshot.jsonStatuses = jsonStatuses;
    snapshot.gitHubStatuses = gitHubStatuses;
    snapshot.refreshedAt = latest ?: [NSDate date];
    [self prepareSnapshotForDisplay:snapshot];
    NSArray<LCSourceApp *> *library = [self mergedLibraryForSnapshot:snapshot];
    snapshot.library = library;
    [self fillMatchesForSnapshot:snapshot installed:installed library:library];
    return snapshot;
}

#pragma mark - Single-source refresh / preview

- (BOOL)status:(LCSourceStatus *)a matchesStatus:(LCSourceStatus *)b {
    if (!a || !b) { return NO; }
    if (a.isGitHub || b.isGitHub) {
        return a.isGitHub == b.isGitHub &&
            [a.gitHubFullName caseInsensitiveCompare:b.gitHubFullName ?: @""] == NSOrderedSame;
    }
    return [a.url.absoluteString isEqualToString:b.url.absoluteString ?: @""];
}

- (void)refreshSingleSourceWithStatus:(LCSourceStatus *)status
                           completion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    if (!status) {
        [self refreshAllWithCompletion:completion];
        return;
    }
    BOOL disabled = status.isGitHub
        ? [[self disabledKeysForDefaultsKey:LCUpdaterDisabledGitHubReposDefaultsKey]
              containsObject:status.gitHubFullName.lowercaseString ?: @""]
        : ![self isJSONSourceEnabled:status.url];
    if (disabled) {
        // Disabled since the row was rendered: a full refresh rebuilds
        // the snapshot without it instead of merging it back in.
        [self refreshAllWithCompletion:completion];
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterSnapshot *base = self.latestSnapshot;
        if (!base) {
            // Nothing to merge into yet: a full refresh is the honest fallback.
            [self refreshAllWithCompletion:completion];
            return;
        }
        NSArray<LCInstalledApp *> *installed = base.installedApps.count ? base.installedApps : [self scanInstalledApps];
        LCSourceStatus *fresh = [[LCSourceStatus alloc] init];
        NSArray<LCSourceApp *> *apps = @[];
        if (status.isGitHub) {
            LCGitHubRepo *repo = nil;
            for (LCGitHubRepo *item in [self gitHubRepos]) {
                if ([item.fullName caseInsensitiveCompare:status.gitHubFullName ?: @""] == NSOrderedSame) { repo = item; break; }
            }
            if (!repo) { [self refreshAllWithCompletion:completion]; return; }
            apps = [self loadGitHubRepo:repo installed:installed status:fresh forceNetwork:YES];
        } else if (status.url) {
            apps = [self loadJSONSource:status.url status:fresh forceNetwork:YES];
        } else {
            [self refreshAllWithCompletion:completion];
            return;
        }
        (void)apps;
        // Merge the freshly loaded status into a copy of the latest snapshot.
        NSMutableArray<LCSourceStatus *> *json = [base.jsonStatuses mutableCopy] ?: [NSMutableArray array];
        NSMutableArray<LCSourceStatus *> *github = [base.gitHubStatuses mutableCopy] ?: [NSMutableArray array];
        BOOL replaced = NO;
        for (NSUInteger i = 0; i < json.count; i++) {
            if ([self status:json[i] matchesStatus:status]) { json[i] = fresh; replaced = YES; break; }
        }
        if (!replaced) {
            for (NSUInteger i = 0; i < github.count; i++) {
                if ([self status:github[i] matchesStatus:status]) { github[i] = fresh; replaced = YES; break; }
            }
        }
        if (!replaced) { [self refreshAllWithCompletion:completion]; return; }
        LCUpdaterSnapshot *snapshot = [[LCUpdaterSnapshot alloc] init];
        snapshot.installedApps = installed;
        snapshot.jsonStatuses = json;
        snapshot.gitHubStatuses = github;
        // refreshedAt = when this single source was reloaded; the other
        // statuses keep their own lastRefresh, shown per source.
        snapshot.refreshedAt = [NSDate date];
        [self prepareSnapshotForDisplay:snapshot];
        NSArray<LCSourceApp *> *library = [self mergedLibraryForSnapshot:snapshot];
        snapshot.library = library;
        [self fillMatchesForSnapshot:snapshot installed:installed library:library];
        self.latestSnapshot = snapshot;
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(snapshot); });
        }
    });
}

- (void)previewSourceFromInput:(NSString *)input
                    completion:(void (^)(NSString * _Nullable title, NSString * _Nullable detail, NSError * _Nullable error))completion {
    void (^done)(NSString *, NSString *, NSError *) = ^(NSString *title, NSString *detail, NSError *error) {
        if (completion) { dispatch_async(dispatch_get_main_queue(), ^{ completion(title, detail, error); }); }
    };
    NSString *text = [LCSafeString(input) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        done(nil, nil, [self errorWithCode:1 message:LCLocalized(@"请输入源地址。")]);
        return;
    }
    // Duplicate check first: no network call for a source that is already added.
    if ([LCUpdaterService inputLooksLikeGitHubRepo:text]) {
        NSString *owner = nil, *repoName = nil;
        [LCGitHubRepo parseInput:text owner:&owner repo:&repoName];
        for (LCGitHubRepo *existing in [self gitHubRepos]) {
            if ([existing.owner.lowercaseString isEqualToString:owner.lowercaseString] &&
                [existing.repo.lowercaseString isEqualToString:repoName.lowercaseString]) {
                done(nil, nil, [self errorWithCode:5 message:LCLocalized(@"这个 GitHub 仓库已经添加过了。")]);
                return;
            }
        }
    } else {
        NSURL *probe = LCSafeURL(text, nil) ?: LCSafeURL([@"https://" stringByAppendingString:text], nil);
        if (probe) {
            for (NSURL *existing in [self jsonSourceURLs]) {
                if ([existing.absoluteString isEqualToString:probe.absoluteString]) {
                    done(nil, nil, [self errorWithCode:3 message:LCLocalized(@"这个 JSON 源已经添加过了。")]);
                    return;
                }
            }
        }
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if ([LCUpdaterService inputLooksLikeGitHubRepo:text]) {
            LCGitHubRepo *repo = [[LCGitHubRepo alloc] init];
            NSString *owner = nil, *repoName = nil;
            [LCGitHubRepo parseInput:text owner:&owner repo:&repoName];
            repo.owner = owner; repo.repo = repoName;
            LCSourceStatus *status = [[LCSourceStatus alloc] init];
            NSArray<LCSourceApp *> *apps = [self loadGitHubRepo:repo installed:[self scanInstalledApps] status:status forceNetwork:NO];
            if (status.errorMessage.length && apps.count == 0) {
                done(nil, nil, [self errorWithCode:6 message:status.errorMessage]);
                return;
            }
            NSUInteger versions = 0;
            for (LCSourceApp *app in apps) { versions += app.versions.count; }
            done(status.name.length ? status.name : repo.fullName,
                 LCLocalizedFormat(@"GitHub 仓库 · %lu 个可安装版本", (unsigned long)versions), nil);
        } else {
            NSURL *url = LCSafeURL(text, nil);
            if (!url && ![text containsString:@"://"]) {
                url = LCSafeURL([@"https://" stringByAppendingString:text], nil);
            }
            if (!url) {
                done(nil, nil, [self errorWithCode:2 message:LCLocalized(@"不是有效的 URL。")]);
                return;
            }
            LCSourceStatus *status = [[LCSourceStatus alloc] init];
            NSArray<LCSourceApp *> *apps = [self loadJSONSource:url status:status forceNetwork:NO];
            if (apps.count == 0 && !status.errorMessage.length) {
                // Zero apps with a readable name means the bytes came from
                // cache (304 / TTL) and parsed empty, or the cached copy
                // predates an unlock. One forced network retry decides
                // whether the live source really has no usable apps.
                status = [[LCSourceStatus alloc] init];
                apps = [self loadJSONSource:url status:status forceNetwork:YES];
            }
            if (status.errorMessage.length && apps.count == 0) {
                done(nil, nil, [self errorWithCode:6 message:status.errorMessage]);
                return;
            }
            if (apps.count == 0) {
                done(nil, nil, [self errorWithCode:7 message:LCLocalized(@"源里没有可识别的应用，请确认源地址完整（带参数的链接不要截断）。")]);
                return;
            }
            done(status.name.length ? status.name : url.host,
                 LCLocalizedFormat(@"JSON 源 · %lu 个应用", (unsigned long)apps.count), nil);
        }
    });
}

#pragma mark - Download bar app icon

// LiveContainer's native download bar only shows a generic arrow on the
// left. When an install is triggered from this plugin we know which app
// it is (matched by download URL against the source library), so watch
// for the bar and cover the arrow placeholder with that app's icon.
static UIImage *LCDownloadBarIcon = nil;
static NSTimer *LCDownloadBarTimer = nil;
static NSDate *LCDownloadBarDeadline = nil;
static NSDate *LCDownloadBarLastSeen = nil;
static const NSInteger kLCDownloadBarIconTag = 0x4C434449; // 'LCDI'
// The overlay icon is bound to the task it belongs to by name. A
// share-import install never goes through triggerInstallOfURL, so
// without this binding the previous app's icon stayed stamped on
// the new task's bar. Title mismatch now clears the icon at once
// (native arrow shows) and tries to resolve the new task's own
// icon from installed apps / the source library instead.
static NSSet<NSString *> *LCDownloadBarExpectedNames = nil;
static NSString *LCDownloadBarResolvedName = nil;
static NSUInteger LCDownloadBarGeneration = 0;
static NSString *LCDownloadBarLastTitle = nil;

static NSString *LCDownloadBarNormalizedName(NSString *name) {
    NSString *text = [name stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString ?: @"";
    if ([text hasSuffix:@".ipa"]) {
        text = [text substringToIndex:text.length - 4];
    }
    text = [[text componentsSeparatedByCharactersInSet:
        NSCharacterSet.whitespaceCharacterSet] componentsJoinedByString:@""];
    return text;
}

static NSSet<NSString *> *LCDownloadBarNormalizedNames(NSArray<NSString *> *names) {
    NSMutableSet<NSString *> *out = [NSMutableSet set];
    for (NSString *name in names ?: @[]) {
        NSString *normalized = LCDownloadBarNormalizedName(name);
        if (normalized.length) { [out addObject:normalized]; }
    }
    return out.count ? [out copy] : nil;
}

// SwiftUI Text is not always a UILabel (iOS 26 hosting views), so
// collect any view carrying visible/accessibility text.
static void LCCollectLabels(UIView *view, NSMutableArray<UIView *> *out) {
#if (LC_BATCH_MASK & 2)
    // Iterative + capped: unbounded recursion over the whole key
    // window (SwiftUI hosting hierarchy included) ran inside the
    // download tap and every 0.2s after it; a deep/mutating tree
    // there is a crash risk. Same cap as the progress manager.
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:view];
    int seen = 0;
    while (stack.count && seen < 800) {
        UIView *v = stack.lastObject; [stack removeLastObject]; seen++;
        NSString *text = nil;
        if ([v isKindOfClass:[UILabel class]]) { text = ((UILabel *)v).text; }
        if (!text.length) { text = v.accessibilityLabel; }
        if (text.length) { [out addObject:v]; }
        [stack addObjectsFromArray:[v.subviews copy] ?: @[]];
    }
#else
    // Baseline: plain recursion.
    NSString *text = nil;
    if ([view isKindOfClass:[UILabel class]]) { text = ((UILabel *)view).text; }
    if (!text.length) { text = view.accessibilityLabel; }
    if (text.length) { [out addObject:view]; }
    for (UIView *sub in view.subviews) { LCCollectLabels(sub, out); }
#endif
}
static NSString *LCDownloadBarText(UIView *view) {
    if ([view isKindOfClass:[UILabel class]] && ((UILabel *)view).text.length) {
        return ((UILabel *)view).text;
    }
    return view.accessibilityLabel ?: @"";
}

static BOOL LCDownloadBarHasPlaceholder(UIView *bar) {
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:bar];
#if (LC_BATCH_MASK & 2)
    int seen = 0;
    while (stack.count && seen < 300) {
        UIView *v = stack.lastObject; [stack removeLastObject]; seen++;
#else
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
#endif
        if ([v isKindOfClass:[UIImageView class]] &&
            v.tag != kLCDownloadBarIconTag) {
            CGRect r = [v convertRect:v.bounds toView:bar];
            if (r.origin.x < 80 && r.size.width >= 16 && r.size.width <= 64 &&
                r.size.height >= 16 && r.size.height <= 64) {
                return YES;
            }
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return NO;
}

static UIView *LCDownloadBarAncestor(UIView *label, UIWindow *window) {
    UIView *best = nil;
    for (UIView *v = label.superview; v && v != window; v = v.superview) {
        CGRect r = [v convertRect:v.bounds toView:window];
        // The native capsule is bottom-anchored and contains the
        // arrow placeholder. Requiring both stops a same-sized
        // source-grid card (or a wrapper spanning cards) from being
        // mistaken for the bar, which stamped the previous task's
        // icon onto a card when the next queued download started.
        if (r.size.width >= window.bounds.size.width * 0.55 &&
            r.size.height >= 40 && r.size.height <= 140 &&
            CGRectGetMinY(r) > window.bounds.size.height * 0.5 &&
            LCDownloadBarHasPlaceholder(v)) {
            best = v; // outermost real capsule, never a card above it
        }
    }
    return best;
}

static CGRect LCDownloadBarPlaceholderFrame(UIView *bar) {
    // Leftmost small image view (the arrow) inside the bar.
    NSMutableArray<UIImageView *> *images = [NSMutableArray array];
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:bar];
#if (LC_BATCH_MASK & 2)
    int seen = 0;
    while (stack.count && seen < 300) {
        UIView *v = stack.lastObject; [stack removeLastObject]; seen++;
#else
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
#endif
        if ([v isKindOfClass:[UIImageView class]] && v.tag != kLCDownloadBarIconTag) {
            [images addObject:(UIImageView *)v];
        }
        [stack addObjectsFromArray:v.subviews];
    }
    CGRect best = CGRectNull;
    for (UIImageView *iv in images) {
        CGRect r = [iv convertRect:iv.bounds toView:bar];
        if (r.origin.x < 80 && r.size.width >= 16 && r.size.width <= 64 &&
            r.size.height >= 16 && r.size.height <= 64 &&
            fabs(CGRectGetMidY(r) - bar.bounds.size.height / 2) < bar.bounds.size.height / 2) {
            if (CGRectIsNull(best) || r.origin.x < best.origin.x) { best = r; }
        }
    }
    if (CGRectIsNull(best)) {
        return CGRectNull; // never guess a spot: a guess lands on cards
    }
    // The arrow glyph sits in a rounded box a bit larger than itself.
    CGFloat side = MAX(best.size.width, best.size.height);
    if (side < 36) {
        CGFloat grow = (40 - side) / 2;
        best = CGRectInset(best, -grow, -grow);
    }
    return best;
}

static void LCRemoveDownloadBarIcons(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) { continue; }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            UIView *stale;
            while ((stale = [window viewWithTag:kLCDownloadBarIconTag])) {
                [stale removeFromSuperview];
            }
        }
    }
}

// Only the native bar's status line, in every state it shows:
// downloading / paused ("已暂停 9%") / installing, plus the
// waiting/verifying/signing steps between them. Bare "安装"/"下载"
// also matches the same-bundle alert (title, "安装为新 App",
// "终止安装"), which used to get an icon stamped on each of those
// three rows, so every keyword here is a full status phrase, never
// a bare verb. Paused must match too: otherwise the overlay is
// removed and the watch stops 5s later, so resuming never brings
// the icon back either.
static BOOL LCIsDownloadBarStatusText(NSString *text) {
    return [text containsString:@"正在下载"] || [text containsString:@"正在下載"] ||
        [text containsString:@"正在安装"] || [text containsString:@"正在安裝"] ||
        [text containsString:@"下载中"] || [text containsString:@"下載中"] ||
        [text containsString:@"安装中"] || [text containsString:@"安裝中"] ||
        [text containsString:@"已暂停"] || [text containsString:@"已暫停"] ||
        [text containsString:@"暂停中"] || [text containsString:@"暫停中"] ||
        [text containsString:@"等待下载"] || [text containsString:@"等待下載"] ||
        [text containsString:@"等待安装"] || [text containsString:@"等待安裝"] ||
        [text containsString:@"正在校验"] || [text containsString:@"正在校驗"] ||
        [text containsString:@"正在签名"] || [text containsString:@"正在簽名"] ||
        [text localizedCaseInsensitiveContainsString:@"downloading"] ||
        [text localizedCaseInsensitiveContainsString:@"installing"] ||
        [text localizedCaseInsensitiveContainsString:@"paused"] ||
        [text localizedCaseInsensitiveContainsString:@"waiting to download"] ||
        [text localizedCaseInsensitiveContainsString:@"waiting to install"] ||
        [text localizedCaseInsensitiveContainsString:@"verifying"] ||
        [text localizedCaseInsensitiveContainsString:@"signing"];
}

// The bar's task title: topmost non-status, non-size label inside
// the capsule, never a button/control (alert actions included).
static NSString *LCDownloadBarTitle(UIView *bar, UIWindow *window) {
    NSMutableArray<UIView *> *labels = [NSMutableArray array];
    LCCollectLabels(bar, labels);
    NSString *best = nil;
    CGFloat bestY = CGFLOAT_MAX;
    for (UIView *label in labels) {
        BOOL inControl = NO;
        for (UIView *v = label; v && v != window; v = v.superview) {
            if ([v isKindOfClass:[UIControl class]]) { inControl = YES; break; }
        }
        if (inControl) { continue; }
        NSString *text = [LCDownloadBarText(label)
            stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!text.length || LCIsDownloadBarStatusText(text)) { continue; }
        if ([text containsString:@"%"]) { continue; }
        if ([text containsString:@" / "] &&
            ([text containsString:@"KB"] || [text containsString:@"MB"] ||
             [text containsString:@"GB"])) { continue; }
        CGFloat y = [label convertRect:label.bounds toView:window].origin.y;
        if (y < bestY) { bestY = y; best = text; }
    }
    return best;
}

static BOOL LCApplyDownloadBarIcon(void);

// A task this plugin did not trigger (share import, downloads
// library): try its own icon — an already-installed app of the
// same name (the same-bundle replace case) first, then a source
// library entry of the same name. No match leaves the native
// arrow; a wrong icon is never stamped. Runs once per task name.
static void LCResolveForeignDownloadBarIcon(NSString *normalizedTitle) {
    if (!normalizedTitle.length ||
        [LCDownloadBarResolvedName isEqualToString:normalizedTitle]) {
        return;
    }
    LCDownloadBarResolvedName = [normalizedTitle copy];
    NSUInteger generation = LCDownloadBarGeneration;
    LCUpdaterService *service = [LCUpdaterService sharedService];
    // Scanning installed apps touches disk; keep it off the main
    // thread so the install capsule never hitches.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        UIImage *icon = nil;
        for (LCInstalledApp *app in [service scanInstalledApps]) {
            if (app.icon &&
                [LCDownloadBarNormalizedName(app.displayName)
                    isEqualToString:normalizedTitle]) {
                icon = app.icon;
                break;
            }
        }
        if (!icon) {
            NSMutableArray<LCSourceApp *> *candidates = [NSMutableArray array];
            [candidates addObjectsFromArray:service.latestSnapshot.library ?: @[]];
            for (LCAppUpdateMatch *m in service.latestSnapshot.updates ?: @[]) {
                if (m.sourceApp) { [candidates addObject:m.sourceApp]; }
            }
            for (LCAppUpdateMatch *m in service.latestSnapshot.upToDate ?: @[]) {
                if (m.sourceApp) { [candidates addObject:m.sourceApp]; }
            }
            for (LCSourceApp *app in candidates) {
                if (!app.iconURL ||
                    ![LCDownloadBarNormalizedName(app.name)
                        isEqualToString:normalizedTitle]) {
                    continue;
                }
                NSData *data = [NSData dataWithContentsOfURL:app.iconURL];
                icon = data.length ? [UIImage imageWithData:data] : nil;
                break;
            }
        }
        if (!icon) { return; }
        dispatch_async(dispatch_get_main_queue(), ^{
            // Task may have changed again while resolving.
            if (generation != LCDownloadBarGeneration ||
                ![LCDownloadBarResolvedName isEqualToString:normalizedTitle]) {
                return;
            }
            LCDownloadBarIcon = icon;
            LCDownloadBarExpectedNames = [NSSet setWithObject:normalizedTitle];
            LCApplyDownloadBarIcon();
        });
    });
}

static BOOL LCApplyDownloadBarIcon(void) {
    BOOL seen = NO;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) { continue; }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || !window.isKeyWindow) {
                for (UIView *sub in [window.subviews copy]) {
                    if (sub.tag == kLCDownloadBarIconTag) {
                        [sub removeFromSuperview];
                    }
                }
                continue;
            }
            NSMutableArray<UIView *> *labels = [NSMutableArray array];
            LCCollectLabels(window, labels);
            UIView *foundBar = nil;
            for (UIView *label in labels) {
                NSString *text = LCDownloadBarText(label);
                if (!LCIsDownloadBarStatusText(text)) { continue; }
                // Never stamp a button/control (alert actions included).
                BOOL inControl = NO;
                for (UIView *v = label; v && v != window; v = v.superview) {
                    if ([v isKindOfClass:[UIControl class]]) { inControl = YES; break; }
                }
                if (inControl) { continue; }
                foundBar = LCDownloadBarAncestor(label, window);
                if (foundBar) { break; }
            }
            // One overlay per window, parented to the window itself:
            // a foreign subview inside the SwiftUI bar gets dropped /
            // re-laid-out on progress updates, so the arrow came back.
            UIImageView *iconView = nil;
            for (UIView *sub in window.subviews) {
                if (sub.tag == kLCDownloadBarIconTag &&
                    [sub isKindOfClass:[UIImageView class]]) {
                    iconView = (UIImageView *)sub;
                    break;
                }
            }
            if (!foundBar) {
                [iconView removeFromSuperview];
                LCDownloadBarLastTitle = nil;
                continue;
            }
            seen = YES;
            // Identity gate: only stamp when the bar's title is the
            // task this icon belongs to. A different title means a
            // new task (share import / next queued job) — clear the
            // old icon immediately so it can never linger on the
            // wrong app, then try to resolve the new task's own.
            NSString *title = LCDownloadBarTitle(foundBar, window);
            NSString *normalizedTitle = LCDownloadBarNormalizedName(title);
            if (![LCDownloadBarLastTitle isEqualToString:normalizedTitle]) {
                // Task switched (next queued job / share import):
                // drop the old overlay this instant, before any
                // re-stamp, so it cannot sit on the page behind.
                [iconView removeFromSuperview];
                iconView = nil;
                LCDownloadBarLastTitle = [normalizedTitle copy];
            }
            if (!normalizedTitle.length) {
                [iconView removeFromSuperview];
                continue;
            }
            if (![LCDownloadBarExpectedNames containsObject:normalizedTitle]) {
                if (LCDownloadBarIcon || LCDownloadBarExpectedNames.count) {
                    LCDownloadBarIcon = nil;
                    LCDownloadBarExpectedNames = nil;
                    LCDownloadBarGeneration++;
                }
                [iconView removeFromSuperview];
                LCResolveForeignDownloadBarIcon(normalizedTitle);
                if (!LCDownloadBarIcon ||
                    ![LCDownloadBarExpectedNames containsObject:normalizedTitle]) {
                    continue;
                }
            }
            if (!LCDownloadBarIcon) {
                [iconView removeFromSuperview];
                continue;
            }
            if (!iconView) {
                iconView = [[UIImageView alloc] init];
                iconView.tag = kLCDownloadBarIconTag;
                iconView.contentMode = UIViewContentModeScaleAspectFill;
                iconView.clipsToBounds = YES;
                iconView.backgroundColor = [UIColor tertiarySystemFillColor];
                iconView.layer.borderWidth = 0.5;
                iconView.layer.borderColor = [UIColor separatorColor].CGColor;
                iconView.userInteractionEnabled = NO;
                [window addSubview:iconView];
            }
            CGRect frame = LCDownloadBarPlaceholderFrame(foundBar);
            if (CGRectIsNull(frame)) {
                [iconView removeFromSuperview];
                continue;
            }
            iconView.frame = [foundBar convertRect:frame toView:window];
            iconView.layer.cornerRadius = MIN(iconView.frame.size.width,
                                              iconView.frame.size.height) * 0.28;
            iconView.layer.cornerCurve = kCACornerCurveContinuous;
            iconView.image = LCDownloadBarIcon;
            [window bringSubviewToFront:iconView];
        }
    }
    return seen;
}

static void LCStopDownloadBarWatch(void) {
    LCRemoveDownloadBarIcons();
    [LCDownloadBarTimer invalidate];
    LCDownloadBarTimer = nil;
    LCDownloadBarIcon = nil;
    LCDownloadBarDeadline = nil;
    LCDownloadBarLastSeen = nil;
    LCDownloadBarExpectedNames = nil;
    LCDownloadBarResolvedName = nil;
    LCDownloadBarLastTitle = nil;
    LCDownloadBarGeneration++;
}

// Starts (or rebinds) the watch for one task. icon may be nil
// while it is still being fetched: the watch still runs so a
// previous task's overlay is cleared and identity is tracked.
static void LCStartDownloadBarWatch(UIImage *icon, NSArray<NSString *> *names) {
    LCDownloadBarGeneration++;
    LCDownloadBarIcon = icon;
    LCDownloadBarExpectedNames = LCDownloadBarNormalizedNames(names);
    LCDownloadBarResolvedName = nil;
    LCDownloadBarLastTitle = nil;
    LCDownloadBarDeadline = [NSDate dateWithTimeIntervalSinceNow:15 * 60];
    LCDownloadBarLastSeen = nil;
    LCRemoveDownloadBarIcons();
    if (LCDownloadBarTimer) { LCApplyDownloadBarIcon(); return; }
    LCDownloadBarTimer = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES
        block:^(__unused NSTimer *timer) {
            if ([NSDate date].timeIntervalSince1970 >
                LCDownloadBarDeadline.timeIntervalSince1970) {
                LCStopDownloadBarWatch();
                return;
            }
            if (LCApplyDownloadBarIcon()) {
                LCDownloadBarLastSeen = [NSDate date];
            } else if (LCDownloadBarLastSeen &&
                       [[NSDate date] timeIntervalSinceDate:LCDownloadBarLastSeen] > 5) {
                // Bar was shown and is gone: download finished/cancelled.
                LCStopDownloadBarWatch();
            }
        }];
    LCDownloadBarTimer.tolerance = 0.1;
    [[NSRunLoop mainRunLoop] addTimer:LCDownloadBarTimer forMode:NSRunLoopCommonModes];
    LCApplyDownloadBarIcon();
}

- (void)triggerInstallOfURL:(NSURL *)downloadURL preferURLScheme:(BOOL)preferURLScheme {
    if (![downloadURL isKindOfClass:[NSURL class]]) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self triggerInstallOfURL:downloadURL preferURLScheme:preferURLScheme];
        });
        return;
    }
    if ([downloadURL.scheme.lowercaseString hasPrefix:@"http"]) {
        NSURL *remote = downloadURL;
        UIWindow *win = UIApplication.sharedApplication.windows.firstObject;
        if (win) [LCATToastBannerView showInView:win symbolName:@"arrow.down.circle" message:@"下载中…"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSURL *local = nil;
            NSMutableURLRequest *head = [NSMutableURLRequest requestWithURL:remote];
            head.HTTPMethod = @"HEAD";
            NSHTTPURLResponse *resp = nil;
            [NSURLConnection sendSynchronousRequest:head returningResponse:&resp error:nil];
            long long total = resp.expectedContentLength;
            BOOL rangeOK = [resp.allHeaderFields[@"Accept-Ranges"] containsString:@"bytes"];
            NSString *name = remote.lastPathComponent.length ? remote.lastPathComponent : @"app.ipa";
            NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:name];
            if (rangeOK && total > 4*1024*1024) {
                NSInteger parts = 4;
                NSMutableArray *chunks = [NSMutableArray arrayWithCapacity:parts];
                for (NSInteger i=0;i<parts;i++) [chunks addObject:[NSNull null]];
                dispatch_group_t g = dispatch_group_create();
                __block NSInteger doneParts = 0;
                for (NSInteger i=0;i<parts;i++) {
                    dispatch_group_enter(g);
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
                        long long start = total*i/parts;
                        long long end = (i==parts-1)? total-1 : total*(i+1)/parts-1;
                        NSMutableURLRequest *r=[NSMutableURLRequest requestWithURL:remote];
                        [r setValue:[NSString stringWithFormat:@"bytes=%lld-%lld",start,end] forHTTPHeaderField:@"Range"];
                        NSData *d=[NSURLConnection sendSynchronousRequest:r returningResponse:nil error:nil];
                        @synchronized(chunks){ if(d) chunks[i]=d; doneParts++; }
                        NSInteger pct = doneParts*100/parts;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            UIWindow *w = UIApplication.sharedApplication.windows.firstObject;
                            if (w) [LCATToastBannerView showInView:w symbolName:@"arrow.down.circle" message:[NSString stringWithFormat:@"下载中 %ld%%", (long)pct]];
                        });
                        dispatch_group_leave(g);
                    });
                }
                dispatch_group_wait(g, DISPATCH_TIME_FOREVER);
                NSMutableData *all=[NSMutableData data];
                BOOL ok=YES;
                for (id c in chunks){ if(![c isKindOfClass:[NSData class]]){ok=NO;break;} [all appendData:c]; }
                if (ok && (long long)all.length==total && [all writeToFile:path atomically:YES]) local=[NSURL fileURLWithPath:path];
            }
            if (!local) {
                NSData *d=[NSData dataWithContentsOfURL:remote];
                if (d && [d writeToFile:path atomically:YES]) local=[NSURL fileURLWithPath:path];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self triggerInstallOfURL:(local ?: remote) preferURLScheme:preferURLScheme];
            });
        });
        return;
    }
    // Match the download URL against the library. Exact NSURL equality
    // missed real installs (percent-escaping / query differences after
    // the URL round-trips through the queue or source grid), leaving
    // the native capsule on its generic arrow. Compare normalized
    // forms, then host+filename, across library and update matches.
    NSString *(^norm)(NSURL *) = ^NSString *(NSURL *u) {
        NSString *str = u.absoluteString ?: @"";
        str = [str stringByRemovingPercentEncoding] ?: str;
        NSRange q = [str rangeOfString:@"?"];
        if (q.location != NSNotFound) { str = [str substringToIndex:q.location]; }
        return str.lowercaseString;
    };
    NSString *target = norm(downloadURL);
    NSString *targetFile = downloadURL.lastPathComponent.lowercaseString ?: @"";
    NSMutableArray<LCSourceApp *> *candidates = [NSMutableArray array];
#if (LC_BATCH_MASK & 2)
    // One snapshot read for the whole tap: refresh publishes swap
    // latestSnapshot from the main queue, and reading it four
    // times could mix two generations mid-match.
    LCUpdaterSnapshot *snapshot = self.latestSnapshot;
    [candidates addObjectsFromArray:snapshot.library ?: @[]];
    for (LCAppUpdateMatch *m in snapshot.updates ?: @[]) {
        if (m.sourceApp) { [candidates addObject:m.sourceApp]; }
    }
    for (LCAppUpdateMatch *m in snapshot.upToDate ?: @[]) {
        if (m.sourceApp) { [candidates addObject:m.sourceApp]; }
    }
#else
    [candidates addObjectsFromArray:self.latestSnapshot.library ?: @[]];
    for (LCAppUpdateMatch *m in self.latestSnapshot.updates ?: @[]) {
        if (m.sourceApp) { [candidates addObject:m.sourceApp]; }
    }
    for (LCAppUpdateMatch *m in self.latestSnapshot.upToDate ?: @[]) {
        if (m.sourceApp) { [candidates addObject:m.sourceApp]; }
    }
#endif
    LCSourceApp *matched = nil;
    LCSourceVersion *matchedVersion = nil;
    LCSourceApp *fileMatched = nil;
    LCSourceVersion *fileMatchedVersion = nil;
    for (LCSourceApp *app in candidates) {
        for (LCSourceVersion *version in app.versions) {
            if (!version.downloadURL) { continue; }
            if ([norm(version.downloadURL) isEqualToString:target]) {
                matched = app; matchedVersion = version; break;
            }
            if (!fileMatched && targetFile.length &&
                [version.downloadURL.lastPathComponent.lowercaseString isEqualToString:targetFile] &&
                [version.downloadURL.host.lowercaseString isEqualToString:downloadURL.host.lowercaseString ?: @""]) {
                fileMatched = app; fileMatchedVersion = version;
            }
        }
        if (matched) { break; }
    }
    if (!matched) { matched = fileMatched; matchedVersion = fileMatchedVersion; }
    UIImage *installedIcon = nil;
    BOOL alreadyInstalled = NO;
#if (LC_BATCH_MASK & 2)
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        if (matched.bundleIdentifier.length &&
            [app.bundleIdentifier isEqualToString:matched.bundleIdentifier]) {
            alreadyInstalled = YES;
            installedIcon = app.icon;
            break;
        }
        if (!installedIcon && matched.name.length &&
            [app.displayName isEqualToString:matched.name]) {
            installedIcon = app.icon;
        }
    }
#else
    for (LCInstalledApp *app in self.latestSnapshot.installedApps ?: @[]) {
        if ((matched.bundleIdentifier.length &&
             [app.bundleIdentifier isEqualToString:matched.bundleIdentifier]) ||
            (matched.name.length && [app.displayName isEqualToString:matched.name])) {
            installedIcon = app.icon;
            alreadyInstalled = YES;
            if (installedIcon) { break; }
        }
    }
#endif
    // Bind the overlay to this task's names (source name and/or
    // the download file name, whichever the native bar shows) so
    // a later share-import task can never inherit this icon.
    NSMutableArray<NSString *> *taskNames = [NSMutableArray array];
    if (matched.name.length) { [taskNames addObject:matched.name]; }
    if (downloadURL.lastPathComponent.length) {
        [taskNames addObject:downloadURL.lastPathComponent];
        [taskNames addObject:downloadURL.lastPathComponent
            .stringByDeletingPathExtension];
    }
#if (LC_BATCH_MASK & 2)
    // The download-bar watch (window traversal + overlay removal)
    // starts deferred, after the host notification below: running
    // it synchronously inside the tap, before the host has even
    // enqueued the job, walked the whole SwiftUI hierarchy during
    // presentation churn. A/B/C all crashed on download tap with
    // the progress manager inert in A, so this shared path is the
    // prime suspect; nothing in the tap handler touches the
    // window any more.
#else
    // Baseline: watch starts synchronously inside the tap, and a
    // missing installed icon is fetched right away.
    LCStartDownloadBarWatch(installedIcon, taskNames);
    if (!installedIcon && matched.iconURL) {
        NSURL *iconURL = matched.iconURL;
        NSSet<NSString *> *expected = LCDownloadBarNormalizedNames(taskNames);
        [[_session dataTaskWithURL:iconURL
                 completionHandler:^(NSData *data, __unused NSURLResponse *response,
                                     NSError *error) {
            UIImage *icon = (!error && data.length) ? [UIImage imageWithData:data] : nil;
            if (!icon) { return; }
            dispatch_async(dispatch_get_main_queue(), ^{
                // Only if this task is still the watched one.
                if ([LCDownloadBarExpectedNames isEqualToSet:expected]) {
                    LCDownloadBarIcon = icon;
                    LCApplyDownloadBarIcon();
                }
            });
        }] resume];
    }
#endif
    // Main channel: post InstallAppNotification with the exact keys
    // LiveContainer's receiver reads (LCAppListView): url (NSURL),
    // name / bundleID / version (NSString), iconURL (NSURL),
    // autoReplace (Bool). The old livecontainer://install?url=… scheme
    // path dropped every field except url (the host parses only the
    // url query item and enqueues name/iconURL/bundleID/version as
    // nil), so the native download bar never got the app icon and
    // always showed its generic arrow. preferURLScheme is therefore
    // ignored now; the notification is the only route that carries
    // the metadata. With batch 2, autoReplace mirrors the host source
    // page: already-installed apps replace in place with no
    // same-bundle prompt (that prompt presenting under the plugin
    // source overlay is on the crash path); new apps keep the
    // prompt. Baseline: autoReplace stays NO so the same-bundle
    // prompt behaves exactly as before, and the window-level
    // overlay watch above remains the icon fallback.
    (void)preferURLScheme;
    NSMutableDictionary *payload = [@{@"url": downloadURL,
                                      @"autoReplace": @(alreadyInstalled)} mutableCopy];
    if (matched.name.length) { payload[@"name"] = matched.name; }
    if (matched.iconURL) { payload[@"iconURL"] = matched.iconURL; }
    if (matched.bundleIdentifier.length) {
        payload[@"bundleID"] = matched.bundleIdentifier;
    }
    NSString *versionString = matchedVersion.version.length
        ? matchedVersion.version : matched.latestVersion.version;
    if (versionString.length) { payload[@"version"] = versionString; }
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LCUpdaterInstallNotificationName
                      object:payload
                    userInfo:nil];
#if (LC_BATCH_MASK & 2)
    // Progress ring/capsule inside plugin pages (own watch). The
    // manager itself waits for the host queue/capsule to settle
    // before polling or inserting anything into the window.
    [[LCDownloadProgressManager sharedManager]
        noteInstallStartedBundleID:matched.bundleIdentifier
                              name:matched.name
                           iconURL:matched.iconURL];
    // Icon overlay watch is only a fallback for when the host got
    // no iconURL to show itself. With an iconURL the host capsule
    // already displays the app icon, and running a second
    // whole-window traversal every 0.2s beside the progress poll
    // is needless work on the tap path.
    if (matched.iconURL) { return; }
    UIImage *watchIcon = installedIcon;
    NSArray<NSString *> *watchNames = [taskNames copy];
    NSURL *watchIconURL = matched.iconURL;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCStartDownloadBarWatch(watchIcon, watchNames);
        if (!watchIcon && watchIconURL) {
            NSSet<NSString *> *expected =
                LCDownloadBarNormalizedNames(watchNames);
            [[self->_session dataTaskWithURL:watchIconURL
                     completionHandler:^(NSData *data,
                                         __unused NSURLResponse *response,
                                         NSError *error) {
                UIImage *icon = (!error && data.length)
                    ? [UIImage imageWithData:data] : nil;
                if (!icon) { return; }
                dispatch_async(dispatch_get_main_queue(), ^{
                    // Only if this task is still the watched one.
                    if ([LCDownloadBarExpectedNames isEqualToSet:expected]) {
                        LCDownloadBarIcon = icon;
                        LCApplyDownloadBarIcon();
                    }
                });
            }] resume];
        }
    });
#endif // (LC_BATCH_MASK & 2)
}
@end


