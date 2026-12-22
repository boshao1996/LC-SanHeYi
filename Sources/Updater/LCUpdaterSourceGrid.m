//
//  LCSourceGrid.m
//  LCSourceGrid - LiveContainer Sources UI Enhancer (iOS 15+, arm64)
//
//  Features:
//  - Removes LiveContainer's "too many apps in repo" truncation limit via UIKit UICollectionView
//  - Mode A (Flat): Top source pills ("All" + each repo) -> full IPA grid/cards
//  - Mode B (Two-Level): Styled Source cards/grid -> tap into repo -> full IPA grid/cards
//  - Switchable IPA layout: 2-col Cards / 4-col Grid / App Store-style List Cards
//  - Search, Sort (Default / Latest / A-Z), App Detail + Version Picker Sheet
//  - Native LiveContainer installation via InstallAppNotification (url/name/iconURL/bundleID/version)
//  - Floating toggle button on Sources tab (coexists cleanly with LCGridLayout on Apps tab)
//

// 闪退隔离宏：1=弹窗 2=下载进度 4=源胶囊闪烁 8=源逻辑；默认 0 = 没闪版基线。
#ifndef LC_BATCH_MASK
#define LC_BATCH_MASK 0
#endif

#import <Foundation/Foundation.h>
#import <time.h>
#import "LCATGlassAlert.h"
#import <UIKit/UIKit.h>
#import "LCUpdaterCore.h"
#import "LCUpdaterService.h"
#import "LCUpdaterUI.h"
#if (LC_BATCH_MASK & 2)
#import "LCDownloadProgressUI.h"
#endif
#import "LCATSpringBoardUI.h"
#import "LCATThemeModel.h"
#import "LCATGlassAndDecor.h"
#import "LCATPageBeautifier.h"
#import <ImageIO/ImageIO.h>

#pragma mark - Constants & Keys

// 合并进 LCStrengthen 后换新键：独立版留下的 LCSourceGrid.enabled=YES 不再生效，
// 默认仍是关闭（源页用 LC 原生列表，走它自己的缓存）。
static NSString *const kLCSGEnabledKey       = @"LCStrengthen.sourceGrid.enabled";
static NSString *const kLCSGNavModeKey       = @"LCSourceGrid.navMode";      // 0 = Mode A (Flat), 1 = Mode B (Two-Level)
static NSString *const kLCSGLayoutModeKey    = @"LCSourceGrid.layoutMode";   // 0 = 2-col Cards, 1 = 4-col Grid, 2 = Card List
static NSString *const kLCSGSortModeKey      = @"LCSourceGrid.sortMode";     // 0 = Default, 1 = Date Desc, 2 = Name A-Z

typedef NS_ENUM(NSInteger, LCSGNavMode) {
    LCSGNavModeFlat = 0,      // 方案 A：顶部胶囊切换源，直接看全部 IPA
    LCSGNavModeTwoLevel = 1   // 方案 B：两级结构（源卡片列表 -> 点进看全部 IPA）
};

typedef NS_ENUM(NSInteger, LCSGLayoutMode) {
    LCSGLayoutModeGrid3 = 0,  // 2 列卡片（旧 3 列网格位置）
    LCSGLayoutModeGrid4 = 1,  // 4 列网格
    LCSGLayoutModeCards = 2   // 精致横排卡片
};

typedef NS_ENUM(NSInteger, LCSGSortMode) {
    LCSGSortModeDefault = 0,
    LCSGSortModeDateDesc = 1,
    LCSGSortModeNameAsc = 2,
    LCSGSortModeNameDesc = 3,
    LCSGSortModeDateAsc = 4
};

/// Source-page grid follows the global font setting.
static UIFont *LCSGFont(CGFloat size, UIFontWeight weight) {
    return [[LCATFontManager shared] fontOfSize:size weight:weight]
        ?: [UIFont systemFontOfSize:size weight:weight];
}

#pragma mark - Safe JSON & Color Helpers

static UIColor *LCSGColorFromHex(NSString *hexString) {
    if (!hexString || hexString.length == 0) return nil;
    NSString *clean = [[hexString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                       stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (clean.length == 6) {
        unsigned int rgb = 0;
        if ([[NSScanner scannerWithString:clean] scanHexInt:&rgb]) {
            return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                                   green:((rgb >> 8) & 0xFF) / 255.0
                                    blue:(rgb & 0xFF) / 255.0
                                   alpha:1.0];
        }
    }
    return nil;
}

static NSString *LCSGFormatByteSize(long long bytes) {
    if (bytes <= 0) return @"";
    double mb = (double)bytes / (1024.0 * 1024.0);
    if (mb >= 1024.0) {
        return [NSString stringWithFormat:@"%.2f GB", mb / 1024.0];
    } else if (mb >= 1.0) {
        return [NSString stringWithFormat:@"%.1f MB", mb];
    } else {
        return [NSString stringWithFormat:@"%.0f KB", (double)bytes / 1024.0];
    }
}

static NSString *LCSGNormalizeURL(NSString *urlStr) {
    if (!urlStr) return nil;
    NSString *trimmed = [urlStr stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length < 8) return nil;
    if (![trimmed hasPrefix:@"http://"] && ![trimmed hasPrefix:@"https://"]) return nil;
    return trimmed;
}

static NSString *LCSGHashString(NSString *str) {
    NSUInteger h = 5381;
    const char *cstr = [str UTF8String];
    if (!cstr) return @"0";
    while (*cstr) {
        h = ((h << 5) + h) + (unsigned char)(*cstr++);
    }
    return [NSString stringWithFormat:@"%016lx", (unsigned long)h];
}

#pragma mark - Data Models

@interface LCSGAppVersion : NSObject
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *date;
@property (nonatomic, copy) NSString *downloadURL;
@property (nonatomic, copy) NSString *localizedDescription;
@property (nonatomic, assign) long long size;
@end

@implementation LCSGAppVersion
@end

@interface LCSGAppItem : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *developerName;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *localizedDescription;
@property (nonatomic, copy) NSString *iconURL;
@property (nonatomic, copy) NSString *tintColorHex;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *versionDate;
@property (nonatomic, copy) NSString *downloadURL;
@property (nonatomic, assign) long long size;
@property (nonatomic, copy) NSString *sourceName;
@property (nonatomic, copy) NSString *sourceURL;
@property (nonatomic, strong) NSArray<LCSGAppVersion *> *versions;
/// Backing snapshot app. Versions map lazily from it on first access
/// (detail sheet), so rebuilding the grid no longer copies every
/// version of every app up front.
@property (nonatomic, strong) LCSourceApp *sourceApp;
@property (nonatomic, assign) BOOL locked;
@property (nonatomic, copy) NSString *category;
@property (nonatomic, copy) NSString *unlockURL;
@property (nonatomic, copy) NSString *payURL;
@property (nonatomic, copy) NSString *searchIndexText;
@end

@implementation LCSGAppItem
- (NSArray<LCSGAppVersion *> *)versions {
    if (!_versions && _sourceApp) {
        NSMutableArray<LCSGAppVersion *> *mapped = [NSMutableArray array];
        for (LCSourceVersion *version in _sourceApp.versions) {
            LCSGAppVersion *item = nil;
            // Locked versions stay listed (red 解锁 row) instead of
            // vanishing: the detail sheet is where users check
            // which versions the unlock will open up.
            if (version.downloadURL || _sourceApp.locked) {
                item = [[LCSGAppVersion alloc] init];
                NSString *raw = version.version ?: @"";
                if (raw.length > 1 && ([raw hasPrefix:@"v"] || [raw hasPrefix:@"V"])) {
                    unichar second = [raw characterAtIndex:1];
                    if (second >= '0' && second <= '9') raw = [raw substringFromIndex:1];
                }
                item.version = raw;
                item.date = version.releaseDate
                    ? [NSISO8601DateFormatter stringFromDate:version.releaseDate
                                                    timeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]
                                               formatOptions:NSISO8601DateFormatWithInternetDateTime]
                    : @"";
                item.downloadURL = version.downloadURL.absoluteString ?: @"";
                item.localizedDescription = version.localizedDescription ?: @"";
                item.size = version.size.longLongValue;
            }
            if (item) [mapped addObject:item];
        }
        _versions = mapped;
    }
    return _versions ?: @[];
}
@end

@interface LCSGSourceRepo : NSObject
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, copy) NSString *iconURL;
@property (nonatomic, copy) NSString *tintColorHex;
@property (nonatomic, strong) NSArray<LCSGAppItem *> *apps;
@property (nonatomic, assign) BOOL isLoading;
@property (nonatomic, copy) NSString *errorMessage;
@end

@implementation LCSGSourceRepo
@end

#pragma mark - Image Loader & Cache

@interface LCSGImageLoader : NSObject
+ (instancetype)shared;
/// Synchronous memory-cache peek (nil on miss): configure shows the
/// real icon in the same turn instead of flashing the placeholder
/// on every reload/refresh during a download.
- (UIImage * _Nullable)cachedImageForURLString:(NSString * _Nullable)urlString;
- (void)loadImageURL:(NSString *)urlString completion:(void (^)(UIImage * _Nullable image, NSString *urlString))completion;
@end

@implementation LCSGImageLoader {
    NSCache<NSString *, UIImage *> *_memCache;
    NSString *_diskDir;
    NSURLSession *_session;
    NSMutableDictionary<NSString *, NSMutableArray *> *_inflight;
    dispatch_queue_t _syncQueue;
}

+ (instancetype)shared {
    static LCSGImageLoader *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[LCSGImageLoader alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _memCache = [[NSCache alloc] init];
        _memCache.countLimit = 600;
        _memCache.totalCostLimit = 32 * 1024 * 1024;
        _inflight = [NSMutableDictionary dictionary];
        _syncQueue = dispatch_queue_create("com.lcsourcegrid.imgcache", DISPATCH_QUEUE_SERIAL);

        NSArray *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
        _diskDir = [caches.firstObject stringByAppendingPathComponent:@"LC-SanHeYi/source-grid-icons"];
        [[NSFileManager defaultManager] createDirectoryAtPath:_diskDir withIntermediateDirectories:YES attributes:nil error:nil];

        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.timeoutIntervalForRequest = 15.0;
        cfg.HTTPMaximumConnectionsPerHost = 6;
        _session = [NSURLSession sessionWithConfiguration:cfg];
    }
    return self;
}

/// Same 192px thumbnailing as the list page: never decode/store the
/// full-size original for a ~56pt grid icon.
- (UIImage *)thumbnailFromData:(NSData *)data {
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return [UIImage imageWithData:data];
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                              (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @192,
                              (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES};
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumb) return [UIImage imageWithData:data];
    UIImage *image = [UIImage imageWithCGImage:thumb];
    CGImageRelease(thumb);
    return image;
}

- (UIImage *)cachedImageForURLString:(NSString *)urlString {
    if (!urlString.length) return nil;
    return [_memCache objectForKey:urlString];
}

- (void)loadImageURL:(NSString *)urlString completion:(void (^)(UIImage *, NSString *))completion {
    if (!urlString || urlString.length == 0) {
        if (completion) completion(nil, urlString);
        return;
    }

    UIImage *cached = [_memCache objectForKey:urlString];
    if (cached) {
        if (completion) completion(cached, urlString);
        return;
    }

    NSString *diskPath = [_diskDir stringByAppendingPathComponent:[LCSGHashString(urlString) stringByAppendingPathExtension:@"img"]];

    dispatch_async(_syncQueue, ^{
        if ([[NSFileManager defaultManager] fileExistsAtPath:diskPath]) {
            NSData *data = [NSData dataWithContentsOfFile:diskPath];
            UIImage *img = data ? [self thumbnailFromData:data] : nil;
            if (img) {
                [self->_memCache setObject:img forKey:urlString
                                      cost:(NSUInteger)(img.size.width * img.scale * img.size.height * img.scale * 4)];
                if (data.length > 64 * 1024) {
                    [UIImagePNGRepresentation(img) writeToFile:diskPath atomically:YES];
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(img, urlString);
                });
                return;
            }
        }

        NSMutableArray *callbacks = self->_inflight[urlString];
        if (callbacks) {
            if (completion) [callbacks addObject:[completion copy]];
            return;
        }
        callbacks = [NSMutableArray array];
        if (completion) [callbacks addObject:[completion copy]];
        self->_inflight[urlString] = callbacks;

        NSURL *url = [NSURL URLWithString:urlString];
        if (!url) {
            NSArray *cbs = [self->_inflight[urlString] copy];
            [self->_inflight removeObjectForKey:urlString];
            dispatch_async(dispatch_get_main_queue(), ^{
                for (void (^cb)(UIImage *, NSString *) in cbs) cb(nil, urlString);
            });
            return;
        }

        NSString *scheme = url.scheme.lowercaseString;
        if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) {
            NSArray *cbs = [self->_inflight[urlString] copy];
            [self->_inflight removeObjectForKey:urlString];
            dispatch_async(dispatch_get_main_queue(), ^{
                for (void (^cb)(UIImage *, NSString *) in cbs) cb(nil, urlString);
            });
            return;
        }
        NSURLSessionDataTask *task = [self->_session dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            UIImage *img = nil;
            NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            // Never cache an error page's placeholder image (it
            // would stick in the disk cache forever), and cap the
            // download: icons are thumbnails, not multi-MB files.
            if (data.length > 0 && data.length <= 5 * 1024 * 1024 && !error &&
                (status == 0 || (status >= 200 && status < 300))) {
                img = [self thumbnailFromData:data];
                if (img) {
                    [self->_memCache setObject:img forKey:urlString
                                          cost:(NSUInteger)(img.size.width * img.scale * img.size.height * img.scale * 4)];
                    [UIImagePNGRepresentation(img) writeToFile:diskPath atomically:YES];
                }
            }
            dispatch_async(self->_syncQueue, ^{
                NSArray *cbs = [self->_inflight[urlString] copy];
                [self->_inflight removeObjectForKey:urlString];
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (void (^cb)(UIImage *, NSString *) in cbs) cb(img, urlString);
                });
            });
        }];
        [task resume];
    });
}

@end

#pragma mark - Source data (bridged to LCAppUpdater's service)

// 1.5.18: LCSourceGrid's original data layer (UserDefaults scraping plus its
// own download/cache under Caches/LCSourceGridRepos) is replaced by
// LCUpdaterService. The grid now shares the same on-disk source cache as
// LiveContainer and the plugin's own pages, gets the TTL, and uses the same
// AltStore parser — one fetch, three views.

@interface LCSGSourceManager : NSObject
@property (nonatomic, strong) NSMutableArray<LCSGSourceRepo *> *repos;
@property (nonatomic, strong) NSMutableArray<NSString *> *diagnosticNotes;
@property (nonatomic, strong) NSDictionary<NSString *, NSString *> *installedVersionByBundleID;
+ (instancetype)shared;
- (void)reloadAllSourcesForceNetwork:(BOOL)forceNetwork onUpdate:(void (^)(void))onUpdate;
- (void)rebuildFromSnapshot:(LCUpdaterSnapshot *)snapshot
                 generation:(NSUInteger)generation;
- (void)rebuildFromSnapshotAsync:(LCUpdaterSnapshot *)snapshot completion:(void (^)(void))completion;
- (NSError *)addCustomSourceURL:(NSString *)urlString;
- (void)installAppWithDownloadURL:(NSString *)downloadURL fromVC:(UIViewController *)vc;
- (void)installApp:(LCSGAppItem *)app downloadURL:(NSString *)downloadURL version:(NSString *)version;
@end

