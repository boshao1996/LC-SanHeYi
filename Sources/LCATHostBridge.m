#import "LCATHostBridge.h"
#import "LCATGlassAlert.h"
#import "LCATCommon.h"
#import "LCOrbit/LCOrbitStorage.h"
#import "LCOrbit/LCOrbitGuestService.h"
#import "LCOrbit/LCOrbitMultitask.h"
#import <Security/Security.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

@implementation LCATAppEntry
@end

// Export-picker delegate for the standalone "save app icon" fallback
// (LCAnimeTheme v1.4.2): owns the temp directory until the picker finishes.
static const void *kLCATExportDelegateAssocKey = &kLCATExportDelegateAssocKey;

@interface LCATStandaloneExportDelegate : NSObject <UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>
@property (nonatomic, strong) NSURL *tempDirectoryURL;
@end

@implementation LCATStandaloneExportDelegate
- (void)cleanup {
    if (self.tempDirectoryURL) {
        [NSFileManager.defaultManager removeItemAtURL:self.tempDirectoryURL error:nil];
        self.tempDirectoryURL = nil;
    }
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    [self cleanup];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    [self cleanup];
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    [self cleanup];
}
@end

static NSString *LCATCachedLCVersion = nil;
static NSCache<NSString *, UIImage *> *LCATNativeIconCache = nil;
static dispatch_queue_t LCATIconWorkQueue = nil;
static NSLock *LCATAppInfoLock = nil;
static NSHashTable<id> *LCATLiveAppInfos = nil;

typedef void * (*LCATRawInitIMP)(void *, SEL, __unsafe_unretained NSString *);
static LCATRawInitIMP LCATOrigAppInfoInitIMP = NULL;

// Raw void* trampoline preserves exact ARC +1 consumed/retained semantics of -initWithBundlePath:
static void *LCATTrackedAppInfoInit(void *selfPtr, SEL _cmd, __unsafe_unretained NSString *bundlePath) {
    void *result = LCATOrigAppInfoInitIMP ? LCATOrigAppInfoInitIMP(selfPtr, _cmd, bundlePath) : selfPtr;
    if (result && LCATAppInfoLock && LCATLiveAppInfos) {
        __unsafe_unretained id obj = (__bridge id)result;
        [LCATAppInfoLock lock];
        [LCATLiveAppInfos addObject:obj];
        [LCATAppInfoLock unlock];
    }
    return result;
}

static NSString *LCATCanonicalPath(NSString *path) {
    if (path.length == 0) return @"";
    NSURL *u = [NSURL fileURLWithPath:path];
    return u.URLByResolvingSymlinksInPath.path ?: path.stringByStandardizingPath;
}

static id LCATSendId(id target, NSString *selectorName) {
    if (!target) return nil;
    SEL sel = NSSelectorFromString(selectorName);
    if (![target respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(target, sel);
}

static BOOL LCATSendBool(id target, NSString *selectorName, BOOL fallback) {
    if (!target) return fallback;
    SEL sel = NSSelectorFromString(selectorName);
    if (![target respondsToSelector:sel]) return fallback;
    return ((BOOL (*)(id, SEL))objc_msgSend)(target, sel);
}

static NSDictionary *LCATReadPlist(NSURL *url) {
    if (!url) return nil;
    NSDictionary *dict = [NSDictionary dictionaryWithContentsOfURL:url];
    return [dict isKindOfClass:NSDictionary.class] ? dict : nil;
}

static NSString *LCATSafeString(id val) {
    return [val isKindOfClass:NSString.class] ? (NSString *)val : nil;
}

static BOOL LCATFlag(id val) {
    return [val respondsToSelector:@selector(boolValue)] && [val boolValue];
}

static BOOL LCATPathComponent(NSString *value) {
    return value.length && ![value isEqualToString:@"."] && ![value isEqualToString:@".."] &&
        [value isEqualToString:value.lastPathComponent] &&
        [value rangeOfString:@"/"].location == NSNotFound &&
        [value rangeOfString:@"\\"].location == NSNotFound;
}

// 主题桌面默认布局点应用对齐坞列表：拼一份与坞扫描同口径的启动
// 目标，走坞同款宿主窗口启动（目标窗滑入展开）。只读目标一份
// LCAppInfo/Info，不全量重扫拖慢点开。不合窗口启动条件的返回
// nil，调用方回退原生 URL 启动（JIT/经典兼容/锁定/隐藏/多容器/
// 需补丁/手动签名/插件不可注入/同名冲突都保持原路，不绕锁）。
static NSDictionary *LCATDockLaunchTarget(LCATAppEntry *entry) {
    NSString *folder = entry.bundleURL.path;
    if (!folder.length || !LCATPathComponent(entry.folderName) ||
        ![entry.folderName hasSuffix:@".app"] ||
        entry.isHidden || entry.isLocked || entry.isJITNeeded || entry.is32Bit) return nil;
    NSDictionary *lc = LCATReadPlist([entry.bundleURL URLByAppendingPathComponent:@"LCAppInfo.plist"]);
    if (!lc) return nil;
    if (LCATFlag(lc[@"isHidden"]) || LCATFlag(lc[@"isLocked"]) ||
        LCATFlag(lc[@"isJITNeeded"]) || LCATFlag(lc[@"is32bit"]) ||
        LCATFlag(lc[@"dontSign"])) return nil;
    id patch = lc[@"LCPatchRevision"];
    if (![patch respondsToSelector:@selector(integerValue)] || [patch integerValue] < 7) return nil;
    if (![LCOrbitMultitask isUserMultitaskEnabled] &&
        (LCATFlag(lc[@"LCTweakLoaderCantInject"]) ||
         LCATFlag(lc[@"dontLoadTweakLoader"]) ||
         LCATFlag(lc[@"dontInjectTweakLoader"]))) return nil;
    // 经典兼容应用窗口启动不了，保持原路。
    NSDictionary *classicCache = [lc[@"LCClassicModeCache"] isKindOfClass:NSDictionary.class]
        ? lc[@"LCClassicModeCache"] : nil;
    NSNumber *cachedMode = classicCache[@"defaultClassicMode"];
    NSNumber *cachedSystem = classicCache[@"systemMajorVersion"];
    BOOL knownMode = [cachedMode isKindOfClass:NSNumber.class] &&
        [cachedSystem isKindOfClass:NSNumber.class] &&
        cachedSystem.integerValue == NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
    if (LCATFlag(lc[@"classicMode"]) && (!knownMode || cachedMode.unsignedIntegerValue != 0)) return nil;
    // 容器：已选容器优先，唯一容器可推断，多容器需选择则回退原路。
    NSString *uuid = LCATSafeString(lc[@"LCDataUUID"]);
    if (uuid.length && !LCATPathComponent(uuid)) return nil;
    if (!uuid.length) {
        NSMutableSet<NSString *> *choices = [NSMutableSet set];
        id containers = lc[@"LCContainers"];
        if ([containers isKindOfClass:NSArray.class]) for (id item in containers) {
            if (![item isKindOfClass:NSDictionary.class]) continue;
            NSString *name = LCATSafeString(item[@"folderName"]);
            if (LCATPathComponent(name)) [choices addObject:name];
        }
        if (choices.count != 1) return nil;
        uuid = choices.anyObject;
    }
    // 共享份与私有同名并存时宿主按私有优先解析，窗口路会开错份，回退原路。
    if (entry.isShared) {
        NSString *privateFolder = [[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Applications"]
            stringByAppendingPathComponent:entry.folderName];
        if ([NSFileManager.defaultManager fileExistsAtPath:privateFolder] &&
            ![LCATCanonicalPath(privateFolder) isEqualToString:LCATCanonicalPath(folder)]) return nil;
    }
    NSDictionary *info = LCATReadPlist([entry.bundleURL URLByAppendingPathComponent:@"Info.plist"]);
    NSString *exec = LCATSafeString(info[@"CFBundleExecutable"]);
    BOOL execIsDir = NO;
    if (!LCATPathComponent(exec) ||
        ![NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:exec]
                                           isDirectory:&execIsDir] || execIsDir) return nil;
    NSString *title = entry.originalName.length ? entry.originalName
        : entry.folderName.stringByDeletingPathExtension;
    return @{@"path": entry.folderName, @"title": title, @"uuid": uuid,
             @"classicOnly": @NO, @"bundle": entry.bundleId ?: @"",
             @"folder": folder, @"shared": @(entry.isShared),
             @"hidden": @NO, @"locked": @NO,
             @"identity": [NSString stringWithFormat:@"%@/%@",
                 entry.isShared ? @"shared" : @"private", entry.folderName],
             @"launchable": @YES, @"blockReason": @"", @"status": @""};
}

// 从 App 列表点软件也要进微珠的最近记录并优先排最上：坞点启动
// 会记，列表此前不记坞里顺序不变。identity 与微珠 FMAppKey 一致。
static void LCATRecordRecentOpened(LCATAppEntry *entry) {
    if (entry.folderName.length == 0) return;
    NSString *identity = [NSString stringWithFormat:@"%@/%@",
        entry.isShared ? @"shared" : @"private", entry.folderName];
    id stored = [LCOrbitStorage objectForKey:@"recentOpenedAppKeys" module:@"LCFloatingMenu"];
    NSArray *previous = [stored isKindOfClass:NSArray.class] ? stored : @[];
    NSMutableArray<NSString *> *recent = [NSMutableArray arrayWithObject:identity];
    for (id item in previous) {
        if ([item isKindOfClass:NSString.class] && ![item isEqualToString:identity] && recent.count < 40)
            [recent addObject:item];
    }
    [LCOrbitStorage setObject:recent forKey:@"recentOpenedAppKeys" module:@"LCFloatingMenu"];
    [LCOrbitStorage setObject:identity forKey:@"lastActiveAppKey" module:@"LCFloatingMenu"];
}

// 原版列表关多任务点应用改丝滑：宿主原生列表点击走
// LCAppModel.runApp，多任务关时 signApp 后调
// LCSharedUtils launchToGuestAppWithClassicMode: 重启 LC 换进程
// （selected/selectedContainer 已在调用前写好）。这里只在宿主、
// 原版列表布局、关多任务、classicMode==0、无深链时拦截这一次
// 调用，改走坞同款宿主窗口启动（launchGuestPath 单任务窗口滑入、
// 激活后关其他任务）；JIT/经典兼容/锁定/隐藏/多容器等不合窗口
// 条件的应用 launchGuestPath 内部自会兜底，失败或二次进入一律
// 回原重启路，不让应用打不开。房子回列表（selected=ui）、内置
// SideStore、guest 内调用都不碰。
// 另只补一类：每应用原生多任务选「否」（LCAppInfo.plist 的
// MultitaskSpecified==1，宿主 runApp 对这类应用恒走经典重启，
// 与插件多任务开关、当前布局无关）。这类应用在其他布局/插件
// 多任务开时同样改走窗口滑入；选「默认/是」的应用不扩大范围，
// 正常路原样不动。
typedef BOOL (*LCATLaunchClassicIMP)(id, SEL, NSUInteger);
static LCATLaunchClassicIMP LCATOrigLaunchClassicIMP = NULL;
static BOOL LCATNativeListRerouteInFlight = NO;
static NSString *LCATNativeListLastAttemptKey = nil;
static NSTimeInterval LCATNativeListLastAttemptAt = 0;

static BOOL LCATIsNativeListLayout(void) {
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LCUltimateBuiltInHostManaged"])
        return NO; // 宿主托管模式原版列表被强制桌面网格，不在此路
    Class storeCls = NSClassFromString(@"LCATSettingsStore");
    SEL sharedSel = NSSelectorFromString(@"shared");
    SEL modeSel = NSSelectorFromString(@"layoutMode");
    if (!storeCls || ![storeCls respondsToSelector:sharedSel]) return NO;
    id store = ((id (*)(id, SEL))objc_msgSend)(storeCls, sharedSel);
    if (!store || ![store respondsToSelector:modeSel]) return NO;
    // LCATLayoutModeNativeList == 0
    return ((NSInteger (*)(id, SEL))objc_msgSend)(store, modeSel) == 0;
}

// 每应用原生多任务是否选了「否」：MultitaskSpecified 0=默认、
// 1=否、2=是（宿主 LCAppInfo 口径）。只读目标一份
// LCAppInfo.plist，私有优先、共享兜底，与宿主解析同序；
// 读不到一律当不是「否」，走正常路。
static BOOL LCATFolderMultitaskSpecifiedNo(NSString *folder) {
    if (!folder.length) return NO;
    NSDictionary *lc = LCATReadPlist([NSURL fileURLWithPath:
        [folder stringByAppendingPathComponent:@"LCAppInfo.plist"]]);
    id specified = lc[@"MultitaskSpecified"];
    return [specified respondsToSelector:@selector(integerValue)] &&
        [specified integerValue] == 1;
}

static BOOL LCATAppMultitaskSpecifiedNo(NSString *path) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray arrayWithObject:
        [[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Applications"]
            stringByAppendingPathComponent:path]];
    NSURL *groupURL = LCATSendId(NSClassFromString(@"LCSharedUtils"), @"appGroupPath");
    if ([groupURL isKindOfClass:NSURL.class]) {
        [candidates addObject:[[[groupURL URLByAppendingPathComponent:@"LiveContainer/Applications"] path]
            stringByAppendingPathComponent:path]];
    }
    for (NSString *folder in candidates) {
        if (![NSFileManager.defaultManager fileExistsAtPath:
                [folder stringByAppendingPathComponent:@"LCAppInfo.plist"]]) continue;
        return LCATFolderMultitaskSpecifiedNo(folder);
    }
    return NO;
}

static BOOL LCATNativeListLaunchClassic(id self, SEL _cmd, NSUInteger classicMode) {
    LCATLaunchClassicIMP orig = LCATOrigLaunchClassicIMP;
    if (!orig) return NO;
    if (classicMode != 0 || LCATNativeListRerouteInFlight ||
        !NSThread.isMainThread ||
        ![LCATHostBridge isLiveContainerHostUI]) {
        return orig(self, _cmd, classicMode);
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *path = LCATSafeString([defaults objectForKey:@"selected"]);
    NSString *uuid = LCATSafeString([defaults objectForKey:@"selectedContainer"]);
    if (!LCATPathComponent(path) || ![path hasSuffix:@".app"] ||
        !LCATPathComponent(uuid) ||
        [defaults objectForKey:@"launchAppUrlScheme"]) {
        return orig(self, _cmd, classicMode);
    }
    // 原有改道范围（原版列表+插件多任务关）原样保留；范围外只
    // 放行每应用原生多任务选「否」这一类，其余正常路不碰。
    BOOL inOriginalRerouteScope = ![LCOrbitMultitask isUserMultitaskEnabled] &&
        LCATIsNativeListLayout();
    if (!inOriginalRerouteScope && !LCATAppMultitaskSpecifiedNo(path)) {
        return orig(self, _cmd, classicMode);
    }
    // 一次性改道：窗口启动失败时 launchGuestPath 会经原生链接回
    // 宿主 runApp 再走到这里，第二次直接原路重启，防改道循环。
    NSString *key = [NSString stringWithFormat:@"%@/%@", path, uuid];
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if ([key isEqualToString:LCATNativeListLastAttemptKey] &&
        now - LCATNativeListLastAttemptAt < 15) {
        return orig(self, _cmd, classicMode);
    }
    LCATNativeListLastAttemptKey = [key copy];
    LCATNativeListLastAttemptAt = now;
    // 窗口启动路不认已写好的 selected（会判已有待处理请求），
    // 先清掉再改道，失败恢复原值走重启路。
    [defaults removeObjectForKey:@"selected"];
    [defaults removeObjectForKey:@"selectedContainer"];
    [defaults synchronize];
    LCATNativeListRerouteInFlight = YES;
    NSError *error = nil;
    BOOL accepted = [LCOrbitGuestService launchGuestPath:path uuid:uuid error:&error];
    LCATNativeListRerouteInFlight = NO;
    if (accepted) {
        LCATLog(@"Native list launch rerouted to dock window transition (%@)", path);
        return YES;
    }
    LCATLog(@"Native list window launch declined (%@), falling back to restart",
            error.localizedDescription ?: @"unknown");
    [defaults setObject:path forKey:@"selected"];
    [defaults setObject:uuid forKey:@"selectedContainer"];
    [defaults synchronize];
    return orig(self, _cmd, classicMode);
}

static void LCATInstallNativeListLaunchReroute(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (![LCATHostBridge isLiveContainerHostUI]) return;
        Class cls = NSClassFromString(@"LCSharedUtils");
        SEL sel = NSSelectorFromString(@"launchToGuestAppWithClassicMode:");
        Method m = cls ? class_getClassMethod(cls, sel) : NULL;
        if (!m) return;
        IMP cur = method_getImplementation(m);
        if (!cur || cur == (IMP)LCATNativeListLaunchClassic) return;
        LCATOrigLaunchClassicIMP = (LCATLaunchClassicIMP)cur;
        method_setImplementation(m, (IMP)LCATNativeListLaunchClassic);
        LCATLog(@"Installed native-list single-task launch reroute");
    });
}

