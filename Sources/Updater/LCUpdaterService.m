// LCAppUpdater — installed apps, JSON / GitHub sources, and install trigger.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterService.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterSourceDecode.h"
#import "LCUpdaterUnlockPolicy.h"
#import "LCUpdaterMultiDownload.h"
#import "LCATSpringBoardUI.h"
#import "LCATCommon.h"
#import <Security/Security.h>
#import <UIKit/UIKit.h>

/// Source-identity key (upstream 1.5.20 provenance): scheme/host case,
/// default port, fragment and a trailing slash must not split one source
/// into two identities. Path and query are kept (query can carry the
/// unlock parameter that makes a source a different source).
static NSString *LCCanonicalSourceURLKey(NSString *raw) {
    NSString *text = [LCSafeString(raw) stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSURLComponents *c = [NSURLComponents componentsWithString:text];
    if (!c.scheme.length || !c.host.length) {
        return text;
    }
    c.scheme = c.scheme.lowercaseString;
    c.host = c.host.lowercaseString;
    if (([c.scheme isEqualToString:@"http"] && c.port.integerValue == 80) ||
        ([c.scheme isEqualToString:@"https"] && c.port.integerValue == 443)) {
        c.port = nil;
    }
    c.fragment = nil;
    NSString *path = c.path ?: @"";
    while (path.length > 1 && [path hasSuffix:@"/"]) {
        path = [path substringToIndex:path.length - 1];
    }
    c.path = path;
    return c.string ?: text;
}


#pragma mark - Tag/IPA version aliases (upstream 2.0)

// A bound GitHub tag can differ from the IPA's internal version
// (e.g. tag v1.2.8 shipping iOS 1.1.6); comparing tag to installed
// then false-prompts forever. On a confirmed install we record
// tag -> actual for that exact source+asset+size, and that release
// is no longer re-reported. Any change (new tag, new asset, same
// tag repacked with a different size, different source, installed
// version no longer the recorded actual) misses the alias and the
// normal comparison resumes, so real updates are never hidden.
static NSString * const LCVersionAliasesKey = @"LCAppUpdaterVersionAliases";
static NSString * const LCVersionAliasPendingKey = @"LCAppUpdaterVersionAliasPending";

static NSString *LCVersionAliasSourceIdentity(LCSourceApp *sourceApp) {
    if (sourceApp.isGitHub && sourceApp.gitHubFullName.length) {
        return [@"gh:" stringByAppendingString:sourceApp.gitHubFullName.lowercaseString];
    }
    NSString *url = sourceApp.sourceURL.absoluteString;
    return url.length ? LCCanonicalSourceURLKey(url) : @"";
}
static NSString *LCVersionAliasAssetIdentity(LCSourceVersion *version) {
    NSString *asset = version.assetName.length ? version.assetName
        : version.downloadURL.lastPathComponent;
    asset = [asset stringByRemovingPercentEncoding] ?: asset;
    return asset.lowercaseString ?: @"";
}
static NSString *LCVersionAliasKeyFor(NSString *bundleID, NSString *sourceIdentity,
                                      LCSourceVersion *version) {
    if (!bundleID.length || !sourceIdentity.length || !version.version.length) return nil;
    return [NSString stringWithFormat:@"%@|%@|%@|%@|%@",
            bundleID.lowercaseString, sourceIdentity, version.version,
            LCVersionAliasAssetIdentity(version),
            version.size ? version.size.stringValue : @""];
}
static NSMutableDictionary *LCVersionAliasesLoad(void) {
    NSDictionary *stored = [[NSUserDefaults standardUserDefaults]
                            dictionaryForKey:LCVersionAliasesKey];
    return stored ? [stored mutableCopy] : [NSMutableDictionary dictionary];
}
static BOOL LCVersionIsAliased(LCInstalledApp *app, LCSourceApp *sourceApp,
                               LCSourceVersion *version) {
    NSString *key = LCVersionAliasKeyFor(app.bundleIdentifier,
                                         LCVersionAliasSourceIdentity(sourceApp), version);
    if (!key) return NO;
    NSDictionary *record = LCSafeDictionary(LCVersionAliasesLoad()[key]);
    NSString *actual = LCSafeString(record[@"actualVersion"]);
    if (!actual.length || ![actual isEqualToString:app.version ?: @""]) return NO;
    NSString *actualBuild = LCSafeString(record[@"actualBuild"]);
    if (actualBuild.length && app.buildVersion.length &&
        ![actualBuild isEqualToString:app.buildVersion]) return NO;
    return YES;
}
static NSTimeInterval LCBundleInfoMtime(NSString *bundlePath) {
    if (!bundlePath.length) return 0;
    NSString *info = [bundlePath stringByAppendingPathComponent:@"Info.plist"];
    NSDate *date = [[NSFileManager defaultManager] attributesOfItemAtPath:info error:nil]
        [NSFileModificationDate];
    return date ? date.timeIntervalSince1970 : 0;
}
// Record a pending alias at install handoff; it only becomes a real
// alias once a later scan proves the bundle actually changed
// (version/build flip, fresh appearance, or Info.plist mtime move
// for a same-version reinstall). Cancel/failure leaves no trace
// after the pending entry expires.
static void LCVersionAliasRecordPending(LCInstalledApp *before, NSString *bundleID,
                                        LCSourceApp *sourceApp, LCSourceVersion *version) {
    NSString *key = LCVersionAliasKeyFor(bundleID,
                                         LCVersionAliasSourceIdentity(sourceApp), version);
    if (!key) return;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *pending = [[defaults dictionaryForKey:LCVersionAliasPendingKey]
                                    mutableCopy] ?: [NSMutableDictionary dictionary];
    pending[key] = @{@"bundle": bundleID.lowercaseString,
                     @"beforeVersion": before.version ?: @"",
                     @"beforeBuild": before.buildVersion ?: @"",
                     @"beforeMtime": @(LCBundleInfoMtime(before.bundlePath)),
                     @"at": @([[NSDate date] timeIntervalSince1970])};
    [defaults setObject:pending forKey:LCVersionAliasPendingKey];
}
static void LCVersionAliasReconcilePending(NSArray<LCInstalledApp *> *installed) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary *pending = [defaults dictionaryForKey:LCVersionAliasPendingKey];
    if (!pending.count) return;
    NSMutableDictionary *remaining = [pending mutableCopy];
    NSMutableDictionary *aliases = nil;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    for (NSString *key in pending) {
        NSDictionary *entry = LCSafeDictionary(pending[key]);
        NSTimeInterval at = [entry[@"at"] doubleValue];
        if (at <= 0 || now - at > 900) { [remaining removeObjectForKey:key]; continue; }
        NSString *bundle = LCSafeString(entry[@"bundle"]);
        LCInstalledApp *app = nil;
        for (LCInstalledApp *candidate in installed) {
            if ([candidate.bundleIdentifier.lowercaseString isEqualToString:bundle ?: @""]) {
                app = candidate; break;
            }
        }
        if (!app || !app.version.length) continue;
        NSString *beforeVersion = LCSafeString(entry[@"beforeVersion"]) ?: @"";
        NSString *beforeBuild = LCSafeString(entry[@"beforeBuild"]) ?: @"";
        BOOL landed = !beforeVersion.length
            || ![beforeVersion isEqualToString:app.version]
            || (beforeBuild.length && app.buildVersion.length &&
                ![beforeBuild isEqualToString:app.buildVersion])
            || LCBundleInfoMtime(app.bundlePath) > [entry[@"beforeMtime"] doubleValue] + 1;
        if (!landed) continue;
        if (!aliases) aliases = LCVersionAliasesLoad();
        aliases[key] = @{@"actualVersion": app.version,
                         @"actualBuild": app.buildVersion ?: @"",
                         @"recordedAt": @(now)};
        [remaining removeObjectForKey:key];
    }
    if (aliases) {
        // Keep the store bounded: drop the oldest records past 64.
        while (aliases.count > 64) {
            NSString *oldest = nil; NSTimeInterval oldestAt = DBL_MAX;
            for (NSString *key in aliases) {
                NSTimeInterval recorded = [LCSafeDictionary(aliases[key])[@"recordedAt"] doubleValue];
                if (recorded < oldestAt) { oldestAt = recorded; oldest = key; }
            }
            if (!oldest) break;
            [aliases removeObjectForKey:oldest];
        }
        [defaults setObject:aliases forKey:LCVersionAliasesKey];
    }
    if (remaining.count != pending.count) {
        [defaults setObject:remaining forKey:LCVersionAliasPendingKey];
    }
}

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
- (NSURL *)cacheFileURLForJSONSource:(NSURL *)url unlocked:(BOOL)unlocked;
- (NSData *)fetchURL:(NSURL *)url headers:(NSDictionary<NSString *, NSString *> *)headers cachePolicy:(NSURLRequestCachePolicy)cachePolicy response:(NSHTTPURLResponse **)response error:(NSError **)error;
- (NSData *)fetchURL:(NSURL *)url headers:(NSDictionary<NSString *, NSString *> *)headers cachePolicy:(NSURLRequestCachePolicy)cachePolicy timeout:(NSTimeInterval)timeout response:(NSHTTPURLResponse **)response error:(NSError **)error;
/// totalTimeout > 0 caps the whole synchronous wait (the request
/// timeout alone is an idle timer, and the semaphore grace used to
/// stretch an 8s proof fetch to ~23s).
- (NSData *)fetchURL:(NSURL *)url headers:(NSDictionary<NSString *, NSString *> *)headers cachePolicy:(NSURLRequestCachePolicy)cachePolicy timeout:(NSTimeInterval)timeout totalTimeout:(NSTimeInterval)totalTimeout response:(NSHTTPURLResponse **)response error:(NSError **)error;
/// Fetch + decode a source payload (appstore_v2 UA retry and the
/// ysign refetch loop included, like loadJSONSource) within one
/// overall deadline. udid nil fetches the plain payload and sends
/// no UDID; non-nil appends ?udid= (https only). Nil on any failure.
- (NSDictionary *)fetchSourceDictionaryForURL:(NSURL *)url udid:(NSString *)udid deadline:(NSDate *)deadline;
/// UDID proof payload with short-TTL reuse: repeated ?udid= pulls
/// in quick succession (add-source recovery + redeem preflight +
/// failure recheck + success refresh) look like abuse to source
/// backends and can get the UDID blacklisted. Same source+UDID
/// reuses the last proof payload instead of pulling again.
- (NSDictionary *)proofDictionaryForURL:(NSURL *)url udid:(NSString *)udid forceFresh:(BOOL)forceFresh;
- (NSDictionary *)freshProofDictionaryForURL:(NSURL *)url udid:(NSString *)udid found:(BOOL *)found;
- (NSDictionary *)freshProofDictionaryForURL:(NSURL *)url udid:(NSString *)udid found:(BOOL *)found date:(NSDate **)date;
- (void)invalidateProofCacheForSourceURL:(NSURL *)url;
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
static const NSInteger kParsedCacheVersion = 5;
static NSString * const kDeviceUDIDKey = @"LCAppUpdaterDeviceUDID";
static NSString * const kUnlockedSourcesKey = @"LCAppUpdaterUnlockedSources";
/// Per-source redeemed UDID (authorization key -> UDID). A single
/// global UDID meant redeeming source B with a different UDID
/// silently re-pointed source A at the wrong UDID and re-locked it.
static NSString * const kUnlockedSourceUDIDsKey = @"LCAppUpdaterUnlockedSourceUDIDs";
/// Sources whose unlock the user explicitly cleared: re-adding the
/// source must not silently auto-restore authorization from a UDID
/// proof (the clear-unlock dialog promises re-redeeming is needed).
/// A successful manual redeem removes the tombstone.
static NSString * const kClearedUnlockSourcesKey = @"LCAppUpdaterClearedUnlockSources";
static NSString * const kEncryptedSourceUserAgent = @"esign/LCSign/CFNetwork";

/// Latest = first non-prerelease version (versions arrive newest-first).
/// A GitHub pre-release is never promoted to "latest" — same rule as the
/// plugin self-update channel, which only checks stable releases. The
/// pre-release stays in the version history, labelled as such. A source
/// with only pre-releases has no latest (nil), so nothing is pushed.
static LCSourceVersion *LCStableLatestVersion(NSArray<LCSourceVersion *> *versions) {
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

/// Upstream 1.5.23 redirect guard: UDID/unlock code never follow an
/// https->http downgrade, and a redeem never redirects cross-host.
@interface LCUpdaterServiceRedirector : NSObject <NSURLSessionTaskDelegate>
@end
@implementation LCUpdaterServiceRedirector
- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(__unused NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    if (!LCUpdaterUnlockRedirectIsAllowed(task.originalRequest.URL, request.URL)) {
        completionHandler(nil);
        return;
    }
    completionHandler(request);
}
@end

@implementation LCUpdaterService {
    NSURLSession *_session;
    LCUpdaterServiceRedirector *_redirector;
    NSObject *_persistLock;
    dispatch_queue_t _refreshStateQueue;
    // Serial snapshot-build queue: full refresh, single-source
    // refresh and disk-cache load used to build concurrently on
    // global queues and overwrite each other's latestSnapshot
    // (stale base merged over a newer full snapshot and vice versa).
    dispatch_queue_t _buildQueue;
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

/// Translation was removed, but installs that used it still hold
/// the user's API key in the Keychain (service LCAppUpdater,
/// accounts TranslationAPIKey / TranslationAPIKey.<provider>) and
/// a plaintext fallback + settings in defaults
/// (LCAppUpdaterTranslation*). Delete both once at startup; the
/// feature is gone, so nothing may keep the secret around.
static void LCUpdaterPurgeTranslationResidue(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSString *account in @[@"TranslationAPIKey",
                                    @"TranslationAPIKey.openai",
                                    @"TranslationAPIKey.deepseek",
                                    @"TranslationAPIKey.qwen",
                                    @"TranslationAPIKey.custom"]) {
            NSDictionary *query = @{
                (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                (__bridge id)kSecAttrService: @"LCAppUpdater",
                (__bridge id)kSecAttrAccount: account,
            };
            (void)SecItemDelete((__bridge CFDictionaryRef)query);
        }
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        BOOL removed = NO;
        for (NSString *key in defaults.dictionaryRepresentation.allKeys) {
            if ([key hasPrefix:@"LCAppUpdaterTranslation"]) {
                [defaults removeObjectForKey:key];
                removed = YES;
            }
        }
        if (removed) [defaults synchronize];
    });
}

