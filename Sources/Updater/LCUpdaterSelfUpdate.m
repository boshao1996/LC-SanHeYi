// LCAppUpdater — self-update of the host dylib from GitHub Releases.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterReleaseSelection.h"
#import "LCUpdaterTweaks.h"
#import "LCOrbitGitHubProxy.h"
#import "LCUpdaterMachO.h"
#import <objc/message.h>
#import <dlfcn.h>
#import <mach-o/loader.h>
#import <sys/stat.h>

NSString * const LCUpdaterSelfUpdateDefaultRepo = @"boshao1996/LC-SanHeYi";
NSString * const LCUpdaterSelfUpdateDidChangeNotification = @"LCUpdaterSelfUpdateDidChange";

typedef id (*LCIdImp)(id, SEL);
typedef id (*LCSignFilesImp)(id, SEL, NSArray *, void (^)(BOOL, NSError *));
typedef BOOL (*LCLaunchClassicImp)(id, SEL, BOOL);

static const NSUInteger LCUpdaterReleasePageSize = 100;
static const NSUInteger LCUpdaterReleaseMaxPages = 5;
static const NSTimeInterval LCUpdaterReleasePageCacheTTL = 60;
static const NSUInteger LCUpdaterReleasePageCacheLimit = 200;

typedef void (^LCUpdaterReleasePageCompletion)(NSArray<NSDictionary *> * _Nullable releases,
                                               NSError * _Nullable error);

@implementation LCUpdaterSelfUpdateInfo
@end

@interface LCUpdaterRedirector : NSObject <NSURLSessionTaskDelegate>
@end

@implementation LCUpdaterRedirector
- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
willPerformHTTPRedirection:(__unused NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    // Never follow an https->http downgrade: the self-update payload
    // is verified by size/SHA when GitHub provides them, but a
    // digest-less asset would otherwise be replaceable in transit.
    if ([task.originalRequest.URL.scheme.lowercaseString isEqualToString:@"https"] &&
        ![request.URL.scheme.lowercaseString isEqualToString:@"https"]) {
        completionHandler(nil);
        return;
    }
    NSMutableURLRequest *next = [request mutableCopy];
    // Anonymous access: never carry an Authorization header, even if
    // the original request somehow had one.
    [next setValue:nil forHTTPHeaderField:@"Authorization"];
    BOOL api = [next.URL.scheme.lowercaseString isEqualToString:@"https"] &&
               [next.URL.host.lowercaseString isEqualToString:@"api.github.com"];
    if (api) {
        [next setValue:@"application/octet-stream" forHTTPHeaderField:@"Accept"];
    }
    completionHandler(next);
}
@end

// Download delegate for the self-update install (1.5.7): the install
// used to be a data task with a completion handler, which reports no
// progress until the whole file arrives — the "Updating Tweak" alert
// sat on one static line. A download task reports incremental progress;
// this delegate forwards it (main queue) and hands the finished data
// back. Redirects go through the same redirector as _session, so
// the anonymous-access rule is identical.
@interface LCUpdaterInstallDownloadDelegate : NSObject <NSURLSessionDownloadDelegate>
@property (nonatomic, weak) LCUpdaterRedirector *redirector;
@property (nonatomic, copy) void (^progress)(int64_t received, int64_t expected);
@property (nonatomic, copy) void (^completion)(NSData *data, NSHTTPURLResponse *response, NSError *error);
@property (nonatomic, strong) NSData *downloadedData;
@end
@implementation LCUpdaterInstallDownloadDelegate
- (void)URLSession:(__unused NSURLSession *)session
      downloadTask:(__unused NSURLSessionDownloadTask *)downloadTask
      didWriteData:(__unused int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    if (self.progress) {
        void (^block)(int64_t, int64_t) = self.progress;
        dispatch_async(dispatch_get_main_queue(), ^{
            block(totalBytesWritten, totalBytesExpectedToWrite);
        });
    }
}
- (void)URLSession:(__unused NSURLSession *)session
      downloadTask:(__unused NSURLSessionDownloadTask *)downloadTask
didFinishDownloadingToURL:(NSURL *)location {
    self.downloadedData = [NSData dataWithContentsOfURL:location];
}
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    if (self.redirector) {
        [self.redirector URLSession:session task:task willPerformHTTPRedirection:response newRequest:request completionHandler:completionHandler];
    } else {
        completionHandler(request);
    }
}
- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    NSHTTPURLResponse *http = [task.response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)task.response : nil;
    if (self.completion) {
        self.completion(self.downloadedData, http, error);
    }
}
@end

static NSError *LCUpdateError(NSString *message) {
    return [NSError errorWithDomain:@"LCAppUpdater.SelfUpdate" code:1 userInfo:@{NSLocalizedDescriptionKey: message ?: LCLocalized(@"更新失败")}];
}

// Best-effort rpath patch for a staged replacement, mirroring the import
// path in LCUpdaterTweaks.m (same LCParseMachO/LCPatchAddRPath symbols,
// same NULL guards). Applied to the staged file BEFORE the Mach-O
// re-validation and the atomic rename, so a broken patch is caught and
// the old file is never touched.
typedef void (^LCUpdaterParseMachOCallback)(const char *, struct mach_header_64 *, int, void *);
typedef NSString * (*LCUpdaterParseMachOImp)(const char *, bool, LCUpdaterParseMachOCallback);
typedef void (*LCUpdaterPatchAddRPathImp)(const char *, struct mach_header_64 *);

static void LCUpdaterTryPatchRPath(NSString *path) {
    LCUpdaterParseMachOImp parse = (LCUpdaterParseMachOImp)dlsym(RTLD_DEFAULT, "LCParseMachO");
    LCUpdaterPatchAddRPathImp patch = (LCUpdaterPatchAddRPathImp)dlsym(RTLD_DEFAULT, "LCPatchAddRPath");
    if (!parse || !patch) {
        return;
    }
    @try {
        parse(path.fileSystemRepresentation, false, ^(const char *p, struct mach_header_64 *header, int fd, void *filePtr) {
            if (p && header) {
                patch(p, header);
            }
        });
    } @catch (NSException *exception) {
        // Patching is best-effort; never fail an update over it.
    }
}

static NSString *LCNormalizeRepo(NSString *input) {
    NSString *text = [LCSafeString(input) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return LCUpdaterSelfUpdateDefaultRepo;
    }
    NSString *candidate = text;
    NSURL *url = [NSURL URLWithString:text];
    if (url.host.length && [url.host.lowercaseString containsString:@"github.com"]) {
        NSArray *parts = [url.path componentsSeparatedByString:@"/"];
        NSMutableArray *clean = [NSMutableArray array];
        for (NSString *part in parts) {
            if (part.length) {
                [clean addObject:part];
            }
        }
        if (clean.count >= 2) {
            candidate = [NSString stringWithFormat:@"%@/%@", clean[0], [clean[1] stringByDeletingPathExtension]];
        }
    }
    NSArray *parts = [candidate componentsSeparatedByString:@"/"];
    NSRegularExpression *ok = [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9._-]+$" options:0 error:nil];
    if (parts.count == 2 &&
        [ok numberOfMatchesInString:parts[0] options:0 range:NSMakeRange(0, [parts[0] length])] > 0 &&
        [ok numberOfMatchesInString:parts[1] options:0 range:NSMakeRange(0, [parts[1] length])] > 0) {
        return [NSString stringWithFormat:@"%@/%@", parts[0], parts[1]];
    }
    return LCUpdaterSelfUpdateDefaultRepo;
}

static NSString *LCStripTag(NSString *tag) {
    NSString *text = LCSafeString(tag);
    if ([text hasPrefix:@"v"] || [text hasPrefix:@"V"]) {
        return [text substringFromIndex:1];
    }
    return text ?: @"";
}