@implementation LCATHostBridge

+ (void)initialize {
    if (self == [LCATHostBridge class]) {
        LCATNativeIconCache = [NSCache new];
        LCATNativeIconCache.countLimit = 120;
        LCATNativeIconCache.totalCostLimit = 24 * 1024 * 1024;
        LCATIconWorkQueue = dispatch_queue_create("com.lcanimetheme.icons", DISPATCH_QUEUE_SERIAL);
    }
}

+ (BOOL)isLiveContainerHostUI {
    Class defaultsClass = NSUserDefaults.class;
    SEL liveProcSel = NSSelectorFromString(@"isLiveProcess");
    SEL guestIdSel = NSSelectorFromString(@"lcGuestAppId");
    if (![defaultsClass respondsToSelector:liveProcSel] || ![defaultsClass respondsToSelector:guestIdSel]) {
        return NO;
    }
    // Never run in LiveProcess multitask extension
    if (LCATSendBool(defaultsClass, @"isLiveProcess", YES)) return NO;
    // Never run in any Guest application
    if (LCATSendId(defaultsClass, @"lcGuestAppId") != nil) return NO;
    if (LCATSendId(defaultsClass, @"guestAppInfo") != nil) return NO;
    // Never run inside built-in SideStore runtime
    if (LCATSendBool(defaultsClass, @"isSideStore", NO)) return NO;

    NSBundle *hostBundle = LCATSendId(defaultsClass, @"lcMainBundle");
    if (![hostBundle isKindOfClass:NSBundle.class]) return NO;
    if (![hostBundle.bundlePath isEqualToString:NSBundle.mainBundle.bundlePath]) return NO;

    // LiveContainerSwiftUI must be loaded (LCUtils exists)
    // LCUtils 缺失也放行兜底

    NSString *ver = LCATSafeString(hostBundle.infoDictionary[@"CFBundleShortVersionString"]);
    LCATCachedLCVersion = ver ?: @"unknown";
    if (ver.length > 0 && LCATCompareVersions(ver, @"3.0.0") == NSOrderedAscending) {
        return NO;
    }
    return YES;
}

+ (void)installLiveAppInfoTrackerIfAvailable {
    LCATInstallNativeListLaunchReroute();
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LCATAppInfoLock = [NSLock new];
        LCATLiveAppInfos = [NSHashTable weakObjectsHashTable];
        Class cls = NSClassFromString(@"LCAppInfo");
        if (!cls) return;
        SEL initSel = NSSelectorFromString(@"initWithBundlePath:");
        Method m = class_getInstanceMethod(cls, initSel);
        if (!m) return;
        IMP cur = method_getImplementation(m);
        if (!cur || cur == (IMP)LCATTrackedAppInfoInit) return;
        LCATOrigAppInfoInitIMP = (LCATRawInitIMP)cur;
        method_setImplementation(m, (IMP)LCATTrackedAppInfoInit);
        LCATLog(@"Installed lightweight LCAppInfo weak instance tracker for instant JIT/Tweak sync");
    });
}