- (instancetype)init {
    self = [super init];
    if (self) {
        LCUpdaterPurgeTranslationResidue();
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
        config.timeoutIntervalForRequest = kRequestTimeout;
        config.timeoutIntervalForResource = 60.0;
        config.HTTPAdditionalHeaders = @{@"User-Agent": kUserAgent};
        _redirector = [[LCUpdaterServiceRedirector alloc] init];
        _session = [NSURLSession sessionWithConfiguration:config
                                                 delegate:_redirector
                                            delegateQueue:nil];
        _persistLock = [[NSObject alloc] init];
        _refreshStateQueue = dispatch_queue_create("com.lcappupdater.refresh", DISPATCH_QUEUE_SERIAL);
        _buildQueue = dispatch_queue_create("com.lcappupdater.build", DISPATCH_QUEUE_SERIAL);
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
        // Capture data containers BEFORE deleting the bundle: the lookup
        // reads LCDataUUID from LCAppInfo.plist inside the .app, so after
        // deletion only the LCContainerInfo fallback remains and thorough
        // deletes could leave the container behind as reinstall residue.
        NSArray<NSString *> *dataPaths = deleteData ? [self dataContainerPathsForApp:app] : @[];
        NSError *error = nil;
        if (!LCATRemoveItemForcefully(app.bundlePath, &error)) {
            NSString *message = error.localizedDescription ?: LCLocalized(@"无法删除应用文件。");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, message); });
            return;
        }
        // Same folder may also exist in the other root (private/shared);
        // the scan dedupes private-first, so the shared copy is invisible
        // yet blocks reinstall at the destination path. Remove matching
        // or invalid-skeleton copies in both roots.
        if (app.folderName.length && ![app.folderName containsString:@"/"]) {
            NSMutableArray<NSString *> *roots = [NSMutableArray arrayWithObject:
                [LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents/Applications"]];
            NSString *group = LCUpdaterAppGroupPath();
            if (group.length) [roots addObject:[[group stringByAppendingPathComponent:@"LiveContainer"]
                                                  stringByAppendingPathComponent:@"Applications"]];
            for (NSString *root in roots) {
                NSString *copy = [root stringByAppendingPathComponent:app.folderName];
                if ([copy isEqualToString:app.bundlePath]) continue;
                if (![[NSFileManager defaultManager] fileExistsAtPath:copy]) continue;
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
                    [copy stringByAppendingPathComponent:@"Info.plist"]];
                NSString *bid = LCSafeString(LCSafeDictionary(info)[@"CFBundleIdentifier"]);
                if (!bid.length || [bid caseInsensitiveCompare:app.bundleIdentifier ?: @""] == NSOrderedSame) {
                    LCATRemoveItemForcefully(copy, nil);
                }
            }
        }
        NSMutableArray<NSString *> *failed = [NSMutableArray array];
        if (deleteData) {
            for (NSString *path in dataPaths) {
                NSError *dataError = nil;
                if (!LCATRemoveItemForcefully(path, &dataError)) {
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

- (BOOL)refreshInFlight {
    __block BOOL refreshing = NO;
    dispatch_sync(_refreshStateQueue, ^{ refreshing = self->_refreshing; });
    return refreshing;
}

#pragma mark - Locked sources (upstream 1.5.23)

/// Real UDID shape only: legacy 40-hex, or modern
/// 8hex-16hex (e.g. 00008030-001A2B3C4D5E6F70). This rejects
/// identifierForVendor and other UUIDs, which must never be
/// passed off as the device UDID to an unlock server.
static BOOL LCUpdaterIsRealUDID(NSString *value) {
    NSString *v = [LCSafeString(value) stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSCharacterSet *hex = [NSCharacterSet
        characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
    if (v.length == 40) {
        return [v rangeOfCharacterFromSet:hex.invertedSet].location == NSNotFound;
    }
    if (v.length == 25 && [v characterAtIndex:8] == '-') {
        NSString *joined = [[v substringToIndex:8]
            stringByAppendingString:[v substringFromIndex:9]];
        return [joined rangeOfCharacterFromSet:hex.invertedSet].location == NSNotFound;
    }
    return NO;
}

/// Auto-detect this device's real UDID so the unlock prompt can
/// prefill it instead of asking the user to type it. A sandboxed
/// app cannot read the UDID from the system (identifierForVendor
/// is not it, MobileGestalt is entitlement-gated), but when LC
/// itself was signed with a development profile (SideStore /
/// AltStore / free or paid dev certificate) the host's
/// embedded.mobileprovision carries ProvisionedDevices with this
/// device's UDID. TrollStore / enterprise / App Store builds
/// have no such entry and fall back to manual entry. Read-only;
/// the value is only ever sent where a typed UDID would go
/// (HTTPS redeem / ?udid= refresh of an unlocked source).
static NSString *LCUpdaterAutoDetectedUDID(void) {
    // dispatch_once: concurrent first callers used to race the
    // didRead flag — one set it before filling the cache and the
    // others returned nil for a device whose UDID was detectable.
    static NSString *cached = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
    NSString *profilePath = [NSBundle.mainBundle
        pathForResource:@"embedded" ofType:@"mobileprovision"];
    NSData *raw = profilePath.length
        ? [NSData dataWithContentsOfFile:profilePath] : nil;
    if (raw.length >= 32) {
        NSData *startTag = [@"<plist" dataUsingEncoding:NSASCIIStringEncoding];
        NSData *endTag = [@"</plist>" dataUsingEncoding:NSASCIIStringEncoding];
        NSRange start = [raw rangeOfData:startTag options:0
                                   range:NSMakeRange(0, raw.length)];
        if (start.location != NSNotFound) {
            NSRange end = [raw rangeOfData:endTag options:0
                range:NSMakeRange(start.location,
                                  raw.length - start.location)];
            if (end.location != NSNotFound) {
                NSData *plistData = [raw subdataWithRange:
                    NSMakeRange(start.location,
                                NSMaxRange(end) - start.location)];
                NSDictionary *dict = [NSPropertyListSerialization
                    propertyListWithData:plistData options:0
                                  format:NULL error:nil];
                // Only a single-device profile identifies this
                // device. A paid-team profile lists many devices
                // and the first entry is usually somebody else's:
                // pre-filling it would burn the unlock code on the
                // wrong UDID. Multiple entries fall through to the
                // defaults search / manual entry.
                NSMutableDictionary<NSString *, NSString *> *devices =
                    [NSMutableDictionary dictionary];
                for (id device in LCSafeArray(dict[@"ProvisionedDevices"]) ?: @[]) {
                    NSString *udid = [LCSafeString(device)
                        stringByTrimmingCharactersInSet:
                            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (LCUpdaterIsRealUDID(udid)) {
                        devices[udid.uppercaseString] = udid;
                    }
                }
                if (devices.count == 1) {
                    cached = devices.allValues.firstObject;
                    return;
                }
            }
        }
    }
    // Secondary: a UDID-shaped value under a *udid* key in the
    // host defaults or the shared SideStore suite (another tool
    // may have stored it there). Shape-checked, never guessed.
    NSMutableArray<NSUserDefaults *> *suites = [NSMutableArray arrayWithObject:
        [NSUserDefaults standardUserDefaults]];
    NSUserDefaults *sideStore = [[NSUserDefaults alloc]
        initWithSuiteName:@"group.com.SideStore.SideStore"];
    if (sideStore) [suites addObject:sideStore];
    // Same single-candidate rule: several distinct UDID-shaped
    // values under *udid* keys cannot be told apart (dictionary
    // order is arbitrary), and guessing risks the wrong device.
    NSMutableDictionary<NSString *, NSString *> *candidates =
        [NSMutableDictionary dictionary];
    for (NSUserDefaults *suite in suites) {
        NSDictionary *all = suite.dictionaryRepresentation;
        for (NSString *key in all) {
            if ([key rangeOfString:@"udid"
                           options:NSCaseInsensitiveSearch].location == NSNotFound) {
                continue;
            }
            NSString *value = [LCSafeString(all[key])
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (LCUpdaterIsRealUDID(value)) {
                candidates[value.uppercaseString] = value;
            }
        }
    }
    if (candidates.count == 1) {
        cached = candidates.allValues.firstObject;
        return;
    }
    });
    return cached;
}

- (NSString *)deviceUDID {
    NSString *stored = LCSafeString([[self defaults] stringForKey:kDeviceUDIDKey]);
    stored = [stored stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (stored.length) { return stored; }
    for (NSString *key in @[@"LCUDID", @"UDID", @"DeviceUDID", @"deviceUDID"]) {
        NSString *value = [LCSafeString([[self defaults] stringForKey:key])
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (value.length >= 20) { return value; }
    }
    // Nothing typed yet: prefill from the host signing profile
    // when it carries this device (see above). Not persisted
    // here; redeem persists on submit as before, and the field
    // stays editable if the user needs a different UDID.
    return LCUpdaterAutoDetectedUDID();
}
- (NSSet<NSString *> *)unlockedSourceKeys {
    NSArray *stored = LCSafeArray([[self defaults] arrayForKey:kUnlockedSourcesKey]);
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (id item in stored ?: @[]) {
        NSString *key = LCSafeString(item);
        if ([key hasPrefix:@"unlock:v1:"]) { [keys addObject:key]; }
    }
    return keys;
}
- (NSMutableDictionary<NSString *, NSString *> *)unlockedSourceUDIDs {
    NSDictionary *stored = LCSafeDictionary(
        [[self defaults] dictionaryForKey:kUnlockedSourceUDIDsKey]);
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    for (id rawKey in stored ?: @{}) {
        NSString *key = LCSafeString(rawKey);
        NSString *udid = [LCSafeString(stored[rawKey])
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([key hasPrefix:@"unlock:v1:"] && udid.length) {
            map[key] = udid;
        }
    }
    return map;
}
- (BOOL)isUnlockedJSONSource:(NSURL *)url {
    NSString *key = LCUpdaterUnlockAuthorizationKey(url);
    return key.length && [[self unlockedSourceKeys] containsObject:key];
}
/// UDID redeemed for this exact source; legacy authorizations
/// (before per-source storage) fall back to the global UDID.
- (NSString *)deviceUDIDForSourceURL:(NSURL *)url {
    NSString *key = LCUpdaterUnlockAuthorizationKey(url);
    if (key.length) {
        NSString *perSource = [self unlockedSourceUDIDs][key];
        if (perSource.length) { return perSource; }
    }
    return [self deviceUDID];
}
- (NSSet<NSString *> *)clearedUnlockSourceKeys {
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (id item in LCSafeArray([[self defaults]
            arrayForKey:kClearedUnlockSourcesKey]) ?: @[]) {
        NSString *key = LCSafeString(item);
        if ([key hasPrefix:@"unlock:v1:"]) [keys addObject:key];
    }
    return keys;
}
- (void)clearUnlockAuthorizationsForURLs:(NSArray<NSURL *> *)urls {
    NSMutableSet<NSString *> *drop = [NSMutableSet set];
    for (NSURL *url in urls) {
        NSString *key = LCUpdaterUnlockAuthorizationKey(url);
        if (key.length) { [drop addObject:key]; }
        // A cached positive proof must not resurrect a cleared
        // authorization on the next add-source recovery.
        [self invalidateProofCacheForSourceURL:url];
    }
    if (!drop.count) return;
    // Tombstone first: delete-source + re-add must not auto-restore
    // what the user explicitly cleared (dialog says re-redeem).
    @synchronized (_persistLock) {
        NSMutableSet<NSString *> *cleared =
            [[self clearedUnlockSourceKeys] mutableCopy];
        [cleared unionSet:drop];
        [[self defaults] setObject:cleared.allObjects
                            forKey:kClearedUnlockSourcesKey];
        [[self defaults] synchronize];
    }
    // 清除解锁连带删解锁版载荷缓存：只删授权标记的话，解锁后的源内容
    // 还留在解锁缓存文件里，重新添加源会被当成已解锁内容读回。
    // HTTP validators from the unlocked payload must go too, or a
    // later locked fetch revalidates against the unlocked ETag and
    // a 304 pins the locked cache as current.
    for (NSURL *url in urls) {
        NSURL *unlockedCache = [self cacheFileURLForJSONSource:url unlocked:YES];
        if (unlockedCache) {
            [[NSFileManager defaultManager] removeItemAtURL:unlockedCache error:nil];
        }
        NSString *parsedKey = [@"json:" stringByAppendingString:url.absoluteString ?: @""];
        // 解析缓存（plist）与 validators（meta）一并清：只清 meta 的话
        // 解锁版解析结果还会被读回，清除解锁等于没清。
        for (NSString *suffix in @[@"plist", @"meta"]) {
            NSURL *file = [self parsedCacheFileURLForKey:parsedKey suffix:suffix];
            if (file) {
                [[NSFileManager defaultManager] removeItemAtURL:file error:nil];
            }
        }
    }
    @synchronized (_persistLock) {
        NSMutableSet<NSString *> *keys = [[self unlockedSourceKeys] mutableCopy];
        NSMutableDictionary<NSString *, NSString *> *udids =
            [self unlockedSourceUDIDs];
        NSUInteger before = keys.count + udids.count;
        [keys minusSet:drop];
        [udids removeObjectsForKeys:drop.allObjects];
        if (keys.count + udids.count != before) {
            if (keys.count) {
                [[self defaults] setObject:keys.allObjects forKey:kUnlockedSourcesKey];
            } else {
                [[self defaults] removeObjectForKey:kUnlockedSourcesKey];
            }
            if (udids.count) {
                [[self defaults] setObject:udids forKey:kUnlockedSourceUDIDsKey];
            } else {
                [[self defaults] removeObjectForKey:kUnlockedSourceUDIDsKey];
            }
            [[self defaults] synchronize];
        }
    }
}
- (void)clearUnlockAuthorizationForSourceURL:(NSURL *)url {
    if (!url) return;
    // 只清该源授权+解锁/解析缓存；不删源、不动全局 UDID 与其他源。
    [self clearUnlockAuthorizationsForURLs:@[url]];
}

#pragma mark - UDID proof throttle

static NSMutableDictionary<NSString *, NSDictionary *> *LCProofCache(void) {
    static NSMutableDictionary *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    return cache;
}

/// In-flight proof fetches, keyed like the cache: concurrent
/// callers for the same source+UDID join the leader instead of
/// each pulling ?udid= (burst pulls get UDIDs blacklisted).
/// Guarded by @synchronized(LCProofCache()) like the cache itself.
static NSMutableDictionary<NSString *, NSMutableDictionary *> *
LCProofInFlight(void) {
    static NSMutableDictionary *flights;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ flights = [NSMutableDictionary dictionary]; });
    return flights;
}

/// Per-source invalidation generation (authKey -> NSNumber).
/// Clearing an unlock bumps it, so a proof fetch that was already
/// in flight cannot write its (positive) result back over the
/// cleared authorization when it lands.
static NSMutableDictionary<NSString *, NSNumber *> *LCProofGenerations(void) {
    static NSMutableDictionary *generations;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ generations = [NSMutableDictionary dictionary]; });
    return generations;
}

static NSString *LCProofCacheKey(NSURL *url, NSString *udid) {
    NSString *authKey = LCUpdaterUnlockAuthorizationKey(url);
    if (!authKey.length || !udid.length) return nil;
    return [NSString stringWithFormat:@"%@|%@", authKey, udid.uppercaseString];
}

/// Fresh cached proof payload, or nil. *found distinguishes
/// "fresh entry, payload was nil/negative" from "no fresh entry".
/// Positive proof reuses for 5 min, negative 2 min, fetch
/// failure 1 min: long enough to collapse add+redeem+refresh
/// bursts, short enough that a later manual retry re-checks.
- (NSDictionary *)freshProofDictionaryForURL:(NSURL *)url
                                        udid:(NSString *)udid
                                       found:(BOOL *)found {
    return [self freshProofDictionaryForURL:url udid:udid
                                      found:found date:nil];
}
- (NSDictionary *)freshProofDictionaryForURL:(NSURL *)url
                                        udid:(NSString *)udid
                                       found:(BOOL *)found
                                        date:(NSDate **)date {
    if (found) *found = NO;
    if (date) *date = nil;
    NSString *key = LCProofCacheKey(url, udid);
    if (!key) return nil;
    NSDictionary *entry = nil;
    @synchronized (LCProofCache()) {
        entry = LCProofCache()[key];
    }
    NSDate *entryDate = entry[@"date"];
    if (!entryDate) return nil;
    NSTimeInterval age = -[entryDate timeIntervalSinceNow];
    id payload = entry[@"payload"];
    NSDictionary *dict = [payload isKindOfClass:[NSDictionary class]]
        ? payload : nil;
    NSTimeInterval ttl = !dict ? 60.0
        : (LCUpdaterUnlockPayloadProvesAuthorizedForSource(dict, YES)
               ? 300.0 : 120.0);
    if (age >= ttl) return nil;
    if (found) *found = YES;
    if (date) *date = entry[@"date"];
    return dict;
}

- (NSDictionary *)proofDictionaryForURL:(NSURL *)url
                                   udid:(NSString *)udid
                             forceFresh:(BOOL)forceFresh {
    if (!forceFresh) {
        BOOL found = NO;
        NSDictionary *cached = [self freshProofDictionaryForURL:url
                                                           udid:udid
                                                          found:&found];
        if (found) return cached;
    }
    NSString *key = LCProofCacheKey(url, udid);
    NSString *authKey = LCUpdaterUnlockAuthorizationKey(url);
    if (!key || !authKey.length) {
        return [self fetchSourceDictionaryForURL:url
                                            udid:udid
                                        deadline:[NSDate dateWithTimeIntervalSinceNow:12.0]];
    }
    // Join an in-flight fetch for the same source+UDID instead of
    // pulling ?udid= again; the leader publishes its result to
    // every waiter. forceFresh callers join too — the flight they
    // join started moments ago, which is fresher than the cache
    // entry forceFresh was bypassing.
    NSMutableDictionary *flight = nil;
    dispatch_semaphore_t waiter = nil;
    NSUInteger generation = 0;
    @synchronized (LCProofCache()) {
        generation = LCProofGenerations()[authKey].unsignedIntegerValue;
        flight = LCProofInFlight()[key];
        if (flight) {
            waiter = dispatch_semaphore_create(0);
            [flight[@"waiters"] addObject:waiter];
        } else {
            flight = [@{@"waiters": [NSMutableArray array],
                        @"generation": @(generation)} mutableCopy];
            LCProofInFlight()[key] = flight;
        }
    }
    if (waiter) {
        // Leader deadline is 12s; allow grace, then fall back to
        // whatever the cache holds rather than pulling ourselves.
        dispatch_semaphore_wait(waiter, dispatch_time(
            DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)));
        @synchronized (LCProofCache()) {
            if ([flight[@"invalidated"] boolValue]) return nil;
            id payload = flight[@"payload"];
            return [payload isKindOfClass:[NSDictionary class]]
                ? payload : nil;
        }
    }
    NSDictionary *dict = [self
        fetchSourceDictionaryForURL:url
                               udid:udid
                           deadline:[NSDate dateWithTimeIntervalSinceNow:12.0]];
    NSArray *waiters = nil;
    BOOL invalidated = NO;
    @synchronized (LCProofCache()) {
        invalidated =
            LCProofGenerations()[authKey].unsignedIntegerValue != generation;
        if (invalidated) {
            // Unlock was cleared while this fetch was in flight:
            // discard the result entirely — writing it to the
            // proof cache (or handing it to a recovery waiter)
            // would resurrect the cleared authorization.
            flight[@"invalidated"] = @YES;
        } else {
            LCProofCache()[key] = @{
                @"date": [NSDate date],
                @"payload": dict ?: [NSNull null],
            };
            flight[@"payload"] = dict ?: [NSNull null];
        }
        if (LCProofInFlight()[key] == flight) {
            [LCProofInFlight() removeObjectForKey:key];
        }
        waiters = [flight[@"waiters"] copy];
    }
    for (dispatch_semaphore_t sem in waiters) {
        dispatch_semaphore_signal(sem);
    }
    return invalidated ? nil : dict;
}

- (void)invalidateProofCacheForSourceURL:(NSURL *)url {
    NSString *authKey = LCUpdaterUnlockAuthorizationKey(url);
    if (!authKey.length) return;
    NSString *prefix = [authKey stringByAppendingString:@"|"];
    @synchronized (LCProofCache()) {
        // Bump the generation so any in-flight proof for this
        // source discards its result instead of writing it back.
        LCProofGenerations()[authKey] =
            @(LCProofGenerations()[authKey].unsignedIntegerValue + 1);
        for (NSString *key in [LCProofCache().allKeys copy]) {
            if ([key hasPrefix:prefix]) {
                [LCProofCache() removeObjectForKey:key];
            }
        }
    }
}

- (NSURL *)fetchURLForJSONSource:(NSURL *)url {
    if (![self isUnlockedJSONSource:url]) return url;
    NSString *udid = [self deviceUDIDForSourceURL:url];
    if (!udid.length) return url;
    return LCUpdaterURLByAppendingUDID(url, udid) ?: url;
}
- (void)redeemUnlockCode:(NSString *)code
                    udid:(NSString *)udid
               unlockURL:(NSURL *)unlockURL
               sourceURL:(NSURL *)sourceURL
              completion:(void (^)(BOOL, NSString * _Nullable))completion {
    void (^done)(BOOL, NSString *) = ^(BOOL success, NSString *message) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(success, message); });
        }
    };
    if (!LCUpdaterURLIsHTTPS(unlockURL)) {
        done(NO, LCLocalized(@"解锁需要 HTTPS 地址。"));
        return;
    }
    // Pre-checks BEFORE the code is consumed: redeeming against a
    // source that can never be authorized (http / userinfo / not
    // added / disabled) used to report success, burn the code, and
    // leave the source locked forever.
    NSString *authKey = LCUpdaterUnlockAuthorizationKey(sourceURL);
    if (!authKey.length) {
        done(NO, LCLocalized(@"解锁需要 HTTPS 地址。"));
        return;
    }
    // Resolve to the configured URL object: the caller's copy can
    // differ in trailing slash / percent-encoding (parsed-cache
    // round-trip), and an exact-string match then refused the
    // redeem as 未添加, while cache/parsed-key cleanup below would
    // have missed the stored source's files anyway. The
    // authorization key is the identity that matters.
    NSURL *configuredURL = nil;
    for (NSURL *item in [self jsonSourceURLs]) {
        if ([item.absoluteString isEqualToString:sourceURL.absoluteString] ||
            [LCUpdaterUnlockAuthorizationKey(item) isEqualToString:authKey]) {
            configuredURL = item;
            break;
        }
    }
    if (!configuredURL || ![self isJSONSourceEnabled:configuredURL]) {
        done(NO, LCLocalized(@"这个源未添加或已停用，请先添加并启用后再解锁。"));
        return;
    }
    sourceURL = configuredURL;
    NSURL *redeemURL = LCUpdaterUnlockRedeemURL(unlockURL, udid, code);
    if (!redeemURL) {
        done(NO, LCLocalized(@"请输入 UDID 和解锁码。"));
        return;
    }
    NSString *trimmedUDID = [udid stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // One redeem per source at a time: the alert dismisses
    // immediately, so a second tap used to redeem the same code
    // twice while the first request was still in flight.
    static NSMutableSet<NSString *> *inFlight;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inFlight = [NSMutableSet set]; });
    @synchronized (inFlight) {
        if ([inFlight containsObject:authKey]) {
            done(NO, LCLocalized(@"正在兑换，请稍候。"));
            return;
        }
        [inFlight addObject:authKey];
    }
    // Capture pre-redeem cache files: the unlocked cache identity
    // is UDID-scoped, so after persisting the new UDID the old
    // file would be orphaned and could be served as stale
    // unlocked content on a later network failure.
    NSURL *oldUnlockedCache = [self cacheFileURLForJSONSource:sourceURL unlocked:YES];
    // The global UDID is NOT overwritten on submit: a failed redeem
    // with a mistyped UDID used to re-point the global (and every
    // legacy authorization resolving through it) at the wrong
    // value. saveAuthorization persists it on success only; the
    // in-flow proof recheck below covers a lost success response.
    // Effective UDID other (legacy) authorizations currently
    // resolve through, captured before any success overwrite.
    NSString *effectivePreviousUDID = [self deviceUDID];
    @synchronized (_persistLock) {
        // Pin legacy authorizations to the UDID they were using
        // before a successful redeem overwrites the global: a
        // failed redeem with a
        // different UDID used to re-point every legacy source at
        // the new (possibly mistyped) UDID and re-lock them, since
        // the backfill only ran on success.
        if (effectivePreviousUDID.length &&
            ![effectivePreviousUDID isEqualToString:trimmedUDID]) {
            NSMutableSet<NSString *> *keys =
                [[self unlockedSourceKeys] mutableCopy];
            NSMutableDictionary<NSString *, NSString *> *udids =
                [self unlockedSourceUDIDs];
            BOOL pinned = NO;
            for (NSString *key in keys) {
                if (!udids[key].length) {
                    udids[key] = effectivePreviousUDID;
                    pinned = YES;
                }
            }
            if (pinned) {
                [[self defaults] setObject:udids
                                    forKey:kUnlockedSourceUDIDsKey];
                [[self defaults] synchronize];
            }
        }
    }
    NSDate *redeemStart = [NSDate date];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // UDID-only recovery proof (upstream 1.5.24): fetch the
        // source with ?udid= and check whether the payload already
        // proves this UDID authorized. Best-effort: any failure
        // just means "no proof", never blocks the redeem itself.
        // One 12s overall deadline covers the UA retry and the
        // ysign refetch loop (the old per-fetch 8s timeouts stacked
        // to ~23s each through the semaphore grace, and a refetch
        // result was silently treated as "no proof").
        // One proof payload per redeem, reused from the short-TTL
        // cache when add-source recovery just pulled it: preflight
        // and the failure recheck must not each pull ?udid= again
        // (burst pulls get UDIDs blacklisted by source backends).
        __block NSDictionary *proofDict = nil;
        __block BOOL proofLoaded = NO;
        // Was the preflight verdict served from a cached negative
        // proof (not a pull made during this redeem)? Then a failed
        // redeem earns one fresh proof pull below: the cached
        // negative may predate the server authorizing this UDID.
        BOOL cachedProofFound = NO;
        NSDictionary *cachedProof = [self
            freshProofDictionaryForURL:sourceURL
                                  udid:trimmedUDID
                                 found:&cachedProofFound];
        BOOL cachedNegativeProof = cachedProofFound &&
            !LCUpdaterUnlockPayloadProvesAuthorizedForSource(cachedProof, YES);
        BOOL (^serverAlreadyAuthorized)(BOOL, BOOL) =
            ^BOOL(BOOL allowAllDownloadable, BOOL forceFresh) {
            if (forceFresh || !proofLoaded) {
                proofDict = [self proofDictionaryForURL:sourceURL
                                                   udid:trimmedUDID
                                             forceFresh:forceFresh];
                proofLoaded = YES;
            }
            return LCUpdaterUnlockPayloadProvesAuthorizedForSource(
                proofDict, allowAllDownloadable);
        };
        void (^saveAuthorization)(void) = ^{
            @synchronized (self->_persistLock) {
                NSMutableSet<NSString *> *keys = [[self unlockedSourceKeys] mutableCopy];
                NSMutableDictionary<NSString *, NSString *> *udids =
                    [self unlockedSourceUDIDs];
                // Backfill legacy authorizations with the effective
                // previous UDID (captured before submit overwrote
                // the global; submit already pins them, this covers
                // authorizations added while the redeem ran).
                if (effectivePreviousUDID.length &&
                    ![effectivePreviousUDID isEqualToString:trimmedUDID]) {
                    for (NSString *key in keys) {
                        if (!udids[key].length) {
                            udids[key] = effectivePreviousUDID;
                        }
                    }
                }
                [keys addObject:authKey];
                udids[authKey] = trimmedUDID;
                // Manual redeem supersedes an earlier explicit clear.
                NSMutableSet<NSString *> *cleared =
                    [[self clearedUnlockSourceKeys] mutableCopy];
                if ([cleared containsObject:authKey]) {
                    [cleared removeObject:authKey];
                    if (cleared.count) {
                        [[self defaults] setObject:cleared.allObjects
                                            forKey:kClearedUnlockSourcesKey];
                    } else {
                        [[self defaults]
                            removeObjectForKey:kClearedUnlockSourcesKey];
                    }
                }
                [[self defaults] setObject:trimmedUDID forKey:kDeviceUDIDKey];
                [[self defaults] setObject:keys.allObjects forKey:kUnlockedSourcesKey];
                [[self defaults] setObject:udids forKey:kUnlockedSourceUDIDsKey];
                [[self defaults] synchronize];
            }
            NSFileManager *fm = [NSFileManager defaultManager];
            NSURL *lockedCache = [self cacheFileURLForJSONSource:sourceURL unlocked:NO];
            if (lockedCache) {
                [fm removeItemAtURL:lockedCache error:nil];
            }
            if (oldUnlockedCache) {
                [fm removeItemAtURL:oldUnlockedCache error:nil];
            }
            NSString *parsedKey = [@"json:" stringByAppendingString:sourceURL.absoluteString ?: @""];
            for (NSString *suffix in @[@"plist", @"meta"]) {
                NSURL *file = [self parsedCacheFileURLForKey:parsedKey suffix:suffix];
                if (file) [fm removeItemAtURL:file error:nil];
            }
        };
        // Preflight: server already authorized this UDID (code spent
        // earlier, local authorization lost / source re-added without
        // UDID in the link) — recover locally WITHOUT re-redeeming,
        // so an already-used code is never sent again. Strict proof
        // only: the lenient all-downloadable form must never talk
        // the client out of sending a fresh code.
        if (serverAlreadyAuthorized(NO, NO)) {
            saveAuthorization();
            @synchronized (inFlight) {
                [inFlight removeObject:authKey];
            }
            done(YES, LCLocalized(@"已解锁。"));
            return;
        }
        NSHTTPURLResponse *response = nil;
        NSError *error = nil;
        NSData *data = [self fetchURL:redeemURL
                              headers:@{@"User-Agent": kEncryptedSourceUserAgent}
                        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                               timeout:20.0
                          totalTimeout:25.0
                             response:&response error:&error];
        NSString *message = nil;
        BOOL success = LCUpdaterParseUnlockResponseWithStatus(
            data, response ? response.statusCode : 0, &message);
        if (!success && !message.length) {
            message = error.localizedDescription.length
                ? error.localizedDescription
                : LCLocalized(@"解锁失败，请检查解锁码后重试。");
        }
        if (message.length > 300) {
            // Do not split a composed character sequence (emoji /
            // surrogate pair) at the cut.
            NSRange cut = [message
                rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 300)];
            message = [message substringToIndex:cut.length];
        }
        NSTimeInterval redeemElapsed = -[redeemStart timeIntervalSinceNow];
        if (!success && error.code == NSURLErrorTimedOut) {
            message = [NSString stringWithFormat:
                LCLocalized(@"兑换请求超时（已等约 %d 秒），解锁码可能已生效，请稍后刷新源或重新提交。"),
                (int)redeemElapsed];
        }
        // Failure recheck without another pull by default: the
        // lenient proof re-reads the preflight payload (no-lock-flag
        // backends). Only a timeout (redeem may have landed
        // server-side) or an explicit already-used reply justifies
        // one fresh ?udid= pull; every other failure reuses.
        // Total budget: past ~55s skip the fresh pull.
        BOOL alreadyUsedReply = NO;
        if (!success && message.length) {
            NSString *lower = message.lowercaseString;
            for (NSString *marker in @[@"已使用", @"已经使用", @"已兑换",
                                       @"重复兑换", @"already used",
                                       @"already redeemed", @"code used"]) {
                if ([lower containsString:marker]) {
                    alreadyUsedReply = YES;
                    break;
                }
            }
        }
        BOOL freshProofWarranted = !success &&
            (error.code == NSURLErrorTimedOut || alreadyUsedReply ||
             cachedNegativeProof) &&
            redeemElapsed < 55.0;
        if (!success && serverAlreadyAuthorized(YES, freshProofWarranted)) {
            // Redeem reported failure (e.g. code already used) but
            // the server has this UDID authorized: recover locally
            // instead of leaving the source locked forever.
            success = YES;
            message = LCLocalized(@"已解锁。");
        }
        if (success) {
            saveAuthorization();
        }
        @synchronized (inFlight) {
            [inFlight removeObject:authKey];
        }
        done(success, message);
    });
}

