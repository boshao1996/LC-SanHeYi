#import "LCATCommon.h"
#import <dlfcn.h>
#import <unistd.h>
#import <sys/stat.h>
#import <math.h>

NSString *const LCATSettingsDidChangeNotification = @"LCATSettingsDidChangeNotification";
NSString *const LCATGameConfigsDidChangeNotification = @"LCATGameConfigsDidChangeNotification";
NSString *const LCATPrepareForGameLaunchNotification = @"LCATPrepareForGameLaunchNotification";

// 插件数据统一收进 Documents/LC-SanHeYi/（大哥定）：主题数据在
// LC-SanHeYi/LCAnimeTheme，旧 Application Support/LCAnimeTheme
// 首次访问时整体迁入（新目录已有同名文件不覆盖），settings.json
// 里指向旧目录的绝对路径同步改写，背景图/字体不丢。
// 同名子目录（Backgrounds/Fonts/Games 等）必须递归合并：新目录先被
// 建出同名空子目录时只跳过会让旧文件永久孤儿在旧目录、背景/字体丢失。
// 同名文件仍不覆盖新目录那份。返回旧目录是否已搬空。
static BOOL LCATMergeLegacyDirectory(NSString *from, NSString *to) {
    NSFileManager *fm = NSFileManager.defaultManager;
    struct stat st;
    if (lstat(from.fileSystemRepresentation, &st) != 0 || !S_ISDIR(st.st_mode))
        return NO;
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    BOOL complete = YES;
    for (NSString *name in [fm contentsOfDirectoryAtPath:from error:nil] ?: @[]) {
        NSString *src = [from stringByAppendingPathComponent:name];
        NSString *dst = [to stringByAppendingPathComponent:name];
        struct stat srcSt, dstSt;
        BOOL srcIsDir = lstat(src.fileSystemRepresentation, &srcSt) == 0 &&
                        S_ISDIR(srcSt.st_mode);
        BOOL dstExists = lstat(dst.fileSystemRepresentation, &dstSt) == 0;
        if (srcIsDir && dstExists && S_ISDIR(dstSt.st_mode)) {
            if (!LCATMergeLegacyDirectory(src, dst)) complete = NO;
            else [fm removeItemAtPath:src error:nil];
            continue;
        }
        if (dstExists) { complete = NO; continue; }
        if (![fm moveItemAtPath:src toPath:dst error:nil]) complete = NO;
    }
    return complete &&
           [fm contentsOfDirectoryAtPath:from error:nil].count == 0;
}

static void LCATMigrateLegacySupportDirectory(NSString *dir) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *base = [fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        NSString *legacy = [base URLByAppendingPathComponent:@"LCAnimeTheme" isDirectory:YES].path;
        BOOL isDir = NO;
        if (!legacy.length || [legacy isEqualToString:dir] ||
            ![fm fileExistsAtPath:legacy isDirectory:&isDir] || !isDir) return;
        BOOL complete = LCATMergeLegacyDirectory(legacy, dir);
        NSString *settings = [dir stringByAppendingPathComponent:@"settings.json"];
        NSString *text = [NSString stringWithContentsOfFile:settings encoding:NSUTF8StringEncoding error:nil];
        if ([text containsString:legacy]) {
            [[text stringByReplacingOccurrencesOfString:legacy withString:dir]
                writeToFile:settings atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        if (complete && [fm contentsOfDirectoryAtPath:legacy error:nil].count == 0)
            [fm removeItemAtPath:legacy error:nil];
    });
}