static NSString *LCSGISO8601(NSDate *date) {
    if (!date) {
        return @"";
    }
    // Perf: this runs once per app while mapping a snapshot (a big source
    // is ~23k apps) and NSISO8601DateFormatter stringFromDate: is slow
    // enough to dominate that mapping. Same output as
    // NSISO8601DateFormatWithInternetDateTime in UTC
    // ("yyyy-MM-dd'T'HH:mm:ssZ"), formatted directly; callers only take
    // the yyyy-MM-dd prefix and compare the strings for date sorting.
    time_t t = (time_t)[date timeIntervalSince1970];
    struct tm tmv;
    if (!gmtime_r(&t, &tmv)) {
        return @"";
    }
    char buf[32];
    if (strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%SZ", &tmv) == 0) {
        return @"";
    }
    return [NSString stringWithUTF8String:buf] ?: @"";
}

/// GitHub tags are usually "v1.2.3"; the grid prefixes versions with "v"
/// itself, so strip the tag prefix once here.
static NSString *LCSGVersionText(NSString *raw) {
    if (raw.length > 1 && ([raw hasPrefix:@"v"] || [raw hasPrefix:@"V"])) {
        unichar second = [raw characterAtIndex:1];
        if (second >= '0' && second <= '9') {
            return [raw substringFromIndex:1];
        }
    }
    return raw ?: @"";
}

static LCSGAppItem *LCSGAppFromSourceApp(LCSourceApp *app) {
    LCSourceVersion *latest = app.latestVersion; // nil = only pre-releases; not pushed
    if (!latest || (!latest.downloadURL && !app.locked)) {
        return nil;
    }
    LCSGAppItem *item = [[LCSGAppItem alloc] init];
    item.name = app.name ?: @"";
    item.bundleIdentifier = app.bundleIdentifier ?: @"";
    item.developerName = app.developerName ?: @"";
    item.subtitle = app.subtitle.length ? app.subtitle : @"";
    item.tintColorHex = app.tintColorHex ?: @"";
    item.localizedDescription = latest.localizedDescription ?: @"";
    item.iconURL = app.iconURL.absoluteString ?: @"";
    item.version = LCSGVersionText(latest.version);
    item.versionDate = LCSGISO8601(latest.releaseDate);
    item.downloadURL = latest.downloadURL.absoluteString ?: @"";
    item.size = latest.size.longLongValue;
    item.sourceName = app.sourceName ?: @"";
    item.sourceURL = app.sourceURL.absoluteString ?: @"";
    item.sourceApp = app; // versions map lazily from here
    item.locked = app.locked;
    item.category = app.category ?: @"";
    item.unlockURL = app.unlockURL.absoluteString ?: @"";
    item.payURL = app.payURL.absoluteString ?: @"";
    item.searchIndexText = app.searchIndexText
        ?: [[@[item.name, item.bundleIdentifier, item.subtitle, item.sourceName,
               item.category]
             componentsJoinedByString:@"\n"] lowercaseString];
    return item;
}

static LCSGSourceRepo *LCSGRepoFromStatus(LCSourceStatus *status) {
    LCSGSourceRepo *repo = [[LCSGSourceRepo alloc] init];
    repo.url = status.url.absoluteString.length ? status.url.absoluteString : (status.gitHubFullName ?: @"");
    repo.name = status.name.length ? status.name : repo.url;
    repo.iconURL = status.apps.firstObject.iconURL.absoluteString ?: @"";
    repo.errorMessage = status.errorMessage;
    repo.isLoading = NO;
    NSMutableArray<LCSGAppItem *> *apps = [NSMutableArray array];
    for (LCSourceApp *app in status.sortedApps ?: status.apps) {
        LCSGAppItem *mapped = LCSGAppFromSourceApp(app);
        if (mapped) {
            [apps addObject:mapped];
        }
    }
    repo.apps = apps;
    NSString *when = status.lastRefresh ? LCSGISO8601(status.lastRefresh) : @"";
    if (when.length >= 10) {
        repo.subtitle = [NSString stringWithFormat:@"%lu 个应用 · %@", (unsigned long)apps.count, [when substringToIndex:10]];
    } else {
        repo.subtitle = [NSString stringWithFormat:@"%lu 个应用", (unsigned long)apps.count];
    }
    if (status.usedCache && status.errorMessage.length) {
        repo.subtitle = [repo.subtitle stringByAppendingString:@" · 缓存"];
    }
    return repo;
}

@implementation LCSGSourceManager {
    // Mapped repo per snapshot status object: a status reused across
    // snapshots (TTL hit / not yet refreshed) keeps its mapped repo, so
    // an incremental publish only re-maps the source that changed.
    NSMutableDictionary<NSValue *, LCSGSourceRepo *> *_repoByStatus;
    // Retains the status objects _repoByStatus is keyed by pointer:
    // without this a deallocated status's address can be reused by
    // a new status, which then hits the old status's mapped repo.
    NSMutableDictionary<NSValue *, LCSourceStatus *> *_statusByPointer;
    NSUInteger _rebuildGeneration;
    // Guards _rebuildGeneration/_lastRebuiltSnapshot only, held
    // briefly; the mapping itself runs under @synchronized(self),
    // which the main thread must never wait on.
    NSLock *_generationLock;
    // Last snapshot actually mapped; entry paths hand the same snapshot
    // in twice (cached first paint + refresh completion), and re-mapping
    // a ~23k-app source for the identical snapshot is pure waste.
    __weak LCUpdaterSnapshot *_lastRebuiltSnapshot;
}

+ (instancetype)shared {
    static LCSGSourceManager *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[LCSGSourceManager alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _repos = [NSMutableArray array];
        _diagnosticNotes = [NSMutableArray array];
        _repoByStatus = [NSMutableDictionary dictionary];
        _statusByPointer = [NSMutableDictionary dictionary];
        _generationLock = [[NSLock alloc] init];
    }
    return self;
}

- (void)reloadAllSourcesForceNetwork:(BOOL)forceNetwork onUpdate:(void (^)(void))onUpdate {
    __weak typeof(self) weakSelf = self;
    void (^finish)(LCUpdaterSnapshot *) = ^(LCUpdaterSnapshot *snapshot) {
        // Mapping thousands of apps happens off the main thread now.
        [weakSelf rebuildFromSnapshotAsync:snapshot completion:onUpdate];
    };
    if (forceNetwork) {
        [[LCUpdaterService sharedService] refreshAllWithCompletion:finish];
    } else {
        [[LCUpdaterService sharedService] refreshAllIfNeededWithCompletion:finish];
    }
}

- (void)rebuildFromSnapshotAsync:(LCUpdaterSnapshot *)snapshot completion:(void (^)(void))completion {
    // Generation is taken at call time (snapshot order), not when
    // the background mapping starts: concurrent rebuilds on the
    // global queue can finish out of order, and the slower older
    // snapshot must never overwrite the newer one. (This guard
    // used to sit behind LC_BATCH_MASK bit 64, which the shipped
    // mask 61 leaves off, so it never ran.)
    [_generationLock lock];
    BOOL duplicate = snapshot && snapshot == _lastRebuiltSnapshot &&
        self.repos.count > 0;
    NSUInteger generation = duplicate ? _rebuildGeneration
                                      : ++_rebuildGeneration;
    [_generationLock unlock];
    if (duplicate) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self rebuildFromSnapshot:snapshot generation:generation];
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
    });
}

/// Builds into locals, then swaps on the main queue, so the grid never
/// reads a half-rebuilt repo list. Safe to call from any queue.
- (void)rebuildFromSnapshot:(LCUpdaterSnapshot *)snapshot
                 generation:(NSUInteger)generation {
    [_generationLock lock];
    BOOL superseded = generation != _rebuildGeneration;
    [_generationLock unlock];
    if (superseded) {
        return; // a newer snapshot is already queued/mapping
    }
    NSMutableDictionary<NSString *, NSString *> *installed = [NSMutableDictionary dictionary];
    for (LCInstalledApp *app in snapshot.installedApps) {
        if (app.bundleIdentifier.length && app.version.length) installed[app.bundleIdentifier] = app.version;
    }
    NSMutableArray<LCSGSourceRepo *> *repos = [NSMutableArray array];
    NSMutableDictionary<NSValue *, LCSGSourceRepo *> *cache = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSValue *, LCSourceStatus *> *statusCache = [NSMutableDictionary dictionary];
    NSArray<LCSourceStatus *> *statuses = snapshot.browseStatuses
        ?: [(snapshot.jsonStatuses ?: @[]) arrayByAddingObjectsFromArray:snapshot.gitHubStatuses ?: @[]];
    @synchronized (self) {
        for (LCSourceStatus *status in statuses) {
            NSValue *key = [NSValue valueWithPointer:(__bridge const void *)status];
            LCSGSourceRepo *repo = _repoByStatus[key];
            if (!repo) {
                repo = LCSGRepoFromStatus(status);
            }
            cache[key] = repo;
            statusCache[key] = status; // retain: pointer-key ABA guard
            [repos addObject:repo];
        }
        _repoByStatus = cache; // prune statuses that left the snapshot
        _statusByPointer = statusCache;
    }
    NSMutableArray<NSString *> *notes = [NSMutableArray array];
    NSUInteger appCount = 0;
    for (LCSGSourceRepo *repo in repos) {
        appCount += repo.apps.count;
        if (repo.errorMessage.length) {
            [notes addObject:[NSString stringWithFormat:@"%@：%@", repo.name, repo.errorMessage]];
        }
    }
    [notes insertObject:[NSString stringWithFormat:@"%lu 个源 · %lu 个应用 · 数据时间 %@",
                                       (unsigned long)repos.count,
                                       (unsigned long)appCount,
                                       LCSGISO8601(snapshot.refreshedAt)]
                               atIndex:0];
    void (^apply)(void) = ^{
        [self->_generationLock lock];
        if (generation == self->_rebuildGeneration) {
            self.installedVersionByBundleID = installed;
            self.repos = repos;
            self.diagnosticNotes = notes;
            self->_lastRebuiltSnapshot = snapshot;
        }
        [self->_generationLock unlock];
    };
    if ([NSThread isMainThread]) {
        apply();
    } else {
        dispatch_sync(dispatch_get_main_queue(), apply);
    }
}

- (NSError *)addCustomSourceURL:(NSString *)urlString {
    // Auto-detects JSON source vs GitHub repository (owner/repo or link).
    NSError *error = [[LCUpdaterService sharedService] addSourceFromInput:urlString];
    if (error.localizedDescription.length) {
        [self.diagnosticNotes insertObject:error.localizedDescription atIndex:0];
    }
    return error;
}

- (void)installAppWithDownloadURL:(NSString *)downloadURL fromVC:(UIViewController *)vc {
    [self installApp:nil downloadURL:downloadURL version:nil];
}
- (void)installApp:(LCSGAppItem *)app downloadURL:(NSString *)downloadURL version:(NSString *)version {
    NSURL *url = LCSGNormalizeURL(downloadURL) ? [NSURL URLWithString:downloadURL] : nil;
    if (!url) {
        return;
    }
    // Pass identity known at tap time: matching by download URL alone
    // missed (query/escaping/redirect), leaving bundleID empty and
    // autoReplace NO, so LC prompted same-bundle choice and its
    // manual replace failed with "未能移除 <bundle>.app".
    [[LCUpdaterService sharedService] triggerSourceInstallOfURL:url
                                                       bundleID:app.bundleIdentifier
                                                           name:app.name
                                                        iconURL:app.iconURL.length ? [NSURL URLWithString:app.iconURL] : nil
                                                        version:version.length ? version : app.version];
}

@end


#pragma mark - Card palette (源页彩色卡片)

static UIColor *LCSGRGB(CGFloat r, CGFloat g, CGFloat b) {
    return [UIColor colorWithRed:r/255.0 green:g/255.0 blue:b/255.0 alpha:1.0];
}
/// Deterministic pastel card + saturated button pair, rotated by bundle ID hash.
// Shared with the manager's 软件源 tab (LCUpdaterUI.m) so both lists
// use identical card colours.
void LCSGCardPalette(NSString *bundleIdentifier, NSString *tintColorHex, UIColor **bgOut, UIColor **btnOut) {
    static NSArray<NSArray<UIColor *> *> *palette;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        palette = @[
            @[LCSGRGB(163,178,232), LCSGRGB(43,72,196)],   // 蓝紫
            @[LCSGRGB(244,160,205), LCSGRGB(205,35,145)],  // 粉
            @[LCSGRGB(168,160,240), LCSGRGB(74,52,205)],   // 紫
            @[LCSGRGB(214,160,240), LCSGRGB(150,45,205)],  // 亮紫
            @[LCSGRGB(178,226,160), LCSGRGB(92,168,32)],   // 绿
            @[LCSGRGB(240,168,178), LCSGRGB(196,38,62)],   // 红粉
            @[LCSGRGB(160,226,214), LCSGRGB(18,168,140)],  // 青
            @[LCSGRGB(250,214,160), LCSGRGB(224,128,24)],  // 橙
        ];
    });
    UIColor *tint = LCSGColorFromHex(tintColorHex);
    if (tint) {
        *btnOut = tint;
        CGFloat h,s,b,a;
        if ([tint getHue:&h saturation:&s brightness:&b alpha:&a]) {
            *bgOut = [UIColor colorWithHue:h saturation:MIN(s,0.42) brightness:0.92 alpha:1.0];
        } else {
            *bgOut = [tint colorWithAlphaComponent:0.35];
        }
        return;
    }
    NSUInteger hash = 5381;
    for (NSUInteger i = 0; i < bundleIdentifier.length; i++)
        hash = ((hash << 5) + hash) + [bundleIdentifier characterAtIndex:i];
    NSArray<UIColor *> *pair = palette[hash % palette.count];
    *bgOut = pair[0]; *btnOut = pair[1];
}

#pragma mark - UI Cells

// 1. Top Source Filter Pill Cell (Mode A)
@interface LCSGPillCell : UICollectionViewCell
@property (nonatomic, strong) UILabel *titleLabel;
#if (LC_BATCH_MASK & 4)
@property (nonatomic, assign) BOOL pillSelected;
#endif
- (void)configureWithTitle:(NSString *)title selected:(BOOL)selected;
@end

@implementation LCSGPillCell
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.contentView.layer.cornerRadius = 16;
        self.contentView.layer.masksToBounds = YES;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCSGFont(13, UIFontWeightSemibold);
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_titleLabel];
        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:12],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-12],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:6],
            [_titleLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-6]
        ]];
    }
    return self;
}

- (void)configureWithTitle:(NSString *)title selected:(BOOL)selected {
#if (LC_BATCH_MASK & 4)
    if ([_titleLabel.text isEqualToString:title] && _pillSelected == selected &&
        self.contentView.backgroundColor != nil) return;
    _pillSelected = selected;
#endif
    _titleLabel.text = title;
    if (selected) {
        self.contentView.backgroundColor = [[LCATSettingsStore shared] resolvedPrimaryColor];
        _titleLabel.textColor = [UIColor whiteColor];
    } else {
        self.contentView.backgroundColor = [UIColor secondarySystemBackgroundColor];
        _titleLabel.textColor = [UIColor labelColor];
    }
}
@end

// 2. Source Repo Card Cell (Mode B Level 1)
@interface LCSGSourceCardCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *countBadge;
@property (nonatomic, copy) NSString *currentIconURL;
- (void)configureWithRepo:(LCSGSourceRepo *)repo;
@end