- (NSArray<NSURL *> *)jsonSourceURLs {
    // 内置源只种一次：首次把三个默认源补进列表，之后用户删掉不加回。
    static NSString * const kBuiltinSourcesSeededKey = @"LC-SanHeYiBuiltinSourcesSeeded";
    @synchronized (_persistLock) {
    if (![[self defaults] boolForKey:kBuiltinSourcesSeededKey]) {
        NSArray *existing = LCSafeArray([[self defaults] arrayForKey:LCUpdaterJSONSourceDefaultsKey]) ?: @[];
        NSMutableArray *merged = [existing mutableCopy];
        NSMutableSet<NSString *> *keys = [NSMutableSet set];
        for (id item in existing) {
            NSString *text = LCSafeString(item);
            if (text.length) [keys addObject:LCCanonicalSourceURLKey(text)];
        }
        for (NSString *builtin in @[@"https://dl.oneduo.app/source.json",
                                    @"https://raw.githubusercontent.com/vaeann/AltSource/main/apps-all.json",
                                    @"https://gh-proxy.com/https://raw.githubusercontent.com/bebound/AltGallery/refs/heads/master/all-apps-proxy.json"]) {
            if (![keys containsObject:LCCanonicalSourceURLKey(builtin)]) {
                [merged addObject:builtin];
            }
        }
        [[self defaults] setObject:merged forKey:LCUpdaterJSONSourceDefaultsKey];
        [[self defaults] setBool:YES forKey:kBuiltinSourcesSeededKey];
        [[self defaults] synchronize];
    }
    }
    NSArray *stored = LCSafeArray([[self defaults] arrayForKey:LCUpdaterJSONSourceDefaultsKey]);
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in stored ?: @[]) {
        NSString *text = LCSafeString(item);
        NSURL *url = LCSafeURL(text, nil);
        if (!url) {
            continue;
        }
        // Canonical identity: trailing-slash / host-case / default-
        // port variants of one source are one source, not two rows
        // fetching (and unlocking) the same endpoint twice.
        NSString *key = LCCanonicalSourceURLKey(url.absoluteString);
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
    NSString *key = LCCanonicalSourceURLKey(url.absoluteString);
    for (NSString *disabled in [self disabledKeysForDefaultsKey:
             LCUpdaterDisabledJSONSourcesDefaultsKey]) {
        if ([LCCanonicalSourceURLKey(disabled) isEqualToString:key]) {
            return NO;
        }
    }
    return YES;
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

/// Re-add recovery: authorization may have been cleared by an
/// older build's delete-source (or clear-unlock + re-add) while the
/// server still has this UDID authorized. On add only (not every
/// fetch, so explicit 清除解锁 stays cleared), run the same
/// UDID-only proof as redeem preflight; if it proves authorized,
/// restore local authorization and refresh so buttons flip to
/// installable without re-entering the code. Best-effort, async.
- (void)recoverUnlockAuthorizationIfProvenForSourceURL:(NSURL *)url {
    if (!url || [self isUnlockedJSONSource:url]) return;
    NSString *udid = [self deviceUDID];
    NSString *authKey = LCUpdaterUnlockAuthorizationKey(url);
    if (!udid.length || !authKey.length) return;
    if (!LCUpdaterURLIsHTTPS(url)) return;
    // Explicitly cleared unlocks stay cleared across delete+re-add.
    if ([[self clearedUnlockSourceKeys] containsObject:authKey]) return;
    // One recovery per source at a time: re-adding (or add racing a
    // refresh-triggered add) used to stack plain+proof pulls.
    static NSMutableSet<NSString *> *recovering;
    static dispatch_once_t recoverOnce;
    dispatch_once(&recoverOnce, ^{ recovering = [NSMutableSet set]; });
    @synchronized (recovering) {
        if ([recovering containsObject:authKey]) return;
        [recovering addObject:authKey];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      @try {
        // Recent proof for this source+UDID (e.g. redeem preflight
        // moments ago) decides without any pull at all.
        BOOL proofFound = NO;
        NSDictionary *dict = [self freshProofDictionaryForURL:url
                                                         udid:udid
                                                        found:&proofFound];
        if (!proofFound) {
            // Gate on the plain payload first: this runs on EVERY
            // source add, and it used to send ?udid= to any https
            // host the user added — including plain free sources
            // and an auto-detected UDID the user never typed. Only
            // a source that actually carries an unlock entry /
            // locked apps gets the UDID proof.
            NSDictionary *plain = [self
                fetchSourceDictionaryForURL:url
                                       udid:nil
                                   deadline:[NSDate dateWithTimeIntervalSinceNow:12.0]];
            if (!LCUpdaterSourceDictionaryHasUnlockEntry(plain)) {
                // Remember the negative gate decision in the proof
                // cache (60s failure TTL) instead of discarding the
                // plain pull and re-fetching it on the next re-add.
                NSString *proofKey = LCProofCacheKey(url, udid);
                if (proofKey) {
                    @synchronized (LCProofCache()) {
                        if (!LCProofCache()[proofKey]) {
                            LCProofCache()[proofKey] = @{
                                @"date": [NSDate date],
                                @"payload": [NSNull null],
                            };
                        }
                    }
                }
                return;
            }
            dict = [self proofDictionaryForURL:url
                                          udid:udid
                                    forceFresh:NO];
        }
        // Lenient proof is safe here (no code is being spent, and
        // the unlock entry stays available if it ever re-locks).
        if (!LCUpdaterUnlockPayloadProvesAuthorizedForSource(dict, YES)) return;
        // Cleared while the proof was in flight: stay cleared.
        if ([[self clearedUnlockSourceKeys] containsObject:authKey]) return;
        @synchronized (self->_persistLock) {
            NSMutableSet<NSString *> *keys =
                [[self unlockedSourceKeys] mutableCopy];
            NSMutableDictionary<NSString *, NSString *> *udids =
                [self unlockedSourceUDIDs];
            [keys addObject:authKey];
            udids[authKey] = udid;
            [[self defaults] setObject:keys.allObjects
                                forKey:kUnlockedSourcesKey];
            [[self defaults] setObject:udids
                                forKey:kUnlockedSourceUDIDsKey];
            [[self defaults] synchronize];
        }
        NSFileManager *fm = [NSFileManager defaultManager];
        NSURL *lockedCache = [self cacheFileURLForJSONSource:url unlocked:NO];
        if (lockedCache) [fm removeItemAtURL:lockedCache error:nil];
        NSString *parsedKey = [@"json:" stringByAppendingString:
            url.absoluteString ?: @""];
        for (NSString *suffix in @[@"plist", @"meta"]) {
            NSURL *file = [self parsedCacheFileURLForKey:parsedKey
                                                  suffix:suffix];
            if (file) [fm removeItemAtURL:file error:nil];
        }
        [self refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            [[NSNotificationCenter defaultCenter]
                postNotificationName:LCUpdaterSnapshotDidRefreshNotification
                              object:snapshot];
        }];
      } @finally {
        @synchronized (recovering) {
            [recovering removeObject:authKey];
        }
      }
    });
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
        if ([LCCanonicalSourceURLKey(item.absoluteString)
                isEqualToString:LCCanonicalSourceURLKey(url.absoluteString)]) {
            return [self errorWithCode:3 message:LCLocalized(@"这个 JSON 源已经添加过了。")];
        }
    }
    NSMutableArray<NSURL *> *next = [existing mutableCopy];
    [next addObject:url];
    [self persistJSONSourceURLs:next];
    [self recoverUnlockAuthorizationIfProvenForSourceURL:url];
    return nil;
}

