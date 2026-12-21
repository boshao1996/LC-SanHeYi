// LC-SanHeYi — multi-connection IPA downloader.
//
// Behaviour summary:
//  * Only http/https URLs whose path extension is "ipa" (any case) or empty
//    are taken over; anything else returns NO and no callback is invoked, so
//    the caller keeps using its original download path.
//  * A 1-byte Range probe decides the strategy: HTTP 206 with a total size
//    over 8 MB downloads with parallel workers pulling dynamic small
//    blocks (1-8 MB, scaled to the file size; a worker that finishes a
//    block immediately takes the next unassigned one, so a slow connection
//    only holds up one small block). Workers ramp up 4 -> 16 (+2/s)
//    instead of bursting all 16 connections at once. A block connection
//    that delivers no data for 15 s is cut and retried. Block bytes are
//    persisted as they arrive: a retry, and the degradation to 4 workers
//    after a block still fails after 2 retries, resume each block at the
//    byte already on disk and never re-download completed blocks
//    (unless the server's ETag/Last-Modified changes mid-download, in
//    which case the resume state is discarded). After 4 workers the job
//    degrades to a single connection, which rewrites the file from
//    byte 0. Non-206 / unknown-size responses use a single connection.
//    Either way the result is a local file. Resume is within the job
//    only; a cancelled/failed job still removes its partial file.
//  * The finished file is validated (exact size when known + PK zip magic)
//    and placed in Documents/LC-SanHeYi/downloads/ under a unique name.
//    Ownership passes to the caller, who should delete it after installing.
//  * On failure the partial file is removed and completion receives an
//    error; the caller is expected to fall back to its original path.
//  * Progress is monotonic (never goes backwards, even across retries or
//    degradation), throttled to one callback per 0.25 s, and both progress
//    and completion are always delivered on the main queue.
//  * Concurrent requests for the same URL are de-duplicated: extra callers
//    just attach their callbacks to the in-flight job. Cancelling a URL
//    therefore cancels it for every attached caller.
//  * The original (host) style download capsule, placed above the tab
//    bar and clear of the source page's floating menu button, shows
//    icon + name + size + progress bar + status while downloading and
//    disappears when done. Its pause/resume and close
//    (cancel) buttons are the only touch targets; the capsule body lets
//    touches pass through. Unknown-size downloads show downloaded bytes
//    instead of a stuck 0%, and the connecting phase shows 连接中.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// progress: 0.0–1.0, monotonic. statusText: e.g. @"45% · 12.3 MB/s",
/// or @"已下载 123.4 MB" when the total size is unknown.
typedef void (^LCUpdaterMultiDownloadProgressBlock)(double progress, NSString *statusText);

/// Exactly one of localFile / error is non-nil.
typedef void (^LCUpdaterMultiDownloadCompletionBlock)(NSURL * _Nullable localFile,
                                                       NSError * _Nullable error);

extern NSErrorDomain const LCUpdaterMultiDownloadErrorDomain;

typedef NS_ENUM(NSInteger, LCUpdaterMultiDownloadErrorCode) {
    LCUpdaterMultiDownloadErrorCodeInvalidURL = 1,
    LCUpdaterMultiDownloadErrorCodeHTTPStatus = 2,
    LCUpdaterMultiDownloadErrorCodeInvalidRangeResponse = 3,
    LCUpdaterMultiDownloadErrorCodeSizeMismatch = 4,
    LCUpdaterMultiDownloadErrorCodeInvalidFile = 5,
    LCUpdaterMultiDownloadErrorCodeInsufficientSpace = 6,
    LCUpdaterMultiDownloadErrorCodeFileIO = 7,
};

@interface LCUpdaterMultiDownload : NSObject

+ (instancetype)sharedDownloader;

/// Starts (or attaches to) a download. Returns YES when this downloader has
/// taken over — completion will then be called exactly once on the main
/// queue. Returns NO for non-http/https URLs or a path extension other than
/// "ipa"/empty; in that case neither block is called and the caller should
/// use its original path. name/iconURL only feed the capsule UI and the
/// generated file name; both may be nil.
- (BOOL)downloadURL:(NSURL * _Nullable)url
               name:(NSString * _Nullable)name
            iconURL:(NSURL * _Nullable)iconURL
           progress:(LCUpdaterMultiDownloadProgressBlock _Nullable)progress
         completion:(LCUpdaterMultiDownloadCompletionBlock _Nullable)completion;

/// Pauses the in-flight job for url, or resumes it when already paused
/// (all block/single tasks suspend or resume together). No-op when
/// nothing is downloading.
- (void)togglePauseForURL:(NSURL * _Nullable)url;

- (BOOL)isPausedURL:(NSURL * _Nullable)url;

/// Cancels the in-flight job for url (all attached callers receive an
/// NSURLErrorCancelled completion). No-op when nothing is downloading.
/// Callers must not treat NSURLErrorCancelled as a failure worth falling
/// back from: it means the user closed the download on purpose.
- (void)cancelDownloadForURL:(NSURL * _Nullable)url;

- (void)cancelAllDownloads;

- (BOOL)isDownloadingURL:(NSURL * _Nullable)url;

@end

NS_ASSUME_NONNULL_END