+ (NSArray<id> *)liveAppInfosMatchingEntry:(LCATAppEntry *)entry {
    if (!entry.bundleURL.path.length || !LCATAppInfoLock || !LCATLiveAppInfos) return @[];
    NSString *targetRaw = entry.bundleURL.path.stringByStandardizingPath;
    NSString *targetCanon = LCATCanonicalPath(entry.bundleURL.path);
    NSMutableArray<id> *matches = [NSMutableArray array];
    [LCATAppInfoLock lock];
    NSArray<id> *snapshot = LCATLiveAppInfos.allObjects;
    [LCATAppInfoLock unlock];
    for (id obj in snapshot) {
        NSString *bp = LCATSafeString(LCATSendId(obj, @"bundlePath"));
        if (bp.length == 0) continue;
        if ([bp.stringByStandardizingPath isEqualToString:targetRaw] ||
            [LCATCanonicalPath(bp) isEqualToString:targetCanon]) {
            [matches addObject:obj];
        }
    }
    return matches;
}

+ (NSString *)detectedLiveContainerVersion {
    return LCATCachedLCVersion ?: @"unknown";
}

+ (NSString *)currentJITEnablerDisplayName {
    NSUserDefaults *group = [self appGroupDefaults];
    id rawObj = [group objectForKey:@"LCJITEnablerType"];
    if (!rawObj) {
        NSString *stikFw = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/StikJIT.framework"];
        if ([NSFileManager.defaultManager fileExistsAtPath:stikFw]) {
            return @"内置 StikJIT";
        }
        return @"StikDebug / 默认";
    }
    NSInteger raw = [group integerForKey:@"LCJITEnablerType"];
    switch (raw) {
        case 0: return @"SideJITServer / JITStreamer 2.0";
        case 1: return @"StikDebug (外置)";
        case 2: return @"JITStreamer-EB";
        case 3: return @"StikDebug (LiveContainer 内)";
        case 4: return @"SideStore";
        case 5: return @"StosDebug";
        case 6: return @"StosDebug (LiveContainer 内)";
        case 7: return @"内置 StikJIT (免跳转)";
        case 8: return @"内置 StikDebug (3.3.0)";
        default: return [NSString stringWithFormat:@"JIT 引擎 #%ld", (long)raw];
    }
}

+ (NSString *)displayLabelForJITScript:(nullable NSString *)scriptJs {
    if (scriptJs.length == 0) return @"默认 (universal.js)";
    if ([scriptJs isEqualToString:@"auto"]) return @"自动匹配 (StikDebug 规则)";
    if ([scriptJs isEqualToString:@"/Frameworks/StikJIT.framework/universal.js"]) return @"universal.js";
    if ([scriptJs isEqualToString:@"/Frameworks/StikJIT.framework/legacy.js"]) return @"legacy.js";
    if ([scriptJs isEqualToString:@"/Geode.js"]) return @"Geode.js";
    if ([scriptJs isEqualToString:@"/maciOS.js"]) return @"maciOS.js";
    return @"自定义脚本 (.js)";
}

+ (nullable NSString *)appUrlScheme {
    NSString *scheme = LCATSafeString(LCATSendId(NSClassFromString(@"LCUtils"), @"appUrlScheme"));
    if (scheme.length > 0) return scheme;
    scheme = LCATSafeString(LCATSendId(NSUserDefaults.class, @"lcAppUrlScheme"));
    if (scheme.length > 0) return scheme;
    NSArray *urlTypes = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"];
    if ([urlTypes isKindOfClass:NSArray.class] && urlTypes.count > 0) {
        NSDictionary *first = urlTypes.firstObject;
        NSArray *schemes = [first isKindOfClass:NSDictionary.class] ? first[@"CFBundleURLSchemes"] : nil;
        if ([schemes isKindOfClass:NSArray.class] && schemes.count > 0) {
            return LCATSafeString(schemes.firstObject);
        }
    }
    return nil;
}

+ (BOOL)isSecondaryLiveContainer {
    NSString *scheme = [self appUrlScheme];
    if (scheme.length == 0) return NO;
    return ![scheme.lowercaseString isEqualToString:@"livecontainer"];
}

+ (BOOL)isBuiltInSideStoreAvailable {
    if (LCATSendBool(NSUserDefaults.class, @"sideStoreExist", NO)) return YES;
    NSString *fwPath = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/SideStoreApp.framework"];
    return [NSFileManager.defaultManager fileExistsAtPath:fwPath];
}

+ (nullable NSUserDefaults *)appGroupDefaults {
    id direct = LCATSendId(NSClassFromString(@"LCUtils"), @"appGroupUserDefault");
    if ([direct isKindOfClass:NSUserDefaults.class]) return (NSUserDefaults *)direct;
    NSString *groupID = LCATSafeString(LCATSendId(NSClassFromString(@"LCSharedUtils"), @"appGroupID"));
    if (groupID.length == 0) return NSUserDefaults.standardUserDefaults;
    return [[NSUserDefaults alloc] initWithSuiteName:groupID] ?: NSUserDefaults.standardUserDefaults;
}

+ (NSString *)localizedHostStringForKey:(NSString *)key fallback:(NSString *)fallback {
    if (key.length == 0) return fallback ?: @"";
    Class utilsCls = NSClassFromString(@"LCSharedUtils");
    SEL locSel = NSSelectorFromString(@"localizedAppStringForKey:");
    if (utilsCls && [utilsCls respondsToSelector:locSel]) {
        NSString *val = ((id (*)(id, SEL, id))objc_msgSend)(utilsCls, locSel, key);
        if ([val isKindOfClass:NSString.class] && val.length > 0 && ![val isEqualToString:key]) {
            return val;
        }
    }
    NSBundle *bundle = LCATSendId(NSUserDefaults.class, @"lcMainBundle") ?: NSBundle.mainBundle;
    NSString *missing = @"__LCATMissingLoc__";
    NSString *val = [bundle localizedStringForKey:key value:missing table:nil];
    if (val.length > 0 && ![val isEqualToString:missing] && ![val isEqualToString:key]) {
        return val;
    }
    return fallback ?: key;
}

+ (NSString *)localizedMyAppsTitle {
    return [self localizedHostStringForKey:@"lc.appList.myApps" fallback:@"My Apps"];
}

+ (NSString *)localizedAppCounterForCount:(NSUInteger)count {
    NSBundle *bundle = LCATSendId(NSUserDefaults.class, @"lcMainBundle") ?: NSBundle.mainBundle;
    NSString *fmt = [bundle localizedStringForKey:@"lc.appList.appCounter %lld" value:@"" table:nil];
    if (fmt.length == 0 || [fmt isEqualToString:@"lc.appList.appCounter %lld"]) {
        fmt = [bundle localizedStringForKey:@"lc.appList.appCounter" value:@"共 %lld 个应用" table:nil];
    }
    if (fmt.length == 0 || ![fmt containsString:@"%"]) {
        return [NSString stringWithFormat:@"共 %lu 个应用", (unsigned long)count];
    }
    return [NSString localizedStringWithFormat:fmt, (long long)count];
}

