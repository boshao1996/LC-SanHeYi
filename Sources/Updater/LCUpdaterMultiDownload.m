// LC-SanHeYi — multi-connection IPA downloader. See the header for the
// contract. ARC, iOS 16. All job state is mutated on the job's serial queue
// (the NSURLSession delegate queue is backed by it); file writes go through
// a second serial queue so seek+write pairs can never interleave.

#import "LCUpdaterMultiDownload.h"
#import <UIKit/UIKit.h>

NSErrorDomain const LCUpdaterMultiDownloadErrorDomain = @"LCUpdaterMultiDownloadErrorDomain";

static const int64_t kLCMultiDownloadThresholdBytes = 8 * 1024 * 1024;
static const NSInteger kLCMultiDownloadFirstSegmentCount = 8;
static const NSInteger kLCMultiDownloadSecondSegmentCount = 4;
static const NSInteger kLCMultiDownloadSegmentMaxRetries = 2;
static const NSTimeInterval kLCMultiDownloadProgressInterval = 0.25;

static NSError *LCMultiDownloadError(LCUpdaterMultiDownloadErrorCode code, NSString *message) {
    return [NSError errorWithDomain:LCUpdaterMultiDownloadErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"下载失败"}];
}

static NSError *LCMultiDownloadHTTPError(NSInteger statusCode) {
    NSString *message = [NSString stringWithFormat:@"服务器返回 HTTP %ld", (long)statusCode];
    return [NSError errorWithDomain:LCUpdaterMultiDownloadErrorDomain
                               code:LCUpdaterMultiDownloadErrorCodeHTTPStatus
                           userInfo:@{NSLocalizedDescriptionKey: message,
                                      @"LCUpdaterMultiDownloadHTTPStatusCode": @(statusCode)}];
}

static BOOL LCMultiDownloadParseInt64(NSString *text, int64_t *outValue) {
    NSScanner *scanner = [NSScanner scannerWithString:text];
    long long value = 0;
    if (![scanner scanLongLong:&value] || !scanner.isAtEnd || value < 0) {
        return NO;
    }
    if (outValue) *outValue = (int64_t)value;
    return YES;
}

static NSString *LCMultiDownloadFormatBytes(double bytes) {
    if (bytes < 1024.0) {
        return [NSString stringWithFormat:@"%.0f B", MAX(bytes, 0.0)];
    } else if (bytes < 1024.0 * 1024.0) {
        return [NSString stringWithFormat:@"%.1f KB", bytes / 1024.0];
    } else if (bytes < 1024.0 * 1024.0 * 1024.0) {
        return [NSString stringWithFormat:@"%.1f MB", bytes / (1024.0 * 1024.0)];
    }
    return [NSString stringWithFormat:@"%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0)];
}

/// Parses "bytes <start>-<end>/<total>" (total may be "*"). Returns NO when
/// the header is missing or malformed. Outputs use -1 for "unknown".
static BOOL LCMultiDownloadParseContentRange(NSString * _Nullable header,
                                             int64_t * _Nullable outStart,
                                             int64_t * _Nullable outEnd,
                                             int64_t * _Nullable outTotal) {
    if (outStart) *outStart = -1;
    if (outEnd) *outEnd = -1;
    if (outTotal) *outTotal = -1;
    if (![header isKindOfClass:[NSString class]] || header.length == 0) {
        return NO;
    }
    NSString *value = [header stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![[value lowercaseString] hasPrefix:@"bytes"]) {
        return NO;
    }
    value = [[value substringFromIndex:5] stringByTrimmingCharactersInSet:
             [NSCharacterSet whitespaceCharacterSet]];
    NSArray<NSString *> *halves = [value componentsSeparatedByString:@"/"];
    if (halves.count != 2) {
        return NO;
    }
    NSString *rangePart = [halves[0] stringByTrimmingCharactersInSet:
                           [NSCharacterSet whitespaceCharacterSet]];
    NSString *totalPart = [halves[1] stringByTrimmingCharactersInSet:
                           [NSCharacterSet whitespaceCharacterSet]];
    if (![totalPart isEqualToString:@"*"]) {
        int64_t total = -1;
        if (!LCMultiDownloadParseInt64(totalPart, &total) || total <= 0) {
            return NO;
        }
        if (outTotal) *outTotal = total;
    }
    if ([rangePart isEqualToString:@"*"]) {
        return YES; // e.g. 416 response: only the total is meaningful.
    }
    NSArray<NSString *> *bounds = [rangePart componentsSeparatedByString:@"-"];
    if (bounds.count != 2) {
        return NO;
    }
    int64_t start = -1, end = -1;
    if (!LCMultiDownloadParseInt64(bounds[0], &start) ||
        !LCMultiDownloadParseInt64(bounds[1], &end) || end < start) {
        return NO;
    }
    if (outStart) *outStart = start;
    if (outEnd) *outEnd = end;
    return YES;
}

static NSString *LCMultiDownloadSanitizedBaseName(NSString * _Nullable name, NSURL *url) {
    NSString *base = [name isKindOfClass:[NSString class]] ? name : nil;
    if (base.length == 0) {
        base = url.lastPathComponent.stringByDeletingPathExtension;
    }
    if (base.length == 0) {
        base = @"download";
    }
    NSMutableCharacterSet *illegal = [NSMutableCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|"];
    [illegal formUnionWithCharacterSet:[NSCharacterSet controlCharacterSet]];
    base = [[base componentsSeparatedByCharactersInSet:illegal] componentsJoinedByString:@"-"];
    base = [base stringByTrimmingCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@" .-"]];
    if (base.length == 0) {
        base = @"download";
    }
    if (base.length > 80) {
        NSRange range = [base rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 80)];
        base = [base substringToIndex:range.length];
    }
    return base;
}

static UIFont *LCMultiDownloadRoundedFont(CGFloat size, UIFontWeight weight) {
    UIFont *font = [UIFont systemFontOfSize:size weight:weight];
    UIFontDescriptor *descriptor = [font.fontDescriptor
        fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
    if (descriptor) {
        font = [UIFont fontWithDescriptor:descriptor size:size];
    }
    return font;
}

static UIWindow * _Nullable LCMultiDownloadForegroundWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]] ||
            scene.activationState != UISceneActivationStateForegroundActive) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha <= 0.01) {
                continue;
            }
            if (window.isKeyWindow) {
                return window;
            }
            if (!fallback) {
                fallback = window;
            }
        }
    }
    return fallback;
}