// Release notes for one tag out of releases.atom (github.com web, no API
// quota). The atom <content> carries the rendered notes HTML-escaped;
// unescape it, turn list items into "- " lines and strip the rest of the
// markup so the update popup shows the real notes instead of the
// "备用通道获取，未包含更新说明" placeholder. Nil when absent/empty.
static NSString *LCNotesFromAtom(NSString *xml, NSString *tag) {
    if (!xml.length || !tag.length) return nil;
    NSString *marker = [NSString stringWithFormat:@"releases/tag/%@\"", tag];
    NSRange entry = [xml rangeOfString:marker];
    if (entry.location == NSNotFound) return nil;
    NSString *rest = [xml substringFromIndex:entry.location];
    NSRange open = [rest rangeOfString:@"<content type=\"html\">"];
    if (open.location == NSNotFound) return nil;
    rest = [rest substringFromIndex:open.location + open.length];
    NSRange close = [rest rangeOfString:@"</content>"];
    if (close.location == NSNotFound) return nil;
    NSString *html = [rest substringToIndex:close.location];
    html = [html stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"];
    html = [html stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"];
    html = [html stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];
    html = [html stringByReplacingOccurrencesOfString:@"&#39;" withString:@"'"];
    html = [html stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
    html = [html stringByReplacingOccurrencesOfString:@"<li>" withString:@"- "];
    for (NSString *br in @[@"</li>", @"</p>", @"<br>", @"<br/>", @"</ul>", @"</ol>", @"</h1>", @"</h2>", @"</h3>"]) {
        html = [html stringByReplacingOccurrencesOfString:br withString:@"\n"];
    }
    NSRegularExpression *tagRe = [NSRegularExpression regularExpressionWithPattern:@"<[^>]+>" options:0 error:nil];
    html = [tagRe stringByReplacingMatchesInString:html options:0
                                             range:NSMakeRange(0, html.length) withTemplate:@""];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in [html componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
                             [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length) [lines addObject:trimmed];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}

@interface LCUpdaterSelfUpdate ()
- (void)fetchReleasesForRepo:(NSString *)repo
                    decision:(BOOL (^ _Nullable)(NSArray<NSDictionary *> *releases))decision
                  completion:(void (^)(NSArray<NSDictionary *> * _Nullable releases, NSError * _Nullable error))completion;
- (void)fetchReleasePageForRepo:(NSString *)repo
                           page:(NSUInteger)page
                    accumulated:(NSMutableArray<NSDictionary *> *)accumulated
                       decision:(BOOL (^ _Nullable)(NSArray<NSDictionary *> *releases))decision
                     completion:(void (^)(NSArray<NSDictionary *> * _Nullable releases, NSError * _Nullable error))completion;
- (void)loadReleasePageForRepo:(NSString *)repo
                          page:(NSUInteger)page
                    completion:(LCUpdaterReleasePageCompletion)completion;
- (LCUpdaterSelfUpdateInfo *)infoFromSelection:(LCUpdaterReleaseSelection *)selection
                              installedVersion:(NSString *)installedVersion;
- (void)fetchWebFallbackForRepo:(NSString *)repo
               installedVersion:(NSString *)installedVersion
                     completion:(void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;
- (void)fetchWebAssetForRepo:(NSString *)repo
                         tag:(NSString *)tag
                     version:(NSString *)version
                       notes:(NSString * _Nullable)notes
            installedVersion:(NSString *)installedVersion
                  completion:(void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;
- (void)fetchPreviousWebFallbackForRepo:(NSString *)repo
                       installedVersion:(NSString *)installedVersion
                             completion:(void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;
- (void)installReleaseInfo:(LCUpdaterSelfUpdateInfo *)info
                 restoring:(BOOL)restoring
                  progress:(void (^ _Nullable)(int64_t, int64_t))progress
                completion:(void (^)(BOOL, NSString *, BOOL))completion;
@end


// Automatic signing first: resolve the host signer (new/old selector)
// and attempt it without a certificate/password pre-check gate.
// When automatic signing is unavailable or fails, the old plugin is
// backed up to Documents, the new dylib is placed in Tweaks, and the
// user is told to sign it manually in LC's Tweaks page (exactly what
// v1 did, and what a manual import amounts to).
static SEL LCUpdaterResolveSignSelector(Class utils) {
    if (!utils) return NULL;
    // New host selector first, old ZSign selector as fallback.
    SEL newSel = NSSelectorFromString(@"signFilesWithURLs:completionHandler:");
    if ([utils respondsToSelector:newSel]) return newSel;
    SEL oldSel = NSSelectorFromString(@"signFilesWithZSignWithURLs:completionHandler:");
    if ([utils respondsToSelector:oldSel]) return oldSel;
    return NULL;
}

static BOOL LCUpdaterSignerReady(Class utils, SEL signSel) {
    // Automatic signing first: no certificate/password pre-check gate.
    // If the host signer fails, the caller falls back to manual signing.
    return utils && signSel && [utils respondsToSelector:signSel];
}

static NSString *LCUpdaterBackupOldPlugin(NSString *destination) {
    NSString *documents = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    if (!documents.length) return nil;
    // 插件数据统一收进 Documents/LC-SanHeYi/：备份在
    // LC-SanHeYi/backup，没有就新建；旧 LC-SanHeYi-backup 迁入。
    NSString *backupDirectory = [documents stringByAppendingPathComponent:@"LC-SanHeYi/backup"];
    {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *legacy = [documents stringByAppendingPathComponent:@"LC-SanHeYi-backup"];
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:legacy isDirectory:&isDir] && isDir) {
            [fm createDirectoryAtPath:backupDirectory withIntermediateDirectories:YES attributes:nil error:nil];
            BOOL complete = YES;
            for (NSString *name in [fm contentsOfDirectoryAtPath:legacy error:nil] ?: @[]) {
                NSString *to = [backupDirectory stringByAppendingPathComponent:name];
                if ([fm fileExistsAtPath:to]) continue;
                if (![fm moveItemAtPath:[legacy stringByAppendingPathComponent:name]
                                 toPath:to error:nil]) complete = NO;
            }
            if (complete && [fm contentsOfDirectoryAtPath:legacy error:nil].count == 0)
                [fm removeItemAtPath:legacy error:nil];
        }
    }
    if (![[NSFileManager defaultManager] createDirectoryAtPath:backupDirectory
                                   withIntermediateDirectories:YES attributes:nil error:nil]) return nil;
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *base = [[destination lastPathComponent] stringByDeletingPathExtension];
    NSString *candidate = [backupDirectory stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%@_backup_%@_%@.dylib",
            base.length ? base : @"LC-SanHeYi",
            [formatter stringFromDate:[NSDate date]],
            [[[NSUUID UUID] UUIDString] substringToIndex:8]]];
    return [[NSFileManager defaultManager] copyItemAtPath:destination toPath:candidate error:nil]
        ? candidate : nil;
}

@implementation LCUpdaterSelfUpdate {
    NSURLSession *_session;
    LCUpdaterRedirector *_redirector;
    dispatch_queue_t _queue;
    NSMutableArray *_pending;
    NSDate *_lastAttempt;
    BOOL _checking;
    // 并发防护：自更新/恢复/插件替换共用一个进行中标志，第二个安装
    // 直接拒绝，避免两个流程互相覆盖暂存文件与目标 dylib。
    BOOL _installInFlight;
    // 1.5.7: the download session for an in-flight self-update install,
    // kept until the download finishes (the delegate reports progress).
    NSURLSession *_installSession;
    // Release pagination is shared by every tweak in a bulk check. Cache
    // raw pages (not the selected asset) so callers with different asset
    // names or pagination stop rules still make their own decisions.
    NSMutableDictionary<NSString *, NSDictionary *> *_releasePageCache;
    NSMutableDictionary<NSString *, NSMutableArray<LCUpdaterReleasePageCompletion> *> *_releasePageWaiters;
}

+ (instancetype)sharedUpdater {
    static LCUpdaterSelfUpdate *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterSelfUpdate alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _redirector = [[LCUpdaterRedirector alloc] init];
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.timeoutIntervalForRequest = 30;
        config.HTTPAdditionalHeaders = @{@"User-Agent": [NSString stringWithFormat:@"LCAppUpdater/%@ (LiveContainer; iOS)", LCUpdaterVersion]};
        _session = [NSURLSession sessionWithConfiguration:config delegate:_redirector delegateQueue:nil];
        _queue = dispatch_queue_create("com.lcappupdater.selfupdate", DISPATCH_QUEUE_SERIAL);
        _pending = [NSMutableArray array];
        _releasePageCache = [NSMutableDictionary dictionary];
        _releasePageWaiters = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSString *)installedVersion {
    return LCUpdaterVersion;
}

/// 原子占用安装槽：已有安装进行中返回 NO，调用方直接拒绝本次安装。
- (BOOL)tryBeginInstall {
    @synchronized (self) {
        if (_installInFlight) return NO;
        _installInFlight = YES;
        return YES;
    }
}
- (void)endInstall {
    @synchronized (self) {
        _installInFlight = NO;
    }
}

/// 1.5.1 product decision: the self-update repo is FIXED to
/// LCUpdaterSelfUpdateDefaultRepo and is not changeable in the UI, so a
/// stale custom value saved by an earlier build can never switch the
/// repo. (LCNormalizeRepo is still used by fetchLatestReleaseForRepo:
/// for per-tweak update sources.)

- (NSString *)installedDylibPath {
    NSString *loaded = nil;
    Dl_info info;
    if (dladdr((const void *)LCUpdaterDataIsMachODylib, &info) && info.dli_fname) {
        loaded = [NSString stringWithUTF8String:info.dli_fname];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (loaded.length) {
        [candidates addObject:loaded];
    }
    [candidates addObject:[LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents/Tweaks/LCAppUpdater.dylib"]];
    NSString *group = LCUpdaterAppGroupPath();
    if (group.length) {
        [candidates addObject:[[group stringByAppendingPathComponent:@"LiveContainer/Tweaks"] stringByAppendingPathComponent:@"LCAppUpdater.dylib"]];
    }
    for (NSString *path in candidates) {
        if (([[path lastPathComponent] hasPrefix:@"LC-SanHeYi"] || [[path lastPathComponent] isEqualToString:@"LCAppUpdater.dylib"]) &&
            [path.lowercaseString containsString:@"/tweaks/"] &&
            [fm fileExistsAtPath:path]) {
            return path;
        }
    }
    // Loaded-path lookup failed: scan the Tweaks folders for our file
    // (LC-SanHeYi.dylib or LC-SanHeYi_v<ver>.dylib), newest first.
    // Newer LC layouts: host plugins in Tweaks/UIAddOns, global
    // plugins in Tweaks/global, legacy in Tweaks root (upstream
    // LCFloatingMenu 1.0.51). Scan all three in both homes.
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    NSMutableArray<NSString *> *roots = [NSMutableArray arrayWithObject:
        [LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents/Tweaks"]];
    if (group.length) {
        [roots addObject:[group stringByAppendingPathComponent:@"LiveContainer/Tweaks"]];
    }
    for (NSString *root in roots) {
        [dirs addObject:root];
        [dirs addObject:[root stringByAppendingPathComponent:@"UIAddOns"]];
        [dirs addObject:[root stringByAppendingPathComponent:@"global"]];
    }
    NSString *best = nil;
    NSDate *bestDate = nil;
    for (NSString *dir in dirs) {
        for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[]) {
            if (![name hasPrefix:@"LC-SanHeYi"] || ![name.lowercaseString hasSuffix:@".dylib"]) continue;
            NSString *path = [dir stringByAppendingPathComponent:name];
            NSDate *date = [fm attributesOfItemAtPath:path error:nil][NSFileModificationDate];
            if (!best || (date && (!bestDate || [date compare:bestDate] == NSOrderedDescending))) {
                best = path;
                bestDate = date;
            }
        }
    }
    return best;
}

- (NSMutableURLRequest *)requestForURL:(NSURL *)url accept:(NSString *)accept {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    request.HTTPMethod = @"GET";
    [request setValue:accept.length ? accept : @"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"2022-11-28" forHTTPHeaderField:@"X-GitHub-Api-Version"];
    // Anonymous access: never carry an Authorization header.
    [request setValue:nil forHTTPHeaderField:@"Authorization"];
    return request;
}

- (NSString *)messageForStatus:(NSInteger)status {
    if (status == 401 || status == 403 || status == 429) {
        return LCLocalized(@"GitHub API 请求过于频繁（未登录每小时限 60 次），请稍后再试。");
    }
    if (status == 404) {
        return LCLocalized(@"没有找到该仓库的 Release。请先推送 v* 标签以发布 LC-SanHeYi 插件，或检查仓库名。");
    }
    return LCLocalizedFormat(@"检查更新失败（HTTP %ld）。", (long)status);
}

// .dylib assets of one Release JSON, in API order. Shared by the asset
// picker, the asset resolver and the ambiguity error (1.5.11).
static NSArray<NSDictionary *> *LCUpdaterDylibAssetsInReleaseJSON(NSDictionary *json) {
    NSMutableArray<NSDictionary *> *dylibs = [NSMutableArray array];
    for (NSDictionary *asset in LCSafeArray(json[@"assets"])) {
        if (!LCSafeDictionary(asset)) {
            continue;
        }
        if ([LCSafeString(asset[@"name"]).lowercaseString hasSuffix:@".dylib"]) {
            [dylibs addObject:asset];
        }
    }
    return dylibs;
}

- (LCUpdaterSelfUpdateInfo *)infoFromReleaseJSON:(NSDictionary *)json
                                       assetName:(NSString *)assetName
                              preferredAssetName:(NSString *)preferredAssetName
                                installedVersion:(NSString *)installedVersion {
    if (!LCSafeDictionary(json)) {
        return nil;
    }
    NSString *tag = LCSafeString(json[@"tag_name"]);
    if (tag.length == 0) {
        return nil;
    }
    NSArray<NSDictionary *> *dylibs = LCUpdaterDylibAssetsInReleaseJSON(json);
    // 1.5.11: one repo can hold several tweaks in one Release, so the
    // asset must be resolved in a fixed order — never silently take the
    // first .dylib, which could install the wrong tweak over this one.
    NSDictionary *chosen = nil;
    // 1. Explicit asset name from the update source.
    if (assetName.length) {
        for (NSDictionary *asset in dylibs) {
            if ([LCSafeString(asset[@"name"]) isEqualToString:assetName]) {
                chosen = asset;
                break;
            }
        }
    }
    // 2. The asset named after this tweak's own file (e.g. a repo holding
    // Foo.dylib and Bar.dylib, bound to the installed Foo.dylib).
    if (!chosen && preferredAssetName.length) {
        for (NSDictionary *asset in dylibs) {
            if ([LCSafeString(asset[@"name"]).lowercaseString isEqualToString:preferredAssetName.lowercaseString]) {
                chosen = asset;
                break;
            }
        }
    }
    // 3. The Release holds a single .dylib.
    if (!chosen && dylibs.count == 1) {
        chosen = dylibs.firstObject;
    }
    // 4. Self-update only (preferredAssetName is nil there): the plugin's
    // own dylib, preserving the old behaviour for multi-asset repos.
    if (!chosen && !preferredAssetName.length) {
        // Exact versioned name first, in its own pass: a prefix
        // match earlier in API order (test/other-variant asset)
        // must not shadow LC-SanHeYi_v<tag>.dylib later in the list.
        NSString *exactName = [NSString stringWithFormat:
            @"LC-SanHeYi_v%@.dylib", LCStripTag(tag)];
        for (NSDictionary *asset in dylibs) {
            if ([LCSafeString(asset[@"name"]) isEqualToString:exactName]) {
                chosen = asset;
                break;
            }
        }
        if (!chosen) {
            for (NSDictionary *asset in dylibs) {
                if ([LCSafeString(asset[@"name"]) hasPrefix:@"LC-SanHeYi"]) {
                    chosen = asset;
                    break;
                }
            }
        }
    }
    if (!chosen) {
        // No .dylib at all, or several with nothing to disambiguate them.
        return nil;
    }
    LCUpdaterSelfUpdateInfo *info = [[LCUpdaterSelfUpdateInfo alloc] init];
    info.version = LCStripTag(tag);
    info.notes = LCSafeString(json[@"body"]);
    info.browserDownloadURL = LCSafeURL(chosen[@"browser_download_url"], nil);
    info.apiAssetURL = LCSafeURL(chosen[@"url"], nil);
    info.size = LCSafeNumber(chosen[@"size"]);
    // GitHub serves a sha256 digest per release asset. The Tweaks check
    // compares it with the recorded payload SHA, so a re-tagged identical
    // asset (common when one repo holds several tweaks) is not reported
    // as an update. Absent on older uploads — then nil, version-only.
    NSString *digest = LCSafeString(chosen[@"digest"]);
    if ([digest hasPrefix:@"sha256:"]) {
        info.assetSHA256 = [digest substringFromIndex:@"sha256:".length];
    }
    // An empty installed version means "unknown": the latest Release counts
    // as available and the UI says so instead of claiming an upgrade.
    info.isNewer = installedVersion.length == 0
        ? YES
        : LCVersionIsOlder(installedVersion, nil, info.version, nil);
    return info;
}


// 403/429 fallback (ported from the removed LCSwitcher checker): the
// github.com web pages do not consume the anonymous API quota.
// releases/latest redirects to .../releases/tag/<tag>; expanded_assets
// lists the asset download links and their sha256 digests. The digest is
// carried into assetSHA256, and installLatest verifies the downloaded
// bytes against it before replacing anything.
- (void)fetchWebFallbackForRepo:(NSString *)repo
               installedVersion:(NSString *)installedVersion
                     completion:(void (^)(LCUpdaterSelfUpdateInfo *, NSError *))completion {
    NSString *latest = [NSString stringWithFormat:@"https://github.com/%@/releases/latest?t=%lld",
                        repo, (long long)[NSDate date].timeIntervalSince1970];
    NSMutableURLRequest *req = [self requestForURL:[NSURL URLWithString:latest] accept:@"text/html"];
    __weak typeof(self) weakSelf = self;
    [[_session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        NSString *tag = response.URL.lastPathComponent;
        NSString *version = LCStripTag(tag);
        NSRegularExpression *verRe = [NSRegularExpression regularExpressionWithPattern:@"^[0-9]{1,9}(\\.[0-9]{1,9}){0,2}$" options:0 error:nil];
        BOOL versionOK = version.length &&
            [verRe numberOfMatchesInString:version options:0 range:NSMakeRange(0, version.length)] > 0;
        if (!strongSelf || error || !tag.length || [tag isEqualToString:@"latest"] || !versionOK) {
            completion(nil, error ?: LCUpdateError(LCLocalized(@"GitHub 接口限流，备用通道也未取到版本，请稍后重试。")));
            return;
        }
        // Best-effort notes from releases.atom (no API quota); a failure
        // here only falls back to the placeholder text, never blocks.
        NSString *atomURL = [NSString stringWithFormat:@"https://github.com/%@/releases.atom", repo];
        NSMutableURLRequest *areq = [strongSelf requestForURL:[NSURL URLWithString:atomURL]
                                                       accept:@"application/atom+xml"];
        [[strongSelf->_session dataTaskWithRequest:areq
                                 completionHandler:^(NSData *adata, NSURLResponse *aresp, NSError *aerror) {
            NSString *xml = adata.length ? [[NSString alloc] initWithData:adata encoding:NSUTF8StringEncoding] : nil;
            NSString *notes = aerror ? nil : LCNotesFromAtom(xml, tag);
            [strongSelf fetchWebAssetForRepo:repo tag:tag version:version notes:notes
                            installedVersion:installedVersion completion:completion];
        }] resume];
    }] resume];
}

// expanded_assets/<tag> (github.com web, no API quota): asset direct
// download link + sha256 for one known tag. Shared by the latest-update
// fallback and the restore-previous fallback.
- (void)fetchWebAssetForRepo:(NSString *)repo
                         tag:(NSString *)tag
                     version:(NSString *)version
                       notes:(NSString *)notes
            installedVersion:(NSString *)installedVersion
                  completion:(void (^)(LCUpdaterSelfUpdateInfo *, NSError *))completion {
        NSString *assetsURL = [NSString stringWithFormat:@"https://github.com/%@/releases/expanded_assets/%@",
                               repo, [tag stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]]];
        NSMutableURLRequest *areq = [self requestForURL:[NSURL URLWithString:assetsURL] accept:@"text/html"];
        __weak typeof(self) weakSelf = self;
        [[_session dataTaskWithRequest:areq completionHandler:^(NSData *adata, NSURLResponse *aresp, NSError *aerror) {
            __strong __unused typeof(self) strongSelf = weakSelf;
            NSString *html = adata.length ? [[NSString alloc] initWithData:adata encoding:NSUTF8StringEncoding] : nil;
            NSString *download = nil;
            NSString *digest = nil;
            if (html.length) {
                NSString *escapedRepo = [NSRegularExpression escapedPatternForString:repo];
                NSString *pattern = [NSString stringWithFormat:@"href=\"(/%@/releases/download/[^\"]+\\.dylib)\"", escapedRepo];
                NSRegularExpression *linkRe = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
                NSArray<NSTextCheckingResult *> *matches = [linkRe matchesInString:html options:0 range:NSMakeRange(0, html.length)];
                NSString *preferred = [NSString stringWithFormat:@"LC-SanHeYi_v%@.dylib", version];
                NSRange chosenRange = NSMakeRange(NSNotFound, 0);
                for (NSTextCheckingResult *m in matches) {
                    if (m.numberOfRanges < 2) continue;
                    NSString *path = [html substringWithRange:[m rangeAtIndex:1]];
                    if (!download.length || [path.lastPathComponent isEqualToString:preferred] ||
                        ([path.lastPathComponent hasPrefix:@"LC-SanHeYi"] &&
                         ![download.lastPathComponent hasPrefix:@"LC-SanHeYi"])) {
                        download = [@"https://github.com" stringByAppendingString:path];
                        chosenRange = m.range;
                        if ([path.lastPathComponent isEqualToString:preferred]) break;
                    }
                }
                if (download.length) {
                    // The digest printed next to the chosen asset, not just
                    // the first sha256 on the page.
                    NSUInteger from = chosenRange.location;
                    NSUInteger length = MIN((NSUInteger)4000, html.length - from);
                    NSRegularExpression *shaRe = [NSRegularExpression regularExpressionWithPattern:@"sha256:([0-9a-fA-F]{64})" options:0 error:nil];
                    NSTextCheckingResult *sm = [shaRe firstMatchInString:html options:0 range:NSMakeRange(from, length)];
                    if (sm && sm.numberOfRanges > 1) {
                        digest = [[html substringWithRange:[sm rangeAtIndex:1]] lowercaseString];
                    }
                }
            }
            if (aerror || !download.length || digest.length != 64) {
                completion(nil, aerror ?: LCUpdateError(LCLocalized(@"GitHub 接口限流，备用通道未取到安装包信息，请稍后重试。")));
                return;
            }
            LCUpdaterSelfUpdateInfo *info = [[LCUpdaterSelfUpdateInfo alloc] init];
            info.version = version;
            info.notes = notes.length ? notes : LCLocalized(@"（备用通道获取，未包含更新说明）");
            info.browserDownloadURL = [NSURL URLWithString:download];
            info.assetSHA256 = digest;
            info.isNewer = installedVersion.length == 0
                ? YES
                : LCVersionIsOlder(installedVersion, nil, version, nil);
            completion(info, nil);
        }] resume];
}

// Restore-previous web fallback (no API quota): releases.atom lists the
// recent Release tags; pick the highest version below the installed one,
// then resolve its asset via expanded_assets. Atom carries no
// prerelease flag, but test tags sit above the formal version, so the
// below-installed filter keeps them out in practice; this only runs
// when the API path already failed (403/429 rate limit).
- (void)fetchPreviousWebFallbackForRepo:(NSString *)repo
                       installedVersion:(NSString *)installedVersion
                             completion:(void (^)(LCUpdaterSelfUpdateInfo *, NSError *))completion {
    NSString *atomURL = [NSString stringWithFormat:@"https://github.com/%@/releases.atom", repo];
    NSMutableURLRequest *req = [self requestForURL:[NSURL URLWithString:atomURL]
                                            accept:@"application/atom+xml"];
    __weak typeof(self) weakSelf = self;
    [[_session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        NSString *xml = data.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        NSString *bestTag = nil;
        NSString *bestVersion = nil;
        if (strongSelf && !error && xml.length) {
            NSString *pattern = @"releases/tag/(v?[0-9]{1,9}(?:\\.[0-9]{1,9}){0,2})\"";
            NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
            for (NSTextCheckingResult *m in [re matchesInString:xml options:0 range:NSMakeRange(0, xml.length)]) {
                if (m.numberOfRanges < 2) continue;
                NSString *tag = [xml substringWithRange:[m rangeAtIndex:1]];
                NSString *version = LCStripTag(tag);
                if (!LCVersionIsOlder(version, nil, installedVersion, nil)) continue;
                if (bestVersion && !LCVersionIsOlder(bestVersion, nil, version, nil)) continue;
                bestTag = tag;
                bestVersion = version;
            }
        }
        if (!strongSelf || !bestTag.length) {
            completion(nil, error ?: LCUpdateError(LCLocalized(@"GitHub 接口限流，备用通道未取到上一版本，请稍后重试。")));
            return;
        }
        [strongSelf fetchWebAssetForRepo:repo tag:bestTag version:bestVersion
                                   notes:LCNotesFromAtom(xml, bestTag)
                        installedVersion:installedVersion
                              completion:^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
            if (info) {
                info.isNewer = NO;
                strongSelf->_previousInfo = info;
            }
            completion(info, err);
        }];
    }] resume];
}

- (void)checkForUpdateForced:(BOOL)force
                  completion:(void (^)(LCUpdaterSelfUpdateInfo *, NSError *))completion {
#if LCUPDATER_SELF_UPDATE_DISABLED
    if (completion) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, nil); });
    }
    return;
#endif
    dispatch_async(_queue, ^{
        if (completion) {
            [self->_pending addObject:[completion copy]];
        }
        if (self->_checking) {
            return;
        }
        // Only throttle when a previous check actually produced an
        // answer: a failed first check used to suppress retries for
        // 30 minutes and report (nil, nil) as if it had succeeded.
        if (!force && self->_latestInfo && self->_lastAttempt && [[NSDate date] timeIntervalSinceDate:self->_lastAttempt] < 30 * 60) {
            LCUpdaterSelfUpdateInfo *cached = self->_latestInfo;
            NSArray *blocks = [self->_pending copy];
            [self->_pending removeAllObjects];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (cached.isNewer) {
                    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSelfUpdateDidChangeNotification object:cached];
                }
                for (void (^block)(LCUpdaterSelfUpdateInfo *, NSError *) in blocks) {
                    block(cached, nil);
                }
            });
            return;
        }
        self->_checking = YES;
        self->_lastAttempt = [NSDate date];
        NSString *repo = LCUpdaterSelfUpdateDefaultRepo;
        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest?t=%lld", repo, (long long)[NSDate date].timeIntervalSince1970]];
        [self fetchJSON:url completion:^(id json, NSInteger status, NSError *error) {
            void (^finish)(LCUpdaterSelfUpdateInfo *, NSError *) = ^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
                dispatch_async(self->_queue, ^{
                    self->_checking = NO;
                    if (info) {
                        self->_latestInfo = info;
                    }
                    NSArray *blocks = [self->_pending copy];
                    [self->_pending removeAllObjects];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (info) {
                            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSelfUpdateDidChangeNotification object:info];
                        }
                        for (void (^block)(LCUpdaterSelfUpdateInfo *, NSError *) in blocks) {
                            block(info, err);
                        }
                    });
                });
            };
            if (error && !json) {
                finish(nil, error);
                return;
            }
            if (status == 404) {
                NSURL *listURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases?per_page=8", repo]];
                [self fetchJSON:listURL completion:^(id list, NSInteger listStatus, NSError *listError) {
                    if (listStatus == 403 || listStatus == 429) {
                        [self fetchWebFallbackForRepo:repo installedVersion:self.installedVersion
                                           completion:^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
                            finish(info, info ? nil : (err ?: LCUpdateError([self messageForStatus:listStatus])));
                        }];
                        return;
                    }
                    if (listStatus >= 400 || ![list isKindOfClass:[NSArray class]]) {
                        finish(nil, listError ?: LCUpdateError([self messageForStatus:listStatus ?: status]));
                        return;
                    }
                    LCUpdaterSelfUpdateInfo *found = nil;
                    for (NSDictionary *item in (NSArray *)list) {
                        if ([item[@"draft"] respondsToSelector:@selector(boolValue)] && [item[@"draft"] boolValue]) {
                            continue;
                        }
                        // 只查正式版：兜底列表同样跳过预发布。
                        if ([item[@"prerelease"] respondsToSelector:@selector(boolValue)] && [item[@"prerelease"] boolValue]) {
                            continue;
                        }
                        found = [self infoFromReleaseJSON:item assetName:nil preferredAssetName:nil installedVersion:self.installedVersion];
                        if (found) {
                            break;
                        }
                    }
                    if (!found) {
                        finish(nil, LCUpdateError([self messageForStatus:listStatus ?: status]));
                        return;
                    }
                    finish(found, nil);
                }];
                return;
            }
            if (status == 403 || status == 429) {
                [self fetchWebFallbackForRepo:repo installedVersion:self.installedVersion
                                   completion:^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
                    finish(info, info ? nil : (err ?: LCUpdateError([self messageForStatus:status])));
                }];
                return;
            }
            if (status >= 400 || !LCSafeDictionary(json)) {
                finish(nil, LCUpdateError([self messageForStatus:status]));
                return;
            }
            LCUpdaterSelfUpdateInfo *info = [self infoFromReleaseJSON:json assetName:nil preferredAssetName:nil installedVersion:self.installedVersion];
            if (!info) {
                finish(nil, LCUpdateError(LCLocalized(@"最新 Release 中没有 LC-SanHeYi 插件。请确认 GitHub Actions 已把产物挂到 Release 上。")));
                return;
            }
            finish(info, nil);
        }];
    });
}

