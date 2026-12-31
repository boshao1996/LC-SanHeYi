#import "LCOrbitGitHubProxy.h"
#import "LCOrbitStorage.h"

#pragma mark - GitHub 加速（代理列表/测速/候选）

// 独立实现：远程镜像列表 + 内置兜底 + 测速排序 + 下载失败/
// 过慢逐个轮换、最后直连。只拼 github.com /
// raw.githubusercontent.com 地址，其他链接一律不套代理。
static NSString *const LCSHGHProxyRemoteListURL =
    @"https://git.hiwiki.org/data/mirror-speeds.json";
static NSString *const LCSHGHProxyProbeOriginalURL =
    @"https://github.com/boshao1996/LC-SanHeYi/releases/download/"
    @"v3.6/LC-SanHeYi_v3.6.dylib";

static id LCSHGHProxyStored(NSString *suffix) {
    NSString *key = [@"LCSanHeYi.githubProxy." stringByAppendingString:suffix];
    id value = [[LCOrbitStorage preferences] objectForKey:key];
    if (value != nil) return value;
    return [[NSUserDefaults standardUserDefaults] objectForKey:key];
}
static void LCSHGHProxyStore(NSString *suffix, id value) {
    NSString *key = [@"LCSanHeYi.githubProxy." stringByAppendingString:suffix];
    @try {
        if (value == nil) [[LCOrbitStorage preferences] removeObjectForKey:key];
        else [[LCOrbitStorage preferences] setObject:value forKey:key];
        [[LCOrbitStorage preferences] synchronize];
        if (value == nil) [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
        else [[NSUserDefaults standardUserDefaults] setObject:value forKey:key];
    } @catch (NSException *exception) {}
}

BOOL LCSHGitHubProxyEnabled(void) {
    id value = LCSHGHProxyStored(@"enabled");
    return [value isKindOfClass:[NSNumber class]]
        ? [value boolValue] : YES;
}
void LCSHGitHubProxySetEnabled(BOOL enabled) {
    LCSHGHProxyStore(@"enabled", @(enabled));
    if (enabled) LCSHGitHubProxyRefreshList(NO, nil);
}
BOOL LCSHGitHubProxyAutoRotate(void) {
    id value = LCSHGHProxyStored(@"autoRotate");
    return [value isKindOfClass:[NSNumber class]]
        ? [value boolValue] : YES;
}
void LCSHGitHubProxySetAutoRotate(BOOL autoRotate) {
    LCSHGHProxyStore(@"autoRotate", @(autoRotate));
}
void LCSHGitHubProxySelectBase(NSString *base) {
    if (base.length == 0) return;
    LCSHGHProxyStore(@"selectedBase", base);
    LCSHGHProxyStore(@"autoRotate", @NO);
}

/// 内置全量兜底（远程列表拉不到时也显几十条，不只几条）：
/// 2026-12-26 远程 ok 快照 33 条 + ghfast/mirror.ghproxy 两条，
/// 带公布速度/延迟与拼接规则；远程拉到后以远程为准合并去重。
static NSArray<NSDictionary *> *LCSHGHProxyBuiltinList(void) {
    NSMutableArray *list = [NSMutableArray array];
    for (NSDictionary *row in @[
        @{@"host": @"fastgit.cc", @"prefix": @"https://github.com", @"speed": @25.2, @"latency": @264},
        @{@"host": @"api.gitproxy.dev", @"prefix": @"github.com", @"speed": @22.69, @"latency": @444},
        @{@"host": @"down.mxw.xx.kg", @"prefix": @"github.com", @"speed": @21.97, @"latency": @89},
        @{@"host": @"getgit.love8yun.eu.org", @"prefix": @"github.com", @"speed": @21.91, @"latency": @95},
        @{@"host": @"xsadwsd.kdns.fr", @"prefix": @"https://github.com", @"speed": @21.52, @"latency": @96},
        @{@"host": @"777.z321.cc.cd", @"prefix": @"https://github.com", @"speed": @19.54, @"latency": @88},
        @{@"host": @"ghproxy.felicity.land", @"prefix": @"https://github.com", @"speed": @19.22, @"latency": @469},
        @{@"host": @"gh-proxy.com", @"prefix": @"https://github.com", @"speed": @17.92, @"latency": @212},
        @{@"host": @"tvv.tw", @"prefix": @"github.com", @"speed": @16.38, @"latency": @160},
        @{@"host": @"g.z321.cc.cd", @"prefix": @"https://github.com", @"speed": @12.56, @"latency": @195},
        @{@"host": @"gg.z321.cc.cd", @"prefix": @"https://github.com", @"speed": @11.54, @"latency": @117},
        @{@"host": @"cdn.gh-proxy.com", @"prefix": @"https://github.com", @"speed": @11.02, @"latency": @488},
        @{@"host": @"gh.07150721.xyz", @"prefix": @"https://github.com", @"speed": @10.86, @"latency": @374},
        @{@"host": @"gh.acmsz.top", @"prefix": @"https://github.com", @"speed": @10.85, @"latency": @219},
        @{@"host": @"gh.monlor.com", @"prefix": @"https://github.com", @"speed": @10.76, @"latency": @102},
        @{@"host": @"gh.idayer.com", @"prefix": @"https://github.com", @"speed": @10.49, @"latency": @216},
        @{@"host": @"cdn.akaere.online", @"prefix": @"https://github.com", @"speed": @10.39, @"latency": @177},
        @{@"host": @"gh.ddlc.top", @"prefix": @"https://github.com", @"speed": @10.1, @"latency": @184},
        @{@"host": @"github.tbap.top", @"prefix": @"https://github.com", @"speed": @6.8, @"latency": @455},
        @{@"host": @"gh.sixyin.com", @"prefix": @"https://github.com", @"speed": @3.59, @"latency": @743},
        @{@"host": @"git.yylx.win", @"prefix": @"https://github.com", @"speed": @3.4, @"latency": @318},
        @{@"host": @"ghfile.geekertao.top", @"prefix": @"https://github.com", @"speed": @2.44, @"latency": @393},
        @{@"host": @"gh.dpik.top", @"prefix": @"https://github.com", @"speed": @1.97, @"latency": @435},
        @{@"host": @"free.cn.eu.org", @"prefix": @"https://github.com", @"speed": @1.97, @"latency": @537},
        @{@"host": @"github.ednovas.xyz", @"prefix": @"https://github.com", @"speed": @1.11, @"latency": @1306},
        @{@"host": @"g.blfrp.cn", @"prefix": @"https://github.com", @"speed": @1.01, @"latency": @984},
        @{@"host": @"git.669966.xyz", @"prefix": @"https://github.com", @"speed": @0.66, @"latency": @1067},
        @{@"host": @"gitproxy.127731.xyz", @"prefix": @"https://github.com", @"speed": @0.51, @"latency": @1044},
        @{@"host": @"ghproxy.net", @"prefix": @"https://github.com", @"speed": @0.3, @"latency": @1569},
        @{@"host": @"gh.nxnow.top", @"prefix": @"github.com", @"speed": @0.09, @"latency": @545},
        @{@"host": @"ghproxy.monkeyray.net", @"prefix": @"https://github.com", @"speed": @0.08, @"latency": @5844},
        @{@"host": @"github.cnxiaobai.com", @"prefix": @"github.com", @"speed": @0.07, @"latency": @546},
        @{@"host": @"github.chenc.dev", @"prefix": @"https://github.com", @"speed": @0.05, @"latency": @2710},
        @{@"host": @"ghfast.top", @"prefix": @"github.com", @"speed": @0, @"latency": @0},
        @{@"host": @"mirror.ghproxy.com", @"prefix": @"https://github.com", @"speed": @0, @"latency": @0},
    ]) {
        NSString *host = row[@"host"];
        [list addObject:@{
            @"base": [NSString stringWithFormat:@"https://%@/", host],
            @"label": host,
            @"pathPrefix": row[@"prefix"],
            @"publishedSpeed": row[@"speed"],
            @"publishedLatency": row[@"latency"],
        }];
    }
    return list;
}

static NSArray<NSDictionary *> *LCSHGHProxyRawList(void) {
    // 远程缓存与内置全量合并去重（缓存优先）：远程拉不到/只拉到
    // 几条时列表仍是几十条，不再只剩内置 8 条。
    NSMutableArray *list = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    id cached = LCSHGHProxyStored(@"listCache");
    if ([cached isKindOfClass:[NSArray class]]) {
        for (id entry in (NSArray *)cached) {
            if ([entry isKindOfClass:[NSDictionary class]] &&
                [entry[@"base"] isKindOfClass:[NSString class]] &&
                ![seen containsObject:entry[@"base"]]) {
                [seen addObject:entry[@"base"]];
                [list addObject:entry];
            }
        }
    }
    for (NSDictionary *entry in LCSHGHProxyBuiltinList()) {
        if (![seen containsObject:entry[@"base"]]) {
            [seen addObject:entry[@"base"]];
            [list addObject:entry];
        }
    }
    return list;
}

NSArray<NSDictionary *> *LCSHGitHubProxyList(void) {
    NSDictionary *measured = nil;
    id stored = LCSHGHProxyStored(@"speedResults");
    if ([stored isKindOfClass:[NSDictionary class]]) measured = stored;
    NSMutableArray<NSDictionary *> *list = [NSMutableArray array];
    for (NSDictionary *entry in LCSHGHProxyRawList()) {
        NSMutableDictionary *item = [entry mutableCopy];
        NSDictionary *result = measured[entry[@"base"]];
        BOOL has = [result isKindOfClass:[NSDictionary class]];
        item[@"hasMeasured"] = @(has);
        item[@"measuredOK"] = @(has && [result[@"ok"] boolValue]);
        item[@"measuredSpeed"] =
            has ? @([result[@"speed"] doubleValue]) : @0;
        item[@"measuredLatency"] =
            has ? @([result[@"latency"] doubleValue]) : @0;
        [list addObject:item];
    }
    [list sortUsingComparator:^NSComparisonResult(
        NSDictionary *a, NSDictionary *b) {
        // 实测可达在前（速度快者在前），未测居中（公布速度），
        // 实测不可达沉底。
        NSInteger rankA = [a[@"measuredOK"] boolValue] ? 0
            : ([a[@"hasMeasured"] boolValue] ? 2 : 1);
        NSInteger rankB = [b[@"measuredOK"] boolValue] ? 0
            : ([b[@"hasMeasured"] boolValue] ? 2 : 1);
        if (rankA != rankB) return rankA < rankB
            ? NSOrderedAscending : NSOrderedDescending;
        double speedA = rankA == 0
            ? [a[@"measuredSpeed"] doubleValue]
            : [a[@"publishedSpeed"] doubleValue];
        double speedB = rankB == 0
            ? [b[@"measuredSpeed"] doubleValue]
            : [b[@"publishedSpeed"] doubleValue];
        if (speedA != speedB) return speedA > speedB
            ? NSOrderedAscending : NSOrderedDescending;
        double latA = rankA == 0
            ? [a[@"measuredLatency"] doubleValue]
            : [a[@"publishedLatency"] doubleValue];
        double latB = rankB == 0
            ? [b[@"measuredLatency"] doubleValue]
            : [b[@"publishedLatency"] doubleValue];
        if (latA <= 0) latA = 1e9;
        if (latB <= 0) latB = 1e9;
        return latA < latB ? NSOrderedAscending : NSOrderedDescending;
    }];
    return list;
}

NSString *LCSHGitHubProxyCurrentBase(void) {
    NSArray<NSDictionary *> *list = LCSHGitHubProxyList();
    if (list.count == 0) return nil;
    if (!LCSHGitHubProxyAutoRotate()) {
        NSString *selected = LCSHGHProxyStored(@"selectedBase");
        if ([selected isKindOfClass:[NSString class]]) {
            for (NSDictionary *entry in list) {
                if ([entry[@"base"] isEqualToString:selected]) {
                    return selected;
                }
            }
        }
    }
    return list.firstObject[@"base"];
}

static BOOL LCSHGHProxyRefreshing = NO;
static NSMutableArray *LCSHGHProxyRefreshWaiters = nil;
static NSTimeInterval LCSHGHProxyLastAttemptAt = 0;

void LCSHGitHubProxyRefreshList(BOOL force,
    void (^completion)(BOOL updated)) {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    BOOL hasCache = [LCSHGHProxyStored(@"listCache")
        isKindOfClass:[NSArray class]] &&
        [(NSArray *)LCSHGHProxyStored(@"listCache") count] > 0;
    NSTimeInterval fetchedAt =
        [LCSHGHProxyStored(@"listFetchedAt") doubleValue];
    // 只有真拉到过列表才吃 4 小时节流；从没拉到（只剩内置兜底）
    // 必重试，旧版失败先记的时间戳不再锁死列表。
    if (!force && hasCache && fetchedAt > 0 &&
        now - fetchedAt < 4 * 3600) {
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO);
            });
        }
        return;
    }
    // force 刷新最小间隔 60 秒（有缓存时），防进页反复全量拉取发热。
    if (force && hasCache && fetchedAt > 0 && now - fetchedAt < 60.0) {
        if (completion != nil) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
        return;
    }
    @synchronized ([LCOrbitStorage class]) {
        if (LCSHGHProxyRefreshing) {
            // 并发调用合并：等同一次拉取结果，不重复发请求。
            if (completion != nil) {
                if (LCSHGHProxyRefreshWaiters == nil) {
                    LCSHGHProxyRefreshWaiters = [NSMutableArray array];
                }
                [LCSHGHProxyRefreshWaiters addObject:[completion copy]];
            }
            return;
        }
        // 无缓存时非强制调用 20 秒内不重复撞墙（进页/测速走 force）。
        if (!force && !hasCache &&
            now - LCSHGHProxyLastAttemptAt < 20.0) {
            if (completion != nil) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(NO);
                });
            }
            return;
        }
        LCSHGHProxyRefreshing = YES;
        LCSHGHProxyLastAttemptAt = now;
        LCSHGHProxyRefreshWaiters = [NSMutableArray array];
        if (completion != nil) {
            [LCSHGHProxyRefreshWaiters addObject:[completion copy]];
        }
    }
    NSURL *url = [NSURL URLWithString:LCSHGHProxyRemoteListURL];
    NSMutableURLRequest *request =
        [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 8.0;
    [request setValue:@"LC-iOSNative/1" forHTTPHeaderField:@"User-Agent"];
    NSURLSessionConfiguration *config =
        [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 8.0;
    NSURLSession *session =
        [NSURLSession sessionWithConfiguration:config];
    [[session dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        BOOL updated = NO;
        @try {
            NSInteger status =
                [(NSHTTPURLResponse *)response statusCode];
            id json = data.length > 0
                ? [NSJSONSerialization JSONObjectWithData:data
                                                  options:0 error:NULL]
                : nil;
            NSArray *mirrors = [json isKindOfClass:[NSDictionary class]]
                ? json[@"mirrors"] : nil;
            if (error == nil && status == 200 &&
                [mirrors isKindOfClass:[NSArray class]]) {
                NSMutableArray *list = [NSMutableArray array];
                NSMutableSet *seen = [NSMutableSet set];
                for (id entry in mirrors) {
                    if (![entry isKindOfClass:[NSDictionary class]]) {
                        continue;
                    }
                    if (![entry[@"status"] isEqualToString:@"ok"]) {
                        continue;
                    }
                    NSString *base = entry[@"base"];
                    if (![base isKindOfClass:[NSString class]] ||
                        ![base hasPrefix:@"https://"] ||
                        [seen containsObject:base]) {
                        continue;
                    }
                    [seen addObject:base];
                    NSString *label = entry[@"label"];
                    if (![label isKindOfClass:[NSString class]] ||
                        label.length == 0) {
                        label = [NSURL URLWithString:base].host ?: base;
                    }
                    NSString *prefix = entry[@"pathPrefix"];
                    if (![prefix isKindOfClass:[NSString class]] ||
                        prefix.length == 0) {
                        prefix = @"https://github.com";
                    }
                    [list addObject:@{
                        @"base": base,
                        @"label": label,
                        @"pathPrefix": prefix,
                        @"publishedSpeed":
                            @([entry[@"speed"] doubleValue]),
                        @"publishedLatency":
                            @([entry[@"latency"] doubleValue]),
                    }];
                }
                if (list.count > 0) {
                    LCSHGHProxyStore(@"listCache", list);
                    // 成功才记时间；失败不记，下次可立即重试。
                    LCSHGHProxyStore(@"listFetchedAt",
                        @([NSDate date].timeIntervalSince1970));
                    updated = YES;
                }
            }
        } @catch (NSException *exception) {}
        [session finishTasksAndInvalidate];
        NSArray *waiters = nil;
        @synchronized ([LCOrbitStorage class]) {
            waiters = [LCSHGHProxyRefreshWaiters copy];
            LCSHGHProxyRefreshWaiters = nil;
            LCSHGHProxyRefreshing = NO;
        }
        if (waiters.count > 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                for (void (^waiter)(BOOL) in waiters) waiter(updated);
            });
        }
    }] resume];
}