#pragma mark - Capsule UI

/// Bottom rounded bar: icon + name + percentage + progress bar.
/// Non-interactive so it never blocks touches underneath.
@interface LCUpdaterMultiDownloadCapsuleView : UIView
@property (nonatomic, copy, nullable) NSString *jobKey;
- (void)updateWithName:(NSString *)name
               percent:(double)percent
              progress:(double)progress
               iconURL:(NSURL * _Nullable)iconURL
                jobKey:(NSString *)jobKey;
@end

@implementation LCUpdaterMultiDownloadCapsuleView {
    UIVisualEffectView *_blurView;
    UIImageView *_iconView;
    UILabel *_nameLabel;
    UILabel *_percentLabel;
    UIProgressView *_progressView;
    NSURLSessionDataTask *_iconTask;
    NSString *_iconToken;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) {
        return nil;
    }
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor clearColor];
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOpacity = 0.18;
    self.layer.shadowRadius = 12.0;
    self.layer.shadowOffset = CGSizeMake(0.0, 4.0);

    _blurView = [[UIVisualEffectView alloc] initWithEffect:
                 [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    _blurView.layer.cornerRadius = 24.0;
    _blurView.layer.masksToBounds = YES;
    _blurView.layer.borderWidth = 0.5;
    _blurView.layer.borderColor = [UIColor separatorColor].CGColor;
    [self addSubview:_blurView];

    _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _iconView.contentMode = UIViewContentModeScaleAspectFill;
    _iconView.layer.cornerRadius = 8.0;
    _iconView.layer.masksToBounds = YES;
    _iconView.tintColor = [UIColor secondaryLabelColor];
    _iconView.image = [UIImage systemImageNamed:@"arrow.down.circle.fill"];
    [_blurView.contentView addSubview:_iconView];

    _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _nameLabel.font = LCMultiDownloadRoundedFont(15.0, UIFontWeightSemibold);
    _nameLabel.textColor = [UIColor labelColor];
    _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_blurView.contentView addSubview:_nameLabel];

    _percentLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _percentLabel.font = [UIFont monospacedDigitSystemFontOfSize:14.0
                                                           weight:UIFontWeightSemibold];
    _percentLabel.textColor = [UIColor secondaryLabelColor];
    _percentLabel.textAlignment = NSTextAlignmentRight;
    [_blurView.contentView addSubview:_percentLabel];

    _progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _progressView.progressTintColor = [UIColor systemBlueColor];
    _progressView.trackTintColor = [UIColor secondarySystemFillColor];
    [_blurView.contentView addSubview:_progressView];
    return self;
}

- (void)traitCollectionDidChange:(UITraitCollection * _Nullable)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    _blurView.layer.borderColor = [UIColor separatorColor].CGColor;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    _blurView.frame = bounds;
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds
                                                       cornerRadius:24.0].CGPath;
    CGFloat iconSize = 36.0;
    _iconView.frame = CGRectMake(11.0, (bounds.size.height - iconSize) / 2.0,
                                 iconSize, iconSize);
    CGFloat percentWidth = 54.0;
    CGFloat textX = CGRectGetMaxX(_iconView.frame) + 10.0;
    CGFloat textWidth = MAX(bounds.size.width - textX - percentWidth - 14.0, 40.0);
    _nameLabel.frame = CGRectMake(textX, 10.0, textWidth, 20.0);
    _percentLabel.frame = CGRectMake(bounds.size.width - percentWidth - 14.0,
                                     10.0, percentWidth, 20.0);
    _progressView.frame = CGRectMake(textX, 38.0,
                                     bounds.size.width - textX - 14.0, 4.0);
}

- (void)updateWithName:(NSString *)name
               percent:(double)percent
              progress:(double)progress
               iconURL:(NSURL * _Nullable)iconURL
                jobKey:(NSString *)jobKey {
    self.jobKey = jobKey;
    _nameLabel.text = name.length > 0 ? name : @"正在下载";
    _percentLabel.text = [NSString stringWithFormat:@"%.0f%%", percent];
    [_progressView setProgress:(float)MIN(MAX(progress, 0.0), 1.0) animated:YES];

    NSString *token = [NSString stringWithFormat:@"%@|%@",
                       jobKey ?: @"", iconURL.absoluteString ?: @""];
    if ([token isEqualToString:_iconToken]) {
        return;
    }
    _iconToken = [token copy];
    [_iconTask cancel];
    _iconTask = nil;
    _iconView.image = [UIImage systemImageNamed:@"arrow.down.circle.fill"];
    NSString *scheme = iconURL.scheme.lowercaseString;
    if (!iconURL || (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"])) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    _iconTask = [[NSURLSession sharedSession] dataTaskWithURL:iconURL
        completionHandler:^(NSData * _Nullable data,
                            NSURLResponse * _Nullable response,
                            NSError * _Nullable error) {
            if (error || data.length == 0) {
                return;
            }
            UIImage *image = [UIImage imageWithData:data];
            if (!image) {
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (strongSelf && [strongSelf->_iconToken isEqualToString:token]) {
                    strongSelf->_iconView.image = image;
                }
            });
        }];
    [_iconTask resume];
}

- (void)removeFromSuperview {
    [_iconTask cancel];
    _iconTask = nil;
    _iconToken = nil;
    self.jobKey = nil;
    [super removeFromSuperview];
}

@end

#pragma mark - Job

@class LCUpdaterMultiDownloadJob;

@interface LCUpdaterMultiDownload ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, LCUpdaterMultiDownloadJob *> *jobs;
@property (nonatomic, strong, nullable) LCUpdaterMultiDownloadCapsuleView *capsuleView;
@property (nonatomic, copy, nullable) NSString *capsuleJobKey;
- (void)jobDidFinish:(LCUpdaterMultiDownloadJob *)job;
/// Must be called on the main queue.
- (void)capsuleUpdateOnMainForJob:(LCUpdaterMultiDownloadJob *)job progress:(double)progress;
@end