- (void)fetchJSON:(NSURL *)url completion:(void (^)(id json, NSInteger status, NSError *error))completion {
    NSURLRequest *request = [self requestForURL:url accept:@"application/vnd.github+json"];
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        NSInteger status = http.statusCode;
        if (error) {
            completion(nil, status, error);
            return;
        }
        id json = nil;
        if (data.length) {
            json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        }
        completion(json, status, nil);
    }];
    [task resume];
}

- (void)downloadDataFromURL:(NSURL *)url
                     accept:(NSString *)accept
                 completion:(void (^)(NSData *, NSInteger, NSError *))completion {
    NSURLRequest *request = [self requestForURL:url accept:accept];
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        if (completion) {
            completion(data, http.statusCode, error);
        }
    }];
    [task resume];
}

- (LCUpdaterSelfUpdateInfo *)infoFromSelection:(LCUpdaterReleaseSelection *)selection
                              installedVersion:(NSString *)installedVersion {
    NSDictionary *release = selection.releaseJSON;
    NSDictionary *asset = selection.asset;
    NSString *tag = LCSafeString(release[@"tag_name"]);
    if (tag.length == 0) {
        return nil;
    }
    LCUpdaterSelfUpdateInfo *info = [[LCUpdaterSelfUpdateInfo alloc] init];
    info.version = LCStripTag(tag);
    info.notes = LCSafeString(release[@"body"]);
    info.browserDownloadURL = LCSafeURL(asset[@"browser_download_url"], nil);
    info.apiAssetURL = LCSafeURL(asset[@"url"], nil);
    info.size = LCSafeNumber(asset[@"size"]);
    NSString *digest = LCSafeString(asset[@"digest"]);
    if ([digest hasPrefix:@"sha256:"]) {
        info.assetSHA256 = [digest substringFromIndex:@"sha256:".length];
    }
    info.isNewer = installedVersion.length == 0
        ? YES
        : LCVersionIsOlder(installedVersion, nil, info.version, nil);
    return info;
}