/// 按代理拼接规则拼 URL：pathPrefix 带 scheme 用 base+完整原址，
/// 不带 scheme 用 base+host+路径（raw 同规则保留原 host）。
static NSString *LCSHGHProxyURLString(NSDictionary *entry,
                                       NSString *canonical) {
    NSString *base = entry[@"base"];
    NSString *prefix = entry[@"pathPrefix"] ?: @"https://github.com";
    if ([prefix containsString:@"://"]) {
        return [base stringByAppendingString:canonical];
    }
    NSString *rest = canonical;
    NSRange scheme = [rest rangeOfString:@"://"];
    if (scheme.location != NSNotFound) {
        rest = [rest substringFromIndex:
            scheme.location + scheme.length];
    }
    return [base stringByAppendingString:rest];
}

/// 剥掉已知代理前缀还原原址（原地址本身已是代理链接时）。
static NSString *LCSHGHProxyCanonical(NSString *original) {
    NSString *canonical = original ?: @"";
    NSMutableArray<NSString *> *bases = [NSMutableArray array];
    for (NSDictionary *entry in LCSHGHProxyRawList()) {
        [bases addObject:entry[@"base"]];
    }
    for (NSDictionary *entry in LCSHGHProxyBuiltinList()) {
        if (![bases containsObject:entry[@"base"]]) {
            [bases addObject:entry[@"base"]];
        }
    }
    for (NSString *base in bases) {
        if ([canonical hasPrefix:base]) {
            canonical = [canonical substringFromIndex:base.length];
            break;
        }
    }
    if (canonical.length > 0 &&
        ![canonical containsString:@"://"]) {
        canonical = [@"https://" stringByAppendingString:canonical];
    }
    return canonical;
}