NSString *LCATSupportDirectory(void) {
    NSURL *base = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    if (!base) base = [NSURL fileURLWithPath:NSTemporaryDirectory()];
    NSURL *dir = [base URLByAppendingPathComponent:@"LC-SanHeYi/LCAnimeTheme" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    LCATMigrateLegacySupportDirectory(dir.path);
    return dir.path;
}

NSString *LCATSubdirectory(NSString *relativePath) {
    NSString *base = LCATSupportDirectory();
    if (!LCATIsSafeRelativePath(relativePath)) return base;
    NSString *full = [base stringByAppendingPathComponent:relativePath];
    [NSFileManager.defaultManager createDirectoryAtPath:full withIntermediateDirectories:YES attributes:nil error:nil];
    return full;
}

NSString *LCATLogFilePath(void) {
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    if (!docs) docs = [NSURL fileURLWithPath:NSTemporaryDirectory()];
    return [docs URLByAppendingPathComponent:@"LC-SanHeYi/logs/LCAnimeTheme.log"].path;
}

void LCATLog(NSString *format, ...) {
    if (!format) return;
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[LCAnimeTheme] %@", msg);

    static dispatch_queue_t logQueue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        logQueue = dispatch_queue_create("com.lcanimetheme.log", DISPATCH_QUEUE_SERIAL);
    });
    NSString *line = [NSString stringWithFormat:@"%@ [pid=%d] %@\n", NSDate.date, getpid(), msg];
    dispatch_async(logQueue, ^{
        NSString *path = LCATLogFilePath();
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        if (!data) return;
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        if (!attrs || [attrs fileSize] > 131072) {
            [data writeToFile:path atomically:YES];
            return;
        }
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) {
            [data writeToFile:path atomically:YES];
            return;
        }
        @try {
            [fh seekToEndOfFile];
            [fh writeData:data];
            [fh closeFile];
        } @catch (__unused NSException *ex) {}
    });
}

NSString *LCATLoadedDylibName(void) {
    Dl_info info;
    if (dladdr((const void *)&LCATLoadedDylibName, &info) && info.dli_fname) {
        return [NSString stringWithUTF8String:info.dli_fname].lastPathComponent ?: @"LCAnimeTheme.dylib";
    }
    return @"LCAnimeTheme.dylib";
}

void LCATMakeTreeOwnerWritable(NSString *path) {
    if (![path isKindOfClass:NSString.class] || path.length == 0) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *all = [NSMutableArray arrayWithObject:path];
    NSDirectoryEnumerator<NSString *> *en = [fm enumeratorAtPath:path];
    for (NSString *rel in en) {
        [all addObject:[path stringByAppendingPathComponent:rel]];
    }
    // Parent needs owner-write too, or the top item itself cannot unlink.
    NSString *parent = path.stringByDeletingLastPathComponent;
    if (parent.length) [all addObject:parent];
    for (NSString *p in all) {
        // lstat, not attributesOfItemAtPath: never follow a symlink out
        // of the bundle (shared-tweak links) when chmodding.
        struct stat st;
        if (lstat(p.fileSystemRepresentation, &st) != 0) continue;
        if (S_ISLNK(st.st_mode)) continue;
        mode_t want = (st.st_mode & 07777) | (S_ISDIR(st.st_mode) ? 0700 : 0600);
        if (want != (st.st_mode & 07777)) {
            chmod(p.fileSystemRepresentation, want);
        }
    }
}

BOOL LCATRemoveItemForcefully(NSString *path, NSError **error) {
    if (![path isKindOfClass:NSString.class] || path.length == 0) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError
                                            userInfo:@{NSLocalizedDescriptionKey: @"路径为空，无法删除。"}];
        return NO;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    // Stale list entry (already deleted elsewhere): nothing to remove.
    if (![fm fileExistsAtPath:path]) return YES;
    NSError *firstError = nil;
    if ([fm removeItemAtPath:path error:&firstError]) return YES;
    if (![fm fileExistsAtPath:path]) return YES;
    // Read-only bundle contents (0555/0444 from the IPA) block unlinking
    // children; make the tree owner-writable and retry once.
    LCATMakeTreeOwnerWritable(path);
    NSError *retryError = nil;
    if ([fm removeItemAtPath:path error:&retryError]) return YES;
    if (![fm fileExistsAtPath:path]) return YES;
    if (error) *error = retryError ?: firstError;
    return NO;
}