- (void)fetchReleasesForRepo:(NSString *)repo
                    decision:(BOOL (^)(NSArray<NSDictionary *> *))decision
                  completion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
    NSMutableArray<NSDictionary *> *accumulated = [NSMutableArray array];
    [self fetchReleasePageForRepo:repo
                             page:1
                      accumulated:accumulated
                         decision:decision
                       completion:completion];
}

- (void)fetchReleasePageForRepo:(NSString *)repo
                           page:(NSUInteger)page
                    accumulated:(NSMutableArray<NSDictionary *> *)accumulated
                       decision:(BOOL (^)(NSArray<NSDictionary *> *))decision
                     completion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
    if (page > LCUpdaterReleaseMaxPages) {
        completion([accumulated copy], nil);
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self loadReleasePageForRepo:repo page:page completion:^(NSArray<NSDictionary *> *items, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            completion(nil, LCUpdateError(LCLocalized(@"更新失败")));
            return;
        }
        if (error) {
            completion(nil, error);
            return;
        }
        [accumulated addObjectsFromArray:items ?: @[]];
        NSArray<NSDictionary *> *snapshot = [accumulated copy];
        BOOL finished = snapshot.count < LCUpdaterReleasePageSize ||
                        page >= LCUpdaterReleaseMaxPages ||
                        (decision && decision(snapshot));
        if (finished) {
            completion(snapshot, nil);
            return;
        }
        [strongSelf fetchReleasePageForRepo:repo
                                       page:page + 1
                                accumulated:accumulated
                                   decision:decision
                                 completion:completion];
    }];
}