NSArray<NSString *> *LCSHGitHubProxyCandidateURLs(NSString *original) {
    if (!LCSHGitHubProxyEnabled() || original.length == 0) return @[];
    NSString *canonical = LCSHGHProxyCanonical(original);
    NSURL *url = [NSURL URLWithString:canonical];
    NSString *host = url.host.lowercaseString ?: @"";
    if (![host isEqualToString:@"github.com"] &&
        ![host isEqualToString:@"raw.githubusercontent.com"] &&
        ![host isEqualToString:@"codex-pets.net"]) {
        return @[];
    }
    NSArray<NSDictionary *> *list = LCSHGitHubProxyList();
    NSMutableArray<NSDictionary *> *ordered =
        [NSMutableArray arrayWithArray:list];
    if (!LCSHGitHubProxyAutoRotate()) {
        NSString *selected = LCSHGHProxyStored(@"selectedBase");
        for (NSDictionary *entry in list) {
            if ([entry[@"base"] isEqualToString:selected]) {
                [ordered removeObject:entry];
                [ordered insertObject:entry atIndex:0];
                break;
            }
        }
    }
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    for (NSDictionary *entry in ordered) {
        if (candidates.count >= 12) break;
        // 实测不可达的不进计划（手动选中的即使不可达也保留首位）。
        BOOL manualFirst = !LCSHGitHubProxyAutoRotate() &&
            candidates.count == 0;
        if ([entry[@"hasMeasured"] boolValue] &&
            ![entry[@"measuredOK"] boolValue] && !manualFirst) {
            continue;
        }
        NSString *candidate = LCSHGHProxyURLString(entry, canonical);
        if (![candidates containsObject:candidate]) {
            [candidates addObject:candidate];
        }
    }
    if (candidates.count == 0) return @[];
    // 直连原址最后兜底。
    if (![candidates containsObject:canonical]) {
        [candidates addObject:canonical];
    }
    return candidates;
}