+ (NSArray<LCATAppEntry *> *)scanInstalledAppsIncludingHidden:(BOOL)includeHidden
                                                   savedOrder:(nullable NSArray<NSString *> *)savedOrder {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL secondaryLC = [self isSecondaryLiveContainer];

    NSMutableArray<NSDictionary *> *roots = [NSMutableArray array];
    NSURL *docs = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
    if (!secondaryLC && docs) {
        [roots addObject:@{@"url": [docs URLByAppendingPathComponent:@"Applications"], @"shared": @NO}];
    }
    NSURL *groupURL = LCATSendId(NSClassFromString(@"LCSharedUtils"), @"appGroupPath");
    if (![groupURL isKindOfClass:NSURL.class]) {
        NSString *groupStr = LCATSafeString(LCATSendId(NSUserDefaults.class, @"lcAppGroupPath"));
        if (groupStr.length > 0) groupURL = [NSURL fileURLWithPath:groupStr];
    }
    if (!groupURL) {
        groupURL = [fm containerURLForSecurityApplicationGroupIdentifier:@"group.com.SideStore.SideStore"];
    }
    if (groupURL) {
        [roots addObject:@{@"url": [groupURL URLByAppendingPathComponent:@"LiveContainer/Applications"], @"shared": @YES}];
    }

    // 改坞期间隐藏/锁定被解耦：被误藏的应用取消隐藏后 isLocked 没清，
    // 没隐藏也挂着锁标。还原原逻辑（隐藏连带上锁、取消隐藏连带解锁）后，
    // 对存量污染做一次性修复：未隐藏却锁定的清掉锁定；隐藏中的保持锁定。
    // 只在宿主桌面扫描时做一次，之后用户单独在 LC 里锁定的应用不受影响。
    BOOL repairPollutedLocks = [self isLiveContainerHostUI] &&
        ![NSUserDefaults.standardUserDefaults boolForKey:@"LCATPollutedLockRepairV1"];
    BOOL lockRepairComplete = YES;

    NSMutableArray<LCATAppEntry *> *entries = [NSMutableArray array];
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];
    NSMutableSet<NSString *> *seenFolders = [NSMutableSet set];
    NSMutableSet<NSString *> *ambiguousFolders = [NSMutableSet set];

    for (NSDictionary *rootInfo in roots) {
        NSURL *root = rootInfo[@"url"];
        BOOL isShared = [rootInfo[@"shared"] boolValue];
        NSArray<NSURL *> *items = [fm contentsOfDirectoryAtURL:root
                                    includingPropertiesForKeys:nil
                                                       options:NSDirectoryEnumerationSkipsHiddenFiles
                                                         error:nil];
        for (NSURL *url in items) {
            if (![url.pathExtension.lowercaseString isEqualToString:@"app"]) continue;
            NSString *canonical = url.URLByResolvingSymlinksInPath.path ?: url.path;
            if ([seenPaths containsObject:canonical]) continue;
            [seenPaths addObject:canonical];

            NSString *folder = url.lastPathComponent;
            if ([seenFolders containsObject:folder]) {
                [ambiguousFolders addObject:folder];
            }
            [seenFolders addObject:folder];

            NSURL *infoURL = [url URLByAppendingPathComponent:@"Info.plist"];
            NSURL *metaURL = [url URLByAppendingPathComponent:@"LCAppInfo.plist"];
            NSDictionary *info = LCATReadPlist(infoURL);
            BOOL metaExists = [fm fileExistsAtPath:metaURL.path];
            NSDictionary *meta = metaExists ? LCATReadPlist(metaURL) : nil;
            if (!info || (metaExists && !meta)) {
                continue;
            }
            // Skip 32-bit emulator runtime helper entries
            if ([info[@"LC32BitTranslationLayer"] boolValue]) continue;

            // 隐藏状态只认 LCAppInfo.plist（与微珠坞/源模块一致）；
            // Info.plist 里的同名字段不是 LC 的隐藏开关，读它会造成桌面隐藏、坞里不隐藏且取消不掉。
            BOOL hidden = [meta[@"isHidden"] boolValue];
            if (hidden && !includeHidden) continue;

            LCATAppEntry *entry = [LCATAppEntry new];
            entry.bundleURL = url;
            entry.folderName = folder;
            entry.storageKey = [NSString stringWithFormat:@"%@_%@", isShared ? @"shared" : @"private", LCATSanitizeFolderKey(folder)];
            entry.isShared = isShared;
            entry.isHidden = hidden;
            entry.isLocked = [meta[@"isLocked"] boolValue];
            if (repairPollutedLocks && !hidden && entry.isLocked) {
                NSMutableDictionary *fixedMeta = [meta mutableCopy] ?: [NSMutableDictionary dictionary];
                fixedMeta[@"isLocked"] = @NO;
                NSData *fixedData = [NSPropertyListSerialization dataWithPropertyList:fixedMeta
                    format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
                if (fixedData && [fixedData writeToURL:metaURL options:NSDataWritingAtomic error:nil]) {
                    SEL lockSel = NSSelectorFromString(@"setIsLocked:");
                    for (id infoObj in [self liveAppInfosMatchingEntry:entry]) {
                        if ([infoObj respondsToSelector:lockSel]) {
                            @try { ((void (*)(id, SEL, BOOL))objc_msgSend)(infoObj, lockSel, NO); }
                            @catch (__unused NSException *ex) {}
                        }
                    }
                    entry.isLocked = NO;
                    LCATLog(@"Repaired polluted lock for visible app %@", folder);
                } else {
                    lockRepairComplete = NO;
                }
            }
            entry.isJITNeeded = [meta[@"isJITNeeded"] boolValue] || [meta[@"is32bit"] boolValue];
            entry.is32Bit = [meta[@"is32bit"] boolValue];

            NSString *bid = [meta[@"doUseLCBundleId"] boolValue] ? LCATSafeString(meta[@"LCOrignalBundleIdentifier"]) : nil;
            if (bid.length == 0) bid = LCATSafeString(info[@"CFBundleIdentifier"]);
            entry.bundleId = bid ?: folder;

            NSString *disp = LCATSafeString(info[@"CFBundleDisplayName"]);
            if (disp.length == 0) disp = LCATSafeString(info[@"CFBundleName"]);
            if (disp.length == 0) disp = LCATSafeString(info[@"CFBundleExecutable"]);
            if (disp.length == 0) disp = folder.stringByDeletingPathExtension;
            entry.originalName = disp;

            entry.version = LCATSafeString(info[@"CFBundleShortVersionString"]) ?: LCATSafeString(info[@"CFBundleVersion"]);
            entry.dataUUID = LCATSafeString(meta[@"LCDataUUID"]);
            entry.tweakFolder = LCATSafeString(meta[@"LCTweakFolder"]);
            entry.jitLaunchScriptJs = LCATSafeString(meta[@"jitLaunchScriptJs"]);
            entry.remark = LCATSafeString(meta[@"remark"]);
            if ([meta[@"lastLaunched"] isKindOfClass:NSDate.class]) {
                entry.lastLaunched = meta[@"lastLaunched"];
            }
            if ([meta[@"LCContainers"] isKindOfClass:NSArray.class]) {
                entry.containers = meta[@"LCContainers"];
            } else {
                entry.containers = @[];
            }
            [entries addObject:entry];
        }
    }

    // Disambiguate private vs shared collisions cleanly (native livecontainer-launch resolves private-first).
    // 只在私有份确实出现在列表里时才去掉共享份：私有份被隐藏（未解锁时不在
    // 列表里）而共享份可见时，以前无条件去掉共享份，应用在桌面凭空消失、
    // 坞里却显示，状态对不上。
    if (ambiguousFolders.count > 0) {
        NSMutableSet<NSString *> *privateFolders = [NSMutableSet set];
        for (LCATAppEntry *e in entries) if (!e.isShared) [privateFolders addObject:e.folderName];
        [entries filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(LCATAppEntry *e, NSDictionary *b) {
            if (e.isShared && [privateFolders containsObject:e.folderName]) return NO;
            return YES;
        }]];
    }

    NSMutableDictionary<NSString *, NSNumber *> *rank = [NSMutableDictionary dictionary];
    for (id key in savedOrder) {
        if ([key isKindOfClass:NSString.class]) {
            rank[(NSString *)key] = @(rank.count);
        }
    }
    [entries sortUsingComparator:^NSComparisonResult(LCATAppEntry *a, LCATAppEntry *b) {
        if (a.isHidden != b.isHidden) return a.isHidden ? NSOrderedDescending : NSOrderedAscending;
        NSNumber *ra = rank[a.folderName] ?: rank[a.storageKey];
        NSNumber *rb = rank[b.folderName] ?: rank[b.storageKey];
        if (ra && rb) return [ra compare:rb];
        if (ra) return NSOrderedAscending;
        if (rb) return NSOrderedDescending;
        return [a.originalName localizedStandardCompare:b.originalName];
    }];

    if (repairPollutedLocks && lockRepairComplete) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"LCATPollutedLockRepairV1"];
    }
    return entries;
}

+ (BOOL)isDarkModeIconEnabled {
    NSUserDefaults *group = [self appGroupDefaults];
    if (group && [group objectForKey:@"darkModeIcon"] != nil) {
        return [group boolForKey:@"darkModeIcon"];
    }
    return [NSUserDefaults.standardUserDefaults boolForKey:@"darkModeIcon"];
}

+ (nullable UIImage *)cachedNativeIconForEntry:(LCATAppEntry *)entry darkMode:(BOOL)darkMode {
    if (!entry.bundleURL.path.length) return nil;
    NSString *cacheKey = [NSString stringWithFormat:@"%@:%d", entry.bundleURL.path, darkMode ? 1 : 0];
    return [LCATNativeIconCache objectForKey:cacheKey];
}

+ (nullable UIImage *)fastBundleIconForEntry:(LCATAppEntry *)entry {
    return [self fastBundleIconForEntry:entry darkMode:[self isDarkModeIconEnabled]];
}

+ (nullable UIImage *)fastBundleIconForEntry:(LCATAppEntry *)entry darkMode:(BOOL)darkMode {
    if (!entry.bundleURL) return nil;
    NSArray<NSString *> *candidates = darkMode
        ? @[
            @"LCAppIconDark.png", @"LCAppIconLight.png",
            @"AppIcon60x60@3x.png", @"AppIcon60x60@2x.png",
            @"AppIcon76x76@2x~ipad.png", @"Icon-60@3x.png", @"Icon-60@2x.png"
          ]
        : @[
            @"LCAppIconLight.png",
            @"AppIcon60x60@3x.png", @"AppIcon60x60@2x.png",
            @"AppIcon76x76@2x~ipad.png", @"Icon-60@3x.png", @"Icon-60@2x.png",
            @"LCAppIconDark.png"
          ];
    for (NSString *name in candidates) {
        NSString *p = [entry.bundleURL URLByAppendingPathComponent:name].path;
        UIImage *img = [UIImage imageWithContentsOfFile:p];
        if (img) return img;
    }
    // Check CFBundleIcons primary icon files
    NSDictionary *info = LCATReadPlist([entry.bundleURL URLByAppendingPathComponent:@"Info.plist"]);
    NSArray *files = info[@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"];
    if ([files isKindOfClass:NSArray.class]) {
        for (NSString *base in files.reverseObjectEnumerator) {
            if (![base isKindOfClass:NSString.class]) continue;
            for (NSString *suffix in @[@"@3x.png", @"@2x.png", @".png", @""]) {
                NSString *p = [entry.bundleURL URLByAppendingPathComponent:[base stringByAppendingString:suffix]].path;
                UIImage *img = [UIImage imageWithContentsOfFile:p];
                if (img) return img;
            }
        }
    }
    return nil;
}

+ (void)loadNativeIconForEntry:(LCATAppEntry *)entry
                      darkMode:(BOOL)darkMode
                    completion:(void (^)(UIImage * _Nullable image))completion {
    if (!entry || !completion) return;
    NSString *cacheKey = [NSString stringWithFormat:@"%@:%d", entry.bundleURL.path, darkMode ? 1 : 0];
    UIImage *cached = [LCATNativeIconCache objectForKey:cacheKey];
    if (cached) {
        completion(cached);
        return;
    }
    dispatch_async(LCATIconWorkQueue, ^{
        UIImage *img = nil;
        NSString *diskName = darkMode ? @"LCAppIconDark.png" : @"LCAppIconLight.png";
        NSString *diskPath = [entry.bundleURL URLByAppendingPathComponent:diskName].path;
        if ([NSFileManager.defaultManager fileExistsAtPath:diskPath]) {
            img = [UIImage imageWithContentsOfFile:diskPath];
        }
        if (!img) {
            SEL sel = NSSelectorFromString(@"generateIconForBundleURL:style:hasBorder:");
            if ([UIImage.class respondsToSelector:sel]) {
                @try {
                    NSInteger style = darkMode ? 1 : 0;
                    img = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(UIImage.class, sel, entry.bundleURL, style, NO);
                } @catch (__unused NSException *ex) {
                    img = nil;
                }
            }
        }
        if (!img) img = [self fastBundleIconForEntry:entry darkMode:darkMode];
        if (img) {
            NSUInteger cost = (NSUInteger)(img.size.width * img.size.height * img.scale * img.scale * 4.0);
            [LCATNativeIconCache setObject:img forKey:cacheKey cost:cost];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(img);
        });
    });
}

+ (void)purgeIconCache {
    [LCATNativeIconCache removeAllObjects];
}

+ (void)launchEntry:(LCATAppEntry *)entry
      containerUUID:(nullable NSString *)containerUUID
           forceJIT:(nullable NSNumber *)forceJIT
         completion:(nullable void (^)(BOOL accepted, NSString * _Nullable errorMessage))completion {
    [self launchEntry:entry containerUUID:containerUUID forceJIT:forceJIT
        preferDockWindowTransition:NO completion:completion];
}