- (void)removeJSONSourceURL:(NSURL *)url {
    if (!url) {
        return;
    }
    // Capture cache files before clearing authorization: the
    // unlocked identity is UDID-scoped, and after the per-source
    // UDID is dropped the same call resolves to a different file.
    NSURL *lockedCache = [self cacheFileURLForJSONSource:url unlocked:NO];
    NSURL *unlockedCache = [self cacheFileURLForJSONSource:url unlocked:YES];
    // Deleting a source keeps its unlock authorization + per-source
    // UDID: re-adding the same source must come back unlocked
    // (device expectation), not demand the code again. Intentional
    // revocation is the explicit 清除解锁 row in source detail,
    // which still clears authorization. Payload/parsed caches
    // below are still dropped so re-add refetches fresh.
    NSMutableArray<NSURL *> *next = [NSMutableArray array];
    for (NSURL *item in [self jsonSourceURLs]) {
        if (![LCCanonicalSourceURLKey(item.absoluteString)
                isEqualToString:LCCanonicalSourceURLKey(url.absoluteString)]) {
            [next addObject:item];
        }
    }
    [self persistJSONSourceURLs:next];
    [self setJSONSource:url enabled:YES];
    // 锁定/解锁两份载荷缓存都删（上面 clearUnlock 已删解锁份，这里
    // 显式再删两份，不依赖调用顺序推导当前是哪一份）。
    for (id cache in @[lockedCache ?: [NSNull null],
                           unlockedCache ?: [NSNull null]]) {
        if ([cache isKindOfClass:[NSURL class]]) {
            [[NSFileManager defaultManager] removeItemAtURL:cache error:nil];
        }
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
    NSMutableDictionary *sanitized = [binding mutableCopy];
    if (LCSafeString(binding[@"url"]).length) {
        sanitized[@"url"] = LCCanonicalSourceURLKey(binding[@"url"]);
    }
    all[key] = sanitized;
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
    return [self cacheFileURLForJSONSource:url
                                  unlocked:[self isUnlockedJSONSource:url]];
}
- (NSURL *)cacheFileURLForJSONSource:(NSURL *)url unlocked:(BOOL)unlocked {
    if (!url.absoluteString.length) {
        return nil;
    }
    NSURL *dir = [self jsonCacheDirectory];
    if (!dir) {
        return nil;
    }
    // Locked/unlocked payloads cache separately (upstream 1.5.23):
    // a pre-unlock cache is never served as post-unlock result.
    // The unlocked identity is also UDID-scoped: payloads redeemed
    // for a different UDID must never be served for this one.
    NSString *identity = url.absoluteString;
    if (unlocked) {
        NSString *udid = [self deviceUDIDForSourceURL:url] ?: @"";
        identity = [NSString stringWithFormat:@"%@|lc-unlocked|%@",
                    url.absoluteString, LCSHA256Hex(udid)];
    }
    NSString *name = [NSString stringWithFormat:@"%@.json", LCSHA256Hex(identity)];
    return [dir URLByAppendingPathComponent:name];
}

- (NSURL *)gitHubCacheDirectory {
    NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    if (!caches) {
        return nil;
    }
    NSURL *dir = [[caches URLByAppendingPathComponent:@"LC-SanHeYi" isDirectory:YES] URLByAppendingPathComponent:@"github" isDirectory:YES];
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
    // Parsed-cache unlockedFetch is historical; current
    // authorization + per-source UDID decide.
    status.unlockedFetch = [self isUnlockedJSONSource:url] &&
                           [self deviceUDIDForSourceURL:url].length > 0;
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
        // GitHub repos are never unlocked JSON sources; don't let a
        // historical parsed-cache flag claim otherwise.
        status.unlockedFetch = NO;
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
    // GitHub repos are never unlocked JSON sources (no `url` here;
    // that check belongs to cachedStatusForJSONSource: above).
    status.unlockedFetch = NO;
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
    dispatch_async(_buildQueue, ^{
        LCUpdaterSnapshot *snapshot = [self snapshotFromDiskCaches];
        if (snapshot && !self.latestSnapshot) {
            self.latestSnapshot = snapshot;
        }
        LCUpdaterSnapshot *result = self.latestSnapshot ?: snapshot;
        dispatch_async(dispatch_get_main_queue(), ^{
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
/// shares: Caches/LC-SanHeYi/parsed/<sha>.plist, keyed by source identity
/// and validated against the SHA-256 of the raw cache bytes, so a cache
/// refreshed by LiveContainer itself simply misses and re-parses once.
/// Cold start then skips NSJSONSerialization + model building for the
/// (potentially tens of thousands of) apps in a big source.
- (NSURL *)parsedCacheDirectory {
    NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    if (!caches) {
        return nil;
    }
    NSURL *dir = [[caches URLByAppendingPathComponent:@"LC-SanHeYi" isDirectory:YES]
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
    return v.version.length ? v : nil;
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
    d[@"locked"] = @(app.locked);
    if (app.unlockURL.absoluteString) d[@"unlockURL"] = app.unlockURL.absoluteString;
    if (app.payURL.absoluteString) d[@"payURL"] = app.payURL.absoluteString;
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
    app.locked = [d[@"locked"] boolValue];
    app.unlockURL = LCSafeURL(d[@"unlockURL"], nil);
    app.payURL = LCSafeURL(d[@"payURL"], nil);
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
    if (status.unlockURL.absoluteString) root[@"unlockURL"] = status.unlockURL.absoluteString;
    if (status.payURL.absoluteString) root[@"payURL"] = status.payURL.absoluteString;
    root[@"unlockedFetch"] = @(status.unlockedFetch);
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
    status.unlockURL = LCSafeURL(root[@"unlockURL"], nil) ?: status.unlockURL;
    status.payURL = LCSafeURL(root[@"payURL"], nil) ?: status.payURL;
    status.unlockedFetch = [root[@"unlockedFetch"] boolValue];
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

- (NSData *)sendRequest:(NSURLRequest *)request totalTimeout:(NSTimeInterval)totalTimeout returningResponse:(NSHTTPURLResponse **)outResponse error:(NSError **)outError {
    // Synchronized box: on timeout the task is cancelled, but its
    // completion can still land after we return; it must never
    // write into variables the caller is already reading (a redeem
    // that timed out locally could otherwise flip state later).
    NSMutableDictionary *box = [NSMutableDictionary dictionary];
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        @synchronized (box) {
            if (d) box[@"data"] = d;
            if (r) box[@"response"] = r;
            if (e) box[@"error"] = e;
            box[@"done"] = @YES;
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    // totalTimeout > 0 is a hard cap on the wait (unlock proof /
    // redeem budgets); otherwise the historical request-timeout
    // plus grace applies to ordinary source fetches.
    NSTimeInterval waitBudget = totalTimeout > 0
        ? totalTimeout
        : (request.timeoutInterval > 0 ? request.timeoutInterval
                                       : kRequestTimeout) + 10;
    long waited = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waitBudget * NSEC_PER_SEC)));
    if (waited != 0) {
        [task cancel];
        // Give the cancellation completion a brief chance to land
        // so the result is the real cancelled error, not a guess.
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((totalTimeout > 0 ? 1 : 5) * NSEC_PER_SEC)));
    }
    NSData *data = nil;
    NSURLResponse *response = nil;
    NSError *error = nil;
    @synchronized (box) {
        data = box[@"data"];
        response = box[@"response"];
        error = box[@"error"];
        if (waited != 0 && totalTimeout > 0 &&
            error.code == NSURLErrorCancelled) {
            // Our own budget cancellation, not a user cancel:
            // report it as the timeout it is (the redeem timeout
            // wording keys off NSURLErrorTimedOut).
            error = [NSError errorWithDomain:NSURLErrorDomain
                                        code:NSURLErrorTimedOut
                                    userInfo:@{NSLocalizedDescriptionKey: LCLocalized(@"请求超时，请稍后再试。")}];
            data = nil;
        }
        if (![box[@"done"] boolValue] && !error) {
            error = [NSError errorWithDomain:NSURLErrorDomain
                                        code:NSURLErrorTimedOut
                                    userInfo:@{NSLocalizedDescriptionKey: LCLocalized(@"请求超时，请稍后再试。")}];
            data = nil;
        }
    }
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
    return [self fetchURL:url headers:headers
              cachePolicy:NSURLRequestUseProtocolCachePolicy
                 response:response error:error];
}
- (NSData *)fetchURL:(NSURL *)url headers:(NSDictionary<NSString *, NSString *> *)headers cachePolicy:(NSURLRequestCachePolicy)cachePolicy response:(NSHTTPURLResponse **)response error:(NSError **)error {
    return [self fetchURL:url headers:headers cachePolicy:cachePolicy
                  timeout:kRequestTimeout response:response error:error];
}
- (NSData *)fetchURL:(NSURL *)url headers:(NSDictionary<NSString *, NSString *> *)headers cachePolicy:(NSURLRequestCachePolicy)cachePolicy timeout:(NSTimeInterval)timeout response:(NSHTTPURLResponse **)response error:(NSError **)error {
    return [self fetchURL:url headers:headers cachePolicy:cachePolicy
                  timeout:timeout totalTimeout:0
                 response:response error:error];
}
- (NSData *)fetchURL:(NSURL *)url headers:(NSDictionary<NSString *, NSString *> *)headers cachePolicy:(NSURLRequestCachePolicy)cachePolicy timeout:(NSTimeInterval)timeout totalTimeout:(NSTimeInterval)totalTimeout response:(NSHTTPURLResponse **)response error:(NSError **)error {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.cachePolicy = cachePolicy;
    request.timeoutInterval = timeout > 0 ? timeout : kRequestTimeout;
    [request setValue:kUserAgent forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        if (LCSafeString(key).length && LCSafeString(value).length) {
            [request setValue:value forHTTPHeaderField:key];
        }
    }];
    NSData *data = [self sendRequest:request totalTimeout:totalTimeout
                   returningResponse:response error:error];
    // 403/429 backoff: honour a short Retry-After (seconds or
    // HTTP-date) with one retry after waiting it out, instead of
    // the caller immediately re-hammering a rate-limited host.
    // Long waits are not slept through (the 403 surfaces and the
    // next scheduled refresh retries), and deadline-budgeted
    // proof/redeem fetches (totalTimeout > 0) never extend.
    NSHTTPURLResponse *http = response ? *response : nil;
    if (totalTimeout <= 0 && http &&
        (http.statusCode == 403 || http.statusCode == 429)) {
        NSString *retryAfter = [http valueForHTTPHeaderField:@"Retry-After"];
        NSTimeInterval wait = retryAfter.doubleValue;
        if (wait <= 0 && retryAfter.length) {
            NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
            formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"GMT"];
            formatter.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss zzz";
            NSDate *when = [formatter dateFromString:retryAfter];
            if (when) wait = [when timeIntervalSinceNow];
        }
        if (wait > 0 && wait <= 10.0) {
            [NSThread sleepForTimeInterval:wait];
            NSHTTPURLResponse *retryResponse = nil;
            NSError *retryError = nil;
            NSData *retryData = [self sendRequest:request totalTimeout:0
                                returningResponse:&retryResponse
                                            error:&retryError];
            if (retryResponse) {
                if (response) *response = retryResponse;
                if (error) *error = retryError;
                return retryData;
            }
        }
    }
    return data;
}

/// Fetch + decode one source payload for the unlock proof paths.
/// Mirrors loadJSONSource's appstore_v2 UA retry and ysign refetch
/// loop, which the proof fetches used to skip — a wrapped source's
/// proof therefore never proved anything and an already-used code
/// was re-sent. One overall deadline bounds every leg.
- (NSDictionary *)fetchSourceDictionaryForURL:(NSURL *)url
                                         udid:(NSString *)udid
                                     deadline:(NSDate *)deadline {
    NSURL *current = url;
    for (int attempt = 0; attempt < 3; attempt++) {
        NSURL *fetchURL = current;
        if (udid.length) {
            fetchURL = LCUpdaterURLByAppendingUDID(current, udid);
            if (!fetchURL || !LCUpdaterURLIsHTTPS(fetchURL)) return nil;
        }
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining < 0.5) return nil;
        NSHTTPURLResponse *response = nil;
        NSError *error = nil;
        NSData *data = [self fetchURL:fetchURL
                              headers:nil
                          cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                              timeout:MIN(8.0, remaining)
                         totalTimeout:remaining
                             response:&response error:&error];
        if (LCUpdaterSourceDataIsAppstoreV2Rejection(data)) {
            remaining = [deadline timeIntervalSinceNow];
            if (remaining < 0.5) return nil;
            data = [self fetchURL:fetchURL
                          headers:@{@"User-Agent": kEncryptedSourceUserAgent}
                      cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                          timeout:MIN(8.0, remaining)
                     totalTimeout:remaining
                         response:&response error:&error];
        }
        if (!data.length || error ||
            (response && response.statusCode >= 400)) {
            return nil;
        }
        NSData *decoded = nil; NSURL *refetch = nil; NSString *decodeError = nil;
        LCUpdaterSourceDecodeResult result = LCUpdaterDecodeSourceData(
            data, fetchURL, LCUpdaterBundledKeystream(),
            &decoded, &refetch, &decodeError);
        if (result == LCUpdaterSourceDecodeYSignRefetch) {
            if (!refetch) return nil;
            if (udid.length && !LCUpdaterURLIsHTTPS(refetch)) {
                // Refetching without the UDID would return the
                // locked payload and prove nothing.
                return nil;
            }
            current = refetch;
            continue;
        }
        if (result == LCUpdaterSourceDecodeError) return nil;
        if (decoded.length) data = decoded;
        id json = [NSJSONSerialization JSONObjectWithData:data
                                                  options:0 error:nil];
        return LCSafeDictionary(json);
    }
    return nil;
}

/// Upstream 1.5.23: appstore_v2 rejection -> one compatible-UA retry,
/// bypassing local cache so the cached rejection is not replayed.
- (NSData *)fetchJSONSourceURL:(NSURL *)url
                       headers:(NSDictionary<NSString *, NSString *> *)headers
                   cachePolicy:(NSURLRequestCachePolicy)cachePolicy
                      response:(NSHTTPURLResponse **)response
                         error:(NSError **)error {
    NSData *data = [self fetchURL:url headers:headers cachePolicy:cachePolicy
                         response:response error:error];
    if (!LCUpdaterSourceDataIsAppstoreV2Rejection(data)) return data;
    NSMutableDictionary *retryHeaders = [headers mutableCopy] ?: [NSMutableDictionary dictionary];
    retryHeaders[@"User-Agent"] = kEncryptedSourceUserAgent;
    NSHTTPURLResponse *retryResponse = nil;
    NSError *retryError = nil;
    NSData *retryData = [self fetchURL:url
                               headers:retryHeaders
                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                              response:&retryResponse error:&retryError];
    if (response) *response = retryResponse;
    if (error) *error = retryError;
    return retryData;
}
- (NSData *)decodedCachedSourceData:(NSData *)cached url:(NSURL *)url {
    if (!cached.length) return nil;
    NSData *decoded = nil;
    LCUpdaterSourceDecodeResult result =
        LCUpdaterDecodeSourceData(cached, url, LCUpdaterBundledKeystream(),
                                  &decoded, nil, nil);
    if (result != LCUpdaterSourceDecodePlaintext &&
        result != LCUpdaterSourceDecodeDecrypted) return nil;
    return decoded.length ? decoded : cached;
}

#pragma mark - JSON source parsing

/// First usable URL among spelling variants (unlockURL / unlockUrl /
/// unlock_url …): backends disagree on casing, and a missed variant
/// silently drops the whole unlock entry.
static NSURL *LCSourceURLForKeys(NSDictionary *dict, NSArray<NSString *> *keys, NSURL *baseURL) {
    for (NSString *key in keys) {
        NSURL *url = LCSafeURL(dict[key], baseURL);
        if (url) return url;
    }
    // Case-insensitive fallback: UnlockURL / UNLOCK_URL / PayUrl …
    // must not silently drop the whole unlock entry.
    NSMutableSet<NSString *> *wanted = [NSMutableSet set];
    for (NSString *key in keys) {
        [wanted addObject:[key lowercaseString]];
    }
    for (id rawKey in dict ?: @{}) {
        if (![rawKey isKindOfClass:[NSString class]]) continue;
        if ([wanted containsObject:[(NSString *)rawKey lowercaseString]]) {
            NSURL *url = LCSafeURL(dict[rawKey], baseURL);
            if (url) return url;
        }
    }
    return nil;
}

/// Download URL spelling variants: a locked app that unlocks into
/// download_url / ipaURL must not stay empty (and locked) forever.
static NSURL *LCSourceDownloadURL(NSDictionary *dict, NSURL *baseURL) {
    return LCSourceURLForKeys(dict,
        @[@"downloadURL", @"downloadUrl", @"download_url",
          @"ipaURL", @"ipaUrl", @"ipa_url"], baseURL);
}

- (NSArray<LCSourceVersion *> *)versionsFromAppResponse:(NSDictionary *)response baseURL:(NSURL *)baseURL sourceName:(NSString *)sourceName sourceURL:(NSURL *)sourceURL {
    NSMutableArray<LCSourceVersion *> *versions = [NSMutableArray array];
    NSArray *raw = LCSafeArray(response[@"versions"]);
    for (id item in raw ?: @[]) {
        NSDictionary *dict = LCSafeDictionary(item);
        if (!dict) {
            continue;
        }
        NSString *version = LCSafeString(dict[@"version"]);
        NSURL *download = LCSourceDownloadURL(dict, baseURL);
        if (version.length == 0) {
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
        NSURL *download = LCSourceDownloadURL(response, baseURL);
        if (version.length) {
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

/// Category name from one raw value: plain string, {name/title/label}
/// object, or an array of either (joined). Numeric ids resolve through
/// the source's top-level category table when present; an unmapped
/// numeric id yields nil instead of polluting search with "1".
static NSString *LCSourceCategoryName(id value, NSDictionary<NSString *, NSString *> *table) {
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (id item in (NSArray *)value) {
            NSString *name = LCSourceCategoryName(item, table);
            if (name.length && ![names containsObject:name]) [names addObject:name];
        }
        return names.count ? [names componentsJoinedByString:@" "] : nil;
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)value;
        for (NSString *key in @[@"name", @"title", @"label", @"typeName", @"categoryName"]) {
            NSString *name = LCSourceCategoryName(dict[key], table);
            if (name.length) return name;
        }
        return LCSourceCategoryName(dict[@"id"] ?: dict[@"type"] ?: dict[@"value"], table);
    }
    NSString *text = [LCSafeString(value) stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) return nil;
    NSString *mapped = table[text];
    if (mapped.length) return mapped;
    NSScanner *scanner = [NSScanner scannerWithString:text];
    double number = 0;
    if ([scanner scanDouble:&number] && scanner.atEnd) return nil;
    return text;
}

/// id -> name table from a top-level categories/types list (array of
/// {id, name} objects) or mapping dictionary; empty when absent.
static NSDictionary<NSString *, NSString *> *LCSourceCategoryTable(NSDictionary *json) {
    NSMutableDictionary<NSString *, NSString *> *table = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"categories", @"categoryList", @"types", @"typeList"]) {
        id raw = json[key];
        if ([raw isKindOfClass:[NSDictionary class]]) {
            for (id itemKey in (NSDictionary *)raw) {
                NSString *name = LCSourceCategoryName(((NSDictionary *)raw)[itemKey], nil);
                NSString *ident = LCSafeString(itemKey);
                if (ident.length && name.length) table[ident] = name;
            }
        }
        for (id item in LCSafeArray(raw) ?: @[]) {
            NSDictionary *dict = LCSafeDictionary(item);
            if (!dict) continue;
            NSString *ident = LCSafeString(dict[@"id"] ?: dict[@"type"] ?: dict[@"value"] ?: dict[@"key"]);
            NSString *name = LCSourceCategoryName(
                dict[@"name"] ?: dict[@"title"] ?: dict[@"label"] ?: dict[@"typeName"], nil);
            if (ident.length && name.length) table[ident] = name;
        }
        if (table.count) break;
    }
    return table;
}

- (NSArray<LCSourceApp *> *)appsFromSourceJSON:(NSDictionary *)json baseURL:(NSURL *)baseURL identityURL:(NSURL *)identityURL status:(LCSourceStatus *)status {
    NSString *name = LCSafeString(json[@"name"]);
    if (name.length == 0) {
        name = baseURL.host.length ? baseURL.host : (baseURL.absoluteString ?: LCLocalized(@"未命名源"));
    }
    status.name = name;
    // AltStore sources use iconURL; 全能签/LCSign uses sourceicon.
    status.iconURL = LCSafeURL(json[@"iconURL"], baseURL)
        ?: LCSafeURL(json[@"sourceicon"], baseURL);
    NSURL *unlockURL = LCSourceURLForKeys(json,
        @[@"unlockURL", @"unlockUrl", @"unlock_url", @"unlockLink",
          @"unlock", @"redeemURL", @"redeem_url",
          @"activationURL", @"activation_url"], baseURL);
    NSURL *payURL = LCSourceURLForKeys(json,
        @[@"payURL", @"payUrl", @"pay_url", @"buyURL", @"buyUrl", @"buy_url",
          @"payLink", @"purchaseURL", @"purchase_url"], baseURL);
    status.unlockURL = unlockURL;
    status.payURL = payURL;
    NSDictionary<NSString *, NSString *> *categoryTable = LCSourceCategoryTable(json);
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
        NSURL *appUnlockURL = LCSourceURLForKeys(dict,
            @[@"unlockURL", @"unlockUrl", @"unlock_url", @"unlockLink",
          @"unlock", @"redeemURL", @"redeem_url",
          @"activationURL", @"activation_url"], baseURL)
            ?: unlockURL;
        // Locked identification: an explicit lock marker, or no marker
        // but an unlock endpoint exists (per-app or top-level) — those
        // entries ship an empty downloadURL and must show 解锁 instead
        // of a dead 获取. The downloadURL check below still decides:
        // an entry that actually carries a download is never locked.
        BOOL locked = LCUpdaterSourceAppIsLocked(dict) || appUnlockURL != nil;
        if (bundle.length == 0) {
            if (LCSafeString(dict[@"version"]).length == 0 ||
                (!locked && !LCSourceDownloadURL(dict, baseURL))) {
                continue;
            }
            NSString *seed = [NSString stringWithFormat:@"%@\n%@",
                              appName, LCSafeString(dict[@"version"]) ?: @""];
            bundle = [@"com.converted." stringByAppendingString:
                      [LCSHA256Hex(seed) substringToIndex:12]];
            converted = YES;
        }
        NSArray<LCSourceVersion *> *versions = [self versionsFromAppResponse:dict baseURL:baseURL sourceName:name sourceURL:identityURL];
        if (versions.count == 0) {
            continue;
        }
        LCSourceApp *app = [[LCSourceApp alloc] init];
        app.name = appName;
        app.bundleIdentifier = bundle;
        app.developerName = LCSafeString(dict[@"developerName"]) ?: (converted ? name : nil);
        app.subtitle = LCSafeString(dict[@"subtitle"]) ?: LCSafeString(dict[@"localizedDescription"]);
        // Category spelling/shape varies: type (全能签), category,
        // categoryName, classify …; value may be a name, an object,
        // an array, or a numeric id into the top-level table.
        for (NSString *key in @[@"type", @"category", @"categoryName",
                                @"typeName", @"classify", @"classification",
                                @"genre", @"categoryId", @"typeId"]) {
            app.category = LCSourceCategoryName(dict[key], categoryTable);
            if (app.category.length) break;
        }
        app.tintColorHex = LCSafeString(dict[@"tintColor"]);
        app.iconURL = LCSafeURL(dict[@"iconURL"], baseURL);
        app.versions = versions;
        app.latestVersion = LCStableLatestVersion(versions);
        app.sourceName = name;
        app.sourceURL = identityURL;
        app.isGitHub = NO;
        app.locked = locked && !app.latestVersion.downloadURL;
        app.unlockURL = appUnlockURL;
        app.payURL = LCSourceURLForKeys(dict,
            @[@"payURL", @"payUrl", @"pay_url", @"buyURL", @"buyUrl", @"buy_url",
          @"payLink", @"purchaseURL", @"purchase_url"],
            baseURL) ?: payURL;
        [apps addObject:app];
    }
    status.appCount = apps.count;
    status.apps = apps;
    return apps;
}