- (NSString *)releasePageCacheKeyForRepo:(NSString *)repo page:(NSUInteger)page {
    return [NSString stringWithFormat:@"%@|%lu",
            repo.lowercaseString, (unsigned long)page];
}

- (void)pruneReleasePageCacheLocked {
    if (_releasePageCache.count <= LCUpdaterReleasePageCacheLimit) {
        return;
    }
    NSDate *now = [NSDate date];
    NSMutableArray<NSString *> *remove = [NSMutableArray array];
    for (NSString *key in _releasePageCache) {
        NSDate *stored = _releasePageCache[key][@"date"];
        if (![stored isKindOfClass:[NSDate class]] ||
            [now timeIntervalSinceDate:stored] > LCUpdaterReleasePageCacheTTL) {
            [remove addObject:key];
        }
    }
    [_releasePageCache removeObjectsForKeys:remove];
    if (_releasePageCache.count <= LCUpdaterReleasePageCacheLimit) {
        return;
    }
    for (NSString *key in _releasePageCache.allKeys) {
        [_releasePageCache removeObjectForKey:key];
        if (_releasePageCache.count <= LCUpdaterReleasePageCacheLimit) {
            break;
        }
    }
}

- (void)loadReleasePageForRepo:(NSString *)repo
                          page:(NSUInteger)page
                    completion:(LCUpdaterReleasePageCompletion)completion {
    NSString *key = [self releasePageCacheKeyForRepo:repo page:page];
    NSArray<NSDictionary *> *cached = nil;
    BOOL isLeader = NO;
    @synchronized (self) {
        NSDictionary *entry = _releasePageCache[key];
        NSDate *stored = entry[@"date"];
        NSArray<NSDictionary *> *items = entry[@"items"];
        if ([stored isKindOfClass:[NSDate class]] &&
            [items isKindOfClass:[NSArray class]] &&
            [[NSDate date] timeIntervalSinceDate:stored] <= LCUpdaterReleasePageCacheTTL) {
            cached = items;
        } else if (entry) {
            [_releasePageCache removeObjectForKey:key];
        }
        if (!cached) {
            NSMutableArray<LCUpdaterReleasePageCompletion> *waiters = _releasePageWaiters[key];
            if (!waiters) {
                waiters = [NSMutableArray array];
                _releasePageWaiters[key] = waiters;
                isLeader = YES;
            }
            if (completion) {
                [waiters addObject:[completion copy]];
            }
        }
    }
    if (cached) {
        if (completion) {
            completion(cached, nil);
        }
        return;
    }
    if (!isLeader) {
        return;
    }

    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
        @"https://api.github.com/repos/%@/releases?per_page=%lu&page=%lu",
        repo, (unsigned long)LCUpdaterReleasePageSize, (unsigned long)page]];
    __weak typeof(self) weakSelf = self;
    [self fetchJSON:url completion:^(id json, NSInteger status, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        NSMutableArray<NSDictionary *> *items = nil;
        NSError *pageError = nil;
        if (error && !json) {
            pageError = error;
        } else if (status >= 400 || ![json isKindOfClass:[NSArray class]]) {
            pageError = LCUpdateError([strongSelf messageForStatus:status]);
        } else {
            items = [NSMutableArray array];
            for (id item in (NSArray *)json) {
                if ([item isKindOfClass:[NSDictionary class]]) {
                    [items addObject:(NSDictionary *)item];
                }
            }
        }
        NSArray<LCUpdaterReleasePageCompletion> *waiters = nil;
        @synchronized (strongSelf) {
            waiters = [strongSelf->_releasePageWaiters[key] copy];
            [strongSelf->_releasePageWaiters removeObjectForKey:key];
            if (items) {
                strongSelf->_releasePageCache[key] = @{
                    @"date": [NSDate date],
                    @"items": [items copy],
                };
                [strongSelf pruneReleasePageCacheLocked];
            }
        }
        NSArray<NSDictionary *> *result = items ? [items copy] : nil;
        for (LCUpdaterReleasePageCompletion waiter in waiters) {
            waiter(result, pageError);
        }
    }];
}