@implementation LCSGSourceCardCell
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.contentView.backgroundColor = [UIColor secondarySystemBackgroundColor];
        self.contentView.layer.cornerRadius = 16;
        self.contentView.layer.masksToBounds = YES;

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.layer.cornerRadius = 12;
        _iconView.layer.masksToBounds = YES;
        _iconView.backgroundColor = [UIColor tertiarySystemFillColor];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;

        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = LCSGFont(16, UIFontWeightBold);
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = LCSGFont(12, UIFontWeightRegular);
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.numberOfLines = 2;
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _countBadge = [[UILabel alloc] init];
        _countBadge.font = LCSGFont(12, UIFontWeightSemibold);
        _countBadge.textColor = [[LCATSettingsStore shared] resolvedPrimaryColor];
        _countBadge.backgroundColor = [[[LCATSettingsStore shared] resolvedPrimaryColor] colorWithAlphaComponent:0.12];
        _countBadge.textAlignment = NSTextAlignmentCenter;
        _countBadge.layer.cornerRadius = 11;
        _countBadge.layer.masksToBounds = YES;
        _countBadge.translatesAutoresizingMaskIntoConstraints = NO;

        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:_nameLabel];
        [self.contentView addSubview:_subtitleLabel];
        [self.contentView addSubview:_countBadge];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:14],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:48],
            [_iconView.heightAnchor constraintEqualToConstant:48],

            [_countBadge.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-14],
            [_countBadge.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_countBadge.heightAnchor constraintEqualToConstant:24],
            [_countBadge.widthAnchor constraintGreaterThanOrEqualToConstant:58],

            [_nameLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
            [_nameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_countBadge.leadingAnchor constant:-10],
            [_nameLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:14],

            [_subtitleLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_subtitleLabel.trailingAnchor constraintEqualToAnchor:_countBadge.leadingAnchor constant:-10],
            [_subtitleLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:3],
            [_subtitleLabel.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-10]
        ]];
    }
    return self;
}

- (void)configureWithRepo:(LCSGSourceRepo *)repo {
    _nameLabel.text = repo.name ?: repo.url;
    if (repo.errorMessage.length > 0) {
        _subtitleLabel.text = [NSString stringWithFormat:@"加载失败: %@", repo.errorMessage];
    } else {
        _subtitleLabel.text = repo.subtitle.length > 0 ? repo.subtitle : repo.url;
    }

    if (repo.isLoading) {
        _countBadge.text = @" 加载中 ";
    } else {
        _countBadge.text = [NSString stringWithFormat:@" %lu 个 ", (unsigned long)repo.apps.count];
    }

    self.currentIconURL = repo.iconURL;
    UIImage *cachedIcon = [[LCSGImageLoader shared]
        cachedImageForURLString:repo.iconURL];
    _iconView.image = cachedIcon
        ?: [UIImage systemImageNamed:@"books.vertical.fill"];
    _iconView.tintColor = [[LCATSettingsStore shared] resolvedPrimaryColor];

    if (!cachedIcon && repo.iconURL.length > 0) {
        NSString *targetURL = repo.iconURL;
        __weak typeof(self) weakSelf = self;
        [[LCSGImageLoader shared] loadImageURL:targetURL completion:^(UIImage *image, NSString *u) {
            if (image && [weakSelf.currentIconURL isEqualToString:u]) {
                weakSelf.iconView.image = image;
            }
        }];
    }
}
@end

// 3. App Grid Cell (3-col / 4-col)
@interface LCSGAppGridCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, copy) NSString *currentIconURL;
- (void)configureWithApp:(LCSGAppItem *)app;
@end

@implementation LCSGAppGridCell
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.layer.cornerRadius = 16;
        _iconView.layer.masksToBounds = YES;
        _iconView.backgroundColor = [UIColor secondarySystemBackgroundColor];
        _iconView.layer.borderWidth = 0.5;
        _iconView.layer.borderColor = [[UIColor separatorColor] colorWithAlphaComponent:0.3].CGColor;
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;

        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = LCSGFont(12, UIFontWeightMedium);
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.textAlignment = NSTextAlignmentCenter;
        _nameLabel.numberOfLines = 1;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCSGFont(10, UIFontWeightRegular);
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _versionLabel.textAlignment = NSTextAlignmentCenter;
        _versionLabel.numberOfLines = 1;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;

        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:_nameLabel];
        [self.contentView addSubview:_versionLabel];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4],
            [_iconView.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [_iconView.widthAnchor constraintEqualToAnchor:self.contentView.widthAnchor multiplier:0.78],
            [_iconView.heightAnchor constraintEqualToAnchor:_iconView.widthAnchor],

            [_nameLabel.topAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:5],
            [_nameLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:2],
            [_nameLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-2],

            [_versionLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:1],
            [_versionLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:2],
            [_versionLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-2]
        ]];
    }
    return self;
}

- (void)configureWithApp:(LCSGAppItem *)app {
    _nameLabel.text = app.name;
    _versionLabel.text = app.version.length > 0 ? [NSString stringWithFormat:@"v%@", app.version] : app.sourceName;

    self.currentIconURL = app.iconURL;
    UIImage *cachedIcon = [[LCSGImageLoader shared]
        cachedImageForURLString:app.iconURL];
    _iconView.image = cachedIcon
        ?: [UIImage systemImageNamed:@"app.fill"];
    _iconView.tintColor = LCSGColorFromHex(app.tintColorHex) ?: [UIColor systemGray3Color];

    if (!cachedIcon && app.iconURL.length > 0) {
        NSString *targetURL = app.iconURL;
        __weak typeof(self) weakSelf = self;
        [[LCSGImageLoader shared] loadImageURL:targetURL completion:^(UIImage *image, NSString *u) {
            if (image && [weakSelf.currentIconURL isEqualToString:u]) {
                weakSelf.iconView.image = image;
            }
        }];
    }
}
@end

// 4. App Horizontal Card Cell（彩色染色大圆角卡片，参照用户图）
@interface LCSGAppCardCell : UICollectionViewCell
@property (nonatomic, strong) LCATGlassView *glassView;
@property (nonatomic, copy) NSString *lastGlassKey;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *sourcePillLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *descLabel;
@property (nonatomic, strong) UIButton *duplicateButton;
@property (nonatomic, strong) UIButton *installButton;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, copy) NSString *currentIconURL;
@property (nonatomic, copy) NSString *duplicateText;
@property (nonatomic, copy) void (^onInstallTap)(void);
#if (LC_BATCH_MASK & 2)
@property (nonatomic, strong) LCDownloadRingView *ringView;
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *metaText;
@property (nonatomic, strong) UIColor *ringTint;
#endif
- (void)configureWithApp:(LCSGAppItem *)app installedVersion:(NSString *)installedVersion;
@end

@implementation LCSGAppCardCell
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.contentView.layer.cornerRadius = 24;
        self.contentView.layer.masksToBounds = YES;
        self.contentView.backgroundColor = [UIColor clearColor];
        _glassView = [[LCATGlassView alloc] initWithCornerRadius:24];
        _glassView.interactiveGlass = NO;
        _glassView.enhancedRim = NO; // 去描边：清透液态玻璃不加 rim 高光线
        _glassView.userInteractionEnabled = NO;
        _glassView.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_glassView];
        [NSLayoutConstraint activateConstraints:@[
            [_glassView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_glassView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_glassView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_glassView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor]
        ]];

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.layer.cornerRadius = 14;
        _iconView.layer.masksToBounds = YES;
        _iconView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.5];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;

        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = LCSGFont(16, UIFontWeightBold);
        _nameLabel.textColor = [UIColor colorWithWhite:0.08 alpha:0.95];
        _nameLabel.numberOfLines = 1;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _sourcePillLabel = [[UILabel alloc] init];
        _sourcePillLabel.font = LCSGFont(10, UIFontWeightSemibold);
        _sourcePillLabel.textColor = [UIColor colorWithWhite:0.1 alpha:0.9];
        _sourcePillLabel.backgroundColor = LCSGRGB(139,195,74);
        _sourcePillLabel.layer.cornerRadius = 9;
        _sourcePillLabel.layer.masksToBounds = YES;
        _sourcePillLabel.numberOfLines = 1;
        _sourcePillLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCSGFont(12, UIFontWeightRegular);
        _metaLabel.textColor = [UIColor colorWithWhite:0.15 alpha:0.72];
        _metaLabel.numberOfLines = 1;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _descLabel = [[UILabel alloc] init];
        _descLabel.font = LCSGFont(12, UIFontWeightRegular);
        _descLabel.textColor = [UIColor colorWithWhite:0.15 alpha:0.72];
        _descLabel.numberOfLines = 1;
        _descLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _duplicateButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_duplicateButton setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
        _duplicateButton.accessibilityLabel = @"复制 IPA 直链";
        _duplicateButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_duplicateButton addTarget:self action:@selector(handleCopyTap) forControlEvents:UIControlEventTouchUpInside];

        _installButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_installButton setTitle:@"获取" forState:UIControlStateNormal];
        _installButton.titleLabel.font = LCSGFont(14, UIFontWeightBold);
        [_installButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _installButton.layer.cornerRadius = 16;
        _installButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_installButton addTarget:self action:@selector(handleInstallTap) forControlEvents:UIControlEventTouchUpInside];

        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCSGFont(11, UIFontWeightRegular);
        _versionLabel.textColor = [UIColor colorWithWhite:0.15 alpha:0.65];
        _versionLabel.textAlignment = NSTextAlignmentCenter;
        _versionLabel.numberOfLines = 1;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;

#if (LC_BATCH_MASK & 2)
        // Progress ring is created lazily on first active download
        // (ensureRingView): building one in every cell init was on
        // the shared crash path of all A/B/C variants.
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(refreshDownloadState)
                name:LCDownloadProgressDidChangeNotification object:nil];
#endif

        for (UIView *v in @[_iconView, _nameLabel, _sourcePillLabel, _metaLabel, _descLabel,
                            _duplicateButton, _installButton, _versionLabel]) {
            [self.contentView addSubview:v];
        }

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:12],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:56],
            [_iconView.heightAnchor constraintEqualToConstant:56],

            [_installButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-14],
            [_installButton.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:20],
            [_installButton.widthAnchor constraintEqualToConstant:68],
            [_installButton.heightAnchor constraintEqualToConstant:32],

            [_versionLabel.topAnchor constraintEqualToAnchor:_installButton.bottomAnchor constant:3],
            [_versionLabel.leadingAnchor constraintEqualToAnchor:_installButton.leadingAnchor],
            [_versionLabel.trailingAnchor constraintEqualToAnchor:_installButton.trailingAnchor],

            [_duplicateButton.trailingAnchor constraintEqualToAnchor:_installButton.leadingAnchor constant:-10],
            [_duplicateButton.centerYAnchor constraintEqualToAnchor:_installButton.centerYAnchor],
            [_duplicateButton.widthAnchor constraintEqualToConstant:26],
            [_duplicateButton.heightAnchor constraintEqualToConstant:26],

            [_nameLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
            [_nameLabel.trailingAnchor constraintEqualToAnchor:_duplicateButton.leadingAnchor constant:-8],
            [_nameLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:10],

            [_sourcePillLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_sourcePillLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_duplicateButton.leadingAnchor constant:-8],
            [_sourcePillLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:4],
            [_sourcePillLabel.heightAnchor constraintEqualToConstant:16],

            [_metaLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_metaLabel.trailingAnchor constraintEqualToAnchor:_duplicateButton.leadingAnchor constant:-8],
            [_metaLabel.topAnchor constraintEqualToAnchor:_sourcePillLabel.bottomAnchor constant:5],

            [_descLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_descLabel.trailingAnchor constraintEqualToAnchor:_duplicateButton.leadingAnchor constant:-8],
            [_descLabel.topAnchor constraintEqualToAnchor:_metaLabel.bottomAnchor constant:3]
        ]];
    }
    return self;
}

#if (LC_BATCH_MASK & 2)
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self
        name:LCDownloadProgressDidChangeNotification object:nil];
}
#endif
- (void)handleInstallTap {
    if (self.onInstallTap) self.onInstallTap();
}

#if (LC_BATCH_MASK & 2)
- (void)handleRingTap {
    // Only the active download's ring pauses/resumes (vaeann).
    LCDownloadProgressManager *mgr = [LCDownloadProgressManager sharedManager];
    if ([mgr phaseForBundleID:self.bundleID] == LCDownloadPhaseDownloading) {
        [mgr togglePause];
    }
}

- (LCDownloadRingView *)ensureRingView {
    if (!_ringView) {
        _ringView = [[LCDownloadRingView alloc] init];
        _ringView.translatesAutoresizingMaskIntoConstraints = NO;
        [_ringView addTarget:self action:@selector(handleRingTap)
            forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_ringView];
        [NSLayoutConstraint activateConstraints:@[
            [_ringView.centerXAnchor constraintEqualToAnchor:_installButton.centerXAnchor],
            [_ringView.centerYAnchor constraintEqualToAnchor:_installButton.centerYAnchor],
            [_ringView.widthAnchor constraintEqualToConstant:44],
            [_ringView.heightAnchor constraintEqualToConstant:44]
        ]];
    }
    return _ringView;
}
- (void)refreshDownloadState {
    LCDownloadProgressManager *mgr = [LCDownloadProgressManager sharedManager];
    LCDownloadPhase phase = [mgr phaseForBundleID:self.bundleID];
    BOOL active = phase != LCDownloadPhaseNone;
    if (active) { [self ensureRingView]; }
    self.ringView.hidden = !active;
    self.installButton.hidden = active;
    if (!active) {
        if (self.metaText) self.metaLabel.text = self.metaText;
        return;
    }
    self.ringView.phase = phase;
    self.ringView.progress = mgr.progress;
    self.ringView.paused = mgr.paused;
    if (self.ringTint) self.ringView.ringTint = self.ringTint;
    // Status line replaces the version/date line while in pipeline.
    self.metaLabel.text = phase == LCDownloadPhaseQueued
        ? @"等待下载" : mgr.statusText;
}
#endif

- (void)handleCopyTap {
    if (self.duplicateText.length) {
        [UIPasteboard generalPasteboard].string = self.duplicateText;
        [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
        // 反馈：顶部弹出玻璃胶囊「✓ 已复制」，约 1.5 秒后消失
        if (self.window) {
            [LCATToastBannerView showCopiedInView:self.window];
        }
        // 反馈：图标变勾，1.2 秒后恢复
        [_duplicateButton setImage:[UIImage systemImageNamed:@"checkmark"] forState:UIControlStateNormal];
        _duplicateButton.accessibilityLabel = @"已复制";
        NSString *copied = self.duplicateText;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([weakSelf.duplicateText isEqualToString:copied]) {
                [weakSelf.duplicateButton setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
                weakSelf.duplicateButton.accessibilityLabel = @"复制 IPA 直链";
            }
        });
    }
}