- (NSArray<LCSourceApp *> *)loadJSONSource:(NSURL *)url status:(LCSourceStatus *)status forceNetwork:(BOOL)forceNetwork {
    status.url = url;
    status.name = url.host.length ? url.host : (url.absoluteString ?: LCLocalized(@"JSON 源"));
    status.isGitHub = NO;
    status.apps = @[];
    NSURL *cacheURL = [self cacheFileURLForJSONSource:url];
    NSString *parsedKey = [@"json:" stringByAppendingString:url.absoluteString ?: @""];
    BOOL haveCache = cacheURL && [[NSFileManager defaultManager] fileExistsAtPath:cacheURL.path];
    NSHTTPURLResponse *response = nil;
    NSError *error = nil;
    BOOL unlocked = [self isUnlockedJSONSource:url] &&
                    [self deviceUDIDForSourceURL:url].length > 0;
    if (unlocked) {
        // Just proved authorized with this exact payload (redeem
        // preflight / add-source recovery): parse it instead of
        // pulling ?udid= again for the success refresh.
        BOOL proofFound = NO;
        NSDate *proofDate = nil;
        NSDictionary *proof = [self
            freshProofDictionaryForURL:url
                                  udid:[self deviceUDIDForSourceURL:url]
                                 found:&proofFound
                                  date:&proofDate];
        if (proofFound && proof &&
            LCUpdaterUnlockPayloadProvesAuthorizedForSource(proof, YES)) {
            status.unlockedFetch = YES;
            status.usedCache = YES;
            // The payload's own fetch time, not now: stamping now
            // restarted the TTL clock on every proof hit and the
            // source could serve this payload far past its TTL.
            status.lastRefresh = proofDate ?: [NSDate date];
            NSArray<LCSourceApp *> *proofApps =
                [self appsFromSourceJSON:proof
                                 baseURL:url
                             identityURL:url
                                  status:status];
            // Persist the proved payload like a network fetch
            // would, so the next refresh reads it from disk
            // instead of pulling ?udid= again once the short
            // proof TTL lapses. File time = payload time, so the
            // disk TTL also runs from the real fetch.
            NSData *proofData = [NSJSONSerialization
                dataWithJSONObject:proof options:0 error:nil];
            if (proofData.length && cacheURL) {
                [proofData writeToURL:cacheURL atomically:YES];
                if (proofDate) {
                    [[NSFileManager defaultManager]
                        setAttributes:@{NSFileModificationDate: proofDate}
                         ofItemAtPath:cacheURL.path error:nil];
                }
                [self saveParsedStatus:status key:parsedKey
                               rawData:proofData];
            }
            return proofApps;
        }
        // Burst throttle: an unlocked payload fetched under a
        // minute ago serves even a forced refresh from disk
        // instead of another ?udid= pull. Post-redeem the old
        // unlocked cache is deleted first, so the one necessary
        // pull after a fresh redeem still happens.
        NSDate *cacheDate = haveCache
            ? [self modificationDateOfFileAtURL:cacheURL] : nil;
        if (cacheDate &&
            [[NSDate date] timeIntervalSinceDate:cacheDate] < 60.0) {
            LCSourceStatus *cached = [self cachedStatusForJSONSource:url];
            if (cached && cached.apps.count) {
                status.name = cached.name;
                status.apps = cached.apps;
                status.appCount = cached.appCount;
                status.unlockURL = cached.unlockURL;
                status.payURL = cached.payURL;
                status.iconURL = cached.iconURL;
                status.unlockedFetch = YES;
                status.usedCache = YES;
                status.lastRefresh = cached.lastRefresh;
                return status.apps;
            }
        }
    }
    // Forced refresh still revalidates: validators ride along
    // whenever a locked cache exists, so an unchanged source
    // answers 304 instead of a full re-download. Unlocked fetches
    // stay validator-free (their validators are never saved, and
    // replaying the locked ones could 304-pin the locked cache).
    (void)forceNetwork;
    NSData *data = [self fetchJSONSourceURL:[self fetchURLForJSONSource:url]
                                    headers:(haveCache && !unlocked) ? [self validatorsForKey:parsedKey] : nil
                                cachePolicy:unlocked ? NSURLRequestReloadIgnoringLocalCacheData
                                                     : NSURLRequestUseProtocolCachePolicy
                                   response:&response error:&error];
    BOOL fromCache = NO;
    BOOL revalidated = NO;
    BOOL notModified = response && response.statusCode == 304 && haveCache;
    if (notModified) {
        data = [NSData dataWithContentsOfURL:cacheURL];
        fromCache = data.length > 0;
        revalidated = fromCache;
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
    // Upstream 1.5.23 encrypted/wrapped decode (ysign refetch loop).
    // rawDataForCache keeps pre-decode bytes; plaintext never cached.
    NSURL *currentURL = url;
    NSData *rawDataForCache = nil;
    NSString *decodeFailure = nil;
    BOOL decodedOK = NO;
    for (int attempt = 0; attempt < 3 && data.length; attempt++) {
        NSData *decoded = nil; NSURL *refetch = nil; NSString *decodeError = nil;
        LCUpdaterSourceDecodeResult result = LCUpdaterDecodeSourceData(
            data, currentURL, LCUpdaterBundledKeystream(), &decoded, &refetch, &decodeError);
        if (result == LCUpdaterSourceDecodeYSignRefetch) {
            if (fromCache || !refetch) {
                decodeFailure = (fromCache && error.localizedDescription.length)
                    ? error.localizedDescription
                    : LCLocalized(@"无法去掉签名重新获取这个包装源。");
                break;
            }
            if (unlocked && !LCUpdaterURLIsHTTPS(refetch)) {
                // Refetching without the UDID would return the
                // locked payload and cache it as the unlocked one.
                decodeFailure = LCLocalized(@"无法去掉签名重新获取这个包装源。");
                break;
            }
            NSURL *refetchURL = refetch;
            if (unlocked) {
                refetchURL = LCUpdaterURLByAppendingUDID(
                    refetch, [self deviceUDIDForSourceURL:url]) ?: refetch;
            }
            NSHTTPURLResponse *reResponse = nil; NSError *reError = nil;
            NSData *reData = [self fetchJSONSourceURL:refetchURL headers:nil
                                          cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                             response:&reResponse error:&reError];
            if (!reData.length || reError || reResponse.statusCode >= 400) {
                decodeFailure = reError.localizedDescription.length
                    ? reError.localizedDescription
                    : LCLocalized(@"无法去掉签名重新获取这个包装源。");
                break;
            }
            data = reData;
            currentURL = refetchURL;
            response = reResponse;
            continue;
        }
        if (result == LCUpdaterSourceDecodeError) {
            decodeFailure = decodeError ?: LCLocalized(@"源不是有效的 AltStore JSON。");
            break;
        }
        rawDataForCache = data; // pre-decode bytes (cache write still gated on !fromCache)
        if (decoded.length) data = decoded;
        decodedOK = YES;
        break;
    }
    if (!decodedOK) {
        if (!decodeFailure.length) {
            decodeFailure = LCLocalized(@"无法去掉签名重新获取这个包装源。");
        }
        NSData *cachedDecoded = fromCache ? nil
            : [self decodedCachedSourceData:(cacheURL ? [NSData dataWithContentsOfURL:cacheURL] : nil) url:url];
        if (cachedDecoded.length) {
            data = cachedDecoded;
            fromCache = YES;
            rawDataForCache = nil;
            error = [self errorWithCode:3 message:decodeFailure];
        } else {
            status.errorMessage = decodeFailure;
            return @[];
        }
    }
    status.unlockedFetch = unlocked;
    if (fromCache && [self loadParsedStatus:status key:parsedKey rawData:(rawDataForCache ?: data)]) {
        status.unlockedFetch = unlocked;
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
            NSData *cached = [self decodedCachedSourceData:
                (cacheURL ? [NSData dataWithContentsOfURL:cacheURL] : nil) url:url];
            if (cached.length) {
                json = [NSJSONSerialization JSONObjectWithData:cached options:0 error:nil];
                dict = LCSafeDictionary(json);
                if (dict) { data = cached; fromCache = YES; rawDataForCache = nil; }
            }
        }
        if (!dict) {
            status.errorMessage = LCLocalized(@"源不是有效的 AltStore JSON。");
            return @[];
        }
    }
    if (!fromCache && cacheURL && rawDataForCache.length) {
        [rawDataForCache writeToURL:cacheURL atomically:YES];
        if (!unlocked) {
            // Unlocked validators must not be replayed by a later
            // locked fetch (304 would pin the locked cache).
            [self saveValidatorsFromResponse:response key:parsedKey];
        }
    }
    status.usedCache = fromCache && !revalidated;
    status.lastRefresh = [NSDate date];
    if (fromCache && error) {
        status.errorMessage = LCLocalizedFormat(@"网络失败，已使用缓存。%@", error.localizedDescription ?: @"");
    }
    NSArray<LCSourceApp *> *apps = [self appsFromSourceJSON:dict baseURL:currentURL identityURL:url status:status];
    [self saveParsedStatus:status key:parsedKey rawData:(rawDataForCache ?: data)];
    return apps;
}