- (void)fetchLatestReleaseForRepo:(NSString *)repo
                        assetName:(NSString *)assetName
               preferredAssetName:(NSString *)preferredAssetName
                 installedVersion:(NSString *)installedVersion
                       completion:(void (^)(LCUpdaterSelfUpdateInfo *, NSError *))completion {
    NSString *normalized = LCNormalizeRepo(repo);
    void (^finishOnMain)(LCUpdaterSelfUpdateInfo *, NSError *) = ^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(info, err);
            }
        });
    };
    __weak typeof(self) weakSelf = self;
    BOOL (^stopWhenStableMatch)(NSArray<NSDictionary *> *) = ^BOOL(NSArray<NSDictionary *> *releases) {
        // Do not let the single-asset fallback stop pagination: a page may
        // contain only one distinct .dylib while the tweak's preferred name
        // appears in an older Release on a later page.
        LCUpdaterReleaseSelection *selection = LCUpdaterSelectReleaseForDylib(
            releases, assetName, preferredAssetName, NO);
        return selection != nil && !selection.isPrerelease;
    };
    [self fetchReleasesForRepo:normalized decision:stopWhenStableMatch completion:^(NSArray<NSDictionary *> *releases, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            finishOnMain(nil, LCUpdateError(LCLocalized(@"更新失败")));
            return;
        }
        BOOL isSelfRepo = [normalized caseInsensitiveCompare:LCUpdaterSelfUpdateDefaultRepo] == NSOrderedSame;
        if (error) {
            if (isSelfRepo) {
                // API rate limit etc.: web fallback (Latest only, no test).
                [strongSelf fetchWebFallbackForRepo:normalized installedVersion:installedVersion
                                         completion:^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
                    finishOnMain(info, info ? nil : error);
                }];
            } else {
                finishOnMain(nil, error);
            }
            return;
        }
        if (isSelfRepo) {
            // Own plugin: ignore the installed file name (LC-SanHeYi.dylib
            // would match the test pre-release, LC-SanHeYi_v1.2.dylib no
            // longer exists), exclude pre-releases/test, take the newest
            // stable Release's LC-SanHeYi*.dylib asset.
            for (NSDictionary *release in releases ?: @[]) {
                if (![release isKindOfClass:[NSDictionary class]]) continue;
                if ([release[@"draft"] respondsToSelector:@selector(boolValue)] && [release[@"draft"] boolValue]) continue;
                if ([release[@"prerelease"] respondsToSelector:@selector(boolValue)] && [release[@"prerelease"] boolValue]) continue;
                NSString *tag = LCSafeString(release[@"tag_name"]);
                if (!tag.length || [tag isEqualToString:@"test"]) continue;
                NSString *preferred = [NSString stringWithFormat:@"LC-SanHeYi_v%@.dylib", LCStripTag(tag)];
                NSString *assetName = nil;
                for (NSDictionary *asset in LCUpdaterDylibAssetsInReleaseJSON(release)) {
                    NSString *name = LCSafeString(asset[@"name"]);
                    if ([name isEqualToString:preferred]) { assetName = name; break; }
                    if (!assetName && [name hasPrefix:@"LC-SanHeYi"]) assetName = name;
                }
                if (!assetName) continue;
                LCUpdaterSelfUpdateInfo *info = [strongSelf infoFromReleaseJSON:release
                                                                      assetName:assetName
                                                             preferredAssetName:nil
                                                               installedVersion:installedVersion];
                if (info) { finishOnMain(info, nil); return; }
            }
            [strongSelf fetchWebFallbackForRepo:normalized installedVersion:installedVersion
                                     completion:^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
                finishOnMain(info, info ? nil : LCUpdateError(LCLocalized(@"没有找到可用的 .dylib Release。")));
            }];
            return;
        }
        LCUpdaterReleaseSelection *selection = LCUpdaterSelectReleaseForDylib(
            releases ?: @[], assetName, preferredAssetName, YES);
        if (!selection) {
            NSArray<NSString *> *names = LCUpdaterDylibAssetNamesInReleases(releases ?: @[]);
            NSString *message = nil;
            if (names.count == 0) {
                message = LCLocalized(@"Release 历史中没有 .dylib 产物。");
            } else if (assetName.length) {
                message = LCLocalizedFormat(
                    @"最近 %lu 个 Release 中没有找到资源名 %@。请检查资源名或仓库。",
                    (unsigned long)(LCUpdaterReleasePageSize * LCUpdaterReleaseMaxPages),
                    assetName);
            } else if (preferredAssetName.length) {
                message = LCLocalizedFormat(
                    @"Release 历史里有多个 .dylib，且没有找到与“%@”同名的资源；请在更新源中指定资源名。",
                    preferredAssetName);
            } else {
                message = LCLocalized(@"Release 历史里有多个 .dylib，请在更新源中指定资源名。");
            }
            finishOnMain(nil, LCUpdateError(message));
            return;
        }
        LCUpdaterSelfUpdateInfo *info = [strongSelf infoFromSelection:selection
                                                    installedVersion:installedVersion];
        if (!info) {
            finishOnMain(nil, LCUpdateError(LCLocalized(@"没有找到可用的 .dylib Release。")));
            return;
        }
        finishOnMain(info, nil);
    }];
}

- (void)fetchDylibAssetNamesForRepo:(NSString *)repo
                         completion:(void (^)(NSArray<NSString *> *, NSError *))completion {
    NSString *normalized = LCNormalizeRepo(repo);
    void (^finishOnMain)(NSArray<NSString *> *, NSError *) = ^(NSArray<NSString *> *names, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(names, err);
            }
        });
    };
    [self fetchReleasesForRepo:normalized decision:nil completion:^(NSArray<NSDictionary *> *releases, NSError *error) {
        if (error) {
            finishOnMain(nil, error);
            return;
        }
        finishOnMain(LCUpdaterDylibAssetNamesInReleases(releases ?: @[]), nil);
    }];
}

- (void)installLatestWithProgress:(void (^)(int64_t, int64_t))progress
                       completion:(void (^)(BOOL, NSString *, BOOL))completion {
    LCUpdaterSelfUpdateInfo *info = self.latestInfo;
    if (!info.isNewer || (!info.apiAssetURL && !info.browserDownloadURL)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, LCLocalized(@"没有可安装的新版本。请先检查更新。"), NO);
        });
        return;
    }
    [self installReleaseInfo:info restoring:NO progress:progress completion:completion];
}

- (void)restorePreviousVersion:(LCUpdaterSelfUpdateInfo *)info
                      progress:(void (^)(int64_t, int64_t))progress
                    completion:(void (^)(BOOL, NSString *, BOOL))completion {
    if (!info || (!info.apiAssetURL && !info.browserDownloadURL) ||
        !LCVersionIsOlder(info.version, nil, self.installedVersion, nil)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(NO, LCLocalized(@"没有可恢复的上一版本。"), NO);
        });
        return;
    }
    [self installReleaseInfo:info restoring:YES progress:progress completion:completion];
}

- (void)fetchPreviousReleaseCompletion:(void (^)(LCUpdaterSelfUpdateInfo *, NSError *))completion {
    void (^finishOnMain)(LCUpdaterSelfUpdateInfo *, NSError *) = ^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(info, err);
        });
    };
    if (self.previousInfo) {
        finishOnMain(self.previousInfo, nil);
        return;
    }
    NSString *installed = self.installedVersion;
    __weak typeof(self) weakSelf = self;
    // Stop paging once a stable older Release is in hand; the first page
    // (100 Releases) covers it in practice.
    BOOL (^hasPrevious)(NSArray<NSDictionary *> *) = ^BOOL(NSArray<NSDictionary *> *releases) {
        for (NSDictionary *release in releases ?: @[]) {
            if (![release isKindOfClass:[NSDictionary class]]) continue;
            if ([release[@"draft"] respondsToSelector:@selector(boolValue)] && [release[@"draft"] boolValue]) continue;
            if ([release[@"prerelease"] respondsToSelector:@selector(boolValue)] && [release[@"prerelease"] boolValue]) continue;
            NSString *tag = LCSafeString(release[@"tag_name"]);
            if (!tag.length || [tag isEqualToString:@"test"]) continue;
            if (LCVersionIsOlder(LCStripTag(tag), nil, installed, nil)) return YES;
        }
        return NO;
    };
    [self fetchReleasesForRepo:LCUpdaterSelfUpdateDefaultRepo decision:hasPrevious
                    completion:^(NSArray<NSDictionary *> *releases, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            finishOnMain(nil, LCUpdateError(LCLocalized(@"更新失败")));
            return;
        }
        if (error) {
            // API rate limit (403/429) used to dead-end restore here;
            // fall back to the github.com web channel (no API quota).
            [strongSelf fetchPreviousWebFallbackForRepo:LCUpdaterSelfUpdateDefaultRepo
                                       installedVersion:installed
                                             completion:^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
                finishOnMain(info, info ? nil : error);
            }];
            return;
        }
        // Highest stable version below the installed one (not merely the
        // first older entry: Release order is by creation date).
        LCUpdaterSelfUpdateInfo *best = nil;
        for (NSDictionary *release in releases ?: @[]) {
            if (![release isKindOfClass:[NSDictionary class]]) continue;
            if ([release[@"draft"] respondsToSelector:@selector(boolValue)] && [release[@"draft"] boolValue]) continue;
            if ([release[@"prerelease"] respondsToSelector:@selector(boolValue)] && [release[@"prerelease"] boolValue]) continue;
            NSString *tag = LCSafeString(release[@"tag_name"]);
            if (!tag.length || [tag isEqualToString:@"test"]) continue;
            NSString *version = LCStripTag(tag);
            if (!LCVersionIsOlder(version, nil, installed, nil)) continue;
            if (best && !LCVersionIsOlder(best.version, nil, version, nil)) continue;
            NSString *preferred = [NSString stringWithFormat:@"LC-SanHeYi_v%@.dylib", version];
            NSString *assetName = nil;
            for (NSDictionary *asset in LCUpdaterDylibAssetsInReleaseJSON(release)) {
                NSString *name = LCSafeString(asset[@"name"]);
                if ([name isEqualToString:preferred]) { assetName = name; break; }
                if (!assetName && [name hasPrefix:@"LC-SanHeYi"]) assetName = name;
            }
            if (!assetName) continue;
            LCUpdaterSelfUpdateInfo *info = [strongSelf infoFromReleaseJSON:release
                                                                  assetName:assetName
                                                         preferredAssetName:nil
                                                           installedVersion:installed];
            if (info) best = info;
        }
        if (!best) {
            [strongSelf fetchPreviousWebFallbackForRepo:LCUpdaterSelfUpdateDefaultRepo
                                       installedVersion:installed
                                             completion:^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
                finishOnMain(info, info ? nil : LCUpdateError(LCLocalized(@"没有可恢复的上一版本。")));
            }];
            return;
        }
        best.isNewer = NO;
        strongSelf->_previousInfo = best;
        finishOnMain(best, nil);
    }];
}

- (void)installReleaseInfo:(LCUpdaterSelfUpdateInfo *)info
                 restoring:(BOOL)restoring
                  progress:(void (^)(int64_t, int64_t))progress
                completion:(void (^)(BOOL, NSString *, BOOL))completion {
#if LCUPDATER_SELF_UPDATE_DISABLED
    if (completion) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(NO, LCLocalized(@"更新已统一由 LC三合一 的更新通道负责。"), NO);
        });
    }
    return;