#pragma mark GitHub 加速测速

@interface LCSHGHProxyProbe : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, copy) void (^finish)(BOOL ok, double speedKBs,
                                           double latencyMs);
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSURLSessionDataTask *task;
@property (nonatomic, assign) NSTimeInterval startedAt;
@property (nonatomic, assign) NSTimeInterval firstByteAt;
@property (nonatomic, assign) long long received;
@property (nonatomic, assign) BOOL done;
- (void)startWithURL:(NSURL *)url;
@end

@implementation LCSHGHProxyProbe
- (void)startWithURL:(NSURL *)url {
    NSMutableURLRequest *request =
        [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 8.0;
    [request setValue:@"bytes=0-262143" forHTTPHeaderField:@"Range"];
    [request setValue:@"LC-iOSNative/1" forHTTPHeaderField:@"User-Agent"];
    NSURLSessionConfiguration *config =
        [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 8.0;
    config.HTTPMaximumConnectionsPerHost = 1;
    self.session = [NSURLSession sessionWithConfiguration:config
                                                 delegate:self
                                            delegateQueue:nil];
    self.startedAt = [NSDate date].timeIntervalSince1970;
    self.task = [self.session dataTaskWithRequest:request];
    [self.task resume];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(8.0 * NSEC_PER_SEC)),
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [weakSelf completeWithOK:weakSelf.received >= 32768];
    });
}
- (void)completeWithOK:(BOOL)ok {
    @synchronized (self) {
        if (self.done) return;
        self.done = YES;
    }
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    double elapsed = MAX(0.05, now - self.startedAt);
    double speed = ok ? (double)self.received / 1024.0 / elapsed : 0;
    double latency = self.firstByteAt > 0
        ? (self.firstByteAt - self.startedAt) * 1000.0 : 0;
    [self.task cancel];
    [self.session invalidateAndCancel];
    void (^finish)(BOOL, double, double) = self.finish;
    self.finish = nil;
    if (finish != nil) finish(ok, speed, latency);
}
- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    NSInteger status = [(NSHTTPURLResponse *)response statusCode];
    if (status != 200 && status != 206) {
        handler(NSURLSessionResponseCancel);
        [self completeWithOK:NO];
        return;
    }
    handler(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    if (self.firstByteAt == 0) {
        self.firstByteAt = [NSDate date].timeIntervalSince1970;
    }
    self.received += (long long)data.length;
    if (self.received >= 262144) [self completeWithOK:YES];
}
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    if (self.done) return;
    [self completeWithOK:error == nil && self.received >= 32768];
}
@end

