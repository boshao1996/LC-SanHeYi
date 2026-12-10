#import "LCATCommon.h"
#import <dlfcn.h>
#import <unistd.h>
#import <math.h>

NSString *const LCATGitHubRepo = @"123huaiyy/LCAnimeTheme";
NSString *const LCATSettingsDidChangeNotification = @"LCATSettingsDidChangeNotification";
NSString *const LCATGameConfigsDidChangeNotification = @"LCATGameConfigsDidChangeNotification";
NSString *const LCATPrepareForGameLaunchNotification = @"LCATPrepareForGameLaunchNotification";

NSString *LCATSupportDirectory(void) {
    NSURL *base = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    if (!base) base = [NSURL fileURLWithPath:NSTemporaryDirectory()];
    NSURL *dir = [base URLByAppendingPathComponent:@"LCAnimeTheme" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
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
    NSURL *lib = [NSFileManager.defaultManager URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject;
    if (!lib) lib = [NSURL fileURLWithPath:NSTemporaryDirectory()];
    return [lib URLByAppendingPathComponent:@"Logs/LCAnimeTheme.log"].path;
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

BOOL LCATIsAllowedThemePackExtension(NSString *ext) {
    if (![ext isKindOfClass:NSString.class] || ext.length == 0) return NO;
    static NSSet<NSString *> *allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        allowed = [NSSet setWithArray:@[
            @"json", @"png", @"jpg", @"jpeg", @"heic", @"gif",
            @"mp4", @"mov", @"ttf", @"otf", @"mp3", @"aac", @"wav", @"m4a"
        ]];
    });
    return [allowed containsObject:ext.lowercaseString];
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

NSString *LCATFormatHexRGB(double r, double g, double b) {
    unsigned ri = (unsigned)llround(LCATClamp(r, 0.0, 1.0) * 255.0);
    unsigned gi = (unsigned)llround(LCATClamp(g, 0.0, 1.0) * 255.0);
    unsigned bi = (unsigned)llround(LCATClamp(b, 0.0, 1.0) * 255.0);
    return [NSString stringWithFormat:@"#%02X%02X%02X", ri, gi, bi];
}

static double LCATLinearizeChannel(double c) {
    c = LCATClamp(c, 0.0, 1.0);
    return c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4);
}

double LCATRelativeLuminance(double r, double g, double b) {
    return 0.2126 * LCATLinearizeChannel(r) + 0.7152 * LCATLinearizeChannel(g) + 0.0722 * LCATLinearizeChannel(b);
}

double LCATContrastRatio(double l1, double l2) {
    double hi = MAX(l1, l2);
    double lo = MIN(l1, l2);
    return (hi + 0.05) / (lo + 0.05);
}