- (void)configureWithApp:(LCSGAppItem *)app installedVersion:(NSString *)installedVersion {
    _nameLabel.text = app.name;
    _sourcePillLabel.text = app.sourceName.length ? [NSString stringWithFormat:@"  %@  ", app.sourceName] : nil;
    _sourcePillLabel.hidden = app.sourceName.length == 0;

    NSMutableArray *parts = [NSMutableArray array];
    if (app.versionDate.length >= 10) [parts addObject:[app.versionDate substringToIndex:10]];
    if (app.size > 0) [parts addObject:LCSGFormatByteSize(app.size)];
    _metaLabel.text = [parts componentsJoinedByString:@" · "];
#if (LC_BATCH_MASK & 2)
    self.metaText = _metaLabel.text;
    self.bundleID = app.bundleIdentifier;
#endif
    // 简介优先源的 subtitle，其次版本说明，最后开发者名降级
    _descLabel.text = app.subtitle.length ? app.subtitle
        : (app.localizedDescription.length ? app.localizedDescription : app.developerName);
    _versionLabel.text = app.version;
    self.duplicateText = app.downloadURL;
    [_duplicateButton setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
    _duplicateButton.accessibilityLabel = @"复制 IPA 直链";
    _duplicateButton.hidden = app.downloadURL.length == 0;

    BOOL hasUpdate = installedVersion.length && app.version.length &&
        LCVersionIsOlder(installedVersion, nil, app.version, nil);
    [_installButton setTitle:app.locked ? @"解锁" : (hasUpdate ? @"更新" : @"获取") forState:UIControlStateNormal];

    UIColor *bg = nil, *btn = nil;
    LCSGCardPalette(app.bundleIdentifier, app.tintColorHex, &bg, &btn);
    BOOL dark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    // Key on the actual tint too: bundleID alone (empty string for
    // some apps, same bundle from another source with a different
    // tint) reused the previous cell's glass colour.
    NSString *glassKey = [NSString stringWithFormat:@"%@|%@|%@|%d",
        app.bundleIdentifier.length ? app.bundleIdentifier : (app.name ?: @""),
        app.tintColorHex ?: @"", bg, dark];
    if (![glassKey isEqualToString:self.lastGlassKey]) {
        self.lastGlassKey = glassKey;
        [_glassView applyThemeWithTint:bg borderColor:nil opacity:0.5 isDark:dark
                          glassEnabled:YES preferNativeGlass:YES glassIntensity:0.75];
        _glassView.layer.borderWidth = 0; // 去描边
        _glassView.layer.borderColor = nil;
    }
    UIColor *actionTint = app.locked
        ? [UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0]
        : btn;
    _installButton.backgroundColor = [actionTint colorWithAlphaComponent:app.locked ? 0.14 : 0.18];
    _installButton.layer.borderWidth = 0; // 去描边
    _installButton.layer.borderColor = nil;
    [_installButton setTitleColor:actionTint forState:UIControlStateNormal];
    [_installButton setTitleColor:actionTint forState:UIControlStateHighlighted];
    _sourcePillLabel.backgroundColor = [btn colorWithAlphaComponent:0.15];
    _duplicateButton.tintColor = [btn colorWithAlphaComponent:0.85];
    _iconView.tintColor = btn;
#if (LC_BATCH_MASK & 2)
    self.ringTint = btn;
    [self refreshDownloadState];
#endif

    self.currentIconURL = app.iconURL;
    UIImage *cachedIcon = [[LCSGImageLoader shared]
        cachedImageForURLString:app.iconURL];
    _iconView.image = cachedIcon
        ?: [UIImage systemImageNamed:@"app.fill"];
    if (!cachedIcon && app.iconURL.length > 0) {
        NSString *targetURL = app.iconURL;
        __weak typeof(self) weakSelf = self;
        [[LCSGImageLoader shared] loadImageURL:targetURL completion:^(UIImage *image, NSString *u) {
            if (image && [weakSelf.currentIconURL isEqualToString:u]) {
                weakSelf.iconView.image = image;
            }
        }];
    }
}
@end


// 4b. App Two-Column Card Cell（两列卡片，参照用户第四张图）
@interface LCSGAppTwoColCardCell : UICollectionViewCell
@property (nonatomic, strong) LCATGlassView *glassView;
@property (nonatomic, copy) NSString *lastGlassKey;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *sourcePillLabel;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UIButton *installButton;
@property (nonatomic, copy) NSString *currentIconURL;
@property (nonatomic, strong) LCSGAppItem *lastApp;
@property (nonatomic, copy) NSString *lastInstalledVersion;
@property (nonatomic, copy) void (^onInstallTap)(void);
- (void)configureWithApp:(LCSGAppItem *)app installedVersion:(NSString *)installedVersion;
@end

@implementation LCSGAppTwoColCardCell
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.contentView.layer.cornerRadius = 20;
        self.contentView.layer.masksToBounds = YES;
        self.contentView.backgroundColor = [UIColor clearColor];
        _glassView = [[LCATGlassView alloc] initWithCornerRadius:20];
        _glassView.interactiveGlass = NO;
        _glassView.enhancedRim = NO; // 去描边：清透液态玻璃不加 rim 高光线
        _glassView.userInteractionEnabled = NO;
        _glassView.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_glassView];
        [NSLayoutConstraint activateConstraints:@[
            [_glassView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_glassView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_glassView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_glassView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor]
        ]];

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.layer.cornerRadius = 14;
        _iconView.layer.masksToBounds = YES;
        _iconView.backgroundColor = [UIColor tertiarySystemFillColor];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;

        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = LCSGFont(15, UIFontWeightBold);
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.numberOfLines = 1;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCSGFont(11, UIFontWeightRegular);
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        _metaLabel.numberOfLines = 1;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _sourcePillLabel = [[UILabel alloc] init];
        _sourcePillLabel.font = LCSGFont(10, UIFontWeightSemibold);
        _sourcePillLabel.textColor = [UIColor whiteColor];
        _sourcePillLabel.layer.cornerRadius = 8;
        _sourcePillLabel.layer.masksToBounds = YES;
        _sourcePillLabel.numberOfLines = 1;
        _sourcePillLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCSGFont(11, UIFontWeightRegular);
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _versionLabel.textAlignment = NSTextAlignmentCenter;
        _versionLabel.numberOfLines = 1;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _installButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_installButton setTitle:@"获取" forState:UIControlStateNormal];
        _installButton.titleLabel.font = LCSGFont(14, UIFontWeightBold);
        [_installButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _installButton.layer.cornerRadius = 16;
        _installButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_installButton addTarget:self action:@selector(handleInstallTap) forControlEvents:UIControlEventTouchUpInside];

        for (UIView *v in @[_iconView, _nameLabel, _metaLabel, _sourcePillLabel, _versionLabel, _installButton]) {
            [self.contentView addSubview:v];
        }
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:12],
            [_iconView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:14],
            [_iconView.widthAnchor constraintEqualToConstant:52],
            [_iconView.heightAnchor constraintEqualToConstant:52],

            [_versionLabel.topAnchor constraintEqualToAnchor:_iconView.bottomAnchor constant:5],
            [_versionLabel.leadingAnchor constraintEqualToAnchor:_iconView.leadingAnchor],
            [_versionLabel.trailingAnchor constraintEqualToAnchor:_iconView.trailingAnchor],

            [_nameLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:10],
            [_nameLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-10],
            [_nameLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:12],

            [_metaLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_metaLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-10],
            [_metaLabel.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:4],

            [_sourcePillLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_sourcePillLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.contentView.trailingAnchor constant:-10],
            [_sourcePillLabel.topAnchor constraintEqualToAnchor:_metaLabel.bottomAnchor constant:6],
            [_sourcePillLabel.heightAnchor constraintEqualToConstant:17],

            [_installButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-12],
            [_installButton.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-12],
            [_installButton.widthAnchor constraintEqualToConstant:72],
            [_installButton.heightAnchor constraintEqualToConstant:32]
        ]];
    }
    return self;
}

- (void)handleInstallTap {
    if (self.onInstallTap) self.onInstallTap();
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (self.lastApp && previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [self configureWithApp:self.lastApp installedVersion:self.lastInstalledVersion];
    }
}

- (void)configureWithApp:(LCSGAppItem *)app installedVersion:(NSString *)installedVersion {
    self.lastApp = app;
    self.lastInstalledVersion = installedVersion;
    _nameLabel.text = app.name;
    NSMutableArray *parts = [NSMutableArray array];
    if (app.versionDate.length >= 10) [parts addObject:[app.versionDate substringWithRange:NSMakeRange(5, 5)]];
    if (app.size > 0) [parts addObject:LCSGFormatByteSize(app.size)];
    _metaLabel.text = [parts componentsJoinedByString:@" · "];
    _sourcePillLabel.text = app.sourceName.length ? [NSString stringWithFormat:@"  %@  ", app.sourceName] : nil;
    _sourcePillLabel.hidden = app.sourceName.length == 0;
    _versionLabel.text = app.version;

    BOOL hasUpdate = installedVersion.length && app.version.length &&
        LCVersionIsOlder(installedVersion, nil, app.version, nil);
    [_installButton setTitle:app.locked ? @"解锁" : (hasUpdate ? @"更新" : @"获取") forState:UIControlStateNormal];

    UIColor *bg = nil, *btn = nil;
    LCSGCardPalette(app.bundleIdentifier, app.tintColorHex, &bg, &btn);
    BOOL dark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    if (dark) {
        CGFloat h, sat, bri, a;
        if ([bg getHue:&h saturation:&sat brightness:&bri alpha:&a]) {
            bg = [UIColor colorWithHue:h saturation:MIN(sat + 0.15, 0.65) brightness:0.22 alpha:1.0];
        }
    }
    // Key on the actual tint too: bundleID alone (empty string for
    // some apps, same bundle from another source with a different
    // tint) reused the previous cell's glass colour.
    NSString *glassKey = [NSString stringWithFormat:@"%@|%@|%@|%d",
        app.bundleIdentifier.length ? app.bundleIdentifier : (app.name ?: @""),
        app.tintColorHex ?: @"", bg, dark];
    if (![glassKey isEqualToString:self.lastGlassKey]) {
        self.lastGlassKey = glassKey;
        [_glassView applyThemeWithTint:bg borderColor:nil opacity:0.5 isDark:dark
                          glassEnabled:YES preferNativeGlass:YES glassIntensity:0.75];
        _glassView.layer.borderWidth = 0; // 去描边
        _glassView.layer.borderColor = nil;
    }
    UIColor *actionTint = app.locked
        ? [UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0]
        : btn;
    _installButton.backgroundColor = [actionTint colorWithAlphaComponent:app.locked ? 0.14 : 0.18];
    _installButton.layer.borderWidth = 0; // 去描边
    _installButton.layer.borderColor = nil;
    [_installButton setTitleColor:actionTint forState:UIControlStateNormal];
    [_installButton setTitleColor:actionTint forState:UIControlStateHighlighted];
    _sourcePillLabel.backgroundColor = [btn colorWithAlphaComponent:0.15];
    _sourcePillLabel.textColor = dark ? [UIColor whiteColor] : btn;
    _iconView.tintColor = btn;

    self.currentIconURL = app.iconURL;
    UIImage *cachedIcon = [[LCSGImageLoader shared]
        cachedImageForURLString:app.iconURL];
    _iconView.image = cachedIcon
        ?: [UIImage systemImageNamed:@"app.fill"];
    if (!cachedIcon && app.iconURL.length > 0) {
        NSString *targetURL = app.iconURL;
        __weak typeof(self) weakSelf = self;
        [[LCSGImageLoader shared] loadImageURL:targetURL completion:^(UIImage *image, NSString *u) {
            if (image && [weakSelf.currentIconURL isEqualToString:u]) {
                weakSelf.iconView.image = image;
            }
        }];
    }
}
@end

#pragma mark - App Detail & Version Picker Sheet

@interface LCSGAppDetailViewController : UIViewController
@property (nonatomic, strong) LCSGAppItem *app;
@end

@implementation LCSGAppDetailViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-20],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-30]
    ]];

    // Header Row
    UIStackView *header = [[UIStackView alloc] init];
    header.axis = UILayoutConstraintAxisHorizontal;
    header.spacing = 14;
    header.alignment = UIStackViewAlignmentCenter;

    UIImageView *iconView = [[UIImageView alloc] init];
    iconView.contentMode = UIViewContentModeScaleAspectFill;
    iconView.layer.cornerRadius = 16;
    iconView.layer.masksToBounds = YES;
    iconView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    UIImage *cachedIcon = [[LCSGImageLoader shared]
        cachedImageForURLString:self.app.iconURL];
    iconView.image = cachedIcon
        ?: [UIImage systemImageNamed:@"app.fill"];
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    [iconView.widthAnchor constraintEqualToConstant:68].active = YES;
    [iconView.heightAnchor constraintEqualToConstant:68].active = YES;
    if (!cachedIcon && self.app.iconURL.length > 0) {
        [[LCSGImageLoader shared] loadImageURL:self.app.iconURL completion:^(UIImage *image, NSString *u) {
            if (image) iconView.image = image;
        }];
    }

    UIStackView *titleCol = [[UIStackView alloc] init];
    titleCol.axis = UILayoutConstraintAxisVertical;
    titleCol.spacing = 4;

    UILabel *nameLbl = [[UILabel alloc] init];
    nameLbl.text = self.app.name;
    nameLbl.font = LCSGFont(20, UIFontWeightBold);
    nameLbl.numberOfLines = 2;

    UILabel *subLbl = [[UILabel alloc] init];
    subLbl.text = [NSString stringWithFormat:@"%@ · %@", self.app.developerName.length > 0 ? self.app.developerName : self.app.sourceName, self.app.bundleIdentifier];
    subLbl.font = LCSGFont(12, UIFontWeightRegular);
    subLbl.textColor = [UIColor secondaryLabelColor];
    subLbl.numberOfLines = 2;

    [titleCol addArrangedSubview:nameLbl];
    [titleCol addArrangedSubview:subLbl];

    [header addArrangedSubview:iconView];
    [header addArrangedSubview:titleCol];
    [stack addArrangedSubview:header];

    // Primary Install Button + Copy Link Button
    UIStackView *btnRow = [[UIStackView alloc] init];
    btnRow.axis = UILayoutConstraintAxisHorizontal;
    btnRow.spacing = 10;
    btnRow.distribution = UIStackViewDistributionFillEqually;

    UIButton *installBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    NSString *btnTitle = self.app.locked ? @"解锁"
        : (self.app.version.length > 0 ? [NSString stringWithFormat:@"安装 v%@", self.app.version] : @"立即安装");
    [installBtn setTitle:btnTitle forState:UIControlStateNormal];
    UIColor *unlockRed = [UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0];
    [installBtn setTitleColor:self.app.locked ? unlockRed : [UIColor whiteColor]
                     forState:UIControlStateNormal];
    [installBtn setTitleColor:self.app.locked ? unlockRed : [UIColor whiteColor]
                     forState:UIControlStateHighlighted];
    installBtn.titleLabel.font = LCSGFont(15, UIFontWeightBold);
    installBtn.backgroundColor = self.app.locked
        ? [unlockRed colorWithAlphaComponent:0.14]
        : [[LCATSettingsStore shared] resolvedPrimaryColor]; // 详情下载按钮跟主题主色（列表获取按钮除外不改）
    installBtn.layer.cornerRadius = 12;
    [installBtn.heightAnchor constraintEqualToConstant:44].active = YES;
    [installBtn addTarget:self action:@selector(tapInstallLatest) forControlEvents:UIControlEventTouchUpInside];

    UIButton *copyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [copyBtn setTitle:self.app.downloadURL.length ? @"复制 IPA 直链" : @"暂无直链"
             forState:UIControlStateNormal];
    copyBtn.enabled = self.app.downloadURL.length > 0;
    copyBtn.titleLabel.font = LCSGFont(14, UIFontWeightSemibold);
    copyBtn.backgroundColor = [UIColor secondarySystemBackgroundColor];
    copyBtn.layer.cornerRadius = 12;
    [copyBtn.heightAnchor constraintEqualToConstant:44].active = YES;
    [copyBtn addTarget:self action:@selector(tapCopyURL) forControlEvents:UIControlEventTouchUpInside];

    [btnRow addArrangedSubview:installBtn];
    [btnRow addArrangedSubview:copyBtn];
    [stack addArrangedSubview:btnRow];

    // Description
    NSString *descText = self.app.localizedDescription.length > 0 ? self.app.localizedDescription : self.app.subtitle;
    if (descText.length > 0) {
        UILabel *descTitle = [[UILabel alloc] init];
        descTitle.text = @"应用简介";
        descTitle.font = LCSGFont(15, UIFontWeightBold);
        [stack addArrangedSubview:descTitle];

        UILabel *descLbl = [[UILabel alloc] init];
        descLbl.text = descText;
        LCUpdaterMaybeTranslateText(descText, ^(NSString *translated) {
            descLbl.text = translated;
        });
        descLbl.font = LCSGFont(14, UIFontWeightRegular);
        descLbl.textColor = [UIColor secondaryLabelColor];
        descLbl.numberOfLines = 0;
        [stack addArrangedSubview:descLbl];
    }

    // Version History
    if (self.app.versions.count > 0) {
        UILabel *verTitle = [[UILabel alloc] init];
        verTitle.text = [NSString stringWithFormat:@"可用版本 (%lu)", (unsigned long)self.app.versions.count];
        verTitle.font = LCSGFont(15, UIFontWeightBold);
        [stack addArrangedSubview:verTitle];

        NSUInteger maxShow = MIN(self.app.versions.count, (NSUInteger)30);
        for (NSUInteger i = 0; i < maxShow; i++) {
            LCSGAppVersion *v = self.app.versions[i];
            UIView *row = [[UIView alloc] init];
            row.backgroundColor = [UIColor secondarySystemBackgroundColor];
            row.layer.cornerRadius = 12;
            row.translatesAutoresizingMaskIntoConstraints = NO;

            UILabel *vLbl = [[UILabel alloc] init];
            NSString *sizeStr = LCSGFormatByteSize(v.size);
            NSString *dateShort = v.date.length >= 10 ? [v.date substringToIndex:10] : (v.date ?: @"");
            vLbl.text = [NSString stringWithFormat:@"v%@  %@  %@", v.version ?: @"?", dateShort, sizeStr];
            vLbl.font = LCSGFont(13, UIFontWeightSemibold);
            vLbl.translatesAutoresizingMaskIntoConstraints = NO;

            UIButton *vBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            BOOL versionLocked = self.app.locked && v.downloadURL.length == 0;
            [vBtn setTitle:versionLocked ? @"解锁" : @"安装" forState:UIControlStateNormal];
            if (versionLocked) {
                UIColor *red = [UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0];
                [vBtn setTitleColor:red forState:UIControlStateNormal];
                [vBtn setTitleColor:red forState:UIControlStateHighlighted];
            }
            vBtn.titleLabel.font = LCSGFont(12, UIFontWeightBold);
            vBtn.tag = (NSInteger)i;
            [vBtn addTarget:self action:@selector(tapInstallVersion:) forControlEvents:UIControlEventTouchUpInside];
            vBtn.translatesAutoresizingMaskIntoConstraints = NO;

            [row addSubview:vLbl];
            [row addSubview:vBtn];
            [NSLayoutConstraint activateConstraints:@[
                [row.heightAnchor constraintEqualToConstant:44],
                [vLbl.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:12],
                [vLbl.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
                [vBtn.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-12],
                [vBtn.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
                [vLbl.trailingAnchor constraintLessThanOrEqualToAnchor:vBtn.leadingAnchor constant:-8]
            ]];
            [stack addArrangedSubview:row];
        }
    }
}

- (void)presentUnlockAndDismissOnSuccess {
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentUnlock(self, self.app.name,
        [NSURL URLWithString:self.app.unlockURL],
        [NSURL URLWithString:self.app.payURL],
        [NSURL URLWithString:self.app.sourceURL], ^(BOOL success) {
            // 本页 app 是解锁前快照；成功后关详情，回到已刷新的源页，
            // 避免继续显示红字「解锁」误以为没生效。
            if (success) [weakSelf dismissViewControllerAnimated:YES completion:nil];
        });
}
- (void)tapInstallLatest {
    if (self.app.locked && self.app.downloadURL.length == 0) {
        [self presentUnlockAndDismissOnSuccess];
        return;
    }
    [self dismissViewControllerAnimated:YES completion:^{
        [[LCSGSourceManager shared] installApp:self.app downloadURL:self.app.downloadURL version:self.app.version];
    }];
}

- (void)tapInstallVersion:(UIButton *)sender {
    NSInteger idx = sender.tag;
    if (idx >= 0 && (NSUInteger)idx < self.app.versions.count) {
        LCSGAppVersion *ver = self.app.versions[(NSUInteger)idx];
        if (self.app.locked && ver.downloadURL.length == 0) {
            [self presentUnlockAndDismissOnSuccess];
            return;
        }
        if (ver.downloadURL.length == 0) return;
        [self dismissViewControllerAnimated:YES completion:^{
            [[LCSGSourceManager shared] installApp:self.app downloadURL:ver.downloadURL version:ver.version];
        }];
    }
}

- (void)tapCopyURL {
    if (self.app.downloadURL.length == 0) return;
    [UIPasteboard generalPasteboard].string = self.app.downloadURL;
    LCATGlassAlertController *ok = [LCATGlassAlertController alertControllerWithTitle:@"已复制" message:nil preferredStyle:LCATGlassAlertStyleAlert];
    [ok addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleDefault handler:nil]];
    [self presentViewController:ok animated:YES completion:nil];
}