+ (void)launchEntry:(LCATAppEntry *)entry
      containerUUID:(nullable NSString *)containerUUID
           forceJIT:(nullable NSNumber *)forceJIT
preferDockWindowTransition:(BOOL)preferDockWindowTransition
         completion:(nullable void (^)(BOOL accepted, NSString * _Nullable errorMessage))completion {
    if (!entry || entry.folderName.length == 0) {
        if (completion) completion(NO, @"无效的应用条目");
        return;
    }

    // Notify all visual/audio engines to release memory & stop audio BEFORE launch!
    [NSNotificationCenter.defaultCenter postNotificationName:LCATPrepareForGameLaunchNotification object:entry];

    // 默认布局普通点选对齐坞列表：先走坞同款宿主窗口启动，目标窗
    // 从侧边滑入展开（与坞点应用同一条路）。指定容器/JIT 的入口
    // 不走这条；不合条件或窗口启动失败就落回下面原生 URL 启动。
    // 每应用原生多任务选「否」的应用坞点本就正常，列表点选在
    // 任何布局都对齐坞路（原生链接会落经典重启）；选「默认/是」
    // 的应用不扩大范围，仍只默认布局走这条。
    BOOL multitaskSpecifiedNo = !preferDockWindowTransition &&
        LCATFolderMultitaskSpecifiedNo(entry.bundleURL.path);
    if ((preferDockWindowTransition || multitaskSpecifiedNo) &&
        containerUUID.length == 0 && forceJIT == nil &&
        [self isLiveContainerHostUI]) {
        NSDictionary *target = LCATDockLaunchTarget(entry);
        NSError *dockError = nil;
        if (target && [LCOrbitGuestService launchGuest:target error:&dockError]) {
            LCATRecordRecentOpened(entry);
            LCATLog(@"Launching via dock window transition (%@)", entry.folderName);
            if (completion) completion(YES, nil);
            return;
        }
        if (target) LCATLog(@"Dock window launch declined (%@), falling back to URL",
                           dockError.localizedDescription ?: @"unknown");
    }

    NSString *scheme = [self appUrlScheme];
    if (scheme.length == 0) {
        if (completion) completion(NO, @"LiveContainer 未暴露 URL Scheme，请切换至原版列表启动。");
        return;
    }

    NSURLComponents *comp = [NSURLComponents new];
    comp.scheme = scheme;
    comp.host = @"livecontainer-launch";
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray arrayWithObject:[NSURLQueryItem queryItemWithName:@"bundle-name" value:entry.folderName]];
    if (containerUUID.length > 0) {
        [items addObject:[NSURLQueryItem queryItemWithName:@"container-folder-name" value:containerUUID]];
    }
    NSNumber *effectiveForceJIT = forceJIT;
    if (effectiveForceJIT == nil && !entry.is32Bit) {
        // Belt-and-suspenders: if live LCAppInfo wasn't captured for this entry, pass &jit=true/false
        // so LiveContainer's launchAppWithBundleId still obeys the user's toggled JIT preference.
        if ([self liveAppInfosMatchingEntry:entry].count == 0) {
            effectiveForceJIT = @(entry.isJITNeeded);
        }
    }
    if (effectiveForceJIT != nil) {
        [items addObject:[NSURLQueryItem queryItemWithName:@"jit" value:effectiveForceJIT.boolValue ? @"true" : @"false"]];
    }
    comp.queryItems = items;
    NSURL *launchURL = comp.URL;
    if (!launchURL) {
        if (completion) completion(NO, @"无法构造启动链接");
        return;
    }

    LCATRecordRecentOpened(entry);

    LCATLog(@"Launching via native URL scheme (jit=%@, customContainer=%@)", forceJIT ?: @"default", containerUUID.length ? @"yes" : @"no");
    [UIApplication.sharedApplication openURL:launchURL options:@{} completionHandler:^(BOOL success) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(success, success ? nil : @"系统拒绝了启动请求，请切回原版列表尝试。");
            }
        });
    }];
}

+ (BOOL)currentHiddenForEntry:(LCATAppEntry *)entry {
    if (!entry.bundleURL) return entry.isHidden;
    NSMutableArray<NSString *> *candidates = [NSMutableArray arrayWithObject:entry.bundleURL.path];
    if (entry.folderName.length) {
        [candidates addObject:[[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Applications"]
                               stringByAppendingPathComponent:entry.folderName]];
        NSURL *groupURL = LCATSendId(NSClassFromString(@"LCSharedUtils"), @"appGroupPath");
        if ([groupURL isKindOfClass:NSURL.class]) {
            [candidates addObject:[[[groupURL URLByAppendingPathComponent:@"LiveContainer/Applications"] path]
                                   stringByAppendingPathComponent:entry.folderName]];
        }
    }
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *candidate in candidates) {
        NSString *canon = LCATCanonicalPath(candidate);
        if ([seen containsObject:canon]) continue;
        [seen addObject:canon];
        NSDictionary *meta = LCATReadPlist([NSURL fileURLWithPath:
            [candidate stringByAppendingPathComponent:@"LCAppInfo.plist"]]);
        if ([meta[@"isHidden"] boolValue]) return YES;
    }
    return NO;
}

+ (BOOL)setAppFolderPath:(NSString *)folderPath hidden:(BOOL)hidden {
    if (!folderPath.length) return NO;
    LCATAppEntry *entry = [LCATAppEntry new];
    entry.bundleURL = [NSURL fileURLWithPath:folderPath];
    entry.folderName = folderPath.lastPathComponent;
    return [self setEntry:entry hidden:hidden error:nil];
}