typedef NS_ENUM(NSInteger, LCMultiDownloadStage) {
    LCMultiDownloadStageProbe = 0,
    LCMultiDownloadStageMulti,
    LCMultiDownloadStageSingle,
};

typedef NS_ENUM(NSInteger, LCMultiDownloadContextKind) {
    LCMultiDownloadContextKindProbe = 0,
    LCMultiDownloadContextKindSegment,
    LCMultiDownloadContextKindSingle,
};

@interface LCUpdaterMultiDownloadContext : NSObject
@property (nonatomic, assign) LCMultiDownloadContextKind kind;
@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, assign) int64_t start;          // segment: first byte
@property (nonatomic, assign) int64_t end;            // segment: last byte (inclusive)
@property (nonatomic, assign) int64_t expectedLength; // -1 when unknown (single)
@property (nonatomic, assign) int64_t receivedLength;
@property (nonatomic, assign) NSInteger retryCount;
@property (nonatomic, assign) NSInteger httpStatus;
@property (nonatomic, assign) BOOL intentionalCancel; // we cancelled on purpose
@property (nonatomic, assign) BOOL immediateDowngrade; // retrying cannot help
@property (nonatomic, strong, nullable) NSError *failureError;
@property (nonatomic, strong, nullable) NSURLSessionDataTask *task;
@end

@implementation LCUpdaterMultiDownloadContext
@end

@interface LCUpdaterMultiDownloadJob : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, copy, readonly) NSString *key;
@property (nonatomic, copy, readonly, nullable) NSString *name;
@property (nonatomic, strong, readonly, nullable) NSURL *iconURL;
@property (atomic, assign) double lastReportedProgress;
@property (atomic, assign) BOOL cancelled;
- (instancetype)initWithURL:(NSURL *)url
                       name:(NSString * _Nullable)name
                    iconURL:(NSURL * _Nullable)iconURL
                        key:(NSString *)key
                      owner:(LCUpdaterMultiDownload *)owner;
/// Returns NO when the job already finished (caller should start a new job).
- (BOOL)appendProgress:(LCUpdaterMultiDownloadProgressBlock _Nullable)progress
            completion:(LCUpdaterMultiDownloadCompletionBlock _Nullable)completion;
- (void)start;
- (void)cancel;
@end

@implementation LCUpdaterMultiDownloadJob {
    NSURL *_url;
    NSURL *_effectiveURL; // final URL after the probe's redirects
    __weak LCUpdaterMultiDownload *_owner;
    dispatch_queue_t _jobQueue;
    dispatch_queue_t _fileQueue;
    NSURLSession *_session;
    NSMutableDictionary<NSNumber *, LCUpdaterMultiDownloadContext *> *_contexts;
    NSMutableArray<LCUpdaterMultiDownloadProgressBlock> *_progressBlocks;
    NSMutableArray<LCUpdaterMultiDownloadCompletionBlock> *_completionBlocks;
    NSLock *_callbackLock;
    BOOL _finished; // guarded by _callbackLock
    NSUInteger _generation;
    LCMultiDownloadStage _stage;
    NSInteger _segmentCount;
    NSInteger _totalSegments;
    NSInteger _completedSegments;
    int64_t _totalLength;      // -1 when unknown
    int64_t _knownTotalLength; // from probe / single response, -1 unknown
    int64_t _downloadedBytes;  // current attempt only
    int64_t _cumulativeBytes;  // never resets; drives the speed readout
    double _maxProgress;
    NSTimeInterval _lastReportTime;
    NSTimeInterval _lastSpeedTime;
    int64_t _lastSpeedBytes;
    double _currentSpeed;
    NSURL *_directoryURL;
    NSURL *_fileURL;
    NSFileHandle *_fileHandle;
}

- (instancetype)initWithURL:(NSURL *)url
                       name:(NSString * _Nullable)name
                    iconURL:(NSURL * _Nullable)iconURL
                        key:(NSString *)key
                      owner:(LCUpdaterMultiDownload *)owner {
    self = [super init];
    if (!self) {
        return nil;
    }
    _url = [url copy];
    _effectiveURL = [url copy];
    _name = [name copy];
    _iconURL = [iconURL copy];
    _key = [key copy];
    _owner = owner;
    _jobQueue = dispatch_queue_create("LCUpdaterMultiDownload.job",
                                      DISPATCH_QUEUE_SERIAL);
    _fileQueue = dispatch_queue_create("LCUpdaterMultiDownload.file",
                                       DISPATCH_QUEUE_SERIAL);
    _contexts = [NSMutableDictionary dictionary];
    _progressBlocks = [NSMutableArray array];
    _completionBlocks = [NSMutableArray array];
    _callbackLock = [[NSLock alloc] init];
    _stage = LCMultiDownloadStageProbe;
    _totalLength = -1;
    _knownTotalLength = -1;
    _lastReportedProgress = 0.0;
    return self;
}

- (BOOL)appendProgress:(LCUpdaterMultiDownloadProgressBlock _Nullable)progress
            completion:(LCUpdaterMultiDownloadCompletionBlock _Nullable)completion {
    [_callbackLock lock];
    if (_finished) {
        [_callbackLock unlock];
        return NO;
    }
    if (progress) {
        [_progressBlocks addObject:[progress copy]];
    }
    if (completion) {
        [_completionBlocks addObject:[completion copy]];
    }
    [_callbackLock unlock];
    return YES;
}

- (void)start {
    dispatch_async(_jobQueue, ^{
        [self begin];
    });
}

- (void)cancel {
    self.cancelled = YES;
    dispatch_async(_jobQueue, ^{
        if (self->_finished) {
            return;
        }
        [self finishWithFile:nil
                       error:[NSError errorWithDomain:NSURLErrorDomain
                                                 code:NSURLErrorCancelled
                                             userInfo:@{NSLocalizedDescriptionKey: @"下载已取消"}]];
    });
}

#pragma mark Job setup