/// Parses cached source bytes without touching the network (1.5.17).
/// Returns nil when the bytes are not a usable AltStore JSON source. The
/// caller decides `lastRefresh` from the cache file's modification date.
- (NSArray<LCSourceApp *> *)appsFromCachedJSONSourceData:(NSData *)data
                                                     url:(NSURL *)url
                                                  status:(LCSourceStatus *)status {
    NSData *decoded = [self decodedCachedSourceData:data url:url];
    if (!decoded.length) {
        return nil;
    }
    id json = [NSJSONSerialization JSONObjectWithData:decoded options:0 error:nil];
    NSDictionary *dict = LCSafeDictionary(json);
    if (!dict) {
        return nil;
    }
    status.url = url;
    status.isGitHub = NO;
    status.unlockedFetch = [self isUnlockedJSONSource:url] &&
                           [self deviceUDIDForSourceURL:url].length > 0;
    if (!status.name.length) {
        status.name = url.host.length ? url.host : (url.absoluteString ?: LCLocalized(@"JSON 源"));
    }
    return [self appsFromSourceJSON:dict baseURL:url identityURL:url status:status];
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
    (void)forceNetwork; // forced refresh still revalidates (304)
    if (cacheURL && [[NSFileManager defaultManager] fileExistsAtPath:cacheURL.path]) {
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
        revalidated = fromCache;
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
            if (forced) {
                // Even when the running build is itself forced: it
                // may have started before an unlock landed, and
                // handing its pre-unlock snapshot to the unlock
                // completion would leave the UI showing 解锁.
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
    dispatch_async(_buildQueue, ^{
        LCUpdaterSnapshot *snapshot = [self buildSnapshotForced:forced];
        // Publish before freeing the build queue: a queued
        // single-source build must merge into this snapshot, not
        // race a main-queue publish that lands after it.
        self.latestSnapshot = snapshot;
        dispatch_async(dispatch_get_main_queue(), ^{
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
    LCVersionAliasReconcilePending(installed);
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
            NSString *url = LCCanonicalSourceURLKey(sourceApp.sourceURL.absoluteString);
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
        NSString *linkedRepoNoIPA = nil;
        {
            LCSourceApp *bound = nil;
            NSDictionary *binding = app.bundleIdentifier.length
                ? [self appBindingForBundleIdentifier:app.bundleIdentifier] : nil;
            if ([LCSafeString(binding[@"kind"]) isEqualToString:@"github"]) {
                bound = gitHubByFullName[LCSafeString(binding[@"repo"]).lowercaseString ?: @""];
            }
            if (!bound && [LCSafeString(binding[@"kind"]) isEqualToString:@"github"]) {
                // Upstream 2.0: a manually linked repo with no IPA in
                // its Releases shows Linked + no installable version,
                // not Unmatched. Only when the fetched status proves
                // the repo answered with zero apps (a deleted repo or
                // a failed fetch stays on the old unmatched path).
                NSString *repoName = LCSafeString(binding[@"repo"]);
                for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
                    if ([status.gitHubFullName caseInsensitiveCompare:repoName ?: @""] == NSOrderedSame &&
                        status.apps.count == 0 && status.lastRefresh &&
                        [status.errorMessage containsString:@".ipa"]) {
                        linkedRepoNoIPA = repoName;
                        break;
                    }
                }
            } else if ([LCSafeString(binding[@"kind"]) isEqualToString:@"json"]) {
                NSString *url = LCCanonicalSourceURLKey(binding[@"url"]);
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
            if (linkedRepoNoIPA.length) {
                LCSourceApp *linked = [[LCSourceApp alloc] init];
                linked.name = app.displayName;
                linked.bundleIdentifier = app.bundleIdentifier;
                linked.versions = @[];
                linked.isGitHub = YES;
                linked.gitHubFullName = linkedRepoNoIPA;
                linked.sourceName = linkedRepoNoIPA;
                LCAppUpdateMatch *linkedMatch = [[LCAppUpdateMatch alloc] init];
                linkedMatch.installed = app;
                linkedMatch.sourceApp = linked;
                linkedMatch.allVersions = @[];
                linkedMatch.bound = YES;
                linkedMatch.linkedNoIPA = YES;
                linkedMatch.hasUpdate = NO;
                [upToDate addObject:linkedMatch];
            } else {
                [unmatched addObject:app];
            }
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
        display.locked = primary.locked;
        display.unlockURL = primary.unlockURL;
        display.payURL = primary.payURL;

        LCAppUpdateMatch *match = [[LCAppUpdateMatch alloc] init];
        match.installed = app;
        match.sourceApp = display;
        match.allVersions = allVersions;
        match.bound = boundDerived;
        // Upstream 1.5.20+: incomparable versions (e.g. "nightly" vs a
        // numeric release) are never judged as updates by release date;
        // LCVersionIsOlder already returns NO for them.
        BOOL newer = bestLatest && bestLatest.downloadURL && LCVersionIsOlder(app.version, app.buildVersion, bestLatest.version, bestLatest.buildVersion);
        if (bestLatest && [bestLatest matchesInstalled:app]) {
            newer = NO;
        }
        if (newer && bestLatest && LCVersionIsAliased(app, primary, bestLatest)) {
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
    // Cap concurrent source fetches: an unbounded fan-out over
    // dozens of sources stampeded hosts (and the radio) and
    // tripped rate limits that a 4-wide refresh avoids.
    dispatch_semaphore_t fetchSlots = dispatch_semaphore_create(4);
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
        // Never publish an intermediate set at all. A partial set makes
        // updates vanish/reappear (count jumping 0/1/2), and the first
        // complete intermediate lands exactly when the final snapshot
        // assembly starts on the build thread: two assemblies then
        // prepare/fill the same status and app objects concurrently
        // and race the grid rebuild. The final snapshot below always
        // publishes the complete set, so intermediate is redundant.
        (void)jsonNow; (void)githubNow;
        return;
        NSMutableArray<LCSourceApp *> *libraryNow = [NSMutableArray array];
        for (LCSourceStatus *status in jsonNow) [libraryNow addObjectsFromArray:status.apps ?: @[]];
        for (LCSourceStatus *status in githubNow) [libraryNow addObjectsFromArray:status.apps ?: @[]];
        LCUpdaterSnapshot *intermediate = [[LCUpdaterSnapshot alloc] init];
        intermediate.installedApps = installed;
        intermediate.library = libraryNow;
        intermediate.jsonStatuses = jsonNow;
        intermediate.gitHubStatuses = githubNow;
        intermediate.refreshedAt = self.latestSnapshot.refreshedAt ?: [NSDate date];
        // Fetch threads finish concurrently; assembling two
        // intermediates at once mutates the same shared status/app
        // objects (sortedApps/search index/matches) in parallel.
        @synchronized (lock) {
            [self prepareSnapshotForDisplay:intermediate];
            [self fillMatchesForSnapshot:intermediate installed:installed library:libraryNow];
            self.latestSnapshot = intermediate;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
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
            dispatch_semaphore_wait(fetchSlots, DISPATCH_TIME_FOREVER);
            LCSourceStatus *status = [[LCSourceStatus alloc] init];
            [self loadJSONSource:url status:status forceNetwork:forced];
            dispatch_semaphore_signal(fetchSlots);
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
            dispatch_semaphore_wait(fetchSlots, DISPATCH_TIME_FOREVER);
            LCSourceStatus *status = [[LCSourceStatus alloc] init];
            [self loadGitHubRepo:repo installed:installed status:status forceNetwork:forced];
            dispatch_semaphore_signal(fetchSlots);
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
    dispatch_async(_buildQueue, ^{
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
            if (apps.count == 0 && !status.unlockURL) {
                done(nil, nil, [self errorWithCode:7 message:LCLocalized(@"源里没有可识别的应用，请确认源地址完整（带参数的链接不要截断）。")]);
                return;
            }
            // A locked source whose apps all parse away (no version
            // fields yet) must still be addable: the source-detail
            // unlock entry is how the user redeems it.
            done(status.name.length ? status.name : url.host,
                 apps.count
                     ? LCLocalizedFormat(@"JSON 源 · %lu 个应用", (unsigned long)apps.count)
                     : LCLocalized(@"锁定源 · 兑换后显示下载地址"), nil);
        }
    });
}

// 下载条已有图标，不再额外覆盖（原 LCDownloadBar* 覆盖判断已删除）。

- (void)triggerInstallOfURL:(NSURL *)downloadURL preferURLScheme:(BOOL)preferURLScheme {
    [self triggerInstallOfURL:downloadURL preferURLScheme:preferURLScheme
                     bundleID:nil name:nil iconURL:nil version:nil sourcePage:NO];
}
- (void)triggerSourceInstallOfURL:(NSURL *)downloadURL
                         bundleID:(NSString *)bundleID
                             name:(NSString *)name
                          iconURL:(NSURL *)iconURL
                          version:(NSString *)version {
    [self triggerInstallOfURL:downloadURL preferURLScheme:YES
                     bundleID:bundleID name:name iconURL:iconURL
                      version:version sourcePage:YES];
}
- (void)triggerInstallOfURL:(NSURL *)downloadURL preferURLScheme:(BOOL)preferURLScheme
                   bundleID:(NSString *)givenBundleID name:(NSString *)givenName
                    iconURL:(NSURL *)givenIconURL version:(NSString *)givenVersion
                 sourcePage:(BOOL)sourcePage {
    if (![downloadURL isKindOfClass:[NSURL class]]) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self triggerInstallOfURL:downloadURL preferURLScheme:preferURLScheme
                             bundleID:givenBundleID name:givenName
                              iconURL:givenIconURL version:givenVersion
                           sourcePage:sourcePage];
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
    [candidates addObjectsFromArray:self.latestSnapshot.library ?: @[]];
    for (LCAppUpdateMatch *m in self.latestSnapshot.updates ?: @[]) {
        if (m.sourceApp) { [candidates addObject:m.sourceApp]; }
    }
    for (LCAppUpdateMatch *m in self.latestSnapshot.upToDate ?: @[]) {
        if (m.sourceApp) { [candidates addObject:m.sourceApp]; }
    }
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
    // Source-page rule (user, repeated): reinstall/update from a source
    // overwrites directly, never the same-bundle choice prompt. The
    // fresh-scan gate below still missed real cases (scan bundle ID
    // rewritten by LC signing, placeholder source bundle IDs, residue
    // folders the scan cannot see), so autoReplace was NO and LC
    // prompted after download. Source-page installs therefore always
    // send autoReplace=YES; LC installs normally when no old bundle
    // exists, and the residue cleanup below clears skeletons first.
    // Non-source paths keep the scan-based value.
    NSString *effectiveBundleID = givenBundleID.length ? givenBundleID : matched.bundleIdentifier;
    BOOL alreadyInstalled = NO;
    BOOL freshScanDecided = NO;
    if (effectiveBundleID.length) {
        freshScanDecided = YES;
        for (LCInstalledApp *app in [self scanInstalledApps]) {
            if ([app.bundleIdentifier caseInsensitiveCompare:effectiveBundleID] == NSOrderedSame) {
                alreadyInstalled = YES; break;
            }
        }
    }
    for (LCInstalledApp *app in (freshScanDecided ? @[] : (self.latestSnapshot.installedApps ?: @[]))) {
        if ((matched.bundleIdentifier.length &&
             [app.bundleIdentifier isEqualToString:matched.bundleIdentifier]) ||
            (matched.name.length && [app.displayName isEqualToString:matched.name])) {
            alreadyInstalled = YES;
            break;
        }
    }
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
    // prompt behaves exactly as before.
    (void)preferURLScheme;
    NSString *effectiveName = givenName.length ? givenName : matched.name;
    // Prepare every possible replace destination before LC downloads.
    // Device-confirmed failure after uninstall+reinstall: no prompt any
    // more, but install still aborted with “未能移除 <bundle>.app”.
    // LC's replace step is try removeItem(outputFolder); it throws both
    // when plugin uninstall already deleted the files while LC's
    // in-memory list still selects replace (missing folder), and when a
    // leftover valid bundle is read-only. The remove guard in
    // LCUpdaterCore covers the missing case; here both roots are swept
    // for exact / timestamped (<bundleID>_<ts>.app) / identity-matching
    // (Info.plist or LCOrignalBundleIdentifier) / same-name bundles:
    // invalid skeletons are force-removed, valid bundles are only made
    // owner-writable (never deleted before the download succeeds, so a
    // failed download cannot strand the user without the old app).
    // Data containers are left alone (keep-data reinstall reuses them).
    if (sourcePage && effectiveBundleID.length &&
        ![effectiveBundleID containsString:@"/"]) {
        NSMutableArray<NSString *> *roots = [NSMutableArray arrayWithObject:
            [LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents/Applications"]];
        NSString *group = LCUpdaterAppGroupPath();
        if (group.length) [roots addObject:[[group stringByAppendingPathComponent:@"LiveContainer"]
                                              stringByAppendingPathComponent:@"Applications"]];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *timestampPrefix = [effectiveBundleID stringByAppendingString:@"_"];
        for (NSString *root in roots) {
            for (NSString *entry in [fm contentsOfDirectoryAtPath:root error:nil] ?: @[]) {
                if (![entry isKindOfClass:NSString.class] ||
                    [entry.pathExtension caseInsensitiveCompare:@"app"] != NSOrderedSame ||
                    [entry hasPrefix:@"."] || [entry containsString:@"/"]) continue;
                NSString *stem = entry.stringByDeletingPathExtension;
                BOOL exactFolder = [stem caseInsensitiveCompare:effectiveBundleID] == NSOrderedSame;
                BOOL timestampFolder = [stem.lowercaseString hasPrefix:timestampPrefix.lowercaseString];
                NSString *dest = [root stringByAppendingPathComponent:entry];
                NSDictionary *info = LCSafeDictionary([NSDictionary dictionaryWithContentsOfFile:
                    [dest stringByAppendingPathComponent:@"Info.plist"]]);
                NSString *bid = LCSafeString(info[@"CFBundleIdentifier"]);
                NSDictionary *lcInfo = LCSafeDictionary([NSDictionary dictionaryWithContentsOfFile:
                    [dest stringByAppendingPathComponent:@"LCAppInfo.plist"]]);
                NSString *originalBid = LCSafeString(lcInfo[@"LCOrignalBundleIdentifier"]);
                BOOL identityMatch = exactFolder || timestampFolder ||
                    (bid.length && [bid caseInsensitiveCompare:effectiveBundleID] == NSOrderedSame) ||
                    (originalBid.length &&
                     [originalBid caseInsensitiveCompare:effectiveBundleID] == NSOrderedSame);
                NSString *displayName = LCSafeString(info[@"CFBundleDisplayName"]);
                if (!displayName.length) displayName = LCSafeString(info[@"CFBundleName"]);
                BOOL nameMatch = effectiveName.length && displayName.length &&
                    [displayName caseInsensitiveCompare:effectiveName] == NSOrderedSame;
                if (!identityMatch && !nameMatch) continue;
                if (!info && (exactFolder || timestampFolder)) {
                    LCATRemoveItemForcefully(dest, nil);
                } else {
                    LCATMakeTreeOwnerWritable(dest);
                }
            }
        }
    }
    NSMutableDictionary *payload = [@{@"url": downloadURL,
                                      @"autoReplace": @(sourcePage || alreadyInstalled)} mutableCopy];
    if (effectiveName.length) { payload[@"name"] = effectiveName; }
    NSURL *effectiveIcon = givenIconURL ?: matched.iconURL;
    if (effectiveIcon) { payload[@"iconURL"] = effectiveIcon; }
    if (effectiveBundleID.length) {
        payload[@"bundleID"] = effectiveBundleID;
    }
    NSString *versionString = givenVersion.length ? givenVersion
        : (matchedVersion.version.length
           ? matchedVersion.version : matched.latestVersion.version);
    if (versionString.length) { payload[@"version"] = versionString; }
    // Multi-connection download (user-authorized): http/https IPA URLs are
    // downloaded by the plugin first (Range probe; 206 + >8MB = 8 segments,
    // degrading to 4 then single connection; otherwise single connection),
    // validated, then handed to the host as a local file URL in the same
    // InstallAppNotification payload (host installFromUrl installs file
    // URLs directly; name/icon/bundleID/version/autoReplace unchanged).
    // Any download failure falls back to the original remote-URL payload,
    // so the host's own download path remains the safety net — except a
    // user cancel from the capsule's close button, which must stop the
    // install entirely instead of restarting it as a host download.
    if (matched && matchedVersion && effectiveBundleID.length) {
        LCInstalledApp *beforeApp = nil;
        for (LCInstalledApp *candidate in [self scanInstalledApps]) {
            if ([candidate.bundleIdentifier caseInsensitiveCompare:effectiveBundleID] == NSOrderedSame) {
                beforeApp = candidate; break;
            }
        }
        LCVersionAliasRecordPending(beforeApp, effectiveBundleID, matched, matchedVersion);
    }
    NSDictionary *remotePayload = [payload copy];
    BOOL takenOver = [[LCUpdaterMultiDownload sharedDownloader]
        downloadURL:downloadURL
               name:effectiveName
            iconURL:effectiveIcon
           progress:nil
         completion:^(NSURL * _Nullable localFile, NSError * _Nullable error) {
        if (error && [error.domain isEqualToString:NSURLErrorDomain] &&
            error.code == NSURLErrorCancelled) {
            return;
        }
        NSMutableDictionary *finalPayload = [remotePayload mutableCopy];
        if (localFile && !error) {
            finalPayload[@"url"] = localFile;
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterInstallNotificationName
                          object:finalPayload
                        userInfo:nil];
    }];
    if (!takenOver) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterInstallNotificationName
                          object:payload
                        userInfo:nil];
    }
}
@end