BOOL LCATIsSafeRelativePath(NSString *path) {
    if (![path isKindOfClass:NSString.class] || path.length == 0 || path.length > 260) return NO;
    if ([path hasPrefix:@"/"] || [path hasPrefix:@"~"]) return NO;
    if ([path rangeOfString:@"\\"].location != NSNotFound) return NO;
    if ([path rangeOfString:@":"].location != NSNotFound) return NO;
    if ([path rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    for (NSString *part in parts) {
        if (part.length == 0 || [part isEqualToString:@"."] || [part isEqualToString:@".."]) return NO;
    }
    return YES;
}

NSString *LCATSanitizeFolderKey(NSString *rawKey) {
    if (![rawKey isKindOfClass:NSString.class] || rawKey.length == 0) return @"unknown";
    NSMutableString *out = [NSMutableString stringWithCapacity:rawKey.length];
    NSCharacterSet *safe = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    for (NSUInteger i = 0; i < rawKey.length && out.length < 96; i++) {
        unichar ch = [rawKey characterAtIndex:i];
        if ([safe characterIsMember:ch]) {
            [out appendFormat:@"%C", ch];
        } else {
            [out appendString:@"_"];
        }
    }
    if (out.length == 0 || [out isEqualToString:@"."] || [out isEqualToString:@".."]) return @"app_item";
    return out;
}

NSComparisonResult LCATCompareVersions(NSString *a, NSString *b) {
    NSString *cleanA = [a stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"vV \t\r\n"]];
    NSString *cleanB = [b stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"vV \t\r\n"]];
    NSArray<NSString *> *pa = [cleanA componentsSeparatedByString:@"."];
    NSArray<NSString *> *pb = [cleanB componentsSeparatedByString:@"."];
    NSUInteger count = MAX(pa.count, pb.count);
    for (NSUInteger i = 0; i < count; i++) {
        NSInteger va = i < pa.count ? pa[i].integerValue : 0;
        NSInteger vb = i < pb.count ? pb[i].integerValue : 0;
        if (va < vb) return NSOrderedAscending;
        if (va > vb) return NSOrderedDescending;
    }
    return NSOrderedSame;
}

BOOL LCATParseHexRGB(NSString *hex, double *rOut, double *gOut, double *bOut, double *aOut) {
    if (![hex isKindOfClass:NSString.class]) return NO;
    NSString *s = [hex stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([s hasPrefix:@"#"]) s = [s substringFromIndex:1];
    if (s.length != 6 && s.length != 8) return NO;
    unsigned long long val = 0;
    NSScanner *scanner = [NSScanner scannerWithString:s];
    if (![scanner scanHexLongLong:&val] || !scanner.isAtEnd) return NO;
    double r, g, b, a = 1.0;
    if (s.length == 6) {
        r = ((val >> 16) & 0xFF) / 255.0;
        g = ((val >> 8) & 0xFF) / 255.0;
        b = (val & 0xFF) / 255.0;
    } else {
        r = ((val >> 24) & 0xFF) / 255.0;
        g = ((val >> 16) & 0xFF) / 255.0;
        b = ((val >> 8) & 0xFF) / 255.0;
        a = (val & 0xFF) / 255.0;
    }
    if (rOut) *rOut = r;
    if (gOut) *gOut = g;
    if (bOut) *bOut = b;
    if (aOut) *aOut = a;
    return YES;
}

static double LCATLinearizeChannel(double c) {
    c = LCATClamp(c, 0.0, 1.0);
    return c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4);
}

double LCATRelativeLuminance(double r, double g, double b) {
    return 0.2126 * LCATLinearizeChannel(r) + 0.7152 * LCATLinearizeChannel(g) + 0.0722 * LCATLinearizeChannel(b);
}

NSString *LCATFormatHexRGB(double r, double g, double b) {
    unsigned ri = (unsigned)llround(LCATClamp(r, 0.0, 1.0) * 255.0);
    unsigned gi = (unsigned)llround(LCATClamp(g, 0.0, 1.0) * 255.0);
    unsigned bi = (unsigned)llround(LCATClamp(b, 0.0, 1.0) * 255.0);
    return [NSString stringWithFormat:@"#%02X%02X%02X", ri, gi, bi];
}