- (void)begin {
    if (self.cancelled) {
        [self finishWithFile:nil
                       error:[NSError errorWithDomain:NSURLErrorDomain
                                                 code:NSURLErrorCancelled
                                             userInfo:@{NSLocalizedDescriptionKey: @"下载已取消"}]];
        return;
    }
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSURL *documents = [fileManager URLsForDirectory:NSDocumentDirectory
                                           inDomains:NSUserDomainMask].firstObject;
    if (!documents) {
        [self finishWithFile:nil
                       error:LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeFileIO,
                                                  @"找不到 Documents 目录")];
        return;
    }
    _directoryURL = [[documents URLByAppendingPathComponent:@"LC-SanHeYi" isDirectory:YES]
                     URLByAppendingPathComponent:@"downloads" isDirectory:YES];
    NSError *error = nil;
    if (![fileManager createDirectoryAtURL:_directoryURL
               withIntermediateDirectories:YES
                                attributes:nil
                                     error:&error]) {
        [self finishWithFile:nil error:error];
        return;
    }
    NSString *base = LCMultiDownloadSanitizedBaseName(_name, _url);
    for (NSInteger attempt = 0; attempt < 10 && !_fileURL; attempt++) {
        NSString *suffix = [[[NSUUID UUID] UUIDString] substringToIndex:8];
        NSString *fileName = [NSString stringWithFormat:@"%@-%@.ipa", base, suffix];
        NSURL *candidate = [_directoryURL URLByAppendingPathComponent:fileName];
        if (![fileManager fileExistsAtPath:candidate.path]) {
            _fileURL = candidate;
        }
    }
    if (!_fileURL ||
        ![fileManager createFileAtPath:_fileURL.path contents:nil attributes:nil]) {
        [self finishWithFile:nil
                       error:LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeFileIO,
                                                  @"创建下载文件失败")];
        return;
    }
    _fileHandle = [NSFileHandle fileHandleForWritingToURL:_fileURL error:&error];
    if (!_fileHandle) {
        [self finishWithFile:nil error:error];
        return;
    }

    // Default configuration shares the host's cookie storage, which some
    // source servers rely on; caching is disabled per-request below.
    NSURLSessionConfiguration *config =
        [NSURLSessionConfiguration defaultSessionConfiguration];
    config.timeoutIntervalForRequest = 60.0;
    config.timeoutIntervalForResource = 6.0 * 60.0 * 60.0;
    config.HTTPMaximumConnectionsPerHost = (NSUInteger)kLCMultiDownloadFirstSegmentCount;
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    NSOperationQueue *delegateQueue = [[NSOperationQueue alloc] init];
    delegateQueue.maxConcurrentOperationCount = 1;
    delegateQueue.underlyingQueue = _jobQueue;
    _session = [NSURLSession sessionWithConfiguration:config
                                             delegate:self
                                        delegateQueue:delegateQueue];

    [self reportProgressForce:YES final:NO];
    [self startProbe];
}

- (NSMutableURLRequest *)requestWithURL:(NSURL *)url range:(NSString * _Nullable)range {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    request.timeoutInterval = 60.0;
    // Identity encoding keeps byte ranges and lengths exact.
    [request setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
    [request setValue:@"*/*" forHTTPHeaderField:@"Accept"];
    if (range.length > 0) {
        [request setValue:range forHTTPHeaderField:@"Range"];
    }
    return request;
}

- (void)startTaskForContext:(LCUpdaterMultiDownloadContext *)context
                    request:(NSURLRequest *)request {
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request];
    context.task = task;
    context.generation = _generation;
    _contexts[@(task.taskIdentifier)] = context;
    [task resume];
}

- (void)startProbe {
    _stage = LCMultiDownloadStageProbe;
    LCUpdaterMultiDownloadContext *context = [[LCUpdaterMultiDownloadContext alloc] init];
    context.kind = LCMultiDownloadContextKindProbe;
    context.expectedLength = 1;
    [self startTaskForContext:context
                      request:[self requestWithURL:_url range:@"bytes=0-0"]];
}

- (BOOL)hasEnoughSpaceForBytes:(int64_t)bytes {
    if (bytes <= 0 || !_directoryURL) {
        return YES;
    }
    NSDictionary *values = [_directoryURL resourceValuesForKeys:
                            @[NSURLVolumeAvailableCapacityKey] error:nil];
    NSNumber *available = values[NSURLVolumeAvailableCapacityKey];
    if (![available isKindOfClass:[NSNumber class]]) {
        return YES; // Unknown: let the writes surface any real failure.
    }
    return available.longLongValue >= bytes;
}

- (NSError * _Nullable)truncateFileToLength:(int64_t)length {
    __block NSError *error = nil;
    NSFileHandle *handle = _fileHandle;
    dispatch_sync(_fileQueue, ^{
        @try {
            BOOL ok = [handle truncateAtOffset:(unsigned long long)MAX(length, 0)
                                         error:&error];
            if (!ok && !error) {
                error = LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeFileIO,
                                             @"文件预分配失败");
            }
        } @catch (NSException *exception) {
            error = LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeFileIO,
                                         exception.reason ?: @"文件写入失败");
        }
    });
    return error;
}

- (void)startMultiWithSegmentCount:(NSInteger)segmentCount {
    _stage = LCMultiDownloadStageMulti;
    _segmentCount = segmentCount;
    _totalLength = _knownTotalLength;
    _downloadedBytes = 0;
    _completedSegments = 0;
    if (![self hasEnoughSpaceForBytes:_totalLength]) {
        [self finishWithFile:nil
                       error:LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeInsufficientSpace,
                                                  @"存储空间不足")];
        return;
    }
    NSError *error = [self truncateFileToLength:_totalLength]; // preallocate
    if (error) {
        [self finishWithFile:nil error:error];
        return;
    }
    int64_t chunk = (_totalLength + segmentCount - 1) / segmentCount;
    NSInteger created = 0;
    for (NSInteger i = 0; i < segmentCount; i++) {
        int64_t start = (int64_t)i * chunk;
        if (start >= _totalLength) {
            break;
        }
        int64_t end = MIN(start + chunk - 1, _totalLength - 1);
        LCUpdaterMultiDownloadContext *context = [[LCUpdaterMultiDownloadContext alloc] init];
        context.kind = LCMultiDownloadContextKindSegment;
        context.start = start;
        context.end = end;
        context.expectedLength = end - start + 1;
        NSString *range = [NSString stringWithFormat:@"bytes=%lld-%lld",
                           (long long)start, (long long)end];
        [self startTaskForContext:context
                          request:[self requestWithURL:_effectiveURL range:range]];
        created++;
    }
    _totalSegments = created;
    if (created == 0) {
        [self finishWithFile:nil
                       error:LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeSizeMismatch,
                                                  @"文件大小异常")];
    }
}