@end

#pragma mark - Main Overlay Controller

@interface LCSGOverlayViewController : UIViewController <UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UISearchBarDelegate>
@property (nonatomic, assign) LCSGNavMode navMode;
@property (nonatomic, assign) LCSGLayoutMode layoutMode;
@property (nonatomic, assign) LCSGSortMode sortMode;
@property (nonatomic, assign) NSInteger selectedPillIndex;     // Mode A: 0 = All, 1..N = Repo[i-1]
@property (nonatomic, strong, nullable) LCSGSourceRepo *activeRepo; // Mode B Level 2
@property (nonatomic, copy) NSString *searchQuery;

@property (nonatomic, strong) UIView *topBar;
@property (nonatomic, strong) UIButton *backButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *refreshButton;
@property (nonatomic, strong) UIButton *pluginSourcesButton;
@property (nonatomic, strong) UILabel *pluginSourcesBadge;
@property (nonatomic, strong) UIButton *modeButton;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UICollectionView *pillCollectionView;
@property (nonatomic, strong) NSLayoutConstraint *pillHeightConstraint;
@property (nonatomic, strong) UICollectionView *mainCollectionView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, strong) UIRefreshControl *refreshControl;

@property (nonatomic, strong) NSArray<LCSGAppItem *> *displayedApps;
@property (nonatomic, assign) NSUInteger rebuildGeneration;
// Memoized displayedRepos (keyed by repos array identity + sort mode):
// data-source callbacks ask for it per cell, and the date sort used to
// rescan every app of both repos inside each comparison, on main.
@property (nonatomic, strong, nullable) NSArray<LCSGSourceRepo *> *displayedReposCache;
@property (nonatomic, weak, nullable) NSArray<LCSGSourceRepo *> *displayedReposCacheSource;
@property (nonatomic, assign) LCSGSortMode displayedReposCacheSortMode;
// Signature of the inputs the current displayedApps were built from;
// an identical rebuild (cached paint + refresh landing with the same
// repos) skips the background flatten/sort and the 23k-item reloadData.
@property (nonatomic, copy, nullable) NSString *lastRebuildSignature;
#if (LC_BATCH_MASK & 4)
@property (nonatomic, copy) NSString *pillSignature;
#endif
@property (nonatomic, strong, nullable) NSTimer *searchDebounceTimer;
@property (nonatomic, strong, nullable) NSDate *lastAppearRefreshAt;
// Snapshot-notification rebuild coalescing (unlock success etc.).
@property (nonatomic, assign) BOOL snapshotRebuildInFlight;
@property (nonatomic, assign) NSUInteger reloadInFlightCount;
@property (nonatomic, strong, nullable) LCUpdaterSnapshot *pendingSnapshot;
@end

@implementation LCSGOverlayViewController

- (instancetype)init {
    self = [super init];
    if (self) {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        _navMode = [ud integerForKey:kLCSGNavModeKey];
        _layoutMode = [ud integerForKey:kLCSGLayoutModeKey];
        _sortMode = [ud integerForKey:kLCSGSortModeKey];
        _selectedPillIndex = 0;
        _searchQuery = @"";
        _displayedApps = @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    [self setupUI];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshPluginSourcesBadge) name:LCUpdaterBadgeDidChangeNotification object:nil];
    // Unlock success (and any other forced refresh) publishes a new
    // snapshot + this notification, but the grid never observed it:
    // redeeming from a cell/detail left the visible 解锁 buttons
    // unchanged until the next appear/pull refresh. Observe and
    // rebuild in place.
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotDidRefresh:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [self refreshPluginSourcesBadge];
    UILongPressGestureRecognizer *pillLP = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handlePillLongPress:)];
    [self.pillCollectionView addGestureRecognizer:pillLP];
    UILongPressGestureRecognizer *listLP = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleSourceListLongPress:)];
    [self.mainCollectionView addGestureRecognizer:listLP];
    // 美化其他页面（源/模块/设置）：源页是插件自己的覆盖层，不是 LC 原生
    // SwiftUI 页，美化器的窗口遍历够不到，必须自己接主题背景。
    [[LCATPageBeautifier shared] applyBeautifyToPluginViewController:self];
    // 缓存优先：先用磁盘里的快照把界面画出来（离线也有内容、秒开），
    // 再按 TTL 去补拉过期的源。以前只在网络回来后才有内容，所以每次进来都是转圈。
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] loadCachedSnapshotWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        if (!snapshot) return;
        [[LCSGSourceManager shared] rebuildFromSnapshotAsync:snapshot completion:^{
            [weakSelf rebuildDisplayedApps];
        }];
    }];
    [self reloadSourcesForce:NO];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[LCATPageBeautifier shared] applyBeautifyToPluginViewController:self];
    __weak typeof(self) weakSelf = self;
    // 切页回来别每次都强制全量刷新（网络+重建跟切换动画抢主线程，
    // 画面卡顿/重叠感来源之一）：20 秒内回来只走缓存策略，
    // 已安装状态仍按快照重建；手动下拉/点刷新仍是强制刷新。
    BOOL forceRefresh = !self.lastAppearRefreshAt ||
        [[NSDate date] timeIntervalSinceDate:self.lastAppearRefreshAt] > 20.0;
    if (forceRefresh) self.lastAppearRefreshAt = [NSDate date];
    void (^appearCompletion)(LCUpdaterSnapshot *) = ^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [weakSelf refreshPluginSourcesBadge];
        // 不只刷角标：按新快照重建已安装状态（installedVersionByBundleID）
        // 并重排列表，装/卸/更新后回源页按钮态立刻跟上。
        if (snapshot) {
            [[LCSGSourceManager shared] rebuildFromSnapshotAsync:snapshot completion:^{
                [weakSelf rebuildDisplayedApps];
            }];
        }
    };
    if (forceRefresh) {
        [[LCUpdaterService sharedService] refreshAllWithCompletion:appearCompletion];
    } else {
        [[LCUpdaterService sharedService] refreshAllIfNeededWithCompletion:appearCompletion];
    }
}

- (void)snapshotDidRefresh:(NSNotification *)note {
    LCUpdaterSnapshot *snapshot = note.object;
    if (![snapshot isKindOfClass:[LCUpdaterSnapshot class]]) return;
    // Intermediate publishes arrive in bursts during a refresh;
    // coalesce to the latest instead of re-mapping per publish.
    if (self.snapshotRebuildInFlight) {
        self.pendingSnapshot = snapshot;
        return;
    }
    self.snapshotRebuildInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [[LCSGSourceManager shared] rebuildFromSnapshotAsync:snapshot completion:^{
        LCSGOverlayViewController *controller = weakSelf;
        if (!controller) return;
        controller.snapshotRebuildInFlight = NO;
        [controller rebuildDisplayedApps];
        LCUpdaterSnapshot *pending = controller.pendingSnapshot;
        controller.pendingSnapshot = nil;
        if (pending && pending != snapshot) {
            [controller snapshotDidRefresh:
                [NSNotification notificationWithName:
                    LCUpdaterSnapshotDidRefreshNotification object:pending]];
        }
    }];
}