+ (BOOL)setEntry:(LCATAppEntry *)entry hidden:(BOOL)hidden error:(NSError **)error {
    if (!entry.bundleURL) return NO;
    // 还原改坞前的隐藏/锁定逻辑：隐藏连带上锁、取消隐藏连带解锁
    // （原 LCFloatingMenu FMSetAppHidden 就是这么写的）。上一批解耦后
    // 取消隐藏不清锁，没隐藏的应用也挂着锁标、还被当锁定拦启动。
    BOOL syncedLive = NO;
    SEL sel = NSSelectorFromString(@"setIsHidden:");
    SEL lockSel = NSSelectorFromString(@"setIsLocked:");
    for (id infoObj in [self liveAppInfosMatchingEntry:entry]) {
        if ([infoObj respondsToSelector:sel]) {
            @try {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(infoObj, sel, hidden);
                if ([infoObj respondsToSelector:lockSel]) {
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(infoObj, lockSel, hidden);
                }
                syncedLive = YES;
            } @catch (__unused NSException *ex) {}
        }
    }
    NSURL *metaURL = [entry.bundleURL URLByAppendingPathComponent:@"LCAppInfo.plist"];
    NSMutableDictionary *meta = [[NSDictionary dictionaryWithContentsOfURL:metaURL] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (!syncedLive || [meta[@"isHidden"] boolValue] != hidden || [meta[@"isLocked"] boolValue] != hidden) {
        meta[@"isHidden"] = @(hidden);
        meta[@"isLocked"] = @(hidden);
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:meta format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
        if (!data) return NO;
        if (![data writeToURL:metaURL options:NSDataWritingAtomic error:error]) return NO;
    }
    entry.isHidden = hidden;
    entry.isLocked = hidden;
    // 同名应用私有/共享各一份时两份一起同步，否则一份隐藏一份显示、状态来回打架。
    // 只在宿主进程里找另一份（桌面入口）；微珠坞在 guest 里由它自己遍历两份调用本方法。
    if ([self isLiveContainerHostUI] && entry.folderName.length) {
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        [candidates addObject:[[NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Applications"]
                               stringByAppendingPathComponent:entry.folderName]];
        NSURL *groupURL = LCATSendId(NSClassFromString(@"LCSharedUtils"), @"appGroupPath");
        if ([groupURL isKindOfClass:NSURL.class]) {
            [candidates addObject:[[[groupURL URLByAppendingPathComponent:@"LiveContainer/Applications"] path]
                                   stringByAppendingPathComponent:entry.folderName]];
        }
        NSString *selfCanon = LCATCanonicalPath(entry.bundleURL.path);
        for (NSString *candidate in candidates) {
            if ([LCATCanonicalPath(candidate) isEqualToString:selfCanon]) continue;
            BOOL isDir = NO;
            if (![[NSFileManager defaultManager] fileExistsAtPath:candidate isDirectory:&isDir] || !isDir) continue;
            LCATAppEntry *sibling = [LCATAppEntry new];
            sibling.bundleURL = [NSURL fileURLWithPath:candidate];
            sibling.folderName = entry.folderName;
            // 直接写另一份的内存对象与 plist，不再递归找兄弟，避免来回调用。
            BOOL siblingSynced = NO;
            for (id infoObj in [self liveAppInfosMatchingEntry:sibling]) {
                if ([infoObj respondsToSelector:sel]) {
                    @try {
                        ((void (*)(id, SEL, BOOL))objc_msgSend)(infoObj, sel, hidden);
                        if ([infoObj respondsToSelector:lockSel]) {
                            ((void (*)(id, SEL, BOOL))objc_msgSend)(infoObj, lockSel, hidden);
                        }
                        siblingSynced = YES;
                    } @catch (__unused NSException *ex) {}
                }
            }
            NSURL *siblingMetaURL = [sibling.bundleURL URLByAppendingPathComponent:@"LCAppInfo.plist"];
            NSMutableDictionary *siblingMeta = [[NSDictionary dictionaryWithContentsOfURL:siblingMetaURL] mutableCopy]
                ?: [NSMutableDictionary dictionary];
            if (!siblingSynced || [siblingMeta[@"isHidden"] boolValue] != hidden || [siblingMeta[@"isLocked"] boolValue] != hidden) {
                siblingMeta[@"isHidden"] = @(hidden);
                siblingMeta[@"isLocked"] = @(hidden);
                NSData *siblingData = [NSPropertyListSerialization dataWithPropertyList:siblingMeta
                    format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
                if (siblingData) [siblingData writeToURL:siblingMetaURL options:NSDataWritingAtomic error:nil];
            }
        }
    }
    return YES;
}

+ (BOOL)setEntry:(LCATAppEntry *)entry tweakFolder:(nullable NSString *)tweakFolder error:(NSError **)error {
    if (!entry.bundleURL) return NO;
    NSString *normalized = tweakFolder.length > 0 ? tweakFolder : nil;
    BOOL syncedLive = NO;
    SEL sel = NSSelectorFromString(@"setTweakFolder:");
    for (id infoObj in [self liveAppInfosMatchingEntry:entry]) {
        if ([infoObj respondsToSelector:sel]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(infoObj, sel, normalized);
                syncedLive = YES;
            } @catch (__unused NSException *ex) {}
        }
    }
    NSURL *metaURL = [entry.bundleURL URLByAppendingPathComponent:@"LCAppInfo.plist"];
    NSMutableDictionary *meta = [[NSDictionary dictionaryWithContentsOfURL:metaURL] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *diskVal = LCATSafeString(meta[@"LCTweakFolder"]);
    BOOL matchesDisk = (normalized == nil && diskVal.length == 0) || (normalized != nil && [diskVal isEqualToString:normalized]);
    if (!syncedLive || !matchesDisk) {
        if (normalized.length > 0) {
            meta[@"LCTweakFolder"] = normalized;
        } else {
            [meta removeObjectForKey:@"LCTweakFolder"];
        }
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:meta format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
        if (!data) return NO;
        if (![data writeToURL:metaURL options:NSDataWritingAtomic error:error]) return NO;
    }
    entry.tweakFolder = normalized;
    LCATLog(@"Updated tweakFolder=%@ for %@ (liveSync=%d)", normalized ?: @"None", entry.folderName, syncedLive);
    return YES;
}

+ (BOOL)setEntry:(LCATAppEntry *)entry jitNeeded:(BOOL)jitNeeded error:(NSError **)error {
    if (!entry.bundleURL) return NO;
    if (entry.is32Bit && !jitNeeded) {
        if (error) {
            *error = [NSError errorWithDomain:@"LCATHostBridge"
                                         code:1001
                                     userInfo:@{NSLocalizedDescriptionKey: @"32 位应用必须启用 JIT，无法关闭。"}];
        }
        return NO;
    }
    BOOL syncedLive = NO;
    SEL sel = NSSelectorFromString(@"setIsJITNeeded:");
    for (id infoObj in [self liveAppInfosMatchingEntry:entry]) {
        if ([infoObj respondsToSelector:sel]) {
            @try {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(infoObj, sel, jitNeeded);
                syncedLive = YES;
            } @catch (__unused NSException *ex) {}
        }
    }
    NSURL *metaURL = [entry.bundleURL URLByAppendingPathComponent:@"LCAppInfo.plist"];
    NSMutableDictionary *meta = [[NSDictionary dictionaryWithContentsOfURL:metaURL] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (!syncedLive || [meta[@"isJITNeeded"] boolValue] != jitNeeded) {
        meta[@"isJITNeeded"] = @(jitNeeded);
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:meta format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
        if (!data) return NO;
        if (![data writeToURL:metaURL options:NSDataWritingAtomic error:error]) return NO;
    }
    entry.isJITNeeded = jitNeeded || entry.is32Bit;
    LCATLog(@"Updated JIT=%d for %@ (liveSync=%d)", jitNeeded, entry.folderName, syncedLive);
    return YES;
}

+ (BOOL)setEntry:(LCATAppEntry *)entry jitLaunchScriptJs:(nullable NSString *)scriptJs error:(NSError **)error {
    if (!entry.bundleURL) return NO;
    NSString *normalized = scriptJs.length > 0 ? scriptJs : nil;
    BOOL syncedLive = NO;
    SEL sel = NSSelectorFromString(@"setJitLaunchScriptJs:");
    for (id infoObj in [self liveAppInfosMatchingEntry:entry]) {
        if ([infoObj respondsToSelector:sel]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(infoObj, sel, normalized);
                syncedLive = YES;
            } @catch (__unused NSException *ex) {}
        }
    }
    NSURL *metaURL = [entry.bundleURL URLByAppendingPathComponent:@"LCAppInfo.plist"];
    NSMutableDictionary *meta = [[NSDictionary dictionaryWithContentsOfURL:metaURL] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *diskVal = LCATSafeString(meta[@"jitLaunchScriptJs"]);
    BOOL matchesDisk = (normalized == nil && diskVal.length == 0) || (normalized != nil && [diskVal isEqualToString:normalized]);
    if (!syncedLive || !matchesDisk) {
        if (normalized.length > 0) {
            meta[@"jitLaunchScriptJs"] = normalized;
        } else {
            [meta removeObjectForKey:@"jitLaunchScriptJs"];
        }
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:meta format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
        if (!data) return NO;
        if (![data writeToURL:metaURL options:NSDataWritingAtomic error:error]) return NO;
    }
    entry.jitLaunchScriptJs = normalized;
    LCATLog(@"Updated jitLaunchScriptJs=%@ for %@ (liveSync=%d)", [self displayLabelForJITScript:normalized], entry.folderName, syncedLive);
    return YES;
}

+ (NSArray<NSString *> *)availableTweakFolders {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableOrderedSet<NSString *> *folders = [NSMutableOrderedSet orderedSet];
    NSMutableArray<NSURL *> *tweakRoots = [NSMutableArray array];
    NSURL *docs = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
    if (docs) [tweakRoots addObject:[docs URLByAppendingPathComponent:@"Tweaks"]];
    NSURL *groupURL = LCATSendId(NSClassFromString(@"LCSharedUtils"), @"appGroupPath");
    if (![groupURL isKindOfClass:NSURL.class]) {
        NSString *groupStr = LCATSafeString(LCATSendId(NSUserDefaults.class, @"lcAppGroupPath"));
        if (groupStr.length > 0) groupURL = [NSURL fileURLWithPath:groupStr];
    }
    if (groupURL) [tweakRoots addObject:[groupURL URLByAppendingPathComponent:@"LiveContainer/Tweaks"]];

    for (NSURL *root in tweakRoots) {
        NSArray<NSURL *> *items = [fm contentsOfDirectoryAtURL:root
                                    includingPropertiesForKeys:@[NSURLIsDirectoryKey]
                                                       options:NSDirectoryEnumerationSkipsHiddenFiles
                                                         error:nil];
        for (NSURL *u in items) {
            NSNumber *isDir = nil;
            [u getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil];
            if (isDir.boolValue && u.lastPathComponent.length > 0) {
                [folders addObject:u.lastPathComponent];
            }
        }
    }
    return [folders.array sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

// LiveContainer labels a guest app's keychain items with the data
// container folder name in the alias attribute ("alis"); deleting by that
// label across all five item classes mirrors LCUtils.removeAppKeychain
// without needing the Swift-only host API. kSecAttrAlias is macOS-only,
// so the raw "alis" key is used, same as LC's own implementation.
+ (void)removeKeychainItemsForContainerFolder:(NSString *)folder {
    if (folder.length == 0) return;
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
            @"alis": folder,
        };
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        if (status != errSecSuccess && status != errSecItemNotFound) {
            LCATLog(@"Keychain cleanup for container %@ class %@ failed: %d", folder, secClass, (int)status);
        }
    }
}

// Some installed bundles keep read-only directory modes from the IPA
// (r-x), so a plain removeItem fails midway with "you don't have
// permission to access it" (NSCocoaErrorDomain 513) even though the
// bundle sits in our own Documents. The host's native uninstall uses
// the same plain removeItem and hits the same wall; restoring owner
// write permission over the tree and retrying once fixes that class
// without touching anything outside the tree being deleted.
static void LCATMakeTreeWritable(NSURL *url) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:url.path error:nil];
    NSDirectoryEnumerator<NSURL *> *en = [fm enumeratorAtURL:url
                                   includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey]
                                                      options:0
                                                 errorHandler:nil];
    for (NSURL *child in en) {
        NSNumber *isLink = nil;
        [child getResourceValue:&isLink forKey:NSURLIsSymbolicLinkKey error:nil];
        if (isLink.boolValue) continue; // never chmod through a symlink
        NSNumber *isDir = nil;
        [child getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil];
        [fm setAttributes:@{NSFilePosixPermissions: isDir.boolValue ? @0755 : @0644}
             ofItemAtPath:child.path error:nil];
    }
}

static BOOL LCATRemoveTreeWithRetry(NSURL *url, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:url.path]) return YES;
    NSError *firstError = nil;
    if ([fm removeItemAtURL:url error:&firstError]) return YES;
    LCATMakeTreeWritable(url);
    NSError *retryError = nil;
    if ([fm removeItemAtURL:url error:&retryError]) return YES;
    if (error) *error = retryError ?: firstError;
    return NO;
}