- (void)startSingleFresh {
    _stage = LCMultiDownloadStageSingle;
    _segmentCount = 1;
    _totalSegments = 1;
    _completedSegments = 0;
    _downloadedBytes = 0;
    _totalLength = _knownTotalLength;
    NSError *error = [self truncateFileToLength:0];
    if (error) {
        [self finishWithFile:nil error:error];
        return;
    }
    LCUpdaterMultiDownloadContext *context = [[LCUpdaterMultiDownloadContext alloc] init];
    context.kind = LCMultiDownloadContextKindSingle;
    context.expectedLength = -1;
    // Fresh request to the original URL so an expired redirect target from
    // the probe cannot poison the fallback path.
    [self startTaskForContext:context
                      request:[self requestWithURL:_url range:nil]];
}

#pragma mark NSURLSessionDataDelegate (serial job queue)

- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    LCUpdaterMultiDownloadContext *context = _contexts[@(dataTask.taskIdentifier)];
    if (!context || context.generation != _generation || self.cancelled) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]]
        ? (NSHTTPURLResponse *)response : nil;
    if (!http) {
        context.failureError = LCMultiDownloadError(
            LCUpdaterMultiDownloadErrorCodeInvalidRangeResponse, @"服务器响应异常");
        context.intentionalCancel = YES;
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    context.httpStatus = http.statusCode;
    int64_t rangeStart = -1, rangeEnd = -1, rangeTotal = -1;
    BOOL hasRange = LCMultiDownloadParseContentRange(
        [http valueForHTTPHeaderField:@"Content-Range"],
        &rangeStart, &rangeEnd, &rangeTotal);

    switch (context.kind) {
        case LCMultiDownloadContextKindProbe: {
            if (http.statusCode == 206) {
                if (hasRange && rangeStart == 0 && rangeTotal > 0) {
                    _knownTotalLength = rangeTotal;
                    if (response.URL) {
                        _effectiveURL = response.URL;
                    }
                } else if (hasRange && rangeStart != 0) {
                    context.intentionalCancel = YES;
                    completionHandler(NSURLSessionResponseCancel);
                    return;
                }
                completionHandler(NSURLSessionResponseAllow); // 1 byte, ignored
            } else if (http.statusCode == 200) {
                // Server ignored Range: this response already is the single
                // connection download, keep streaming it to the file.
                context.kind = LCMultiDownloadContextKindSingle;
                context.expectedLength = response.expectedContentLength;
                _stage = LCMultiDownloadStageSingle;
                _segmentCount = 1;
                _totalSegments = 1;
                _downloadedBytes = 0;
                _totalLength = response.expectedContentLength > 0
                    ? response.expectedContentLength : -1;
                if (_totalLength > 0) {
                    _knownTotalLength = _totalLength;
                }
                if (![self hasEnoughSpaceForBytes:_totalLength]) {
                    context.failureError = LCMultiDownloadError(
                        LCUpdaterMultiDownloadErrorCodeInsufficientSpace, @"存储空间不足");
                    context.intentionalCancel = YES;
                    completionHandler(NSURLSessionResponseCancel);
                    return;
                }
                completionHandler(NSURLSessionResponseAllow);
            } else {
                // Any other status: drop the probe, try a plain single
                // connection which will surface the real result.
                context.intentionalCancel = YES;
                completionHandler(NSURLSessionResponseCancel);
            }
            break;
        }
        case LCMultiDownloadContextKindSegment: {
            BOOL valid = http.statusCode == 206 && hasRange &&
                         rangeStart == context.start && rangeEnd == context.end &&
                         (rangeTotal <= 0 || rangeTotal == _totalLength);
            if (valid) {
                completionHandler(NSURLSessionResponseAllow);
            } else {
                if (http.statusCode == 200 || http.statusCode == 416) {
                    // Range not honoured for this segment: retrying the same
                    // request cannot help, degrade straight away.
                    context.immediateDowngrade = YES;
                    context.failureError = LCMultiDownloadError(
                        LCUpdaterMultiDownloadErrorCodeInvalidRangeResponse,
                        @"服务器不支持分段下载");
                } else if (http.statusCode == 206) {
                    context.failureError = LCMultiDownloadError(
                        LCUpdaterMultiDownloadErrorCodeInvalidRangeResponse,
                        @"分段响应范围不匹配");
                } else {
                    context.failureError = LCMultiDownloadHTTPError(http.statusCode);
                }
                context.intentionalCancel = YES;
                completionHandler(NSURLSessionResponseCancel);
            }
            break;
        }
        case LCMultiDownloadContextKindSingle: {
            if (http.statusCode == 200) {
                if (response.expectedContentLength > 0) {
                    _totalLength = response.expectedContentLength;
                    _knownTotalLength = _totalLength;
                    context.expectedLength = _totalLength;
                }
                if (![self hasEnoughSpaceForBytes:_totalLength]) {
                    context.failureError = LCMultiDownloadError(
                        LCUpdaterMultiDownloadErrorCodeInsufficientSpace, @"存储空间不足");
                    context.intentionalCancel = YES;
                    completionHandler(NSURLSessionResponseCancel);
                    return;
                }
                completionHandler(NSURLSessionResponseAllow);
            } else if (http.statusCode == 206 && hasRange && rangeStart == 0 &&
                       rangeTotal > 0 && rangeEnd == rangeTotal - 1) {
                _totalLength = rangeTotal;
                _knownTotalLength = rangeTotal;
                context.expectedLength = rangeTotal;
                completionHandler(NSURLSessionResponseAllow);
            } else {
                context.failureError = http.statusCode >= 400
                    ? LCMultiDownloadHTTPError(http.statusCode)
                    : LCMultiDownloadError(
                          LCUpdaterMultiDownloadErrorCodeInvalidRangeResponse,
                          @"服务器响应异常");
                context.intentionalCancel = YES;
                completionHandler(NSURLSessionResponseCancel);
            }
            break;
        }
    }
}