- (void)refreshPluginSourcesBadge {
    NSUInteger count = [LCUpdaterUI sharedUI].badgeCount;
    self.pluginSourcesBadge.hidden = count == 0;
    self.pluginSourcesBadge.text = count > 99 ? @"99+" : [NSString stringWithFormat:@"%lu", (unsigned long)count];
    NSString *badge = count ? self.pluginSourcesBadge.text : nil;
    self.tabBarItem.badgeValue = badge;
    self.navigationController.tabBarItem.badgeValue = badge;
}
- (void)copySourceURL:(NSString *)url {
    if (!url.length) return;
    UIPasteboard.generalPasteboard.string = url;
    [LCATToastBannerView showCopiedInView:self.view.window ?: self.view];
}
- (void)handlePillLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    NSIndexPath *ip = [self.pillCollectionView indexPathForItemAtPoint:[gr locationInView:self.pillCollectionView]];
    if (!ip || ip.item < 1) return;
    NSArray *repos = [LCSGSourceManager shared].repos;
    if (ip.item - 1 < (NSInteger)repos.count) [self copySourceURL:[repos[ip.item - 1] url]];
}
- (void)handleSourceListLongPress:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    // 只在源列表长按复制源地址；应用列表里同下标是应用不是源，误触发会复制错源。
    if (![self isShowingSourceList]) return;
    NSIndexPath *ip = [self.mainCollectionView indexPathForItemAtPoint:[gr locationInView:self.mainCollectionView]];
    NSArray *repos = [self displayedRepos];
    if (ip && ip.item < (NSInteger)repos.count) [self copySourceURL:[repos[ip.item] url]];
}
- (void)setupUI {
    // Top Header Bar
    _topBar = [[UIView alloc] init];
    _topBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_topBar];

    _backButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_backButton setImage:[UIImage systemImageNamed:@"chevron.left"] forState:UIControlStateNormal];
    [_backButton setTitle:@" 源" forState:UIControlStateNormal];
    _backButton.titleLabel.font = LCSGFont(16, UIFontWeightSemibold);
    [_backButton addTarget:self action:@selector(tapBack) forControlEvents:UIControlEventTouchUpInside];
    _backButton.hidden = YES;
    _backButton.translatesAutoresizingMaskIntoConstraints = NO;

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.text = @"源 · 全部 IPA";
    _titleLabel.font = LCSGFont(20, UIFontWeightBold);
    _titleLabel.textColor = [UIColor labelColor];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;

    _refreshButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_refreshButton setImage:[UIImage systemImageNamed:@"arrow.clockwise"] forState:UIControlStateNormal];
    [_refreshButton addTarget:self action:@selector(tapRefresh) forControlEvents:UIControlEventTouchUpInside];
    _refreshButton.translatesAutoresizingMaskIntoConstraints = NO;

    // 1.5.20: opens the plugin's main interface (Updates tab) — updates,
    // installed apps, sources, tweaks and settings — instead of relying on
    // the long-press tab-bar gesture.
    _pluginSourcesButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_pluginSourcesButton setImage:[UIImage systemImageNamed:@"arrow.down.circle"] forState:UIControlStateNormal];
    _pluginSourcesButton.accessibilityLabel = @"管理与更新";
    [_pluginSourcesButton addTarget:self action:@selector(tapPluginSources) forControlEvents:UIControlEventTouchUpInside];
    _pluginSourcesButton.translatesAutoresizingMaskIntoConstraints = NO;
    _pluginSourcesBadge = [UILabel new];
    _pluginSourcesBadge.backgroundColor = UIColor.systemRedColor;
    _pluginSourcesBadge.textColor = UIColor.whiteColor;
    _pluginSourcesBadge.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    _pluginSourcesBadge.textAlignment = NSTextAlignmentCenter;
    _pluginSourcesBadge.layer.cornerRadius = 9;
    _pluginSourcesBadge.clipsToBounds = YES;
    _pluginSourcesBadge.hidden = YES;
    _pluginSourcesBadge.translatesAutoresizingMaskIntoConstraints = NO;
    [_pluginSourcesButton addSubview:_pluginSourcesBadge];
    [_pluginSourcesBadge.topAnchor constraintEqualToAnchor:_pluginSourcesButton.topAnchor constant:-4].active = YES;
    [_pluginSourcesBadge.trailingAnchor constraintEqualToAnchor:_pluginSourcesButton.trailingAnchor constant:6].active = YES;
    [_pluginSourcesBadge.widthAnchor constraintGreaterThanOrEqualToConstant:18].active = YES;
    [_pluginSourcesBadge.heightAnchor constraintEqualToConstant:18].active = YES;

    _modeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_modeButton setImage:[UIImage systemImageNamed:@"square.grid.2x2"] forState:UIControlStateNormal];
    [_modeButton addTarget:self action:@selector(tapCycleLayout) forControlEvents:UIControlEventTouchUpInside];
    _modeButton.translatesAutoresizingMaskIntoConstraints = NO;

    _settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_settingsButton setImage:[UIImage systemImageNamed:@"slider.horizontal.3"] forState:UIControlStateNormal];
    [_settingsButton addTarget:self action:@selector(tapSettings) forControlEvents:UIControlEventTouchUpInside];
    _settingsButton.translatesAutoresizingMaskIntoConstraints = NO;

    [_topBar addSubview:_backButton];
    [_topBar addSubview:_titleLabel];
    [_topBar addSubview:_refreshButton];
    [_topBar addSubview:_pluginSourcesButton];
    [_topBar addSubview:_modeButton];
    [_topBar addSubview:_settingsButton];

    // Search Bar
    _searchBar = [[UISearchBar alloc] init];
    _searchBar.placeholder = @"搜索全部源中的 IPA 名称 / Bundle ID";
    _searchBar.searchBarStyle = UISearchBarStyleMinimal;
    _searchBar.delegate = self;
    _searchBar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_searchBar];

    // Top Source Pills (Mode A)
    UICollectionViewFlowLayout *pillLayout = [[UICollectionViewFlowLayout alloc] init];
    pillLayout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    pillLayout.minimumInteritemSpacing = 8;
    pillLayout.sectionInset = UIEdgeInsetsMake(0, 14, 0, 14);

    _pillCollectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:pillLayout];
    _pillCollectionView.backgroundColor = [UIColor clearColor];
    _pillCollectionView.showsHorizontalScrollIndicator = NO;
    _pillCollectionView.dataSource = self;
    _pillCollectionView.delegate = self;
    [_pillCollectionView registerClass:[LCSGPillCell class] forCellWithReuseIdentifier:@"PillCell"];
    _pillCollectionView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_pillCollectionView];

    // Main Collection View
    UICollectionViewFlowLayout *mainLayout = [[UICollectionViewFlowLayout alloc] init];
    mainLayout.scrollDirection = UICollectionViewScrollDirectionVertical;
    mainLayout.minimumInteritemSpacing = 10;
    mainLayout.minimumLineSpacing = 12;
    // 顶部 inset 2：胶囊视觉底部到列表 = 胶囊内留白 8 + 约束 4 + 2 = 14，
    // 与搜索栏视觉底部到胶囊（栏内留白约 4 + 约束 10 = 14）对称。
    mainLayout.sectionInset = UIEdgeInsetsMake(2, 14, 110, 14);

    _mainCollectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:mainLayout];
    _mainCollectionView.backgroundColor = [UIColor clearColor];
    _mainCollectionView.alwaysBounceVertical = YES;
    _mainCollectionView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _mainCollectionView.dataSource = self;
    _mainCollectionView.delegate = self;
    [_mainCollectionView registerClass:[LCSGSourceCardCell class] forCellWithReuseIdentifier:@"SourceCardCell"];
    [_mainCollectionView registerClass:[LCSGAppGridCell class] forCellWithReuseIdentifier:@"AppGridCell"];
    [_mainCollectionView registerClass:[LCSGAppCardCell class] forCellWithReuseIdentifier:@"AppCardCell"];
    [_mainCollectionView registerClass:[LCSGAppTwoColCardCell class] forCellWithReuseIdentifier:@"AppTwoColCardCell"];
    _mainCollectionView.translatesAutoresizingMaskIntoConstraints = NO;

    _refreshControl = [[UIRefreshControl alloc] init];
    [_refreshControl addTarget:self action:@selector(tapRefresh) forControlEvents:UIControlEventValueChanged];
    _mainCollectionView.refreshControl = _refreshControl;

    [self.view addSubview:_mainCollectionView];

    _emptyLabel = [[UILabel alloc] init];
    _emptyLabel.textAlignment = NSTextAlignmentCenter;
    _emptyLabel.numberOfLines = 0;
    _emptyLabel.font = LCSGFont(14, UIFontWeightRegular);
    _emptyLabel.textColor = [UIColor secondaryLabelColor];
    _emptyLabel.hidden = YES;
    _emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_emptyLabel];

    _pillHeightConstraint = [_pillCollectionView.heightAnchor constraintEqualToConstant:40];

    [NSLayoutConstraint activateConstraints:@[
        [_topBar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:4],
        [_topBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:14],
        [_topBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-14],
        [_topBar.heightAnchor constraintEqualToConstant:40],

        [_backButton.leadingAnchor constraintEqualToAnchor:_topBar.leadingAnchor],
        [_backButton.centerYAnchor constraintEqualToAnchor:_topBar.centerYAnchor],

        [_titleLabel.leadingAnchor constraintEqualToAnchor:_topBar.leadingAnchor constant:2],
        [_titleLabel.centerYAnchor constraintEqualToAnchor:_topBar.centerYAnchor],
        [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_pluginSourcesButton.leadingAnchor constant:-8],

        [_settingsButton.trailingAnchor constraintEqualToAnchor:_topBar.trailingAnchor],
        [_settingsButton.centerYAnchor constraintEqualToAnchor:_topBar.centerYAnchor],
        [_settingsButton.widthAnchor constraintEqualToConstant:34],

        [_modeButton.trailingAnchor constraintEqualToAnchor:_settingsButton.leadingAnchor constant:-6],
        [_modeButton.centerYAnchor constraintEqualToAnchor:_topBar.centerYAnchor],
        [_modeButton.widthAnchor constraintEqualToConstant:34],

        [_refreshButton.trailingAnchor constraintEqualToAnchor:_modeButton.leadingAnchor constant:-6],
        [_refreshButton.centerYAnchor constraintEqualToAnchor:_topBar.centerYAnchor],
        [_refreshButton.widthAnchor constraintEqualToConstant:34],

        [_pluginSourcesButton.trailingAnchor constraintEqualToAnchor:_refreshButton.leadingAnchor constant:-6],
        [_pluginSourcesButton.centerYAnchor constraintEqualToAnchor:_topBar.centerYAnchor],
        [_pluginSourcesButton.widthAnchor constraintEqualToConstant:34],

        // 搜索栏上方间距与下方对称（均约 14pt 视觉）：标题在 40pt 顶栏内
        // 居中、下留白约 8 + 此约束 2 + 搜索框内留白约 4 = 14，
        // 与下方搜索框内留白约 4 + 约束 10 = 14 一致，勿单独改此值。
        [_searchBar.topAnchor constraintEqualToAnchor:_topBar.bottomAnchor constant:2],
        [_searchBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:6],
        [_searchBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-6],
        [_searchBar.heightAnchor constraintEqualToConstant:44],

        [_pillCollectionView.topAnchor constraintEqualToAnchor:_searchBar.bottomAnchor constant:10],
        [_pillCollectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_pillCollectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        _pillHeightConstraint,

        [_mainCollectionView.topAnchor constraintEqualToAnchor:_pillCollectionView.bottomAnchor constant:4],
        [_mainCollectionView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_mainCollectionView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_mainCollectionView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [_emptyLabel.centerXAnchor constraintEqualToAnchor:_mainCollectionView.centerXAnchor],
        [_emptyLabel.centerYAnchor constraintEqualToAnchor:_mainCollectionView.centerYAnchor constant:-30],
        [_emptyLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:32],
        [_emptyLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-32]
    ]];

    [self updateChromeState];
}

- (BOOL)isShowingSourceList {
    return (self.navMode == LCSGNavModeTwoLevel && self.activeRepo == nil && self.searchQuery.length == 0);
}

/// Two-level source list follows the same sort mode: by source name, or
/// by the newest app date inside each source for date modes.
- (NSArray<LCSGSourceRepo *> *)displayedRepos {
    NSArray<LCSGSourceRepo *> *repos = [LCSGSourceManager shared].repos ?: @[];
    if (self.sortMode == LCSGSortModeDefault || repos.count < 2) {
        return repos;
    }
    if (self.displayedReposCache && self.displayedReposCacheSource == repos &&
        self.displayedReposCacheSortMode == self.sortMode) {
        return self.displayedReposCache;
    }
    NSMutableArray<LCSGSourceRepo *> *sorted = [repos mutableCopy];
    if (self.sortMode == LCSGSortModeNameAsc || self.sortMode == LCSGSortModeNameDesc) {
        BOOL desc = self.sortMode == LCSGSortModeNameDesc;
        [sorted sortUsingComparator:^NSComparisonResult(LCSGSourceRepo *a, LCSGSourceRepo *b) {
            NSComparisonResult order = [a.name localizedCaseInsensitiveCompare:b.name];
            return desc ? (NSComparisonResult)(-order) : order;
        }];
    } else {
        // Newest app date per repo, computed once per repo — the old
        // comparator rescanned both repos' full app lists (a big source
        // is ~23k apps) on every comparison, on the main thread, and
        // displayedRepos is asked for per cell.
        NSMutableDictionary<NSValue *, NSString *> *newestByRepo = [NSMutableDictionary dictionary];
        for (LCSGSourceRepo *repo in repos) {
            NSString *newest = @"";
            for (LCSGAppItem *app in repo.apps) {
                if ([(app.versionDate ?: @"") compare:newest] == NSOrderedDescending) {
                    newest = app.versionDate;
                }
            }
            newestByRepo[[NSValue valueWithPointer:(__bridge const void *)repo]] = newest;
        }
        BOOL desc = self.sortMode == LCSGSortModeDateDesc;
        [sorted sortUsingComparator:^NSComparisonResult(LCSGSourceRepo *a, LCSGSourceRepo *b) {
            NSString *da = newestByRepo[[NSValue valueWithPointer:(__bridge const void *)a]] ?: @"";
            NSString *db = newestByRepo[[NSValue valueWithPointer:(__bridge const void *)b]] ?: @"";
            NSComparisonResult order = [da compare:db];
            return desc ? (NSComparisonResult)(-order) : order;
        }];
    }
    self.displayedReposCache = sorted;
    self.displayedReposCacheSource = repos;
    self.displayedReposCacheSortMode = self.sortMode;
    return sorted;
}

- (void)updateChromeState {
    BOOL showPills = (self.navMode == LCSGNavModeFlat);
    _pillHeightConstraint.constant = showPills ? 40 : 0;
    _pillCollectionView.hidden = !showPills;

    BOOL showBack = (self.navMode == LCSGNavModeTwoLevel && self.activeRepo != nil);
    _backButton.hidden = !showBack;
    _titleLabel.hidden = showBack;

    NSString *layoutIcon = @"square.grid.2x2";
    if (self.layoutMode == LCSGLayoutModeGrid4) layoutIcon = @"square.grid.3x3";
    else if (self.layoutMode == LCSGLayoutModeCards) layoutIcon = @"list.bullet.rectangle";
    [_modeButton setImage:[UIImage systemImageNamed:layoutIcon] forState:UIControlStateNormal];

    if (showBack) {
        [_backButton setTitle:[NSString stringWithFormat:@" %@ (%lu)", self.activeRepo.name, (unsigned long)self.displayedApps.count] forState:UIControlStateNormal];
    } else if ([self isShowingSourceList]) {
        _titleLabel.text = [NSString stringWithFormat:@"订阅源 (%lu)", (unsigned long)[self displayedRepos].count];
    } else {
        _titleLabel.text = [NSString stringWithFormat:@"源 · 共 %lu 个 IPA", (unsigned long)self.displayedApps.count];
    }
}

- (void)rebuildDisplayedApps {
    // Flatten + search + sort over every app used to run on the main
    // thread on entry and per search keystroke. It now runs in the
    // background over a copied repo list (apps arrive pre-sorted with a
    // search index); only the result swap + reload touches main.
    NSArray<LCSGSourceRepo *> *managerRepos = [LCSGSourceManager shared].repos;
    NSArray<LCSGSourceRepo *> *repos = [managerRepos copy] ?: @[];
    LCSGNavMode navMode = self.navMode;
    LCSGSourceRepo *activeRepo = self.activeRepo;
    // Two-level mode holds the repo object from before the refresh;
    // manager repos are re-mapped objects after e.g. an unlock, so
    // reading activeRepo.apps would keep showing the pre-unlock
    // locked items. Re-point at the fresh repo for the same source.
    if (activeRepo && ![repos containsObject:activeRepo]) {
        LCSGSourceRepo *fresh = nil;
        for (LCSGSourceRepo *repo in repos) {
            if (repo.url.length && [repo.url isEqualToString:activeRepo.url ?: @""]) {
                fresh = repo;
                break;
            }
        }
        if (fresh) {
            activeRepo = fresh;
            self.activeRepo = fresh;
        } else if (repos.count > 0) {
            // Source was deleted: don't keep showing its stale apps.
            activeRepo = nil;
            self.activeRepo = nil;
        }
    }
    NSInteger pill = self.selectedPillIndex;
    if (repos.count > 0 && pill > (NSInteger)repos.count) {
        // Selected source vanished: fall back to All instead of a
        // pill index with no matching cell.
        pill = 0;
        self.selectedPillIndex = 0;
    }
    NSString *query = self.searchQuery ?: @"";
    LCSGSortMode sortMode = self.sortMode;
    // Identical inputs already produced the current list (entry runs the
    // cached paint and the refresh completion back to back, and a TTL
    // refresh reuses the same repo objects): skip the background
    // flatten/sort and the full reloadData. Keyed on repo object
    // identity + installed content, so a genuinely new source list or
    // an install-state change never matches a stale signature.
    NSMutableString *signature = [NSMutableString string];
    for (LCSGSourceRepo *repo in managerRepos ?: @[]) {
        // Repo pointers alone can be reused after the old repos
        // dealloc (ABA), falsely matching the previous signature
        // and skipping the rebuild. App pointers are safe: the
        // currently displayed apps are retained by displayedApps,
        // so a new app cannot reuse a displayed app's address.
        [signature appendFormat:@"%@:%lu:%p:%p,",
            repo.url ?: @"", (unsigned long)repo.apps.count,
            (void *)repo.apps.firstObject, (void *)repo.apps.lastObject];
    }
    NSDictionary<NSString *, NSString *> *installed = [LCSGSourceManager shared].installedVersionByBundleID ?: @{};
    for (NSString *bundleID in [installed.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [signature appendFormat:@"%@=%@;", bundleID, installed[bundleID]];
    }
    [signature appendFormat:@"|%ld|%p|%ld|%@|%ld",
     (long)navMode, (void *)activeRepo, (long)pill, query, (long)sortMode];
    if (self.displayedApps.count > 0 && [signature isEqualToString:self.lastRebuildSignature ?: @""]) {
        return;
    }
    NSUInteger generation = ++self.rebuildGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<LCSGAppItem *> *result = [NSMutableArray array];
        BOOL singleRepo = NO;
        if (navMode == LCSGNavModeTwoLevel && activeRepo != nil) {
            [result addObjectsFromArray:activeRepo.apps ?: @[]];
            singleRepo = YES;
        } else if (navMode == LCSGNavModeFlat) {
            if (pill <= 0 || (NSUInteger)(pill - 1) >= repos.count) {
                for (LCSGSourceRepo *repo in repos) {
                    [result addObjectsFromArray:repo.apps ?: @[]];
                }
            } else {
                [result addObjectsFromArray:repos[(NSUInteger)(pill - 1)].apps ?: @[]];
                singleRepo = YES;
            }
        } else if (query.length > 0) {
            for (LCSGSourceRepo *repo in repos) {
                [result addObjectsFromArray:repo.apps ?: @[]];
            }
        }
        if (query.length > 0) {
            NSString *q = query.lowercaseString;
            NSMutableArray<LCSGAppItem *> *filtered = [NSMutableArray array];
            for (LCSGAppItem *app in result) {
                if ([app.searchIndexText containsString:q]) {
                    [filtered addObject:app];
                }
            }
            result = filtered;
        }
        if (sortMode == LCSGSortModeNameAsc && !singleRepo) {
            // Single-repo lists are already name-sorted from the snapshot.
            [result sortUsingComparator:^NSComparisonResult(LCSGAppItem *a, LCSGAppItem *b) {
                return [a.name localizedCaseInsensitiveCompare:b.name];
            }];
        } else if (sortMode == LCSGSortModeNameDesc) {
            [result sortUsingComparator:^NSComparisonResult(LCSGAppItem *a, LCSGAppItem *b) {
                return [b.name localizedCaseInsensitiveCompare:a.name];
            }];
        } else if (sortMode == LCSGSortModeDateDesc) {
            [result sortUsingComparator:^NSComparisonResult(LCSGAppItem *a, LCSGAppItem *b) {
                return [(b.versionDate ?: @"") compare:(a.versionDate ?: @"")];
            }];
        } else if (sortMode == LCSGSortModeDateAsc) {
            [result sortUsingComparator:^NSComparisonResult(LCSGAppItem *a, LCSGAppItem *b) {
                return [(a.versionDate ?: @"") compare:(b.versionDate ?: @"")];
            }];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCSGOverlayViewController *controller = weakSelf;
            if (!controller || generation != controller.rebuildGeneration) {
                return;
            }
            controller.displayedApps = result;
            controller.lastRebuildSignature = result.count > 0 ? signature : nil;
            [controller updateChromeState];
            if (repos.count == 0) {
                controller.emptyLabel.hidden = NO;
                controller.emptyLabel.text = @"未自动检测到订阅源\n\n点击右上角设置按钮可「手动导入源链接」\n或查看「诊断信息」";
            } else if (![controller isShowingSourceList] && controller.displayedApps.count == 0) {
                controller.emptyLabel.hidden = NO;
                controller.emptyLabel.text = controller.searchQuery.length > 0 ? @"没有匹配的 IPA" : @"正在拉取订阅源或该源为空";
            } else {
                controller.emptyLabel.hidden = YES;
            }
#if (LC_BATCH_MASK & 4)
            [controller refreshPillsIfNeeded];
#else
            [controller.pillCollectionView reloadData];
#endif
            [controller.mainCollectionView reloadData];
        });
    });
}