static BOOL LCSHGHProxyTesting = NO;
BOOL LCSHGitHubProxySpeedTesting(void) { return LCSHGHProxyTesting; }

/// 测速调度器：4 路并发逐个探针，逐个回调开始/结果。
/// 旧版用弱引用块链推进，刷新回调一返回块链就释放，
/// 测完第一个便停住、按钮永远停在测速中；改对象自保活到测完。
@interface LCSHGHProxySpeedTester : NSObject
@property (nonatomic, strong) NSArray<NSDictionary *> *list;
@property (nonatomic, strong) NSMutableDictionary *results;
@property (nonatomic, copy) void (^item)(NSInteger, NSInteger,
    NSString *, BOOL, BOOL, double, double);
@property (nonatomic, copy) void (^completion)(void);
@property (nonatomic, assign) NSInteger nextIndex;
@property (nonatomic, assign) NSInteger active;
@property (nonatomic, assign) NSInteger done;
- (void)start;
@end

static LCSHGHProxySpeedTester *LCSHGHProxyActiveTester = nil;

@implementation LCSHGHProxySpeedTester
- (void)start {
    for (NSInteger i = 0; i < 4; i++) [self launchNext];
}
- (void)launchNext {
    NSDictionary *entry = nil;
    NSInteger doneSnapshot = 0;
    @synchronized (self) {
        if (self.nextIndex >= (NSInteger)self.list.count) return;
        entry = self.list[self.nextIndex];
        self.nextIndex += 1;
        self.active += 1;
        doneSnapshot = self.done;
    }
    NSInteger total = (NSInteger)self.list.count;
    if (self.item != nil) {
        void (^item)(NSInteger, NSInteger, NSString *, BOOL,
                     BOOL, double, double) = self.item;
        NSString *base = entry[@"base"];
        dispatch_async(dispatch_get_main_queue(), ^{
            item(doneSnapshot, total, base, YES, NO, 0, 0);
        });
    }
    NSString *probeURL = LCSHGHProxyURLString(
        entry, LCSHGHProxyProbeOriginalURL);
    LCSHGHProxyProbe *probe = [[LCSHGHProxyProbe alloc] init];
    __block LCSHGHProxyProbe *held = probe;
    __weak typeof(self) weakSelf = self;
    probe.finish = ^(BOOL ok, double speed, double latency) {
        held = nil;
        [weakSelf finishEntry:entry ok:ok speed:speed
                      latency:latency];
    };
    [probe startWithURL:[NSURL URLWithString:probeURL]];
}
- (void)finishEntry:(NSDictionary *)entry ok:(BOOL)ok
              speed:(double)speed latency:(double)latency {
    NSInteger doneSnapshot = 0;
    BOOL allDone = NO;
    @synchronized (self) {
        self.results[entry[@"base"]] = @{
            @"ok": @(ok),
            @"speed": @(speed),
            @"latency": @(latency),
            @"at": @([NSDate date].timeIntervalSince1970),
        };
        LCSHGHProxyStore(@"speedResults", self.results);
        self.active -= 1;
        self.done += 1;
        doneSnapshot = self.done;
        allDone = self.done >= (NSInteger)self.list.count;
    }
    NSInteger total = (NSInteger)self.list.count;
    if (self.item != nil) {
        void (^item)(NSInteger, NSInteger, NSString *, BOOL,
                     BOOL, double, double) = self.item;
        NSString *base = entry[@"base"];
        dispatch_async(dispatch_get_main_queue(), ^{
            item(doneSnapshot, total, base, NO, ok, speed, latency);
        });
    }
    if (allDone) {
        void (^completion)(void) = self.completion;
        LCSHGHProxyTesting = NO;
        LCSHGHProxyActiveTester = nil;
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(); });
        }
        return;
    }
    [self launchNext];
}
@end