- (NSError * _Nullable)writeData:(NSData *)data atOffset:(int64_t)offset {
    __block NSError *error = nil;
    NSFileHandle *handle = _fileHandle;
    dispatch_sync(_fileQueue, ^{
        @try {
            BOOL ok = [handle seekToOffset:(unsigned long long)offset error:&error] &&
                      [handle writeData:data error:&error];
            if (!ok && !error) {
                error = LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeFileIO,
                                             @"文件写入失败");
            }
        } @catch (NSException *exception) {
            error = LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeFileIO,
                                         exception.reason ?: @"文件写入失败");
        }
    });
    return error;
}

- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    LCUpdaterMultiDownloadContext *context = _contexts[@(dataTask.taskIdentifier)];
    if (!context || context.generation != _generation ||
        context.kind == LCMultiDownloadContextKindProbe ||
        context.failureError || self.cancelled || data.length == 0) {
        return;
    }
    if (context.expectedLength > 0 &&
        context.receivedLength + (int64_t)data.length > context.expectedLength) {
        context.failureError = LCMultiDownloadError(
            LCUpdaterMultiDownloadErrorCodeSizeMismatch, @"下载数据超出预期大小");
        [dataTask cancel];
        return;
    }
    int64_t offset = context.kind == LCMultiDownloadContextKindSegment
        ? context.start + context.receivedLength
        : context.receivedLength;
    NSError *error = [self writeData:data atOffset:offset];
    if (error) {
        // Disk errors do not heal by retrying or degrading.
        context.failureError = error;
        context.immediateDowngrade = NO;
        [dataTask cancel];
        return;
    }
    context.receivedLength += (int64_t)data.length;
    _downloadedBytes += (int64_t)data.length;
    _cumulativeBytes += (int64_t)data.length;
    [self reportProgressForce:NO final:NO];
}

- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError * _Nullable)error {
    LCUpdaterMultiDownloadContext *context = _contexts[@(task.taskIdentifier)];
    if (!context) {
        return;
    }
    [_contexts removeObjectForKey:@(task.taskIdentifier)];
    if (context.generation != _generation || _finished) {
        return; // stale task from a degraded/cancelled attempt
    }
    if (self.cancelled) {
        return; // cancel() already finishes the job
    }

    switch (context.kind) {
        case LCMultiDownloadContextKindProbe: {
            if (!error && context.httpStatus == 206 &&
                _knownTotalLength > kLCMultiDownloadThresholdBytes) {
                [self startMultiWithSegmentCount:kLCMultiDownloadFirstSegmentCount];
            } else {
                // Small file, unknown size, non-206, or probe failure:
                // one plain connection still gets a local file.
                [self startSingleFresh];
            }
            break;
        }
        case LCMultiDownloadContextKindSingle: {
            NSError *failure = context.failureError ?: error;
            if (!failure && context.expectedLength > 0 &&
                context.receivedLength != context.expectedLength) {
                failure = LCMultiDownloadError(
                    LCUpdaterMultiDownloadErrorCodeSizeMismatch, @"下载大小不完整");
            }
            if (!failure && context.receivedLength <= 0) {
                failure = LCMultiDownloadError(
                    LCUpdaterMultiDownloadErrorCodeSizeMismatch, @"下载内容为空");
            }
            if (failure) {
                [self finishWithFile:nil error:failure];
            } else {
                [self validateAndFinish];
            }
            break;
        }
        case LCMultiDownloadContextKindSegment: {
            NSError *failure = context.failureError ?: error;
            if (!failure && context.receivedLength != context.expectedLength) {
                failure = LCMultiDownloadError(
                    LCUpdaterMultiDownloadErrorCodeSizeMismatch, @"分段下载不完整");
            }
            if (!failure) {
                _completedSegments++;
                if (_completedSegments >= _totalSegments) {
                    [self validateAndFinish];
                }
            } else {
                [self segmentFailed:context error:failure];
            }
            break;
        }
    }
}

#pragma mark Failure handling / degradation

- (void)segmentFailed:(LCUpdaterMultiDownloadContext *)context error:(NSError *)error {
    BOOL fileIOError = [error.domain isEqualToString:LCUpdaterMultiDownloadErrorDomain] &&
                       error.code == LCUpdaterMultiDownloadErrorCodeFileIO;
    if (fileIOError) {
        [self finishWithFile:nil error:error];
        return;
    }
    if (!context.immediateDowngrade &&
        context.retryCount < kLCMultiDownloadSegmentMaxRetries) {
        // Roll this segment's bytes back; reported progress stays monotonic
        // via _maxProgress even though the counter drops.
        _downloadedBytes -= context.receivedLength;
        context.receivedLength = 0;
        context.failureError = nil;
        context.httpStatus = 0;
        context.intentionalCancel = NO;
        context.retryCount++;
        NSUInteger generation = _generation;
        NSTimeInterval delay = 0.5 * (NSTimeInterval)context.retryCount;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       _jobQueue, ^{
            if (generation != self->_generation || self->_finished || self.cancelled) {
                return;
            }
            NSString *range = [NSString stringWithFormat:@"bytes=%lld-%lld",
                               (long long)context.start, (long long)context.end];
            [self startTaskForContext:context
                              request:[self requestWithURL:self->_effectiveURL range:range]];
        });
        return;
    }
    [self degradeOrFailWithError:error];
}

