// LC-SanHeYi — download progress UI abandoned; inert stubs only.
#import "LCDownloadProgressUI.h"

NSString * const LCDownloadProgressDidChangeNotification =
    @"LCDownloadProgressDidChangeNotification";

@implementation LCDownloadRingView
@end

@implementation LCDownloadProgressManager
+ (instancetype)sharedManager {
    static LCDownloadProgressManager *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[self alloc] init]; });
    return inst;
}
- (void)noteInstallStartedBundleID:(nullable NSString *)bundleID
                              name:(nullable NSString *)name
                           iconURL:(nullable NSURL *)iconURL {
    (void)bundleID; (void)name; (void)iconURL;
}
- (nullable NSString *)activeBundleID { return nil; }
- (nullable NSString *)activeName { return nil; }
- (LCDownloadPhase)activePhase { return LCDownloadPhaseNone; }
- (double)progress { return -1; }
- (BOOL)paused { return NO; }
- (NSString *)statusText { return @""; }
- (NSString *)sizeText { return @""; }
- (LCDownloadPhase)phaseForBundleID:(nullable NSString *)bundleID {
    (void)bundleID;
    return LCDownloadPhaseNone;
}
- (void)togglePause {}
- (void)cancel {}
@end