void LCSHGitHubProxySpeedTest(
    void (^item)(NSInteger done, NSInteger total, NSString *base,
                 BOOL testing, BOOL ok, double speedKBs,
                 double latencyMs),
    void (^completion)(void)) {
    if (LCSHGHProxyTesting) {
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(); });
        }
        return;
    }
    LCSHGHProxyTesting = YES;
    // 立即用现有全量列表开测（内置几十条），远程列表后台并行拉，
    // 不等拉取（拉不到/超时也不耽误进页自动测速）。
    LCSHGitHubProxyRefreshList(YES, nil);
    {
        NSArray<NSDictionary *> *list = LCSHGitHubProxyList();
        if (list.count == 0) {
            LCSHGHProxyTesting = NO;
            if (completion != nil) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion();
                });
            }
            return;
        }
        LCSHGHProxySpeedTester *tester =
            [[LCSHGHProxySpeedTester alloc] init];
        // 测速上限 20 条（轮换候选最多 12 条），避免全量测速发热耗流量。
        tester.list = list.count > 20
            ? [list subarrayWithRange:NSMakeRange(0, 20)] : list;
        tester.results = [NSMutableDictionary dictionary];
        id stored = LCSHGHProxyStored(@"speedResults");
        if ([stored isKindOfClass:[NSDictionary class]]) {
            [tester.results addEntriesFromDictionary:stored];
        }
        tester.item = item;
        tester.completion = completion;
        LCSHGHProxyActiveTester = tester;
        [tester start];
    }
}