- (void)degradeOrFailWithError:(NSError *)error {
    // Invalidate every other in-flight segment of this attempt.
    _generation++;
    NSArray<LCUpdaterMultiDownloadContext *> *inFlight = _contexts.allValues;
    [_contexts removeAllObjects];
    for (LCUpdaterMultiDownloadContext *context in inFlight) {
        [context.task cancel];
    }
    if (_stage == LCMultiDownloadStageMulti &&
        _segmentCount > kLCMultiDownloadSecondSegmentCount) {
        [self startMultiWithSegmentCount:kLCMultiDownloadSecondSegmentCount];
    } else if (_stage == LCMultiDownloadStageMulti) {
        [self startSingleFresh];
    } else {
        [self finishWithFile:nil error:error];
    }
}

#pragma mark Validation / finish

- (void)validateAndFinish {
    __block NSError *error = nil;
    NSFileHandle *handle = _fileHandle;
    dispatch_sync(_fileQueue, ^{
        @try {
            [handle synchronizeAndReturnError:nil];
        } @catch (NSException *exception) {
            error = LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeFileIO,
                                         exception.reason ?: @"文件写入失败");
        }
    });
    if (error) {
        [self finishWithFile:nil error:error];
        return;
    }
    NSDictionary *attributes = [[NSFileManager defaultManager]
        attributesOfItemAtPath:_fileURL.path error:&error];
    int64_t fileSize = [attributes[NSFileSize] longLongValue];
    if (!attributes) {
        [self finishWithFile:nil error:error];
        return;
    }
    if (_totalLength > 0 && fileSize != _totalLength) {
        [self finishWithFile:nil
                       error:LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeSizeMismatch,
                                                  @"文件大小与服务器不一致")];
        return;
    }
    if (fileSize <= 0) {
        [self finishWithFile:nil
                       error:LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeSizeMismatch,
                                                  @"下载内容为空")];
        return;
    }
    NSFileHandle *reader = [NSFileHandle fileHandleForReadingFromURL:_fileURL error:&error];
    if (!reader) {
        [self finishWithFile:nil error:error];
        return;
    }
    NSData *head = [reader readDataUpToLength:4 error:&error];
    [reader closeAndReturnError:nil];
    const unsigned char *bytes = head.bytes;
    BOOL isZip = head.length >= 4 && bytes[0] == 'P' && bytes[1] == 'K' &&
                 ((bytes[2] == 3 && bytes[3] == 4) ||
                  (bytes[2] == 5 && bytes[3] == 6) ||
                  (bytes[2] == 7 && bytes[3] == 8));
    if (!isZip) {
        [self finishWithFile:nil
                       error:LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeInvalidFile,
                                                  @"下载文件不是有效的 IPA（ZIP）文件")];
        return;
    }
    [self reportProgressForce:YES final:YES];
    [self finishWithFile:_fileURL error:nil];
}

- (void)finishWithFile:(NSURL * _Nullable)fileURL error:(NSError * _Nullable)error {
    [_callbackLock lock];
    if (_finished) {
        [_callbackLock unlock];
        return;
    }
    _finished = YES;
    NSArray<LCUpdaterMultiDownloadCompletionBlock> *completions = [_completionBlocks copy];
    [_progressBlocks removeAllObjects];
    [_completionBlocks removeAllObjects];
    [_callbackLock unlock];

    _generation++; // stale tasks / pending retries become no-ops
    NSArray<LCUpdaterMultiDownloadContext *> *inFlight = _contexts.allValues;
    [_contexts removeAllObjects];
    for (LCUpdaterMultiDownloadContext *context in inFlight) {
        [context.task cancel];
    }
    if (_fileHandle) {
        NSFileHandle *handle = _fileHandle;
        _fileHandle = nil;
        dispatch_sync(_fileQueue, ^{
            @try {
                [handle closeAndReturnError:nil];
            } @catch (NSException *exception) {
                (void)exception; // Nothing useful to do while finishing.
            }
        });
    }
    if (error && _fileURL) {
        [[NSFileManager defaultManager] removeItemAtURL:_fileURL error:nil];
    }
    if (_session) {
        if (error) {
            [_session invalidateAndCancel];
        } else {
            [_session finishTasksAndInvalidate];
        }
        _session = nil;
    }
    // Remove from the registry before callbacks so a completion handler may
    // immediately start a fresh download of the same URL.
    [_owner jobDidFinish:self];
    NSURL *resultFile = error ? nil : fileURL;
    dispatch_async(dispatch_get_main_queue(), ^{
        for (LCUpdaterMultiDownloadCompletionBlock completion in completions) {
            completion(resultFile, error);
        }
    });
}

#pragma mark Progress

- (void)reportProgressForce:(BOOL)force final:(BOOL)final {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!force && now - _lastReportTime < kLCMultiDownloadProgressInterval) {
        return;
    }
    if (_lastSpeedTime > 0 && now > _lastSpeedTime) {
        double speed = (double)(_cumulativeBytes - _lastSpeedBytes) /
                       (now - _lastSpeedTime);
        _currentSpeed = MAX(speed, 0.0);
    }
    _lastSpeedTime = now;
    _lastSpeedBytes = _cumulativeBytes;
    _lastReportTime = now;

    double progress;
    if (final) {
        progress = 1.0;
        _maxProgress = 1.0;
    } else if (_totalLength > 0) {
        double computed = (double)_downloadedBytes / (double)_totalLength;
        computed = MIN(MAX(computed, 0.0), 0.999);
        _maxProgress = MAX(_maxProgress, computed); // never goes backwards
        progress = _maxProgress;
    } else {
        progress = _maxProgress;
    }
    self.lastReportedProgress = progress;

    NSString *status;
    if (_totalLength > 0 || final) {
        status = _currentSpeed > 0 && !final
            ? [NSString stringWithFormat:@"%.0f%% · %@/s",
               progress * 100.0, LCMultiDownloadFormatBytes(_currentSpeed)]
            : [NSString stringWithFormat:@"%.0f%%", progress * 100.0];
    } else {
        status = [NSString stringWithFormat:@"已下载 %@",
                  LCMultiDownloadFormatBytes((double)_downloadedBytes)];
    }

    [_callbackLock lock];
    NSArray<LCUpdaterMultiDownloadProgressBlock> *blocks = [_progressBlocks copy];
    [_callbackLock unlock];
    LCUpdaterMultiDownload *owner = _owner;
    dispatch_async(dispatch_get_main_queue(), ^{
        [owner capsuleUpdateOnMainForJob:self progress:progress];
        for (LCUpdaterMultiDownloadProgressBlock block in blocks) {
            block(progress, status);
        }
    });
}

