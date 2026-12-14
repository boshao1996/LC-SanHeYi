// LC-SanHeYi — download progress (card ring + bottom capsule).
// NOT a transplant: no host class is hooked. The host owns the
// transfer and shows ring + capsule on its own tabs; plugin pages
// cover the host capsule and their cards never changed, so the
// same visual effect is reproduced there using this plugin's own
// original download-bar watch approach (the LCDownloadBar* watch
// in LCUpdaterService): poll the host bar's status line and parse
// percent / size / paused / installing from its text. The earlier
// earlier transplant build (hooking the host helper's
// URLSessionDownloadDelegate IMPs) crashed on download tap on
// device, so that route is abandoned. Pause/cancel forward to
// the host capsule's buttons so the host's own pause/cancel run
// unchanged.
//
// Crash-isolation variants (compile-time, build.sh batch):
//   LC_DL_VARIANT 0 = A: no progress UI at all (manager inert)
//                 1 = B: card ring only, no bottom capsule
//                 2 = C: bottom capsule only, no card ring
//                 3 = both (default, normal build)
//
// Batch isolation (LC_BATCH_MASK, compile-time; default 0 = the
// no-flash baseline, every post-baseline batch off):
//   1 = popup batch, 2 = download-progress batch (this file plus
//   the download path in LCUpdaterService/LCUpdaterUI),
//   4 = source-capsule batch, 8 = source-logic batch.
// LC_DL_VARIANT only takes effect inside batch 2: without bit 2
// the effective variant is forced to 0 and LCDownloadProgressUI.m
// compiles to inert stubs (class symbols kept for references, but
// no constructor, observer, timer/polling or window work at all).
#import <UIKit/UIKit.h>

#ifndef LC_BATCH_MASK
#define LC_BATCH_MASK 0
#endif
#ifndef LC_DL_VARIANT
#define LC_DL_VARIANT 3
#endif
#define LC_DL_EFFECTIVE_VARIANT (((LC_BATCH_MASK) & 2) ? (LC_DL_VARIANT) : 0)
#define LC_DL_ENABLED        (LC_DL_EFFECTIVE_VARIANT != 0)
#define LC_DL_RING_ENABLED   (LC_DL_EFFECTIVE_VARIANT == 1 || LC_DL_EFFECTIVE_VARIANT == 3)
#define LC_DL_CAPSULE_ENABLED (LC_DL_EFFECTIVE_VARIANT == 2 || LC_DL_EFFECTIVE_VARIANT == 3)

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCDownloadPhase) {
    LCDownloadPhaseNone = 0,
    LCDownloadPhaseQueued,      // 等待下载: dimmed ring + ellipsis
    LCDownloadPhaseDownloading, // arc = progress, centre pause/play
    LCDownloadPhaseInstalling,  // full ring + spinner
};

/// Posted on the main queue whenever the download state changes.
/// Cells re-read +sharedManager instead of trusting userInfo.
FOUNDATION_EXPORT NSString * const LCDownloadProgressDidChangeNotification;

@interface LCDownloadProgressManager : NSObject
+ (instancetype)sharedManager;
/// Called by LCUpdaterService when an install is handed to the host.
- (void)noteInstallStartedBundleID:(nullable NSString *)bundleID
                              name:(nullable NSString *)name
                           iconURL:(nullable NSURL *)iconURL;
@property (nonatomic, copy, nullable, readonly) NSString *activeBundleID;
@property (nonatomic, copy, nullable, readonly) NSString *activeName;
@property (nonatomic, assign, readonly) LCDownloadPhase activePhase;
@property (nonatomic, assign, readonly) double progress; // 0..1, -1 unknown
@property (nonatomic, assign, readonly) BOOL paused;
/// e.g. @"正在下载 · 5.4 MB / 39.9 MB" / @"等待下载" / @"已暂停 13%"
@property (nonatomic, copy, readonly) NSString *statusText;
@property (nonatomic, copy, readonly) NSString *sizeText; // @"5.4 MB / 39.9 MB"
- (LCDownloadPhase)phaseForBundleID:(nullable NSString *)bundleID;
- (void)togglePause;  // forwards to the host capsule pause button
- (void)cancel;       // forwards to the host capsule cancel button
@end

/// App Store-style progress ring matching the host effect: 30pt, 2.5pt stroke, secondary 25% track, round-cap
/// tinted arc from the top, 9pt bold centre glyph.
@interface LCDownloadRingView : UIControl
@property (nonatomic, assign) LCDownloadPhase phase;
@property (nonatomic, assign) double progress;
@property (nonatomic, assign) BOOL paused;
@property (nonatomic, strong) UIColor *ringTint;
@end

NS_ASSUME_NONNULL_END