#endif
    __block BOOL installBegan = NO;
    __weak typeof(self) weakSelfForDone = self;
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        if (installBegan) {
            installBegan = NO;
            [weakSelfForDone endInstall];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message, restart);
            }
        });
    };
    if (!LCUpdaterIsHostUI()) {
        done(NO, LCLocalized(@"请在 LiveContainer 主界面中更新插件。"), NO);
        return;
    }
    if (!info || (!info.apiAssetURL && !info.browserDownloadURL)) {
        done(NO, LCLocalized(@"没有可安装的版本。请先检查更新。"), NO);
        return;
    }
    if (![self tryBeginInstall]) {
        done(NO, LCLocalized(@"已有更新正在进行，请稍候。"), NO);
        return;
    }
    installBegan = YES;
    NSString *destination = [self installedDylibPath];
    if (destination.length == 0) {
        done(NO, LCLocalized(@"未在 Documents/Tweaks 中找到 LC-SanHeYi 插件。请先通过 Tweaks 页面导入一次。"), NO);
        return;
    }
    // v1 flow: no signing pre-check gate here. replaceAndSign tries
    // automatic signing when ready and otherwise falls back to
    // replace + manual-sign prompt instead of refusing the update.
    Class utils = NSClassFromString(@"LCUtils");
    SEL signSel = LCUpdaterResolveSignSelector(utils); // 新旧签名接口兼容，自动签名优先

    // Direct browser download first: the api.github.com asset URL
    // consumes the anonymous API quota and 403s once rate-limited,
    // which broke restore even after the version was already known.
    NSURL *assetURL = info.browserDownloadURL ?: info.apiAssetURL;
    NSString *accept = [assetURL.host.lowercaseString isEqualToString:@"api.github.com"]
        ? @"application/octet-stream" : @"*/*";
    // GitHub 加速候选（代理在前、直连最后），失败逐个换线重试。
    NSMutableArray<NSURL *> *candidates = [NSMutableArray array];
    for (NSString *cand in LCSHGitHubProxyCandidateURLs(assetURL.absoluteString)) {
        NSURL *u = [NSURL URLWithString:cand];
        if (u) [candidates addObject:u];
    }
    if (!candidates.count) [candidates addObject:assetURL];
    [self _downloadReleaseInfo:info restoring:restoring destination:destination
                        signer:utils signSelector:signSel accept:accept
                    candidates:candidates index:0 progress:progress done:done];
}

- (void)_downloadReleaseInfo:(LCUpdaterSelfUpdateInfo *)info
                   restoring:(BOOL)restoring
                 destination:(NSString *)destination
                      signer:(Class)utils
                signSelector:(SEL)signSel
                      accept:(NSString *)accept
                  candidates:(NSArray<NSURL *> *)candidates
                       index:(NSUInteger)index
                    progress:(void (^)(int64_t, int64_t))progress
                        done:(void (^)(BOOL, NSString *, BOOL))done {
    NSURLRequest *request = [self requestForURL:candidates[index] accept:accept];
    // 1.5.7: download task (not a data task) so the UI gets real progress.
    // Same ephemeral config as _session, same redirector, so the
    // anonymous-access rule is identical. The session is kept in _installSession until the
    // download finishes, then invalidated (which breaks the
    // session -> delegate -> completion-block -> session retain cycle).
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 30;
    // 资源总超时：默认 7 天，下载停滞会让「正在校验并签名…」无限转圈。
    config.timeoutIntervalForResource = 180;
    config.HTTPAdditionalHeaders = @{@"User-Agent": [NSString stringWithFormat:@"LCAppUpdater/%@ (LiveContainer; iOS)", LCUpdaterVersion]};
    LCUpdaterInstallDownloadDelegate *delegate = [[LCUpdaterInstallDownloadDelegate alloc] init];
    delegate.redirector = _redirector;
    delegate.progress = progress;
    NSURLSession *downloadSession = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];
    _installSession = downloadSession;
    __weak typeof(self) weakSelf = self;
    delegate.completion = ^(NSData *data, NSHTTPURLResponse *http, NSError *error) {
        [downloadSession finishTasksAndInvalidate];
        LCUpdaterSelfUpdate *strongSelf = weakSelf;
        if (!strongSelf) {
            done(NO, LCLocalized(@"更新失败"), NO);
            return;
        }
        strongSelf->_installSession = nil;
        if (error || http.statusCode >= 400 || data.length == 0) {
            if (index + 1 < candidates.count) {
                [strongSelf _downloadReleaseInfo:info restoring:restoring destination:destination
                                          signer:utils signSelector:signSel accept:accept
                                      candidates:candidates index:index + 1 progress:progress done:done];
                return;
            }
            NSString *message = error.localizedDescription
                ?: (http.statusCode >= 400
                        ? [strongSelf messageForStatus:http.statusCode]
                        : LCLocalized(@"下载内容为空，已取消替换。"));
            done(NO, message, NO);
            return;
        }
        if (!LCUpdaterDataIsMachODylib(data)) {
            done(NO, LCLocalized(@"下载内容不是有效的 arm64 Mach-O 插件（可能是登录页或错误 JSON）。为避免损坏 LiveContainer，已取消替换。"), NO);
            return;
        }
        if (info.size && info.size.longLongValue > 0 && (int64_t)data.length != info.size.longLongValue) {
            done(NO, LCLocalized(@"下载大小与 GitHub Release 声明的不一致，已取消替换。"), NO);
            return;
        }
        NSString *payloadSHA = LCSHA256HexOfData(data);
        if (info.assetSHA256.length &&
            [payloadSHA caseInsensitiveCompare:info.assetSHA256] != NSOrderedSame) {
            done(NO, LCLocalized(@"下载内容与 GitHub Release 声明的 SHA-256 不一致，已取消替换。"), NO);
            return;
        }
        if (progress) {
            int64_t size = (int64_t)data.length;
            dispatch_async(dispatch_get_main_queue(), ^{
                progress(size, size);
            });
        }
        NSString *installedVersion = info.version;
        NSString *successMessage = restoring
            ? LCLocalizedFormat(@"已恢复到 %@ 并完成签名。请重启 LiveContainer 后生效。", installedVersion.length ? installedVersion : LCLocalized(@"上一版本"))
            : LCLocalizedFormat(@"已更新到 %@ 并完成签名。请重启 LiveContainer 后生效。", installedVersion.length ? installedVersion : LCLocalized(@"新版本"));
        [strongSelf replaceAndSign:data destination:destination signer:utils signSelector:signSel successMessage:successMessage needsRestart:YES completion:^(BOOL ok, NSString *message, BOOL restart) {
            if (ok) {
                // 1.5.10: tell the Tweaks tab the plugin is now the new
                // version. The self-update replaces the dylib directly,
                // bypassing the Tweaks tab's installs, so without this the
                // tweak registry keeps the old installedVersion and the
                // Tweaks tab keeps showing the old version and prompting
                // an update for a plugin that was just updated. The SHA is
                // the downloaded payload's, not the re-signed on-disk
                // file's (see recordInstalledSource).
                [[LCUpdaterTweakManager sharedManager] recordPluginSelfUpdateToVersion:installedVersion
                                                                                 sha256:payloadSHA
                                                                            destination:destination];
                if (restoring) {
                    // Do not let automatic detection immediately offer
                    // the version just rolled back from.
                    [[NSUserDefaults standardUserDefaults] setObject:LCUpdaterVersion
                                                              forKey:@"LC-SanHeYi.skippedUpdateVersion"];
                }
            }
            done(ok, message, restart);
        }];
    };
    NSURLSessionDownloadTask *task = [downloadSession downloadTaskWithRequest:request];
    [task resume];
}

- (void)installDylibData:(NSData *)data
           toDestination:(NSString *)destination
            versionLabel:(NSString *)version
            needsRestart:(BOOL)needsRestart
              completion:(void (^)(BOOL, NSString *, BOOL))completion {
    __block BOOL installBegan = NO;
    __weak typeof(self) weakSelfForDone = self;
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        if (installBegan) {
            installBegan = NO;
            [weakSelfForDone endInstall];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message, restart);
            }
        });
    };
    if (!LCUpdaterIsHostUI()) {
        done(NO, LCLocalized(@"请在 LiveContainer 主界面中更新插件。"), NO);
        return;
    }
    if (![self tryBeginInstall]) {
        done(NO, LCLocalized(@"已有更新正在进行，请稍候。"), NO);
        return;
    }
    installBegan = YES;
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        done(NO, LCLocalized(@"下载内容不是有效的 arm64 Mach-O 插件（可能是登录页或错误 JSON）。为避免损坏 LiveContainer，已取消替换。"), NO);
        return;
    }
    if (!destination.length || ![[NSFileManager defaultManager] fileExistsAtPath:destination]) {
        done(NO, LCLocalized(@"找不到要替换的插件文件。"), NO);
        return;
    }
    // v1 flow: no signing pre-check gate here. replaceAndSign tries
    // automatic signing when ready and otherwise falls back to
    // replace + manual-sign prompt instead of refusing the update.
    Class utils = NSClassFromString(@"LCUtils");
    SEL signSel = LCUpdaterResolveSignSelector(utils); // 新旧签名接口兼容，自动签名优先
    NSString *label = version.length ? version : LCLocalized(@"新版本");
    NSString *successMessage = needsRestart
        ? LCLocalizedFormat(@"已更新到 %@ 并完成签名。请重启 LiveContainer 后生效。", label)
        : LCLocalizedFormat(@"已更新到 %@ 并完成签名。下次启动对应 App 时生效。", label);
    [self replaceAndSign:data destination:destination signer:utils signSelector:signSel successMessage:successMessage needsRestart:needsRestart completion:done];
}