#pragma mark - GitHub 代理列表页（测速/手动选）

#import <UIKit/UIKit.h>

NSString *LCSHGitHubProxyCurrentDetail(void) {
    if (!LCSHGitHubProxyEnabled()) return @"已关闭，GitHub 下载直连";
    NSString *current = LCSHGitHubProxyCurrentBase();
    for (NSDictionary *entry in LCSHGitHubProxyList()) {
        if (![entry[@"base"] isEqualToString:current]) continue;
        if ([entry[@"hasMeasured"] boolValue] && [entry[@"measuredOK"] boolValue]) {
            return [NSString stringWithFormat:@"%@ · %.0f KB/s · %.0f ms",
                entry[@"label"], [entry[@"measuredSpeed"] doubleValue],
                [entry[@"measuredLatency"] doubleValue]];
        }
        return [NSString stringWithFormat:@"%@ · 未测速", entry[@"label"]];
    }
    return @"点按查看代理列表";
}

@interface LCSHGitHubProxyViewController : UITableViewController
@property (nonatomic, strong) NSArray<NSDictionary *> *proxies;
@property (nonatomic, strong) NSMutableSet<NSString *> *testingBases;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *testDetails;
@end

@implementation LCSHGitHubProxyViewController
- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"GitHub 代理";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:@"测速" style:UIBarButtonItemStylePlain
               target:self action:@selector(handleSpeedTest)];
    self.proxies = LCSHGitHubProxyList();
    self.testingBases = [NSMutableSet set];
    self.testDetails = [NSMutableDictionary dictionary];
    __weak typeof(self) weakSelf = self;
    LCSHGitHubProxyRefreshList(YES, ^(BOOL updated) {
        if (!LCSHGitHubProxySpeedTesting()) weakSelf.proxies = LCSHGitHubProxyList();
        [weakSelf.tableView reloadData];
    });
    // 进页不自动全量测速：已有测速结果直接用缓存，没有才自动测。
    BOOL hasMeasured = NO;
    for (NSDictionary *e in self.proxies) if ([e[@"hasMeasured"] boolValue]) { hasMeasured = YES; break; }
    if (!hasMeasured) dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf handleSpeedTest]; });
}
- (NSArray<NSDictionary *> *)visibleProxies {
    NSMutableArray<NSDictionary *> *visible = [NSMutableArray array];
    for (NSDictionary *entry in self.proxies) {
        NSString *detail = self.testDetails[entry[@"base"]];
        if ([detail isEqualToString:@"暂不可用"]) continue;
        if (detail == nil && [entry[@"hasMeasured"] boolValue] &&
            ![entry[@"measuredOK"] boolValue]) continue;
        [visible addObject:entry];
    }
    return visible;
}
- (void)handleSpeedTest {
    if (LCSHGitHubProxySpeedTesting()) return;
    __weak typeof(self) weakSelf = self;
    [self.testingBases removeAllObjects];
    [self.testDetails removeAllObjects];
    self.navigationItem.rightBarButtonItem.enabled = NO;
    LCSHGitHubProxySpeedTest(
        ^(NSInteger done, NSInteger total, NSString *base, BOOL testing,
          BOOL ok, double speedKBs, double latencyMs) {
            weakSelf.navigationItem.rightBarButtonItem.title =
                [NSString stringWithFormat:@"测速 %ld/%ld", (long)done, (long)total];
            if (testing) [weakSelf.testingBases addObject:base];
            else {
                [weakSelf.testingBases removeObject:base];
                weakSelf.testDetails[base] = ok
                    ? [NSString stringWithFormat:@"%.0f KB/s · %.0f ms", speedKBs, latencyMs]
                    : @"暂不可用";
                if (weakSelf.proxies.count < (NSUInteger)total)
                    weakSelf.proxies = LCSHGitHubProxyList();
            }
            [weakSelf.tableView reloadData];
        }, ^{
            weakSelf.navigationItem.rightBarButtonItem.title = @"测速";
            weakSelf.navigationItem.rightBarButtonItem.enabled = YES;
            [weakSelf.testingBases removeAllObjects];
            weakSelf.proxies = LCSHGitHubProxyList();
            [weakSelf.tableView reloadData];
        });
}
- (void)closeProxyList { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)handleAutoRotate:(UISwitch *)sender {
    LCSHGitHubProxySetAutoRotate(sender.on);
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 1 ? [NSString stringWithFormat:@"代理 · %ld 条", (long)[self visibleProxies].count] : nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? @"手动选择代理后，自动轮换会关闭。下载失败时按测速顺序自动换下一个，最后直连。" : nil;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : (NSInteger)[self visibleProxies].count;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"proxy"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"proxy"];
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    if (indexPath.section == 0) {
        cell.textLabel.text = @"自动轮换";
        cell.detailTextLabel.text = @"按测速顺序用代理，失败自动换线";
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = LCSHGitHubProxyAutoRotate();
        [toggle addTarget:self action:@selector(handleAutoRotate:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *entry = [self visibleProxies][indexPath.row];
    cell.textLabel.text = entry[@"label"];
    NSString *detail = self.testDetails[entry[@"base"]];
    if ([self.testingBases containsObject:entry[@"base"]]) detail = @"测速中…";
    else if (!detail && [entry[@"hasMeasured"] boolValue] && [entry[@"measuredOK"] boolValue])
        detail = [NSString stringWithFormat:@"%.0f KB/s · %.0f ms",
            [entry[@"measuredSpeed"] doubleValue], [entry[@"measuredLatency"] doubleValue]];
    cell.detailTextLabel.text = detail ?: @"未测速";
    if ([entry[@"base"] isEqualToString:LCSHGitHubProxyCurrentBase()])
        cell.accessoryType = UITableViewCellAccessoryCheckmark;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1) return;
    NSDictionary *entry = [self visibleProxies][indexPath.row];
    LCSHGitHubProxySelectBase(entry[@"base"]);
    self.proxies = LCSHGitHubProxyList();
    [self.tableView reloadData];
}
@end

void LCSHGitHubProxyPresentList(UIViewController *presenter) {
    LCSHGitHubProxyViewController *vc = [[LCSHGitHubProxyViewController alloc] init];
    if (presenter.navigationController) {
        [presenter.navigationController pushViewController:vc animated:YES];
    } else {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        vc.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
            initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:vc action:@selector(closeProxyList)];
        [presenter presentViewController:nav animated:YES completion:nil];
    }
}