+ (BOOL)uninstallEntry:(LCATAppEntry *)entry deleteContainers:(BOOL)deleteContainers error:(NSError **)error {
    if (!entry.bundleURL || entry.isShared) {
        if (error && entry.isShared) {
            *error = [NSError errorWithDomain:@"LCATHostBridge" code:1003
                userInfo:@{NSLocalizedDescriptionKey: @"共享应用不在主题桌面卸载，请到原版列表长按该应用卸载，或先在应用设置里移回私有再卸载。"}];
        }
        return NO;
    }
    // A guest still running (multitask window, or classic single-task
    // current guest) has its executable mapped from this bundle;
    // deleting under it fails with a bare permission error. Name the
    // real cause up front instead. Identity keys mirror the dock
    // inventory dict isRunningGuest: expects.
    NSMutableSet<NSString *> *containerFolders = [NSMutableSet set];
    if (entry.dataUUID.length > 0) [containerFolders addObject:entry.dataUUID];
    for (NSDictionary *c in entry.containers) {
        NSString *folder = [c isKindOfClass:NSDictionary.class] ? LCATSafeString(c[@"folderName"]) : nil;
        if (folder.length > 0) [containerFolders addObject:folder];
    }
    for (NSString *uuid in containerFolders) {
        NSDictionary *guest = @{@"path": entry.folderName ?: @"",
                                @"uuid": uuid,
                                @"folder": entry.bundleURL.path ?: @""};
        if ([LCOrbitMultitask isRunningGuest:guest]) {
            if (error) {
                *error = [NSError errorWithDomain:@"LCATHostBridge" code:1004
                    userInfo:@{NSLocalizedDescriptionKey: @"该应用正在运行，先在多任务切换器里关闭它（或完全退出 LiveContainer 重开），再卸载。"}];
            }
            return NO;
        }
    }
    NSError *removeError = nil;
    if (!LCATRemoveTreeWithRetry(entry.bundleURL, &removeError)) {
        if (error) {
            NSString *detail = removeError.localizedDescription ?: @"删除失败";
            *error = [NSError errorWithDomain:@"LCATHostBridge" code:1005
                userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"%@\n\n若该应用刚运行过，先关闭它并完全退出 LiveContainer 重开再卸载；仍失败可到原版列表长按该应用卸载。", detail]}];
        }
        return NO;
    }
    if (deleteContainers) {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *docs = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
        NSURL *dataRoot = [docs URLByAppendingPathComponent:@"Data/Application"];
        NSMutableSet<NSString *> *cleanedFolders = [NSMutableSet set];
        NSMutableArray<NSString *> *failedFolders = [NSMutableArray array];
        for (NSDictionary *c in entry.containers) {
            NSString *folder = [c isKindOfClass:NSDictionary.class] ? LCATSafeString(c[@"folderName"]) : nil;
            if (folder.length > 0 && LCATIsSafeRelativePath(folder)) {
                if (!LCATRemoveTreeWithRetry([dataRoot URLByAppendingPathComponent:folder], nil)) {
                    [failedFolders addObject:folder];
                }
                [self removeKeychainItemsForContainerFolder:folder];
                [cleanedFolders addObject:folder];
            }
        }
        // The active data UUID may not be listed in containers; its
        // keychain label still belongs to this app's deleted data.
        if (entry.dataUUID.length > 0 && LCATIsSafeRelativePath(entry.dataUUID) &&
            ![cleanedFolders containsObject:entry.dataUUID]) {
            [self removeKeychainItemsForContainerFolder:entry.dataUUID];
        }
        if (failedFolders.count > 0 && error) {
            // Bundle is already gone; report partial success through
            // the error out-param so the caller can say so instead of
            // silently leaving data behind.
            *error = [NSError errorWithDomain:@"LCATHostBridge" code:1006
                userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"应用已卸载，但数据目录删除失败：%@。完全退出 LiveContainer 重开后，可在文件 App 的 LiveContainer/Documents/Data/Application 里手动删除同名文件夹。",
                        [failedFolders componentsJoinedByString:@"、"]]}];
        }
    }
    return YES;
}

+ (void)syncCustomSortOrderToLiveContainerIfEnabled:(NSArray<LCATAppEntry *> *)orderedEntries {
    NSUserDefaults *group = [self appGroupDefaults];
    if (!group) return;
    if (![[group stringForKey:@"LCAppSortType"] isEqualToString:@"custom"]) return;
    NSMutableArray<NSString *> *nativeOrder = [NSMutableArray arrayWithCapacity:orderedEntries.count];
    for (LCATAppEntry *e in orderedEntries) {
        if (e.bundleId.length > 0 && e.folderName.length > 0) {
            [nativeOrder addObject:[NSString stringWithFormat:@"%@:%@", e.bundleId, e.folderName]];
        }
    }
    [group setObject:nativeOrder forKey:@"LCCustomSortOrder"];
}

+ (nullable NSString *)resolvedContainerFolderForEntry:(LCATAppEntry *)entry explicitUUID:(nullable NSString *)containerUUID {
    if (containerUUID.length > 0 && LCATIsSafeRelativePath(containerUUID)) return containerUUID;
    if (entry.dataUUID.length > 0 && LCATIsSafeRelativePath(entry.dataUUID)) return entry.dataUUID;
    for (NSDictionary *c in entry.containers) {
        if (![c isKindOfClass:NSDictionary.class]) continue;
        NSString *folder = LCATSafeString(c[@"folderName"]);
        if (folder.length > 0 && LCATIsSafeRelativePath(folder)) return folder;
    }
    return nil;
}

// Standalone (no host bridge) fallbacks synced from LCAnimeTheme
// v1.4.2/v1.4.3 items 2-3. LCBuiltInThemeHostBridge is deliberately not
// implemented or consulted here; these always run the independent path.

+ (id _Nullable)standaloneAppInfoForEntry:(LCATAppEntry *)entry {
    if (!entry.bundleURL.path.length) return nil;
    Class cls = NSClassFromString(@"LCAppInfo");
    if (!cls) return nil;
    id infoObj = [cls alloc];
    SEL initSel = NSSelectorFromString(@"initWithBundlePath:");
    if (![infoObj respondsToSelector:initSel]) return nil;
    infoObj = ((id (*)(id, SEL, id))objc_msgSend)(infoObj, initSel, entry.bundleURL.path);
    if (!infoObj) return nil;
    SEL sharedSel = NSSelectorFromString(@"setIsShared:");
    if ([infoObj respondsToSelector:sharedSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(infoObj, sharedSel, entry.isShared);
    }
    return infoObj;
}

+ (void)promptStandaloneIconStyleFromPresenter:(UIViewController *)presenter
                                    completion:(void (^)(NSInteger style))completion {
    if (@available(iOS 18.0, *)) {
        NSString *title = [self localizedHostStringForKey:@"lc.appList.generatedIconStyleSelector.title" fallback:@"选择图标样式"];
        NSString *lightTitle = [self localizedHostStringForKey:@"lc.appList.generatedIconStyleSelector.light" fallback:@"浅色"];
        NSString *darkTitle = [self localizedHostStringForKey:@"lc.appList.generatedIconStyleSelector.dark" fallback:@"深色"];
        NSString *origTitle = [self localizedHostStringForKey:@"lc.appList.generatedIconStyleSelector.original" fallback:@"原始"];
        NSString *cancelTitle = [self localizedHostStringForKey:@"lc.common.cancel" fallback:@"取消"];
        LCATGlassAlertController *al = [LCATGlassAlertController alertControllerWithTitle:title message:nil preferredStyle:LCATGlassAlertStyleAlert];
        [al addAction:[LCATGlassAlertAction actionWithTitle:lightTitle style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) { completion(0); }]];
        [al addAction:[LCATGlassAlertAction actionWithTitle:darkTitle style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) { completion(1); }]];
        [al addAction:[LCATGlassAlertAction actionWithTitle:origTitle style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *a) { completion(-1); }]];
        [al addAction:[LCATGlassAlertAction actionWithTitle:cancelTitle style:LCATGlassAlertActionStyleCancel handler:nil]];
        [presenter presentViewController:al animated:YES completion:nil];
    } else {
        completion(0);
    }
}

