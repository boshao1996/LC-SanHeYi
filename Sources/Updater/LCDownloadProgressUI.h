// LC-SanHeYi — download progress (card ring + bottom capsule)
// transplanted from vaeann/LiveContainer pre-release (the build
// WU runs): LCDownloadView.swift DownloadHelper/DownloadCapsule
// and LCSourceInstallButton.swift. The host owns the transfer and
// shows both on its own tabs; plugin pages cover the host capsule
// and their cards never changed, so the same UI is reproduced
// there driven by the host helper's own delegate state (exact
// byte counts via its URLSessionDownloadDelegate methods), not by
// scraping the host capsule's text. Pause/cancel forward to the
// host capsule's buttons so the host's Swift-only
// pauseDownload()/cancel() run unchanged.
#import <UIKit/UIKit.h>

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

/// App Store-style progress ring, vaeann LCSourceInstallButton
/// metrics: 30pt, 2.5pt stroke, secondary 25% track, round-cap
/// tinted arc from the top, 9pt bold centre glyph.
@interface LCDownloadRingView : UIControl
@property (nonatomic, assign) LCDownloadPhase phase;
@property (nonatomic, assign) double progress;
@property (nonatomic, assign) BOOL paused;
@property (nonatomic, strong) UIColor *ringTint;
@end

NS_ASSUME_NONNULL_END