- (void)replaceAndSign:(NSData *)binary
           destination:(NSString *)destination
                signer:(Class)utils
          signSelector:(SEL)signSel
        successMessage:(NSString *)successMessage
          needsRestart:(BOOL)needsRestart
            completion:(void (^)(BOOL, NSString *, BOOL))completion {
    // Aligned with the v1 (LCSwitcher) installer:
    // 1. Stage the new dylib in a hidden folder next to the installed
    //    one and sign the staged copy first; only a signed+verified
    //    copy is renamed over the installed plugin.
    // 2. If automatic signing is unavailable or fails, do NOT refuse
    //    the update: back the old plugin up to Documents, put the new
    //    dylib in Tweaks, and prompt for manual signing in LC's
    //    Tweaks page (the same end state as a manual import).
    NSFileManager *fm = [NSFileManager defaultManager];
    struct stat info;
    if (lstat(destination.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode)) {
        completion(NO, LCLocalized(@"原插件不是普通文件，未进行替换。"), NO);
        return;
    }
    // 暂存目录唯一化：即使并发防护被绕过/残留旧暂存，也不会互相覆盖。
    NSString *stagingDirectory = [[destination stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:
            [NSString stringWithFormat:@".lcsanheyi-update-%@",
                [[NSUUID UUID] UUIDString]]];
    if (![fm createDirectoryAtPath:stagingDirectory withIntermediateDirectories:YES attributes:nil error:nil]) {
        completion(NO, LCLocalized(@"无法创建临时更新目录。"), NO);
        return;
    }
    NSString *temporary = [stagingDirectory stringByAppendingPathComponent:@"LC-SanHeYi-update.dylib"];
    NSError *ioError = nil;
    if (![binary writeToFile:temporary options:NSDataWritingAtomic error:&ioError]) {
        [fm removeItemAtPath:stagingDirectory error:nil];
        completion(NO, ioError.localizedDescription ?: LCLocalized(@"无法写入临时文件。"), NO);
        return;
    }
    chmod(temporary.fileSystemRepresentation, MAX(info.st_mode & 0777, 0755));
    // Same rpath patch the import path applies, before signing.
    LCUpdaterTryPatchRPath(temporary);
    if (!LCUpdaterDataIsMachODylib([NSData dataWithContentsOfFile:temporary])) {
        [fm removeItemAtPath:stagingDirectory error:nil];
        completion(NO, LCLocalized(@"替换插件失败，旧插件未被覆盖。"), NO);
        return;
    }

    __block BOOL finished = NO;
    void (^finishInstall)(BOOL, NSString *) =
        ^(BOOL signedOK, NSString *manualReason) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (finished) return;
            finished = YES;
            NSString *backupPath = LCUpdaterBackupOldPlugin(destination);
            if (!backupPath.length) {
                // 备份失败不删/不替换旧版：旧插件原样保留，本次中止。
                [fm removeItemAtPath:stagingDirectory error:nil];
                completion(NO, LCLocalized(@"旧版本备份失败，已取消替换，旧插件未被修改。"), NO);
                return;
            }
            if (signedOK) {
                if (rename(temporary.fileSystemRepresentation, destination.fileSystemRepresentation) != 0) {
                    [fm removeItemAtPath:stagingDirectory error:nil];
                    completion(NO, LCLocalized(@"替换插件文件失败，旧版本未被修改。"), NO);
                    return;
                }
                [fm removeItemAtPath:stagingDirectory error:nil];
                completion(YES, successMessage, needsRestart);
                return;
            }
            // Manual-sign fallback (v1): write a pristine copy to a
            // FRESH staging file first, in case a failed (or timed
            // out but still running) ZSign attempt touches the file
            // it was handed — that path/inode must never become the
            // destination. The write is checked and re-validated:
            // an unchecked rewrite used to rename a possibly
            // half-signed/corrupt staged file over the old plugin
            // and still report success.
            NSString *pristine = [stagingDirectory
                stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"pristine-%@.dylib",
                        [[NSUUID UUID] UUIDString]]];
            BOOL pristineOK = [binary writeToFile:pristine
                                          options:NSDataWritingAtomic
                                            error:nil];
            if (pristineOK) {
                chmod(pristine.fileSystemRepresentation,
                      MAX(info.st_mode & 0777, 0755));
                LCUpdaterTryPatchRPath(pristine);
                pristineOK = LCUpdaterDataIsMachODylib(
                    [NSData dataWithContentsOfFile:pristine]);
            }
            NSError *replaceError = nil;
            // 手动回退不先删旧版：rename 原子覆盖（暂存与目标同目录），
            // 失败再原子写入；两条都失败才把备份自动恢复原位。
            BOOL replaced = pristineOK &&
                rename(pristine.fileSystemRepresentation,
                       destination.fileSystemRepresentation) == 0;
            if (!replaced) {
                replaced = [binary writeToFile:destination options:NSDataWritingAtomic error:&replaceError];
                if (replaced) {
                    chmod(destination.fileSystemRepresentation, MAX(info.st_mode & 0777, 0755));
                    LCUpdaterTryPatchRPath(destination);
                }
            }
            [fm removeItemAtPath:stagingDirectory error:nil];
            if (!replaced) {
                // 失败自动恢复旧版：备份先拷到唯一暂存再原子 rename 回原位，
                // 恢复过程本身也不先删目标。
                NSData *backupData = [NSData dataWithContentsOfFile:backupPath];
                BOOL restored = backupData.length &&
                    [backupData writeToFile:destination options:NSDataWritingAtomic error:nil];
                if (restored) {
                    chmod(destination.fileSystemRepresentation, MAX(info.st_mode & 0777, 0755));
                }
                NSString *documents = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
                NSString *saved = documents.length
                    ? [documents stringByAppendingPathComponent:@"LC-SanHeYi/update/LC-SanHeYi-update.dylib"] : nil;
                if (saved) [fm createDirectoryAtPath:saved.stringByDeletingLastPathComponent
                                 withIntermediateDirectories:YES attributes:nil error:nil];
                if (saved && ![binary writeToFile:saved options:NSDataWritingAtomic error:nil]) saved = nil;
                completion(NO, LCLocalizedFormat(
                    @"替换旧插件失败：%@\n\n%@新版本已保存到：\n%@\n\n请到 LiveContainer → Tweaks 页面左滑删除旧的 LC-SanHeYi 插件，再导入上面的文件并签名，然后完全退出重开 LC。",
                    replaceError.localizedDescription ?: LCLocalized(@"未知错误"),
                    restored ? LCLocalized(@"旧版本已自动恢复原位。\n\n") : @"",
                    saved ?: LCLocalized(@"（保存失败，请直接到 Releases 下载）")), NO);
                return;
            }
            NSString *backupText = backupPath.length
                ? LCLocalizedFormat(@"旧版本已备份到：\n%@\n\n", backupPath) : @"";
            completion(YES, LCLocalizedFormat(
                @"%@\n\n请打开 LiveContainer → Tweaks：\n1. 点击右上角签名按钮\n2. 选中 %@ 完成签名\n3. 完全退出并重新打开 LC\n\n签名完成前，新版本不会被加载。\n\n%@",
                manualReason.length
                    ? manualReason
                    : LCLocalized(@"新版本已替换到 Tweaks，但当前环境没有自动签名。"),
                destination.lastPathComponent, backupText), NO);
        });
    };

    if (!LCUpdaterSignerReady(utils, signSel)) {
        finishInstall(NO, nil);
        return;
    }
    __block BOOL signCallbackDelivered = NO;
    void (^signCompletion)(BOOL, BOOL) = ^(BOOL success, BOOL timedOut) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (signCallbackDelivered) return;
            signCallbackDelivered = YES;
            // Trust the host signer result; no extra signature
            // verification gate (it sent successful auto-signs to manual).
            BOOL verified = success && LCUpdaterDataIsMachODylib([NSData dataWithContentsOfFile:temporary]);
            // Say which fallback happened: "没有自动签名" for a
            // timeout/failure sent users hunting for a setting
            // that was never the problem.
            NSString *reason = verified ? nil
                : timedOut
                    ? LCLocalized(@"新版本已替换到 Tweaks，但自动签名超时（已等约 90 秒）。")
                    : LCLocalized(@"新版本已替换到 Tweaks，但自动签名失败。");
            finishInstall(verified, reason);
        });
    };
    // 签名超时兜底：宿主签名回调不回（证书/网络卡住）时旧逻辑无限
    // 转圈且无取消按钮。90 秒未回走手动签名回退（备份+替换+提示），
    // 迟到回调被 signCallbackDelivered 忽略，不会二次替换；回退用
    // 全新暂存文件，迟到的签名即使还在写旧暂存文件也碰不到目标。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(90 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!signCallbackDelivered) signCompletion(NO, YES);
    });
    @try {
        ((LCSignFilesImp)objc_msgSend)(utils, signSel, @[[NSURL fileURLWithPath:temporary]],
            ^(BOOL success, NSError *error) { signCompletion(success, NO); });
    } @catch (NSException *exception) {
        signCompletion(NO, NO);
    }
}

- (BOOL)restartLiveContainer:(NSError **)error {
    if (!LCUpdaterIsHostUI()) {
        if (error) {
            *error = LCUpdateError(LCLocalized(@"仅能在 LiveContainer 主界面重启。"));
        }
        return NO;
    }
    Class shared = NSClassFromString(@"LCSharedUtils");
    SEL launcher = NSSelectorFromString(@"launchToGuestAppWithClassicMode:");
    if (!shared || ![shared respondsToSelector:launcher]) {
        if (error) {
            *error = LCUpdateError(LCLocalized(@"当前 LiveContainer 不提供自动重启接口，请手动从多任务中划掉后再打开。"));
        }
        return NO;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:@"ui" forKey:@"selected"];
    [defaults removeObjectForKey:@"selectedContainer"];
    [defaults removeObjectForKey:@"launchAppUrlScheme"];
    [defaults setBool:NO forKey:@"LCOpenSideStore"];
    [defaults synchronize];
    BOOL accepted = NO;
    @try {
        accepted = ((LCLaunchClassicImp)objc_msgSend)(shared, launcher, NO);
    } @catch (NSException *exception) {
        accepted = NO;
    }
    if (!accepted && error) {
        *error = LCUpdateError(LCLocalized(@"未能发起自动重启，请手动关闭并重新打开 LiveContainer。"));
    }
    return accepted;
}

@end