#if (LC_BATCH_MASK & 4)
// 胶囊排只在源名/计数变化时重载；切换源时选中态原地更新。
// 以前每次 rebuild 都整排 reloadData，与居中滚动动画叠加，按钮闪烁。
- (void)refreshPillsIfNeeded {
    NSMutableString *sig = [NSMutableString string];
    for (LCSGSourceRepo *r in [LCSGSourceManager shared].repos) {
        [sig appendFormat:@"%@:%lu|", r.name ?: @"", (unsigned long)r.apps.count];
    }
    if ([sig isEqualToString:self.pillSignature ?: @""]) {
        [self refreshPillSelectionInPlace];
        return;
    }
    self.pillSignature = sig;
    CGPoint offset = _pillCollectionView.contentOffset;
    [UIView performWithoutAnimation:^{
        [_pillCollectionView reloadData];
        [_pillCollectionView layoutIfNeeded];
        _pillCollectionView.contentOffset = offset;
    }];
}

- (void)refreshPillSelectionInPlace {
    for (NSIndexPath *ip in _pillCollectionView.indexPathsForVisibleItems) {
        LCSGPillCell *cell = (LCSGPillCell *)[_pillCollectionView cellForItemAtIndexPath:ip];
        if (![cell isKindOfClass:[LCSGPillCell class]]) continue;
        NSString *title;
        if (ip.item == 0) {
            NSUInteger total = 0;
            for (LCSGSourceRepo *r in [LCSGSourceManager shared].repos) total += r.apps.count;
            title = [NSString stringWithFormat:@"全部 (%lu)", (unsigned long)total];
        } else if ((NSUInteger)(ip.item - 1) < [LCSGSourceManager shared].repos.count) {
            LCSGSourceRepo *repo = [LCSGSourceManager shared].repos[(NSUInteger)(ip.item - 1)];
            title = [NSString stringWithFormat:@"%@ (%lu)", repo.name, (unsigned long)repo.apps.count];
        } else continue;
        [cell configureWithTitle:title selected:(self.selectedPillIndex == ip.item)];
    }
}
#endif

- (void)reloadSourcesForce:(BOOL)force {
    __weak typeof(self) weakSelf = self;
    self.reloadInFlightCount++;
    [[LCSGSourceManager shared] reloadAllSourcesForceNetwork:force onUpdate:^{
        LCSGOverlayViewController *controller = weakSelf;
        if (!controller) return;
        // Overlapping reloads (entry + pull + tap): the first to
        // finish must not stop the spinner while another runs.
        if (controller.reloadInFlightCount > 0) {
            controller.reloadInFlightCount--;
        }
        if (controller.reloadInFlightCount == 0) {
            [controller.refreshControl endRefreshing];
        }
        [controller rebuildDisplayedApps];
    }];
}

#pragma mark - Actions

- (void)tapBack {
    self.activeRepo = nil;
    [self rebuildDisplayedApps];
}

- (void)tapRefresh {
    [self reloadSourcesForce:YES];
}

- (void)tapPluginSources {
    [[LCUpdaterUI sharedUI] presentManager];
}

- (void)tapCycleLayout {
    self.layoutMode = (self.layoutMode + 1) % 3;
    [[NSUserDefaults standardUserDefaults] setInteger:self.layoutMode forKey:kLCSGLayoutModeKey];
    [self updateChromeState];
    [_mainCollectionView reloadData];
}

- (void)tapSettings {
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:@"源视图设置 (LCSourceGrid)"
                                                                   message:@"支持一级平铺与两级进入自由切换，全量展示无截断"
                                                            preferredStyle:LCATGlassAlertStyleActionSheet];

    NSString *navA = (self.navMode == LCSGNavModeFlat) ? @"✓ 方案 A：顶部胶囊平铺（全部源 + 单源）" : @"方案 A：顶部胶囊平铺（全部源 + 单源）";
    NSString *navB = (self.navMode == LCSGNavModeTwoLevel) ? @"✓ 方案 B：两级进入（源卡片 -> 全部 IPA）" : @"方案 B：两级进入（源卡片 -> 全部 IPA）";

    [sheet addAction:[LCATGlassAlertAction actionWithTitle:navA style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        self.navMode = LCSGNavModeFlat;
        self.activeRepo = nil;
        [[NSUserDefaults standardUserDefaults] setInteger:self.navMode forKey:kLCSGNavModeKey];
        [self rebuildDisplayedApps];
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:navB style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        self.navMode = LCSGNavModeTwoLevel;
        self.activeRepo = nil;
        [[NSUserDefaults standardUserDefaults] setInteger:self.navMode forKey:kLCSGNavModeKey];
        [self rebuildDisplayedApps];
    }]];

    // Direct sort selection (no cycling), including descending orders.
    NSArray<NSString *> *sortTitles = @[@"排序：默认顺序", @"排序：最近更新优先",
                                        @"排序：按名称 A-Z", @"排序：按名称 Z-A",
                                        @"排序：最早更新优先"];
    for (NSInteger mode = 0; mode < (NSInteger)sortTitles.count; mode++) {
        NSString *title = mode == self.sortMode
            ? [@"✓ " stringByAppendingString:sortTitles[mode]] : sortTitles[mode];
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:title style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
            self.sortMode = (LCSGSortMode)mode;
            [[NSUserDefaults standardUserDefaults] setInteger:self.sortMode forKey:kLCSGSortModeKey];
            [self rebuildDisplayedApps];
        }]];
    }

    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"手动添加 / 导入源链接" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        [self presentAddSourceAlert];
    }]];

    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"查看源发现诊断信息" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        NSString *diag = [[LCSGSourceManager shared].diagnosticNotes componentsJoinedByString:@"\n"];
        if (diag.length == 0) diag = @"未发现匹配的 UserDefaults 键或本地 JSON 文件。";
        LCATGlassAlertController *dAlert = [LCATGlassAlertController alertControllerWithTitle:@"诊断信息" message:diag preferredStyle:LCATGlassAlertStyleAlert];
        [dAlert addAction:[LCATGlassAlertAction actionWithTitle:@"复制" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *x) {
            [UIPasteboard generalPasteboard].string = diag;
        }]];
        [dAlert addAction:[LCATGlassAlertAction actionWithTitle:@"关闭" style:LCATGlassAlertActionStyleCancel handler:nil]];
        [self presentViewController:dAlert animated:YES completion:nil];
    }]];

    [sheet addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = _settingsButton;
    sheet.popoverPresentationController.sourceRect = _settingsButton.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentAddSourceAlert {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:@"添加订阅源"
                                                                   message:@"输入 AltStore / SideStore / 全能签源 JSON 链接，或 GitHub 仓库（owner/repo 或仓库链接）"
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"https://example.com/apps.json 或 owner/repo";
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        NSString *clip = [UIPasteboard generalPasteboard].string;
        if (LCSGNormalizeURL(clip)) tf.text = clip;
    }];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"添加并刷新" style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) {
        NSString *input = [alert.textFields.firstObject.text
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSError *error = input.length
            ? [[LCSGSourceManager shared] addCustomSourceURL:input]
            : [NSError errorWithDomain:@"LCSourceGrid" code:1
                              userInfo:@{NSLocalizedDescriptionKey: @"请输入源链接或 GitHub 仓库。"}];
        if (error) {
            LCATGlassAlertController *fail = [LCATGlassAlertController
                alertControllerWithTitle:@"添加失败"
                                 message:error.localizedDescription ?: @"无法添加这个源。"
                          preferredStyle:LCATGlassAlertStyleAlert];
            [fail addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleDefault handler:nil]];
            [self presentViewController:fail animated:YES completion:nil];
            return;
        }
        [self reloadSourcesForce:YES];
    }]];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark - UISearchBarDelegate

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    self.searchQuery = searchText ?: @"";
    [self.searchDebounceTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.searchDebounceTimer = [NSTimer scheduledTimerWithTimeInterval:0.18 repeats:NO
        block:^(__unused NSTimer *timer) {
            [weakSelf rebuildDisplayedApps];
        }];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

#pragma mark - UICollectionViewDataSource & Delegate

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    if (collectionView == _pillCollectionView) {
        return (NSInteger)[LCSGSourceManager shared].repos.count + 1;
    }
    if ([self isShowingSourceList]) {
        return (NSInteger)[self displayedRepos].count;
    }
    return (NSInteger)self.displayedApps.count;
}

- (__kindof UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    if (collectionView == _pillCollectionView) {
        LCSGPillCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"PillCell" forIndexPath:indexPath];
        if (indexPath.item == 0) {
            NSUInteger total = 0;
            for (LCSGSourceRepo *r in [LCSGSourceManager shared].repos) total += r.apps.count;
            [cell configureWithTitle:[NSString stringWithFormat:@"全部 (%lu)", (unsigned long)total] selected:(self.selectedPillIndex == 0)];
        } else {
#if (LC_BATCH_MASK & (8|16|32))
            NSArray<LCSGSourceRepo *> *repos = [LCSGSourceManager shared].repos;
            if (indexPath.item < 1 || (NSUInteger)(indexPath.item - 1) >= repos.count) {
                [cell configureWithTitle:@"" selected:NO];
                return cell;
            }
            LCSGSourceRepo *repo = repos[(NSUInteger)(indexPath.item - 1)];
#else
            LCSGSourceRepo *repo = [LCSGSourceManager shared].repos[(NSUInteger)(indexPath.item - 1)];
#endif
            NSString *t = [NSString stringWithFormat:@"%@ (%lu)", repo.name, (unsigned long)repo.apps.count];
            [cell configureWithTitle:t selected:(self.selectedPillIndex == indexPath.item)];
        }
        return cell;
    }

    if ([self isShowingSourceList]) {
        LCSGSourceCardCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"SourceCardCell" forIndexPath:indexPath];
#if (LC_BATCH_MASK & (8|16|32))
        NSArray<LCSGSourceRepo *> *repos = [self displayedRepos];
        if ((NSUInteger)indexPath.item < repos.count) {
            [cell configureWithRepo:repos[(NSUInteger)indexPath.item]];
        }
#else
        LCSGSourceRepo *repo = [self displayedRepos][(NSUInteger)indexPath.item];
        [cell configureWithRepo:repo];
#endif
        return cell;
    }

#if (LC_BATCH_MASK & (8|16|32))
    if ((NSUInteger)indexPath.item >= self.displayedApps.count) {
        return [collectionView dequeueReusableCellWithReuseIdentifier:@"AppCardCell" forIndexPath:indexPath];
    }
#endif
    LCSGAppItem *app = self.displayedApps[(NSUInteger)indexPath.item];
    if (self.layoutMode == LCSGLayoutModeCards) {
        LCSGAppCardCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"AppCardCell" forIndexPath:indexPath];
        [cell configureWithApp:app installedVersion:[LCSGSourceManager shared].installedVersionByBundleID[app.bundleIdentifier ?: @""]];
        __weak typeof(self) weakSelf = self;
        cell.onInstallTap = ^{
            if (app.locked && app.downloadURL.length == 0) {
                LCUpdaterPresentUnlock(weakSelf, app.name,
                    [NSURL URLWithString:app.unlockURL],
                    [NSURL URLWithString:app.payURL],
                    [NSURL URLWithString:app.sourceURL], nil);
            } else {
                [[LCSGSourceManager shared] installApp:app downloadURL:app.downloadURL version:app.version];
            }
        };
        return cell;
    } else if (self.layoutMode == LCSGLayoutModeGrid3) {
        LCSGAppTwoColCardCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"AppTwoColCardCell" forIndexPath:indexPath];
        [cell configureWithApp:app installedVersion:[LCSGSourceManager shared].installedVersionByBundleID[app.bundleIdentifier ?: @""]];
        __weak typeof(self) weakSelf = self;
        cell.onInstallTap = ^{
            if (app.locked && app.downloadURL.length == 0) {
                LCUpdaterPresentUnlock(weakSelf, app.name,
                    [NSURL URLWithString:app.unlockURL],
                    [NSURL URLWithString:app.payURL],
                    [NSURL URLWithString:app.sourceURL], nil);
            } else {
                [[LCSGSourceManager shared] installApp:app downloadURL:app.downloadURL version:app.version];
            }
        };
        return cell;
    } else {
        LCSGAppGridCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"AppGridCell" forIndexPath:indexPath];
        [cell configureWithApp:app];
        return cell;
    }
}