@end

#pragma mark - Downloader

@implementation LCUpdaterMultiDownload

+ (instancetype)sharedDownloader {
    static LCUpdaterMultiDownload *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[LCUpdaterMultiDownload alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _jobs = [NSMutableDictionary dictionary];
    }
    return self;
}

- (BOOL)downloadURL:(NSURL * _Nullable)url
               name:(NSString * _Nullable)name
            iconURL:(NSURL * _Nullable)iconURL
           progress:(LCUpdaterMultiDownloadProgressBlock _Nullable)progress
         completion:(LCUpdaterMultiDownloadCompletionBlock _Nullable)completion {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) {
        return NO;
    }
    NSString *extension = url.pathExtension.lowercaseString;
    if (extension.length > 0 && ![extension isEqualToString:@"ipa"]) {
        return NO;
    }
    NSString *key = url.absoluteString;
    if (key.length == 0) {
        return NO;
    }

    LCUpdaterMultiDownloadJob *jobToStart = nil;
    @synchronized (self) {
        LCUpdaterMultiDownloadJob *existing = _jobs[key];
        if (existing && [existing appendProgress:progress completion:completion]) {
            return YES; // de-duplicated onto the in-flight job
        }
        if (existing) {
            [_jobs removeObjectForKey:key]; // finished but not yet unregistered
        }
        LCUpdaterMultiDownloadJob *job = [[LCUpdaterMultiDownloadJob alloc]
            initWithURL:url name:name iconURL:iconURL key:key owner:self];
        [job appendProgress:progress completion:completion];
        _jobs[key] = job;
        jobToStart = job;
    }
    [jobToStart start];
    return YES;
}

- (void)cancelDownloadForURL:(NSURL * _Nullable)url {
    if (![url isKindOfClass:[NSURL class]]) {
        return;
    }
    LCUpdaterMultiDownloadJob *job = nil;
    @synchronized (self) {
        job = _jobs[url.absoluteString];
    }
    [job cancel];
}

- (void)cancelAllDownloads {
    NSArray<LCUpdaterMultiDownloadJob *> *jobs = nil;
    @synchronized (self) {
        jobs = _jobs.allValues;
    }
    for (LCUpdaterMultiDownloadJob *job in jobs) {
        [job cancel];
    }
}

- (BOOL)isDownloadingURL:(NSURL * _Nullable)url {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    @synchronized (self) {
        return _jobs[url.absoluteString] != nil;
    }
}

#pragma mark Job registry / capsule

- (void)jobDidFinish:(LCUpdaterMultiDownloadJob *)job {
    @synchronized (self) {
        if (_jobs[job.key] == job) {
            [_jobs removeObjectForKey:job.key];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self.capsuleJobKey isEqualToString:job.key]) {
            return;
        }
        self.capsuleJobKey = nil;
        // Hand the capsule to another in-flight job, or hide it.
        LCUpdaterMultiDownloadJob *next = nil;
        @synchronized (self) {
            next = self.jobs.allValues.firstObject;
        }
        if (next) {
            [self capsuleUpdateOnMainForJob:next progress:next.lastReportedProgress];
        } else {
            [self capsuleHideOnMain];
        }
    });
}

- (void)capsuleUpdateOnMainForJob:(LCUpdaterMultiDownloadJob *)job
                         progress:(double)progress {
    if (self.capsuleJobKey && ![self.capsuleJobKey isEqualToString:job.key]) {
        return; // capsule is showing another job
    }
    UIWindow *window = LCMultiDownloadForegroundWindow();
    if (!window) {
        return; // retry on the next progress tick
    }
    self.capsuleJobKey = job.key;
    if (!_capsuleView) {
        _capsuleView = [[LCUpdaterMultiDownloadCapsuleView alloc] initWithFrame:CGRectZero];
        _capsuleView.translatesAutoresizingMaskIntoConstraints = NO;
        _capsuleView.alpha = 0.0;
    }
    if (_capsuleView.superview != window) {
        [_capsuleView removeFromSuperview];
        [window addSubview:_capsuleView];
        UILayoutGuide *safeArea = window.safeAreaLayoutGuide;
        NSLayoutConstraint *preferredWidth =
            [_capsuleView.widthAnchor constraintEqualToAnchor:safeArea.widthAnchor
                                                     constant:-32.0];
        preferredWidth.priority = UILayoutPriorityDefaultHigh;
        [NSLayoutConstraint activateConstraints:@[
            [_capsuleView.centerXAnchor constraintEqualToAnchor:window.centerXAnchor],
            [_capsuleView.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor
                                                      constant:-14.0],
            [_capsuleView.heightAnchor constraintEqualToConstant:58.0],
            [_capsuleView.leadingAnchor constraintGreaterThanOrEqualToAnchor:safeArea.leadingAnchor
                                                                     constant:16.0],
            [_capsuleView.trailingAnchor constraintLessThanOrEqualToAnchor:safeArea.trailingAnchor
                                                                   constant:-16.0],
            [_capsuleView.widthAnchor constraintLessThanOrEqualToConstant:520.0],
            preferredWidth,
        ]];
    }
    [_capsuleView updateWithName:job.name ?: @"正在下载"
                         percent:progress * 100.0
                        progress:progress
                         iconURL:job.iconURL
                          jobKey:job.key];
    if (_capsuleView.alpha < 1.0) {
        [UIView animateWithDuration:0.25 animations:^{
            self->_capsuleView.alpha = 1.0;
        }];
    }
}

- (void)capsuleHideOnMain {
    LCUpdaterMultiDownloadCapsuleView *capsule = _capsuleView;
    if (!capsule || !capsule.superview) {
        return;
    }
    [UIView animateWithDuration:0.25 animations:^{
        capsule.alpha = 0.0;
    } completion:^(BOOL finished) {
        // A new job may have claimed the capsule during the fade-out.
        if (capsule.alpha == 0.0 && !self.capsuleJobKey) {
            [capsule removeFromSuperview];
        }
    }];
}

@end