+ (void)saveAppIconForEntry:(LCATAppEntry *)entry
         fromViewController:(UIViewController *)presenter
            completionError:(nullable void (^)(NSString * _Nullable errorMessage))completionError {
    if (!entry) return;
    [self promptStandaloneIconStyleFromPresenter:presenter completion:^(NSInteger style) {
        id infoObj = [self standaloneAppInfoForEntry:entry];
        SEL genSel = NSSelectorFromString(@"generateLiveContainerWrappedIconWithStyle:");
        if (!infoObj || ![infoObj respondsToSelector:genSel]) {
            if (completionError) completionError(@"无法读取应用信息，请切回原版列表尝试。");
            return;
        }
        UIImage *img = ((id (*)(id, SEL, NSInteger))objc_msgSend)(infoObj, genSel, style);
        NSData *pngData = img ? UIImagePNGRepresentation(img) : nil;
        if (!pngData.length) {
            if (completionError) completionError(@"生成应用图标失败。");
            return;
        }
        NSURL *tmpDir = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
        NSError *err = nil;
        if (![NSFileManager.defaultManager createDirectoryAtURL:tmpDir withIntermediateDirectories:YES attributes:nil error:&err]) {
            if (completionError) completionError(err.localizedDescription);
            return;
        }
        NSString *safeName = [(entry.originalName.length ? entry.originalName : @"App") stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
        NSURL *fileURL = [tmpDir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@ Icon.png", safeName]];
        if (![pngData writeToURL:fileURL options:NSDataWritingAtomic error:&err]) {
            [NSFileManager.defaultManager removeItemAtURL:tmpDir error:nil];
            if (completionError) completionError(err.localizedDescription);
            return;
        }
        if (!presenter.viewIfLoaded.window || presenter.presentedViewController) {
            [NSFileManager.defaultManager removeItemAtURL:tmpDir error:nil];
            return;
        }
        LCATStandaloneExportDelegate *del = [LCATStandaloneExportDelegate new];
        del.tempDirectoryURL = tmpDir;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[fileURL] asCopy:YES];
        picker.delegate = del;
        picker.presentationController.delegate = del;
        objc_setAssociatedObject(picker, kLCATExportDelegateAssocKey, del, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [presenter presentViewController:picker animated:YES completion:nil];
    }];
}

+ (void)createAppClipForEntry:(LCATAppEntry *)entry
                containerUUID:(nullable NSString *)containerUUID
           fromViewController:(UIViewController *)presenter
              completionError:(nullable void (^)(NSString * _Nullable errorMessage))completionError {
    if (!entry) return;
    NSString *resolvedContainer = [self resolvedContainerFolderForEntry:entry explicitUUID:containerUUID];
    [self promptStandaloneIconStyleFromPresenter:presenter completion:^(NSInteger style) {
        id infoObj = [self standaloneAppInfoForEntry:entry];
        SEL clipSel = NSSelectorFromString(@"generateWebClipConfigWithContainerId:iconStyle:");
        if (!infoObj || ![infoObj respondsToSelector:clipSel]) {
            if (completionError) completionError(@"无法生成应用剪辑描述文件，请切回原版列表尝试。");
            return;
        }
        NSDictionary *profile = ((id (*)(id, SEL, id, NSInteger))objc_msgSend)(infoObj, clipSel, resolvedContainer, style);
        if (![profile isKindOfClass:NSDictionary.class]) {
            if (completionError) completionError(@"生成应用剪辑配置失败。");
            return;
        }
        NSError *err = nil;
        NSData *plistData = [NSPropertyListSerialization dataWithPropertyList:profile format:NSPropertyListXMLFormat_v1_0 options:0 error:&err];
        if (!plistData.length) {
            if (completionError) completionError(err.localizedDescription ?: @"编码配置失败。");
            return;
        }
        NSString *b64 = [plistData base64EncodedStringWithOptions:0];
        NSURL *dataURL = [NSURL URLWithString:[@"data:application/x-apple-aspen-config;base64," stringByAppendingString:b64]];
        if (!dataURL) {
            if (completionError) completionError(@"构造描述文件链接失败。");
            return;
        }
        // SafariServices is not linked into this dylib; load it on demand
        // instead of adding a link dependency for this one presentation.
        dlopen("/System/Library/Frameworks/SafariServices.framework/SafariServices", RTLD_NOW);
        Class safariCls = NSClassFromString(@"SFSafariViewController");
        SEL initSel = NSSelectorFromString(@"initWithURL:");
        if (!safariCls || ![safariCls instancesRespondToSelector:initSel]) {
            if (completionError) completionError(@"无法打开 Safari 安装描述文件，请切回原版列表尝试。");
            return;
        }
        UIViewController *safari = ((id (*)(id, SEL, id))objc_msgSend)([safariCls alloc], initSel, dataURL);
        if (!safari) {
            if (completionError) completionError(@"无法打开 Safari 安装描述文件，请切回原版列表尝试。");
            return;
        }
        [presenter presentViewController:safari animated:YES completion:nil];
    }];
}

+ (nullable NSURL *)dataFolderURLForEntry:(LCATAppEntry *)entry containerUUID:(nullable NSString *)containerUUID {
    if (!entry) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *folder = [self resolvedContainerFolderForEntry:entry explicitUUID:containerUUID];
    if (entry.isShared) {
        NSURL *groupURL = LCATSendId(NSClassFromString(@"LCSharedUtils"), @"appGroupPath");
        if (![groupURL isKindOfClass:NSURL.class]) {
            NSString *groupStr = LCATSafeString(LCATSendId(NSUserDefaults.class, @"lcAppGroupPath"));
            if (groupStr.length > 0) groupURL = [NSURL fileURLWithPath:groupStr];
        }
        if (!groupURL) {
            groupURL = [fm containerURLForSecurityApplicationGroupIdentifier:@"group.com.SideStore.SideStore"];
        }
        if (!groupURL) return nil;
        NSURL *dataRoot = [groupURL URLByAppendingPathComponent:@"LiveContainer/Data/Application"];
        return folder.length ? [dataRoot URLByAppendingPathComponent:folder] : dataRoot;
    } else {
        NSURL *docs = [fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].lastObject;
        if (!docs) return nil;
        NSURL *dataRoot = [docs URLByAppendingPathComponent:@"Data/Application"];
        return folder.length ? [dataRoot URLByAppendingPathComponent:folder] : dataRoot;
    }
}

+ (void)openDataFolderForEntry:(LCATAppEntry *)entry
                 containerUUID:(nullable NSString *)containerUUID
                    completion:(nullable void (^)(BOOL opened, NSString * _Nullable message, NSString * _Nullable folderPath))completion {
    if (!entry) {
        if (completion) completion(NO, @"无效的应用条目", nil);
        return;
    }
    NSURL *folderURL = [self dataFolderURLForEntry:entry containerUUID:containerUUID];
    NSString *folderPath = folderURL.path;
    if (folderPath.length == 0) {
        if (completion) completion(NO, @"未找到该应用的数据容器目录，请先启动一次应用生成数据容器。", nil);
        return;
    }
    if (entry.isShared) {
        // Matches upstream LiveContainer behavior: Files app's shareddocuments:// only opens private Documents/.
        if (completion) completion(NO, @"该应用为共享应用，其数据位于 App Group 容器内，iOS「文件」无法直接通过快捷链接跳转。您可以复制路径或在原版列表将其转为私有应用。", folderPath);
        return;
    }
    if (![NSFileManager.defaultManager fileExistsAtPath:folderPath]) {
        [NSFileManager.defaultManager createDirectoryAtPath:folderPath withIntermediateDirectories:YES attributes:nil error:nil];
    }
    NSString *encodedPath = [folderPath stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: folderPath;
    NSURL *filesURL = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:encodedPath]];
    if (!filesURL) {
        if (completion) completion(NO, @"无法构造「文件」App 跳转链接。", folderPath);
        return;
    }
    LCATLog(@"Opening app data folder in Files app");
    [UIApplication.sharedApplication openURL:filesURL options:@{} completionHandler:^(BOOL success) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(success, success ? nil : @"未能拉起系统「文件」App，请确认已安装系统「文件」应用。", folderPath);
            }
        });
    }];
}

+ (void)openAppBundleFolderForEntry:(LCATAppEntry *)entry
                         completion:(nullable void (^)(BOOL opened, NSString * _Nullable message, NSString * _Nullable folderPath))completion {
    if (!entry || !entry.bundleURL.path.length) {
        if (completion) completion(NO, @"未找到应用包目录", nil);
        return;
    }
    NSString *path = entry.bundleURL.path;
    if (entry.isShared) {
        if (completion) completion(NO, @"该应用为共享应用，应用包位于 App Group 沙盒中，iOS「文件」不支持直接跳转。您可复制目录路径查看。", path);
        return;
    }
    NSString *encoded = [path stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: path;
    NSURL *filesURL = [NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:encoded]];
    if (!filesURL) {
        if (completion) completion(NO, @"无法构造跳转链接", path);
        return;
    }
    [UIApplication.sharedApplication openURL:filesURL options:@{} completionHandler:^(BOOL success) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(success, success ? nil : @"未能打开系统「文件」App。", path);
        });
    }];
}

+ (nullable NSString *)launchURLStringForEntry:(LCATAppEntry *)entry
                                 containerUUID:(nullable NSString *)containerUUID
                                      forceJIT:(nullable NSNumber *)forceJIT {
    if (!entry || entry.folderName.length == 0) return nil;
    NSString *scheme = [self appUrlScheme];
    if (scheme.length == 0) return nil;
    NSURLComponents *comp = [NSURLComponents new];
    comp.scheme = scheme;
    comp.host = @"livecontainer-launch";
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray arrayWithObject:[NSURLQueryItem queryItemWithName:@"bundle-name" value:entry.folderName]];
    NSString *uuid = containerUUID.length ? containerUUID : entry.dataUUID;
    if (uuid.length > 0) [items addObject:[NSURLQueryItem queryItemWithName:@"container-folder-name" value:uuid]];
    if (forceJIT != nil) [items addObject:[NSURLQueryItem queryItemWithName:@"jit" value:forceJIT.boolValue ? @"true" : @"false"]];
    comp.queryItems = items;
    return comp.URL.absoluteString;
}

+ (nullable NSDate *)provisioningExpirationDate {
    static NSDate *cachedDate = nil;
    static BOOL didRead = NO;
    if (didRead) return cachedDate;
    didRead = YES;

    NSString *profilePath = [NSBundle.mainBundle pathForResource:@"embedded" ofType:@"mobileprovision"];
    if (profilePath.length == 0) return nil;
    NSData *raw = [NSData dataWithContentsOfFile:profilePath];
    if (raw.length < 32) return nil;

    NSData *startTag = [@"<plist" dataUsingEncoding:NSASCIIStringEncoding];
    NSData *endTag = [@"</plist>" dataUsingEncoding:NSASCIIStringEncoding];
    NSRange startRange = [raw rangeOfData:startTag options:0 range:NSMakeRange(0, raw.length)];
    if (startRange.location == NSNotFound) return nil;
    NSRange endRange = [raw rangeOfData:endTag options:0 range:NSMakeRange(startRange.location, raw.length - startRange.location)];
    if (endRange.location == NSNotFound) return nil;

    NSData *plistData = [raw subdataWithRange:NSMakeRange(startRange.location, NSMaxRange(endRange) - startRange.location)];
    NSDictionary *dict = [NSPropertyListSerialization propertyListWithData:plistData options:0 format:NULL error:nil];
    if ([dict isKindOfClass:NSDictionary.class] && [dict[@"ExpirationDate"] isKindOfClass:NSDate.class]) {
        cachedDate = dict[@"ExpirationDate"];
    }
    return cachedDate;
}

+ (NSString *)compactStatusSummaryString {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];

    // Free storage
    NSURL *home = [NSURL fileURLWithPath:NSHomeDirectory()];
    NSNumber *avail = nil;
    if ([home getResourceValue:&avail forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil] && avail) {
        double gb = avail.doubleValue / (1000.0 * 1000.0 * 1000.0);
        [parts addObject:[NSString stringWithFormat:@"余 %.1fGB", gb]];
    }

    // Provisioning / signing certificate expiry countdown
    NSDate *exp = [self provisioningExpirationDate];
    if (exp) {
        NSTimeInterval left = [exp timeIntervalSinceNow];
        if (left <= 0) {
            [parts addObject:@"签名已过期"];
        } else if (left < 86400.0) {
            NSInteger hrs = MAX(1, (NSInteger)floor(left / 3600.0));
            [parts addObject:[NSString stringWithFormat:@"证书剩 %ldh", (long)hrs]];
        } else {
            NSInteger days = (NSInteger)ceil(left / 86400.0);
            [parts addObject:[NSString stringWithFormat:@"证书剩 %ld天", (long)days]];
        }
    }

    if (parts.count == 0) {
        return [NSString stringWithFormat:@"LC %@", [self detectedLiveContainerVersion]];
    }
    return [parts componentsJoinedByString:@" · "];
}

static BOOL LCATViewHasMultitaskGuest(UIView *view, NSUInteger depth) {
    if (!view || view.hidden || view.alpha < 0.01 || depth > 8) return NO;
    NSString *clsName = NSStringFromClass(view.class);
    if ([clsName containsString:@"VirtualWindowsHost"] ||
        [clsName containsString:@"DecoratedAppScene"] ||
        [clsName containsString:@"AppSceneView"]) {
        if (view.subviews.count > 0 && !CGRectIsEmpty(view.bounds)) {
            return YES;
        }
    }
    for (UIView *sub in view.subviews) {
        if (LCATViewHasMultitaskGuest(sub, depth + 1)) return YES;
    }
    return NO;
}

+ (BOOL)isMultitaskGuestVisibleInWindow:(nullable UIWindow *)window {
    if (!window) return NO;
    return LCATViewHasMultitaskGuest(window.rootViewController.view, 0);
}


@end