- (CGSize)collectionView:(UICollectionView *)collectionView layout:(UICollectionViewLayout *)collectionViewLayout sizeForItemAtIndexPath:(NSIndexPath *)indexPath {
    if (collectionView == _pillCollectionView) {
        NSString *title = @"";
        if (indexPath.item == 0) {
            NSUInteger total = 0;
            for (LCSGSourceRepo *r in [LCSGSourceManager shared].repos) total += r.apps.count;
            title = [NSString stringWithFormat:@"全部 (%lu)", (unsigned long)total];
        } else {
#if (LC_BATCH_MASK & (8|16|32))
            NSArray<LCSGSourceRepo *> *repos = [LCSGSourceManager shared].repos;
            if (indexPath.item >= 1 && (NSUInteger)(indexPath.item - 1) < repos.count) {
                LCSGSourceRepo *repo = repos[(NSUInteger)(indexPath.item - 1)];
                title = [NSString stringWithFormat:@"%@ (%lu)", repo.name, (unsigned long)repo.apps.count];
            }
#else
            LCSGSourceRepo *repo = [LCSGSourceManager shared].repos[(NSUInteger)(indexPath.item - 1)];
            title = [NSString stringWithFormat:@"%@ (%lu)", repo.name, (unsigned long)repo.apps.count];
#endif
        }
        CGSize textSize = [title sizeWithAttributes:@{NSFontAttributeName: LCSGFont(13, UIFontWeightSemibold)}];
        return CGSizeMake(ceil(textSize.width) + 28.0, 32.0);
    }

    CGFloat width = collectionView.bounds.size.width - 28.0;
    if (width < 100) width = UIScreen.mainScreen.bounds.size.width - 28.0;

    if ([self isShowingSourceList]) {
        return CGSizeMake(width, 76);
    }
    if (self.layoutMode == LCSGLayoutModeCards) {
        return CGSizeMake(width, 96);
    }
    if (self.layoutMode == LCSGLayoutModeGrid3) {
        CGFloat itemW = floor((width - 10.0) / 2.0);
        return CGSizeMake(itemW, 124);
    }
    NSInteger cols = 4;
    CGFloat spacing = 10.0 * (cols - 1);
    CGFloat itemW = floor((width - spacing) / cols);
    CGFloat itemH = itemW * 0.78 + 42.0;
    return CGSizeMake(itemW, itemH);
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    if (collectionView == _pillCollectionView) {
#if (LC_BATCH_MASK & 4)
        if (self.selectedPillIndex == indexPath.item) return;
#endif
        self.selectedPillIndex = indexPath.item;
#if (LC_BATCH_MASK & 4)
        [self refreshPillSelectionInPlace];
#endif
        [self rebuildDisplayedApps];
#if (LC_BATCH_MASK & 4)
        // 已完整可见就不滚动，避免每次点选整排跳动；半露时才滚入。
        UICollectionViewLayoutAttributes *attrs =
            [collectionView layoutAttributesForItemAtIndexPath:indexPath];
        CGRect visible = CGRectMake(collectionView.contentOffset.x, 0,
                                    collectionView.bounds.size.width,
                                    collectionView.bounds.size.height);
        if (attrs && !CGRectContainsRect(visible, attrs.frame)) {
            [collectionView scrollToItemAtIndexPath:indexPath
                                   atScrollPosition:UICollectionViewScrollPositionCenteredHorizontally
                                           animated:YES];
        }
#else
        [collectionView scrollToItemAtIndexPath:indexPath atScrollPosition:UICollectionViewScrollPositionCenteredHorizontally animated:YES];
#endif
        return;
    }

    if ([self isShowingSourceList]) {
#if (LC_BATCH_MASK & (8|16|32))
        NSArray<LCSGSourceRepo *> *repos = [self displayedRepos];
        if ((NSUInteger)indexPath.item >= repos.count) return;
        self.activeRepo = repos[(NSUInteger)indexPath.item];
#else
        LCSGSourceRepo *repo = [self displayedRepos][(NSUInteger)indexPath.item];
        self.activeRepo = repo;
#endif
        [self rebuildDisplayedApps];
        return;
    }

#if (LC_BATCH_MASK & (8|16|32))
    if ((NSUInteger)indexPath.item >= self.displayedApps.count) return;
#endif
    LCSGAppItem *app = self.displayedApps[(NSUInteger)indexPath.item];
    LCSGAppDetailViewController *detail = [[LCSGAppDetailViewController alloc] init];
    detail.app = app;
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = detail.sheetPresentationController;
        sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
        sheet.prefersGrabberVisible = YES;
    }
    [self presentViewController:detail animated:YES completion:nil];
}

@end

#pragma mark - Host Tab Observer & Floating Switcher

@interface LCSGHostCoordinator : NSObject
@property (nonatomic, weak) UITabBarController *tabBarController;
@property (nonatomic, strong) LCSGOverlayViewController *overlayVC;
@property (nonatomic, strong) UIButton *floatingToggleButton;
@property (nonatomic, assign) BOOL overlayActive;
+ (instancetype)shared;
- (void)start;
@end

@implementation LCSGHostCoordinator {
    NSTimer *_pollTimer;
    NSTimeInterval _pollInterval;
    BOOL _lifecycleObserversInstalled;
    __weak UITabBarController *_observedTabBarController;
}

static void *LCSGTabSelectionContext = &LCSGTabSelectionContext;

+ (instancetype)shared {
    static LCSGHostCoordinator *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[LCSGHostCoordinator alloc] init];
    });
    return inst;
}

- (void)start {
    // 1.5.18: the grid is the sources page by default; the floating button
    // switches back to LiveContainer's own list. An explicit "off" (from a
    // previous toggle) is still respected.
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // LCStrengthen 合并：源页网格默认关闭，可在设置里打开。
    self.overlayActive = [defaults objectForKey:kLCSGEnabledKey] ? [defaults boolForKey:kLCSGEnabledKey] : NO;
    NSLog(@"[LCSourceGrid] Coordinator starting (initial overlayActive=%d)", self.overlayActive);

    // 省电：进后台（保活时进程仍在跑）停源页轮询，回前台激活后
    // 重启并立刻 tick 一次，不等首个间隔。
    if (!_lifecycleObserversInstalled) {
        _lifecycleObserversInstalled = YES;
        __weak typeof(self) weakSelf = self;
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidEnterBackgroundNotification
                        object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
            [weakSelf stopPollTimer];
        }];
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
            __strong typeof(weakSelf) self = weakSelf;
            if (!self || self->_pollTimer) return;
            [self schedulePollTimerWithInterval:0.5];
            [self tick];
        }];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self schedulePollTimerWithInterval:0.5];
        [self tick];
    });
}

- (void)stopPollTimer {
    [_pollTimer invalidate];
    _pollTimer = nil;
    _pollInterval = 0;
}

/// 自适应轮询：源页前台 0.5s 保响应，其余（其它 tab/客体 App/无宿主）
/// 2s 省电。间隔没变不重建定时器。
- (void)schedulePollTimerWithInterval:(NSTimeInterval)interval {
    // 后台不建定时器（保活期间 tick/toggle 等路径也不复活轮询）。
    if (UIApplication.sharedApplication.applicationState ==
        UIApplicationStateBackground) {
        [self stopPollTimer];
        return;
    }
    if (_pollTimer && fabs(_pollInterval - interval) < 0.01) return;
    [_pollTimer invalidate];
    _pollInterval = interval;
    _pollTimer = [NSTimer scheduledTimerWithTimeInterval:interval
                                                  target:self
                                                selector:@selector(tick)
                                                userInfo:nil
                                                 repeats:YES];
    _pollTimer.tolerance = interval * 0.2;
}

- (UIWindow *)activeKeyWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow) return w;
            }
            if (ws.windows.firstObject) return ws.windows.firstObject;
        }
    }
    return nil;
}

- (UITabBarController *)findTabBarControllerFrom:(UIViewController *)vc {
    if (!vc) return nil;
    // Never treat one of our own sheets (the five-tab manager) as the host.
    if ([vc.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) return nil;
    if ([vc isKindOfClass:[UITabBarController class]]) return (UITabBarController *)vc;
    for (UIViewController *child in vc.childViewControllers) {
        UITabBarController *found = [self findTabBarControllerFrom:child];
        if (found) return found;
    }
    return nil;
}

/// 切 tab 立刻 tick，不等轮询：不在源页时轮询是 2s 省电间隔，
/// 以前 App 页切回源页要等下一次 tick 才挂/显网格，原生源列表
/// 先露出来再被网格盖上，就是真机看到的重叠闪烁+切换慢。
- (void)observeTabSelectionOf:(UITabBarController *)tbc {
    if (_observedTabBarController == tbc) return;
    if (_observedTabBarController) {
        [_observedTabBarController removeObserver:self
                                       forKeyPath:@"selectedIndex"
                                          context:LCSGTabSelectionContext];
        [_observedTabBarController removeObserver:self
                                       forKeyPath:@"selectedViewController"
                                          context:LCSGTabSelectionContext];
    }
    _observedTabBarController = tbc;
    if (tbc) {
        [tbc addObserver:self forKeyPath:@"selectedIndex"
                 options:NSKeyValueObservingOptionNew
                 context:LCSGTabSelectionContext];
        [tbc addObserver:self forKeyPath:@"selectedViewController"
                 options:NSKeyValueObservingOptionNew
                 context:LCSGTabSelectionContext];
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context != LCSGTabSelectionContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    // 延到本轮 runloop 末尾：不在 selectedIndex setter 中途改层级，
    // 但仍赶在下一帧绘制前把网格/悬浮按钮状态同步好。
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf tick];
    });
}

- (BOOL)isOnSourcesTab:(UITabBarController *)tbc {
    if (!tbc) return NO;
    NSString *title = (tbc.tabBar.selectedItem.title ?: tbc.selectedViewController.tabBarItem.title ?: @"").lowercaseString;
    if ([title isEqualToString:@"源"] || [title isEqualToString:@"sources"] || [title isEqualToString:@"repos"]) {
        return YES;
    }
    // LiveContainer 3.8.x has 4 tabs: 0=源, 1=App, 2=模块, 3=设置
    if (tbc.viewControllers.count >= 4 && tbc.selectedIndex == 0) {
        return YES;
    }
    return NO;
}

- (void)ensureFloatingButtonInWindow:(UIWindow *)window {
    if (!window) return;
    if (!self.floatingToggleButton) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.backgroundColor = [[LCATSettingsStore shared] resolvedPrimaryColor]; // 源页切换按钮跟主题色
        btn.tintColor = [UIColor whiteColor];
        btn.layer.cornerRadius = 24;
        btn.layer.shadowColor = [UIColor blackColor].CGColor;
        btn.layer.shadowOpacity = 0.25;
        btn.layer.shadowOffset = CGSizeMake(0, 3);
        btn.layer.shadowRadius = 6;
        [btn addTarget:self action:@selector(toggleOverlay) forControlEvents:UIControlEventTouchUpInside];
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        self.floatingToggleButton = btn;
    }
    if (self.floatingToggleButton.superview != window) {
        [self.floatingToggleButton removeFromSuperview];
        [window addSubview:self.floatingToggleButton];
        [NSLayoutConstraint activateConstraints:@[
            [self.floatingToggleButton.trailingAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.trailingAnchor constant:-18],
            [self.floatingToggleButton.bottomAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.bottomAnchor constant:-68],
            [self.floatingToggleButton.widthAnchor constraintEqualToConstant:48],
            [self.floatingToggleButton.heightAnchor constraintEqualToConstant:48]
        ]];
    }
    self.floatingToggleButton.backgroundColor = [[LCATSettingsStore shared] resolvedPrimaryColor];
    NSString *iconName = self.overlayActive ? @"list.bullet" : @"square.grid.2x2.fill";
    [self.floatingToggleButton setImage:[UIImage systemImageNamed:iconName] forState:UIControlStateNormal];
    // tick polls adaptively (0.5s/2s); only restack when something actually covered it.
    if (window.subviews.lastObject != self.floatingToggleButton) {
        [window bringSubviewToFront:self.floatingToggleButton];
    }
}

/// 源页 tab 的控制器：先按 tab 标题认，认不出再用 LC 固定顺序
/// （0=源）。在源页时以 selectedViewController 为准兜底。
- (UIViewController *)sourcesViewControllerIn:(UITabBarController *)tbc
                                    onSources:(BOOL)onSources {
    for (UIViewController *vc in tbc.viewControllers) {
        NSString *title = (vc.tabBarItem.title ?: @"").lowercaseString;
        if ([title isEqualToString:@"源"] || [title isEqualToString:@"sources"] ||
            [title isEqualToString:@"repos"]) {
            return vc;
        }
    }
    if (tbc.viewControllers.count >= 4) return tbc.viewControllers[0];
    return onSources ? tbc.selectedViewController : nil;
}

- (void)mountOverlayOnTabBarController:(UITabBarController *)tbc
                             onSources:(BOOL)onSources {
    // 预挂载：不在源页也先把网格挂到源页控制器上并保持显示，
    // 切回源页那一帧网格已经在位，原生源列表不会先露出来
    // 再被盖住（重叠闪烁根源）。在源页时目标就是当前页，
    // 与以前一致。
    UIViewController *targetVC = onSources
        ? tbc.selectedViewController
        : [self sourcesViewControllerIn:tbc onSources:NO];
    if (!targetVC) return;

    if (!self.overlayVC) {
        self.overlayVC = [[LCSGOverlayViewController alloc] init];
    }

    if (self.overlayVC.parentViewController != targetVC) {
        [self.overlayVC willMoveToParentViewController:nil];
        [self.overlayVC.view removeFromSuperview];
        [self.overlayVC removeFromParentViewController];

        [targetVC addChildViewController:self.overlayVC];
        self.overlayVC.view.frame = targetVC.view.bounds;
        self.overlayVC.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [targetVC.view addSubview:self.overlayVC.view];
        [self.overlayVC didMoveToParentViewController:targetVC];
    }
    // 离屏预挂时 bounds 可能还是旧尺寸，切回来前先对齐，
    // 免得首帧网格尺寸不对、原生列表从边上露出来。
    if (!CGRectEqualToRect(self.overlayVC.view.frame, targetVC.view.bounds) &&
        !CGRectIsEmpty(targetVC.view.bounds)) {
        self.overlayVC.view.frame = targetVC.view.bounds;
    }
    self.overlayVC.view.hidden = NO;
    if (targetVC.view.subviews.lastObject != self.overlayVC.view) {
        [targetVC.view bringSubviewToFront:self.overlayVC.view];
    }
}

- (void)hideOverlay {
    if (self.overlayVC) {
        self.overlayVC.view.hidden = YES;
    }
}

- (void)toggleOverlay {
    self.overlayActive = !self.overlayActive;
    [[NSUserDefaults standardUserDefaults] setBool:self.overlayActive forKey:kLCSGEnabledKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];

    [self tick];
    if (self.overlayActive) {
        [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        }];
    }
}

- (void)tick {
    // 省电：后台不轮询（定时器已停；这里挡住其它路径的直接调用）。
    if (UIApplication.sharedApplication.applicationState ==
        UIApplicationStateBackground) {
        [self stopPollTimer];
        return;
    }
    // The settings-page switch writes the same defaults key; pick it up
    // on the next tick so toggling takes effect immediately, not only
    // at launch.
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:kLCSGEnabledKey]) {
        self.overlayActive = [defaults boolForKey:kLCSGEnabledKey];
    }
    // Inside a guest app the host UI is gone; keep the floating button
    // off. The overlay stays mounted/visible on the (offscreen) sources
    // page so returning to the host doesn't flash the native list first.
    if (!LCUpdaterIsHostUI()) {
        [self schedulePollTimerWithInterval:2.0];
        self.floatingToggleButton.hidden = YES;
        return;
    }
    UIWindow *window = [self activeKeyWindow];
    if (!window) {
        [self schedulePollTimerWithInterval:2.0];
        return;
    }

    UITabBarController *tbc = self.tabBarController;
    if (!tbc || tbc.view.window != window) {
        tbc = [self findTabBarControllerFrom:window.rootViewController];
        self.tabBarController = tbc;
    }
    if (!tbc) {
        [self schedulePollTimerWithInterval:2.0];
        return;
    }
    [self observeTabSelectionOf:tbc];

    BOOL onSources = [self isOnSourcesTab:tbc];
    [self schedulePollTimerWithInterval:onSources ? 0.5 : 2.0];
    BOOL hasModal = (tbc.presentedViewController != nil || self.overlayVC.presentedViewController != nil);

    [self ensureFloatingButtonInWindow:window];
    self.floatingToggleButton.hidden = (!onSources || hasModal);
    if (self.overlayActive) {
        // 预挂载+不随切页隐藏：网格常驻源页，切页首帧即在位。
        [self mountOverlayOnTabBarController:tbc onSources:onSources];
    } else {
        [self hideOverlay];
    }
}

@end

#pragma mark - Entry Point

__attribute__((constructor))
static void LCSGInit(void) {
    @autoreleasepool {
        // Same host gate as the rest of the plugin (guest app / LiveProcess
        // / SideStore are all excluded).
        if (!LCUpdaterIsHostUI()) {
            return;
        }
        NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
        NSLog(@"[LCSourceGrid] Loaded inside LiveContainer %@ (%@)",
                info[@"CFBundleShortVersionString"] ?: @"?",
                info[@"CFBundleVersion"] ?: @"?");
        [[LCSGHostCoordinator shared] start];
    }
}
