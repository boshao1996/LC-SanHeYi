// LC-SanHeYi — multi-connection IPA downloader. See the header for the
// contract. ARC, iOS 16. All job state is mutated on the job's serial queue
// (the NSURLSession delegate queue is backed by it); file writes go through
// a second serial queue so seek+write pairs can never interleave.

#import "LCUpdaterMultiDownload.h"
#import "LCUpdaterModel.h"
#import "LCOrbitGitHubProxy.h"
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>

NSErrorDomain const LCUpdaterMultiDownloadErrorDomain = @"LCUpdaterMultiDownloadErrorDomain";

static const int64_t kLCMultiDownloadThresholdBytes = 8 * 1024 * 1024;
static const NSInteger kLCMultiDownloadFirstWorkerCount = 16;
static const NSInteger kLCMultiDownloadSecondWorkerCount = 4;
static const NSInteger kLCMultiDownloadBlockMaxRetries = 2;
// Connection ramp (DownCore-style, ported as an idea, no Swift code):
// a multi attempt starts with 4 workers and adds 2 every second up to
// its cap (16 first tier, 4 after degradation), so a source that chokes
// on a burst of connections is not hit with all 16 at once and a healthy
// source still reaches full parallelism within ~6 s.
static const NSInteger kLCMultiDownloadRampStartWorkers = 4;
static const NSInteger kLCMultiDownloadRampStepWorkers = 2;
static const NSTimeInterval kLCMultiDownloadRampInterval = 1.0;
// Stall cut (DownCore-style): a block connection that delivers no data
// for 15 s is cancelled and retried from the byte it already persisted,
// instead of pinning a worker until the 60 s request timeout. Paused
// jobs never stall-cut, and resuming grants a fresh 15 s window.
static const NSTimeInterval kLCMultiDownloadStallTimeout = 15.0;
static const NSTimeInterval kLCMultiDownloadStallCheckInterval = 2.0;
// Dynamic small blocks: workers pull the next unassigned block as soon as
// they finish one, so a slow connection only ever holds up a single small
// block instead of a whole eighth of the file. Block size scales with the
// file (aiming for ~128 blocks) clamped to 1-8 MB, which bounds the tail
// while keeping the Range-request count sane on multi-GB IPAs.
static const int64_t kLCMultiDownloadMinBlockBytes = 1 * 1024 * 1024;
static const int64_t kLCMultiDownloadMaxBlockBytes = 8 * 1024 * 1024;
static const int64_t kLCMultiDownloadTargetBlockCount = 128;
static const NSTimeInterval kLCMultiDownloadProgressInterval = 0.25;

/// Weak-validator comparison form: W/"x" and "x" are the same
/// validator, and some CDNs flip the W/ prefix (or mint a fresh
/// ETag) per connection for byte-identical content.
static NSString *LCMultiDownloadNormalizedETag(NSString *etag) {
    NSString *text = [etag stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([text hasPrefix:@"W/"]) text = [text substringFromIndex:2];
    return text.length ? text : nil;
}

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
    text = [text stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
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

#pragma mark - Capsule icon (instant load)

/// The capsule used to fetch its icon from the network every time it
/// appeared (placeholder arrow until the fetch landed), even though
/// the source grid / manager pages had almost always just shown --
/// and cached -- that exact icon. Reuse those caches: memory first,
/// then the manager's Caches/LC-SanHeYi/icons/<sha256>.img, then the
/// source grid's Caches/LC-SanHeYi/source-grid-icons/<djb2>.img,
/// all synchronously, so a cached icon is on screen in the same
/// runloop turn as the capsule with no placeholder flash. Only a
/// true cache miss goes to the network (de-duplicated, thumbnailed,
/// then written back to memory + the manager disk cache for reuse).
static NSCache<NSString *, UIImage *> *LCMultiCapsuleIconMemory(void) {
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 128;
        cache.totalCostLimit = 8 * 1024 * 1024;
    });
    return cache;
}

static NSString *LCMultiCapsuleIconGridHash(NSString *str) {
    // Same djb2 as LCSGHashString in LCUpdaterSourceGrid.
    NSUInteger h = 5381;
    const char *cstr = [str UTF8String];
    if (!cstr) return @"0";
    while (*cstr) {
        h = ((h << 5) + h) + (unsigned char)(*cstr++);
    }
    return [NSString stringWithFormat:@"%016lx", (unsigned long)h];
}

static NSString *LCMultiCapsuleIconDiskPath(NSString *key, BOOL gridCache) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(
        NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    if (!caches.length) return nil;
    NSString *dir = [caches stringByAppendingPathComponent:
        gridCache ? @"LC-SanHeYi/source-grid-icons" : @"LC-SanHeYi/icons"];
    NSString *name = gridCache ? LCMultiCapsuleIconGridHash(key)
                               : LCSHA256Hex(key);
    return [dir stringByAppendingPathComponent:
        [name stringByAppendingPathExtension:@"img"]];
}

static UIImage *LCMultiCapsuleIconThumbnail(NSData *data) {
    if (!data.length) return nil;
    CGImageSourceRef source =
        CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return [UIImage imageWithData:data];
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @192,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES};
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(
        source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumb) return [UIImage imageWithData:data];
    UIImage *image = [UIImage imageWithCGImage:thumb];
    CGImageRelease(thumb);
    return image;
}

static void LCMultiCapsuleIconStore(UIImage *image, NSString *key,
                                    BOOL writeDisk) {
    if (!image || !key.length) return;
    NSUInteger cost = (NSUInteger)(image.size.width * image.scale *
                                   image.size.height * image.scale * 4);
    [LCMultiCapsuleIconMemory() setObject:image forKey:key cost:cost];
    if (!writeDisk) return;
    NSString *path = LCMultiCapsuleIconDiskPath(key, NO);
    NSData *png = path ? UIImagePNGRepresentation(image) : nil;
    if (!png.length) return;
    [[NSFileManager defaultManager]
        createDirectoryAtPath:path.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    [png writeToFile:path atomically:YES];
}

/// Synchronous memory/disk hit, or nil. Disk entries are 192px
/// thumbnails written by the manager/source-grid loaders; the size
/// cap keeps a legacy full-size entry from decoding on the main
/// thread (that one falls through to the async fetch instead).
static UIImage *LCMultiCapsuleIconCached(NSURL *url) {
    NSString *key = url.absoluteString;
    if (!key.length) return nil;
    UIImage *image = [LCMultiCapsuleIconMemory() objectForKey:key];
    if (image) return image;
    for (NSNumber *grid in @[@NO, @YES]) {
        NSString *path = LCMultiCapsuleIconDiskPath(key, grid.boolValue);
        NSDictionary *attrs = path ? [[NSFileManager defaultManager]
            attributesOfItemAtPath:path error:nil] : nil;
        unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
        if (!size || size > 1024 * 1024) continue;
        image = LCMultiCapsuleIconThumbnail(
            [NSData dataWithContentsOfFile:path]);
        if (image) {
            LCMultiCapsuleIconStore(image, key, NO);
            return image;
        }
    }
    return nil;
}

/// Cache-first load. A hit completes synchronously on the caller's
/// thread; a miss fetches once per URL (concurrent callers share
/// the fetch) and completes on the main queue. The result is
/// cached even if the capsule has since moved on, so the next
/// appearance is instant.
static void LCMultiCapsuleIconLoad(NSURL *url,
                                   void (^completion)(UIImage * _Nullable)) {
    NSString *scheme = url.scheme.lowercaseString;
    if (!url || (![scheme isEqualToString:@"http"] &&
                 ![scheme isEqualToString:@"https"])) {
        if (completion) completion(nil);
        return;
    }
    UIImage *cached = LCMultiCapsuleIconCached(url);
    if (cached) {
        if (completion) completion(cached);
        return;
    }
    static NSMutableDictionary<NSString *, NSMutableArray *> *inflight;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inflight = [NSMutableDictionary dictionary]; });
    NSString *key = url.absoluteString;
    @synchronized (inflight) {
        NSMutableArray *waiters = inflight[key];
        if (waiters) {
            if (completion) [waiters addObject:[completion copy]];
            return;
        }
        waiters = [NSMutableArray array];
        if (completion) [waiters addObject:[completion copy]];
        inflight[key] = waiters;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 15;
    [[[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
            NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            UIImage *image = nil;
            if (!error && data.length && data.length <= 5 * 1024 * 1024 &&
                (status == 0 || (status >= 200 && status < 300))) {
                image = LCMultiCapsuleIconThumbnail(data);
                if (image) LCMultiCapsuleIconStore(image, key, YES);
            }
            NSArray *waiters = nil;
            @synchronized (inflight) {
                waiters = [inflight[key] copy];
                [inflight removeObjectForKey:key];
            }
            if (waiters.count) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (void (^block)(UIImage *) in waiters) block(image);
                });
            }
        }] resume];
}

#pragma mark - Capsule UI

/// Original (host) download capsule style, matching LCDownloadCapsuleView:
/// system-material card, 20pt continuous corners, 34pt icon (radius 8),
/// subheadline semibold name + caption size on the first line, 4pt bar,
/// caption status under it, 26pt tertiary-fill circle pause/close
/// buttons. Only the two buttons take touches (see hitTest); the body
/// lets touches pass through so it never blocks icons underneath.
@interface LCUpdaterMultiDownloadCapsuleView : UIView
@property (nonatomic, copy, nullable) NSString *jobKey;
@property (nonatomic, copy, nullable) void (^onPause)(void);
@property (nonatomic, copy, nullable) void (^onClose)(void);
/// progress < 0 = indeterminate (connecting / unknown size): bar shows
/// the original capsule's 30% placeholder fill.
- (void)updateWithName:(NSString *)name
              sizeText:(NSString *)sizeText
            statusText:(NSString *)statusText
              progress:(double)progress
                paused:(BOOL)paused
               iconURL:(NSURL * _Nullable)iconURL
                jobKey:(NSString *)jobKey;
@end

@implementation LCUpdaterMultiDownloadCapsuleView {
    UIVisualEffectView *_blurView;
    UIImageView *_iconView;
    UILabel *_nameLabel;
    UILabel *_sizeLabel;
    UILabel *_statusLabel;
    UIView *_barTrack;
    UIView *_barFill;
    double _progressValue;
    UIButton *_pauseButton;
    UIButton *_closeButton;
    NSString *_iconToken;
    BOOL _iconLoaded;
    BOOL _iconLoading;
    NSDate *_iconFailedAt;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) {
        return nil;
    }
    self.backgroundColor = [UIColor clearColor];
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOpacity = 0.15;
    self.layer.shadowRadius = 12.0;
    self.layer.shadowOffset = CGSizeMake(0.0, 4.0);

    _blurView = [[UIVisualEffectView alloc] initWithEffect:
                 [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    _blurView.layer.cornerRadius = 20.0;
    _blurView.layer.cornerCurve = kCACornerCurveContinuous;
    _blurView.layer.masksToBounds = YES;
    [self addSubview:_blurView];

    _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
    _iconView.contentMode = UIViewContentModeScaleAspectFill;
    _iconView.layer.cornerRadius = 8.0;
    _iconView.layer.masksToBounds = YES;
    _iconView.backgroundColor = [UIColor tertiarySystemFillColor];
    _iconView.tintColor = [UIColor secondaryLabelColor];
    _iconView.image = [UIImage systemImageNamed:@"arrow.down"];
    [_blurView.contentView addSubview:_iconView];

    _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _nameLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _nameLabel.font = [UIFont systemFontOfSize:_nameLabel.font.pointSize
                                        weight:UIFontWeightSemibold];
    _nameLabel.numberOfLines = 1;
    _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_blurView.contentView addSubview:_nameLabel];

    _sizeLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _sizeLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _sizeLabel.textColor = [UIColor secondaryLabelColor];
    _sizeLabel.numberOfLines = 1;
    [_blurView.contentView addSubview:_sizeLabel];

    _barTrack = [[UIView alloc] initWithFrame:CGRectZero];
    _barTrack.backgroundColor = [[UIColor secondaryLabelColor]
        colorWithAlphaComponent:0.2];
    _barTrack.layer.cornerRadius = 2.0;
    _barTrack.layer.masksToBounds = YES;
    [_blurView.contentView addSubview:_barTrack];

    _barFill = [[UIView alloc] initWithFrame:CGRectZero];
    _barFill.backgroundColor = [UIColor systemBlueColor];
    _barFill.layer.cornerRadius = 2.0;
    [_barTrack addSubview:_barFill];

    _statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    _statusLabel.textColor = [UIColor secondaryLabelColor];
    _statusLabel.numberOfLines = 1;
    _statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_blurView.contentView addSubview:_statusLabel];

    _pauseButton = [self circleButtonWithSymbol:@"pause.fill" label:@"暂停下载"];
    [_pauseButton addTarget:self action:@selector(pauseTapped)
           forControlEvents:UIControlEventTouchUpInside];
    [_blurView.contentView addSubview:_pauseButton];

    _closeButton = [self circleButtonWithSymbol:@"xmark" label:@"关闭下载"];
    [_closeButton addTarget:self action:@selector(closeTapped)
           forControlEvents:UIControlEventTouchUpInside];
    [_blurView.contentView addSubview:_closeButton];
    return self;
}

- (UIButton *)circleButtonWithSymbol:(NSString *)symbol label:(NSString *)label {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
        configurationWithPointSize:11.0 weight:UIImageSymbolWeightBold];
    [button setImage:[UIImage systemImageNamed:symbol withConfiguration:config]
            forState:UIControlStateNormal];
    button.tintColor = [UIColor secondaryLabelColor];
    button.backgroundColor = [UIColor tertiarySystemFillColor];
    button.layer.cornerRadius = 13.0;
    button.accessibilityLabel = label;
    return button;
}

- (void)pauseTapped {
    if (self.onPause) {
        self.onPause();
    }
}

- (void)closeTapped {
    if (self.onClose) {
        self.onClose();
    }
}

/// Only the pause/close buttons intercept touches; everything else
/// falls through to whatever is under the capsule.
- (UIView * _Nullable)hitTest:(CGPoint)point withEvent:(UIEvent * _Nullable)event {
    if (self.hidden || self.alpha <= 0.01 || !self.userInteractionEnabled) {
        return nil;
    }
    CGPoint inContent = [self convertPoint:point toView:_blurView.contentView];
    for (UIButton *button in @[_closeButton, _pauseButton]) {
        // Slightly enlarged target: 26pt visual, ~40pt touch area.
        if (CGRectContainsPoint(CGRectInset(button.frame, -7.0, -7.0), inContent)) {
            return button;
        }
    }
    return nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    _blurView.frame = bounds;
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds
                                                       cornerRadius:20.0].CGPath;
    // Original capsule geometry: icon 34 leading 12 centred, text column
    // at icon+10, buttons 26 centred with 8 spacing, trailing 12.
    CGFloat iconSize = 34.0;
    _iconView.frame = CGRectMake(12.0, (bounds.size.height - iconSize) / 2.0,
                                 iconSize, iconSize);
    CGFloat buttonSize = 26.0;
    CGFloat buttonY = (bounds.size.height - buttonSize) / 2.0;
    _closeButton.frame = CGRectMake(bounds.size.width - buttonSize - 12.0,
                                    buttonY, buttonSize, buttonSize);
    _pauseButton.frame = CGRectMake(CGRectGetMinX(_closeButton.frame) - buttonSize - 8.0,
                                    buttonY, buttonSize, buttonSize);
    CGFloat buttonsX = CGRectGetMinX(_pauseButton.frame);
    CGFloat textX = CGRectGetMaxX(_iconView.frame) + 10.0;
    CGFloat textRight = buttonsX - 10.0;
    [_sizeLabel sizeToFit];
    CGFloat sizeWidth = MIN(_sizeLabel.bounds.size.width, 120.0);
    _sizeLabel.frame = CGRectMake(textRight - sizeWidth, 12.0, sizeWidth, 16.0);
    _nameLabel.frame = CGRectMake(textX, 10.0,
                                  MAX(textRight - sizeWidth - 8.0 - textX, 40.0), 20.0);
    _barTrack.frame = CGRectMake(textX, 34.0, MAX(textRight - textX, 40.0), 4.0);
    _statusLabel.frame = CGRectMake(textX, 42.0, MAX(textRight - textX, 40.0), 16.0);
    [self layoutBarFillAnimated:NO];
}

- (void)layoutBarFillAnimated:(BOOL)animated {
    CGFloat width = _barTrack.bounds.size.width;
    double fraction = _progressValue < 0 ? 0.3
        : MIN(MAX(_progressValue, 0.0), 1.0);
    CGRect target = CGRectMake(0.0, 0.0, width * (CGFloat)fraction,
                               _barTrack.bounds.size.height);
    if (animated && width > 0) {
        [UIView animateWithDuration:0.3 delay:0.0
                            options:UIViewAnimationOptionCurveEaseOut |
                                    UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            self->_barFill.frame = target;
        } completion:nil];
    } else {
        _barFill.frame = target;
    }
}

- (void)updateWithName:(NSString *)name
              sizeText:(NSString *)sizeText
            statusText:(NSString *)statusText
              progress:(double)progress
                paused:(BOOL)paused
               iconURL:(NSURL * _Nullable)iconURL
                jobKey:(NSString *)jobKey {
    self.jobKey = jobKey;
    _nameLabel.text = name.length > 0 ? name : @"正在下载";
    _sizeLabel.text = sizeText ?: @"";
    _statusLabel.text = statusText.length > 0 ? statusText : @"连接中";
    _progressValue = progress;
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self layoutBarFillAnimated:YES];
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
        configurationWithPointSize:11.0 weight:UIImageSymbolWeightBold];
    [_pauseButton setImage:[UIImage systemImageNamed:paused ? @"play.fill" : @"pause.fill"
                                   withConfiguration:config]
                  forState:UIControlStateNormal];
    _pauseButton.accessibilityLabel = paused ? @"继续下载" : @"暂停下载";

    NSString *token = [NSString stringWithFormat:@"%@|%@",
                       jobKey ?: @"", iconURL.absoluteString ?: @""];
    if ([token isEqualToString:_iconToken]) {
        // Same job ticking: only a failed fetch retries, throttled,
        // instead of the placeholder sticking for the whole download.
        if (_iconLoaded || _iconLoading || !_iconFailedAt ||
            [[NSDate date] timeIntervalSinceDate:_iconFailedAt] < 3.0) {
            return;
        }
    } else {
        _iconToken = [token copy];
        _iconLoaded = NO;
        _iconLoading = NO;
        _iconFailedAt = nil;
        // Synchronous cache hit: real icon in the same turn the
        // capsule appears, no placeholder flash, no network.
        UIImage *cached = LCMultiCapsuleIconCached(iconURL);
        if (cached) {
            _iconView.image = cached;
            _iconLoaded = YES;
            return;
        }
        _iconView.image = [UIImage systemImageNamed:@"arrow.down"];
    }
    NSString *scheme = iconURL.scheme.lowercaseString;
    if (!iconURL || (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"])) {
        return;
    }
    _iconLoading = YES;
    __weak typeof(self) weakSelf = self;
    LCMultiCapsuleIconLoad(iconURL, ^(UIImage *image) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || ![strongSelf->_iconToken isEqualToString:token]) {
            return; // capsule moved on; the cache still kept the icon
        }
        strongSelf->_iconLoading = NO;
        if (image) {
            strongSelf->_iconView.image = image;
            strongSelf->_iconLoaded = YES;
            strongSelf->_iconFailedAt = nil;
        } else {
            strongSelf->_iconFailedAt = [NSDate date];
        }
    });
}

- (void)removeFromSuperview {
    // Do not cancel the shared icon fetch: it populates the cache
    // even while hidden, so the next appearance is instant.
    _iconToken = nil;
    _iconLoaded = NO;
    _iconLoading = NO;
    _iconFailedAt = nil;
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
- (void)capsuleUpdateOnMainForJob:(LCUpdaterMultiDownloadJob *)job
                         progress:(double)progress
                         sizeText:(NSString *)sizeText
                       statusText:(NSString *)statusText
                           paused:(BOOL)paused;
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
@property (nonatomic, assign) int64_t start;          // block: first byte
@property (nonatomic, assign) int64_t end;            // block: last byte (inclusive)
@property (nonatomic, assign) int64_t expectedLength; // -1 when unknown (single)
@property (nonatomic, assign) int64_t receivedLength;
@property (nonatomic, assign) NSInteger blockIndex;   // segment: -1 otherwise
@property (nonatomic, assign) NSTimeInterval lastDataTime; // stall watchdog
@property (nonatomic, assign) NSInteger retryCount;
@property (nonatomic, assign) NSInteger httpStatus;
@property (nonatomic, assign) BOOL intentionalCancel; // we cancelled on purpose
@property (nonatomic, assign) BOOL immediateDowngrade; // retrying cannot help
@property (nonatomic, assign) BOOL probeRangeCaptured; // probe 206 total known, body cut
@property (nonatomic, strong, nullable) NSError *failureError;
@property (nonatomic, strong, nullable) NSURLSessionDataTask *task;
@end

@implementation LCUpdaterMultiDownloadContext
- (instancetype)init {
    self = [super init];
    if (self) {
        _blockIndex = -1;
    }
    return self;
}
@end

@interface LCUpdaterMultiDownloadJob : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, copy, readonly) NSString *key;
@property (nonatomic, copy, readonly, nullable) NSString *name;
@property (nonatomic, strong, readonly, nullable) NSURL *iconURL;
@property (atomic, assign) double lastReportedProgress;
@property (atomic, copy, nullable) NSString *lastCapsuleStatus;
@property (atomic, copy, nullable) NSString *lastCapsuleSize;
@property (atomic, assign) double lastCapsuleProgress; // <0 = indeterminate
@property (atomic, assign) BOOL cancelled;
@property (atomic, assign) BOOL paused;
@property (atomic, assign) BOOL finishedMirror;
- (instancetype)initWithURL:(NSURL *)url
                       name:(NSString * _Nullable)name
                    iconURL:(NSURL * _Nullable)iconURL
                        key:(NSString *)key
                      owner:(LCUpdaterMultiDownload *)owner;
/// Returns NO when the job already finished (caller should start a new job).
- (BOOL)appendProgress:(LCUpdaterMultiDownloadProgressBlock _Nullable)progress
            completion:(LCUpdaterMultiDownloadCompletionBlock _Nullable)completion;
- (void)start;
- (void)togglePause;
- (void)cancel;
// Private helpers defined below, declared here for callers above them.
- (NSURLRequest *)requestForSegmentContext:(LCUpdaterMultiDownloadContext *)context;
- (NSInteger)segmentSlotCount;
- (void)fillWorkers;
- (BOOL)launchNextBlock;
@end

@implementation LCUpdaterMultiDownloadJob {
    NSURL *_url;
    NSURL *_effectiveURL; // final URL after the probe's redirects
    NSArray<NSURL *> *_proxyCandidates;
    NSUInteger _proxyCandidateIndex;
    __weak LCUpdaterMultiDownload *_owner;
    dispatch_queue_t _jobQueue;
    dispatch_queue_t _fileQueue;
    NSURLSession *_session;
    NSMutableDictionary<NSNumber *, LCUpdaterMultiDownloadContext *> *_contexts;
    NSMutableSet<LCUpdaterMultiDownloadContext *> *_pendingRetryContexts;
    NSMutableArray<LCUpdaterMultiDownloadProgressBlock> *_progressBlocks;
    NSMutableArray<LCUpdaterMultiDownloadCompletionBlock> *_completionBlocks;
    NSLock *_callbackLock;
    BOOL _finished; // guarded by _callbackLock
    NSUInteger _generation;
    LCMultiDownloadStage _stage;
    NSInteger _workerCount;       // cap for the current multi attempt
    NSInteger _rampTargetWorkers; // workers allowed right now (ramp)
    int64_t _blockSize;
    int64_t _nextBlockStart; // first byte not yet handed to a worker
    NSInteger _totalBlocks;
    NSInteger _completedBlocks;
    // Per-block resume state, kept across block retries and across the
    // 16 -> 4 degradation within this job: completed blocks are never
    // re-downloaded and a partial block resumes at the byte already
    // written to the preallocated file. Cleared when falling back to a
    // single connection (no Range, nothing to splice) or when the
    // server's validator changes mid-download (splicing would corrupt).
    NSMutableIndexSet *_completedBlockIndexes;
    NSMutableDictionary<NSNumber *, NSNumber *> *_partialBlockBytes;
    BOOL _resumeInvalidated;
    BOOL _resumedAttempt; // this attempt splices persisted blocks
    NSString *_validatorETag;
    NSString *_validatorLastModified;
    // First-response fingerprint, recorded even when the server
    // sends no validators: total size + Last-Modified (when
    // present) + when we saw them. Every later segment response
    // is re-checked against it before its bytes are spliced in,
    // so a file swapped mid-download (same URL, no ETag) is
    // caught by size/time instead of silently mixing versions.
    int64_t _firstResponseTotal; // -1 unknown
    NSString *_firstResponseModified;
    NSTimeInterval _firstResponseTime;
    int64_t _totalLength;      // -1 when unknown
    int64_t _knownTotalLength; // from probe / single response, -1 unknown
    int64_t _downloadedBytes;  // bytes on disk, incl. resumed blocks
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
    // GitHub 加速：候选代理在前、直连最后；失败逐个换线。
    NSMutableArray<NSURL *> *cands = [NSMutableArray array];
    for (NSString *cand in LCSHGitHubProxyCandidateURLs(url.absoluteString)) {
        NSURL *u = [NSURL URLWithString:cand];
        if (u) [cands addObject:u];
    }
    _proxyCandidates = cands;
    _proxyCandidateIndex = 0;
    if (cands.count) { _url = cands[0]; _effectiveURL = cands[0]; }
    _name = [name copy];
    _iconURL = [iconURL copy];
    _key = [key copy];
    _owner = owner;
    _jobQueue = dispatch_queue_create("LCUpdaterMultiDownload.job",
                                      DISPATCH_QUEUE_SERIAL);
    _fileQueue = dispatch_queue_create("LCUpdaterMultiDownload.file",
                                       DISPATCH_QUEUE_SERIAL);
    _contexts = [NSMutableDictionary dictionary];
    _pendingRetryContexts = [NSMutableSet set];
    _progressBlocks = [NSMutableArray array];
    _completionBlocks = [NSMutableArray array];
    _callbackLock = [[NSLock alloc] init];
    _stage = LCMultiDownloadStageProbe;
    _firstResponseTotal = -1;
    _totalLength = -1;
    _knownTotalLength = -1;
    _lastReportedProgress = 0.0;
    _lastCapsuleProgress = -1.0;
    _lastCapsuleStatus = @"连接中";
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

/// Pause/resume every in-flight task together. Tasks created while
/// paused are left un-resumed (see startTaskForContext) and segment
/// retries that come due while paused wait in _pendingRetryContexts;
/// resume starts both groups. Serialized on the job queue with all
/// other state changes, so it cannot race degradation or finishing.
- (void)togglePause {
    dispatch_async(_jobQueue, ^{
        if (self->_finished || self.cancelled) {
            return;
        }
        self.paused = !self.paused;
        // Speed readout must not span the paused interval.
        self->_lastSpeedTime = 0;
        self->_lastSpeedBytes = self->_cumulativeBytes;
        self->_currentSpeed = 0;
        if (self.paused) {
            for (LCUpdaterMultiDownloadContext *context in self->_contexts.allValues) {
                if (context.task.state == NSURLSessionTaskStateRunning) {
                    [context.task suspend];
                }
            }
        } else {
            // Fresh stall window: time spent paused must not count as
            // a stalled connection the moment the job resumes.
            NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
            for (LCUpdaterMultiDownloadContext *context in self->_contexts.allValues) {
                context.lastDataTime = now;
                [context.task resume];
            }
            NSArray<LCUpdaterMultiDownloadContext *> *pending =
                self->_pendingRetryContexts.allObjects;
            [self->_pendingRetryContexts removeAllObjects];
            for (LCUpdaterMultiDownloadContext *context in pending) {
                if (context.generation != self->_generation) {
                    continue; // degraded/cancelled while waiting
                }
                [self startTaskForContext:context
                                  request:[self requestForSegmentContext:context]];
            }
        }
        [self reportProgressForce:YES final:NO];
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
    config.HTTPMaximumConnectionsPerHost = (NSUInteger)kLCMultiDownloadFirstWorkerCount;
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
    context.lastDataTime = [NSDate timeIntervalSinceReferenceDate];
    _contexts[@(task.taskIdentifier)] = context;
    if (!self.paused) {
        [task resume];
    } // else: togglePause resumes it with the rest
}

/// Range request for a block, resuming at the byte already persisted
/// for it (receivedLength is 0 for a fresh block). Retries and the
/// post-degradation restart therefore never re-download block bytes
/// that are already on disk.
- (NSURLRequest *)requestForSegmentContext:(LCUpdaterMultiDownloadContext *)context {
    NSString *range = [NSString stringWithFormat:@"bytes=%lld-%lld",
                       (long long)(context.start + context.receivedLength),
                       (long long)context.end];
    return [self requestWithURL:_effectiveURL range:range];
}

/// Worker slots currently occupied: in-flight block tasks plus block
/// retries waiting out their delay (they will occupy a slot again).
- (NSInteger)segmentSlotCount {
    NSInteger count = (NSInteger)_pendingRetryContexts.count;
    for (LCUpdaterMultiDownloadContext *context in _contexts.allValues) {
        if (context.kind == LCMultiDownloadContextKindSegment) {
            count++;
        }
    }
    return count;
}

/// Launches blocks until the ramp's current worker target is filled
/// or every block is assigned/completed.
- (void)fillWorkers {
    while ([self segmentSlotCount] < _rampTargetWorkers) {
        if (![self launchNextBlock]) {
            break;
        }
    }
}

/// Connection ramp: +2 workers every second from 4 up to the attempt's
/// cap. Generation-scoped, so degradation/cancel/finish stops the
/// chain; while paused the target holds and the chain keeps ticking.
- (void)scheduleRampTickForGeneration:(NSUInteger)generation {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(kLCMultiDownloadRampInterval * NSEC_PER_SEC)),
                   _jobQueue, ^{
        if (generation != self->_generation || self->_finished ||
            self.cancelled || self->_stage != LCMultiDownloadStageMulti) {
            return;
        }
        if (!self.paused &&
            self->_rampTargetWorkers < self->_workerCount) {
            self->_rampTargetWorkers =
                MIN(self->_workerCount,
                    self->_rampTargetWorkers + kLCMultiDownloadRampStepWorkers);
            [self fillWorkers];
        }
        if (self->_rampTargetWorkers < self->_workerCount) {
            [self scheduleRampTickForGeneration:generation];
        }
    });
}

/// Stall watchdog: cuts a block connection that delivered no data for
/// kLCMultiDownloadStallTimeout. The failure error is preset so the
/// completion handler routes it into the normal block retry (which
/// resumes from the persisted byte) instead of treating the cancel
/// as a user cancel. Generation-scoped like the ramp.
- (void)scheduleStallWatchdogForGeneration:(NSUInteger)generation {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(kLCMultiDownloadStallCheckInterval * NSEC_PER_SEC)),
                   _jobQueue, ^{
        if (generation != self->_generation || self->_finished ||
            self.cancelled || self->_stage != LCMultiDownloadStageMulti) {
            return;
        }
        if (!self.paused) {
            NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
            for (LCUpdaterMultiDownloadContext *context in
                 self->_contexts.allValues) {
                if (context.kind != LCMultiDownloadContextKindSegment ||
                    context.failureError || context.lastDataTime <= 0 ||
                    context.task.state != NSURLSessionTaskStateRunning) {
                    continue;
                }
                if (now - context.lastDataTime >= kLCMultiDownloadStallTimeout) {
                    context.failureError =
                        [NSError errorWithDomain:NSURLErrorDomain
                                            code:NSURLErrorTimedOut
                                        userInfo:@{NSLocalizedDescriptionKey:
                                                   @"分块连接停滞，已切断重试"}];
                    [context.task cancel];
                }
            }
        }
        [self scheduleStallWatchdogForGeneration:generation];
    });
}

- (void)startProbe {
    _stage = LCMultiDownloadStageProbe;
    LCUpdaterMultiDownloadContext *context = [[LCUpdaterMultiDownloadContext alloc] init];
    context.kind = LCMultiDownloadContextKindProbe;
    context.expectedLength = 1;
    NSMutableURLRequest *probe = [self requestWithURL:_url range:@"bytes=0-0"];
    // A stalled probe must not pin the capsule at 连接中 for a minute:
    // time out sooner and let the single-connection path try.
    probe.timeoutInterval = 20.0;
    [self startTaskForContext:context request:probe];
}

/// Free-space check for bytes still to write. A resumed multi attempt
/// must not demand the whole file size again: the preallocated file
/// already occupies most of it, so available < total is normal near
/// the end and previously failed the 16->4 degradation outright.
- (BOOL)hasEnoughSpaceForAdditionalBytes:(int64_t)bytes {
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

/// Hands the next unassigned, not-yet-completed block to a free
/// worker, resuming it at its persisted byte when a previous attempt
/// already wrote part of it. Returns NO when every block is assigned
/// or completed (the remaining workers just finish what they hold;
/// blocks are small, so the tail stays short).
- (BOOL)launchNextBlock {
    while (_nextBlockStart < _totalLength) {
        int64_t start = _nextBlockStart;
        int64_t end = MIN(start + _blockSize - 1, _totalLength - 1);
        _nextBlockStart = end + 1;
        NSInteger blockIndex = _blockSize > 0
            ? (NSInteger)(start / _blockSize) : 0;
        if ([_completedBlockIndexes containsIndex:(NSUInteger)blockIndex]) {
            continue; // already on disk from an earlier attempt
        }
        int64_t length = end - start + 1;
        int64_t received = _partialBlockBytes[@(blockIndex)].longLongValue;
        received = MIN(MAX(received, 0), length);
        if (received >= length) {
            [_completedBlockIndexes addIndex:(NSUInteger)blockIndex];
            [_partialBlockBytes removeObjectForKey:@(blockIndex)];
            _completedBlocks = (NSInteger)_completedBlockIndexes.count;
            continue;
        }
        LCUpdaterMultiDownloadContext *context =
            [[LCUpdaterMultiDownloadContext alloc] init];
        context.kind = LCMultiDownloadContextKindSegment;
        context.blockIndex = blockIndex;
        context.start = start;
        context.end = end;
        context.expectedLength = length;
        context.receivedLength = received;
        [self startTaskForContext:context
                          request:[self requestForSegmentContext:context]];
        return YES;
    }
    return NO;
}

- (void)startMultiWithWorkerCount:(NSInteger)workerCount {
    _stage = LCMultiDownloadStageMulti;
    _workerCount = workerCount;
    _totalLength = _knownTotalLength;
    _nextBlockStart = 0;
    int64_t blockSize = (_totalLength + kLCMultiDownloadTargetBlockCount - 1) /
                        kLCMultiDownloadTargetBlockCount;
    blockSize = MAX(kLCMultiDownloadMinBlockBytes,
                    MIN(kLCMultiDownloadMaxBlockBytes, blockSize));
    // Align up to 256 KB so block boundaries stay tidy.
    const int64_t alignment = 256 * 1024;
    blockSize = ((blockSize + alignment - 1) / alignment) * alignment;
    // Resume only when the block layout is unchanged and the server
    // content was not invalidated; otherwise every block is fetched
    // again and overwrites whatever an earlier attempt left behind.
    BOOL canResume = _completedBlockIndexes != nil &&
                     _blockSize == blockSize && !_resumeInvalidated;
    _blockSize = blockSize;
    _totalBlocks = (NSInteger)((_totalLength + _blockSize - 1) / _blockSize);
    if (!canResume) {
        _completedBlockIndexes = [NSMutableIndexSet indexSet];
        _partialBlockBytes = [NSMutableDictionary dictionary];
        _validatorETag = nil;
        _validatorLastModified = nil;
        _downloadedBytes = 0;
        _completedBlocks = 0;
    } else {
        // Rebuild the byte counter from what is already on disk so
        // progress continues where the previous attempt left off.
        int64_t onDisk = 0;
        NSUInteger index = _completedBlockIndexes.firstIndex;
        while (index != NSNotFound) {
            int64_t start = (int64_t)index * _blockSize;
            onDisk += MIN(_blockSize, _totalLength - start);
            index = [_completedBlockIndexes indexGreaterThanIndex:index];
        }
        for (NSNumber *partial in _partialBlockBytes.allValues) {
            onDisk += MIN(MAX(partial.longLongValue, 0), _blockSize);
        }
        _downloadedBytes = MIN(onDisk, _totalLength);
        _completedBlocks = (NSInteger)_completedBlockIndexes.count;
    }
    _resumedAttempt = canResume &&
        (_completedBlockIndexes.count > 0 || _partialBlockBytes.count > 0);
    _resumeInvalidated = NO;
    if (![self hasEnoughSpaceForAdditionalBytes:
            MAX(_totalLength - _downloadedBytes, 0)]) {
        [self finishWithFile:nil
                       error:LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeInsufficientSpace,
                                                  @"存储空间不足")];
        return;
    }
    // Preallocate. On a resumed attempt the file already has exactly
    // this length, so truncating to it keeps the persisted blocks.
    NSError *error = [self truncateFileToLength:_totalLength];
    if (error) {
        [self finishWithFile:nil error:error];
        return;
    }
    if (_completedBlocks >= _totalBlocks) {
        [self validateAndFinish];
        return;
    }
    _rampTargetWorkers = MIN(kLCMultiDownloadRampStartWorkers, workerCount);
    [self fillWorkers];
    if ([self segmentSlotCount] == 0) {
        [self finishWithFile:nil
                       error:LCMultiDownloadError(LCUpdaterMultiDownloadErrorCodeSizeMismatch,
                                                  @"文件大小异常")];
        return;
    }
    [self scheduleRampTickForGeneration:_generation];
    [self scheduleStallWatchdogForGeneration:_generation];
    [self reportProgressForce:YES final:NO];
}

- (void)startSingleFresh {
    _stage = LCMultiDownloadStageSingle;
    _workerCount = 1;
    _totalBlocks = 1;
    _completedBlocks = 0;
    _downloadedBytes = 0;
    // Single connection has no Range to splice persisted blocks into:
    // drop the resume state and rewrite the file from byte 0.
    _completedBlockIndexes = nil;
    _partialBlockBytes = nil;
    _resumeInvalidated = NO;
    _resumedAttempt = NO;
    _validatorETag = nil;
    _validatorLastModified = nil;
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
    // We ask for identity, but a CDN that still gzips makes
    // expectedContentLength the encoded size while NSURLSession
    // delivers decoded bytes: trusting it fails size checks.
    NSString *encoding = [[http valueForHTTPHeaderField:@"Content-Encoding"]
        lowercaseString];
    BOOL contentEncoded = encoding.length > 0 &&
        ![encoding isEqualToString:@"identity"];
    int64_t rangeStart = -1, rangeEnd = -1, rangeTotal = -1;
    BOOL hasRange = LCMultiDownloadParseContentRange(
        [http valueForHTTPHeaderField:@"Content-Range"],
        &rangeStart, &rangeEnd, &rangeTotal);

    switch (context.kind) {
        case LCMultiDownloadContextKindProbe: {
            if (http.statusCode == 206) {
                if (hasRange && rangeStart == 0 && rangeTotal > 0) {
                    _knownTotalLength = rangeTotal;
                    if (_firstResponseTotal <= 0) {
                        _firstResponseTotal = rangeTotal;
                        _firstResponseModified =
                            [[http valueForHTTPHeaderField:@"Last-Modified"] copy];
                        _firstResponseTime =
                            [NSDate timeIntervalSinceReferenceDate];
                    }
                    if (response.URL) {
                        _effectiveURL = response.URL;
                    }
                } else if (hasRange && rangeStart != 0) {
                    context.intentionalCancel = YES;
                    completionHandler(NSURLSessionResponseCancel);
                    return;
                }
                if (hasRange && rangeEnd > 0 && _knownTotalLength > 0) {
                    // Server ignored the range end and is streaming
                    // more than the 1 probe byte (up to the whole
                    // file, discarded): cut it, total is known.
                    context.probeRangeCaptured = YES;
                    context.intentionalCancel = YES;
                    completionHandler(NSURLSessionResponseCancel);
                    return;
                }
                completionHandler(NSURLSessionResponseAllow); // 1 byte, ignored
            } else if (http.statusCode == 200) {
                // Server ignored Range: this response already is the single
                // connection download, keep streaming it to the file.
                context.kind = LCMultiDownloadContextKindSingle;
                context.expectedLength = contentEncoded
                    ? -1 : response.expectedContentLength;
                _stage = LCMultiDownloadStageSingle;
                _workerCount = 1;
                _totalBlocks = 1;
                _downloadedBytes = 0;
                _totalLength = !contentEncoded &&
                        response.expectedContentLength > 0
                    ? response.expectedContentLength : -1;
                if (_totalLength > 0) {
                    _knownTotalLength = _totalLength;
                }
                if (![self hasEnoughSpaceForAdditionalBytes:_totalLength]) {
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
            // A resumed block asks for start+receivedLength onwards,
            // so the response must begin exactly there.
            BOOL valid = http.statusCode == 206 && hasRange && !contentEncoded &&
                         rangeStart == context.start + context.receivedLength &&
                         rangeEnd == context.end &&
                         (rangeTotal <= 0 || rangeTotal == _totalLength);
            if (valid) {
                // Splicing persisted blocks is only safe while the
                // server content is unchanged. A validator change
                // invalidates the resume state; degradation then
                // re-downloads every block instead of mixing versions.
                NSString *etag = LCMultiDownloadNormalizedETag(
                    [http valueForHTTPHeaderField:@"ETag"]);
                NSString *modified =
                    [http valueForHTTPHeaderField:@"Last-Modified"];
                // Record the first-response fingerprint if the
                // probe did not (no-validator servers included).
                if (_firstResponseTotal <= 0 && rangeTotal > 0) {
                    _firstResponseTotal = rangeTotal;
                    _firstResponseModified = [modified copy];
                    _firstResponseTime =
                        [NSDate timeIntervalSinceReferenceDate];
                }
                // Only enforce when actually splicing persisted
                // bytes: a fresh attempt has nothing stale to
                // protect. An ETag mismatch ALONE no longer
                // downgrades: CDNs mint per-connection ETags for
                // identical content, and the range total already
                // matched _totalLength above. Content is treated
                // as changed only when Last-Modified also differs
                // (or the fingerprint size/time disagrees) — weak
                // comparison first, so W/"x" vs "x" never trips.
                BOOL splicing = _resumedAttempt ||
                                context.receivedLength > 0 ||
                                _completedBlockIndexes.count > 0;
                BOOL modifiedDiffers = modified.length > 0 &&
                    _validatorLastModified.length > 0 &&
                    ![modified isEqualToString:_validatorLastModified];
                BOOL fingerprintDiffers =
                    (_firstResponseTotal > 0 && rangeTotal > 0 &&
                     rangeTotal != _firstResponseTotal) ||
                    (modified.length > 0 &&
                     _firstResponseModified.length > 0 &&
                     ![modified isEqualToString:_firstResponseModified]);
                // ETag difference alone (weak-normalized above,
                // size+range already matched) is tolerated.
                BOOL validatorChanged = splicing &&
                    (modifiedDiffers || fingerprintDiffers);
                if (validatorChanged) {
                    _resumeInvalidated = YES;
                    context.immediateDowngrade = YES;
                    context.failureError = LCMultiDownloadError(
                        LCUpdaterMultiDownloadErrorCodeInvalidRangeResponse,
                        @"服务器文件已变化，重新下载");
                    context.intentionalCancel = YES;
                    completionHandler(NSURLSessionResponseCancel);
                    break;
                }
                if (etag.length > 0 && _validatorETag.length == 0) {
                    _validatorETag = [etag copy];
                }
                if (modified.length > 0 &&
                    _validatorLastModified.length == 0) {
                    _validatorLastModified = [modified copy];
                }
                context.lastDataTime = [NSDate timeIntervalSinceReferenceDate];
                completionHandler(NSURLSessionResponseAllow);
            } else {
                if (http.statusCode == 200 || http.statusCode == 416 ||
                    contentEncoded) {
                    // Range not honoured for this block: retrying the same
                    // request cannot help, degrade straight away.
                    context.immediateDowngrade = YES;
                    context.failureError = LCMultiDownloadError(
                        LCUpdaterMultiDownloadErrorCodeInvalidRangeResponse,
                        @"服务器不支持分块下载");
                } else if (http.statusCode == 206) {
                    context.failureError = LCMultiDownloadError(
                        LCUpdaterMultiDownloadErrorCodeInvalidRangeResponse,
                        @"分块响应范围不匹配");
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
                if (contentEncoded) {
                    _totalLength = -1;
                    context.expectedLength = -1;
                } else if (response.expectedContentLength > 0) {
                    _totalLength = response.expectedContentLength;
                    _knownTotalLength = _totalLength;
                    context.expectedLength = _totalLength;
                }
                if (![self hasEnoughSpaceForAdditionalBytes:_totalLength]) {
                    context.failureError = LCMultiDownloadError(
                        LCUpdaterMultiDownloadErrorCodeInsufficientSpace, @"存储空间不足");
                    context.intentionalCancel = YES;
                    completionHandler(NSURLSessionResponseCancel);
                    return;
                }
                completionHandler(NSURLSessionResponseAllow);
            } else if (http.statusCode == 206 && hasRange && rangeStart == 0 &&
                       rangeTotal > 0 && rangeEnd == rangeTotal - 1) {
                // Encoded body: range total is the encoded size,
                // decoded length unknown (see contentEncoded above).
                _totalLength = contentEncoded ? -1 : rangeTotal;
                if (!contentEncoded) _knownTotalLength = rangeTotal;
                context.expectedLength = contentEncoded ? -1 : rangeTotal;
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
            NSError *ioError = nil;
            BOOL ok = [handle seekToOffset:(unsigned long long)offset error:&ioError] &&
                      [handle writeData:data error:&ioError];
            if (!ok) {
                // Wrap raw NSFileHandle errors (disk full etc.) in
                // the FileIO domain: blockFailed only treats that
                // domain as non-retryable, raw NSCocoa/POSIX errors
                // used to retry + degrade twice before failing.
                NSMutableDictionary *info = [NSMutableDictionary dictionary];
                info[NSLocalizedDescriptionKey] =
                    ioError.localizedDescription ?: @"文件写入失败";
                if (ioError) info[NSUnderlyingErrorKey] = ioError;
                error = [NSError errorWithDomain:LCUpdaterMultiDownloadErrorDomain
                                            code:LCUpdaterMultiDownloadErrorCodeFileIO
                                        userInfo:info];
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
    context.lastDataTime = [NSDate timeIntervalSinceReferenceDate];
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
            if ((!error || context.probeRangeCaptured) &&
                context.httpStatus == 206 &&
                _knownTotalLength > kLCMultiDownloadThresholdBytes) {
                [self startMultiWithWorkerCount:kLCMultiDownloadFirstWorkerCount];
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
                if (_proxyCandidateIndex + 1 < _proxyCandidates.count && !self.cancelled) {
                    _proxyCandidateIndex++;
                    _url = _proxyCandidates[_proxyCandidateIndex];
                    _effectiveURL = _url;
                    _knownTotalLength = -1;
                    [self startProbe];
                } else {
                    [self finishWithFile:nil error:failure];
                }
            } else {
                [self validateAndFinish];
            }
            break;
        }
        case LCMultiDownloadContextKindSegment: {
            NSError *failure = context.failureError ?: error;
            if (!failure && context.receivedLength != context.expectedLength) {
                failure = LCMultiDownloadError(
                    LCUpdaterMultiDownloadErrorCodeSizeMismatch, @"分块下载不完整");
            }
            if (!failure) {
                if (context.blockIndex >= 0) {
                    [_completedBlockIndexes
                        addIndex:(NSUInteger)context.blockIndex];
                    [_partialBlockBytes
                        removeObjectForKey:@(context.blockIndex)];
                    _completedBlocks =
                        (NSInteger)_completedBlockIndexes.count;
                } else {
                    _completedBlocks++;
                }
                // Persist the finished block before counting on it
                // for resume; a sync failure surfaces at validation.
                NSFileHandle *handle = _fileHandle;
                dispatch_sync(_fileQueue, ^{
                    @try {
                        [handle synchronizeAndReturnError:nil];
                    } @catch (NSException *exception) {
                        (void)exception;
                    }
                });
                if (_completedBlocks >= _totalBlocks) {
                    [self validateAndFinish];
                } else {
                    // This worker is free: hand it the next small
                    // block, and top up to the ramp target in case
                    // slots freed up while retries were pending.
                    [self launchNextBlock];
                    [self fillWorkers];
                }
            } else {
                [self blockFailed:context error:failure];
            }
            break;
        }
    }
}

#pragma mark Failure handling / degradation

- (void)blockFailed:(LCUpdaterMultiDownloadContext *)context error:(NSError *)error {
    BOOL fileIOError = [error.domain isEqualToString:LCUpdaterMultiDownloadErrorDomain] &&
                       error.code == LCUpdaterMultiDownloadErrorCodeFileIO;
    if (fileIOError) {
        [self finishWithFile:nil error:error];
        return;
    }
    if (!context.immediateDowngrade &&
        context.retryCount < kLCMultiDownloadBlockMaxRetries) {
        // Keep the bytes already written for this block: the retry
        // resumes at start+receivedLength instead of re-downloading
        // them, and the byte counter (hence progress) never drops.
        // A block that somehow holds its full length yet failed is
        // the exception: its range would be empty, so restart it.
        if (context.receivedLength >= context.expectedLength) {
            _downloadedBytes -= context.receivedLength;
            context.receivedLength = 0;
        }
        if (context.blockIndex >= 0) {
            // A 0-byte failure is not a partial block: recording
            // @(0) made the block count as resumed/splicing and
            // inflated partial bookkeeping for no persisted byte.
            if (context.receivedLength > 0) {
                _partialBlockBytes[@(context.blockIndex)] =
                    @(context.receivedLength);
            } else {
                [_partialBlockBytes removeObjectForKey:@(context.blockIndex)];
            }
        }
        context.failureError = nil;
        context.httpStatus = 0;
        context.intentionalCancel = NO;
        context.retryCount++;
        NSUInteger generation = _generation;
        NSTimeInterval delay = 0.5 * (NSTimeInterval)context.retryCount;
        [_pendingRetryContexts addObject:context];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       _jobQueue, ^{
            if (generation != self->_generation || self->_finished || self.cancelled) {
                [self->_pendingRetryContexts removeObject:context];
                return;
            }
            if (self.paused) {
                return; // stays pending; togglePause restarts it on resume
            }
            if (![self->_pendingRetryContexts containsObject:context]) {
                return; // resume already restarted it before the delay fired
            }
            [self->_pendingRetryContexts removeObject:context];
            [self startTaskForContext:context
                              request:[self requestForSegmentContext:context]];
        });
        // The pending retry keeps holding its worker slot, so the
        // ramp cap is never exceeded; fill only tops up slots that
        // are genuinely free.
        [self fillWorkers];
        return;
    }
    // Degrading: remember this block's persisted byte so the next
    // attempt resumes it instead of starting over.
    if (context.blockIndex >= 0 && context.receivedLength > 0 &&
        context.receivedLength < context.expectedLength) {
        _partialBlockBytes[@(context.blockIndex)] =
            @(context.receivedLength);
    }
    [self degradeOrFailWithError:error];
}

- (void)degradeOrFailWithError:(NSError *)error {
    // Record every block's persisted byte before cancelling, so the
    // degraded attempt resumes completed/partial blocks from disk
    // instead of re-downloading the whole file at 4 workers.
    for (LCUpdaterMultiDownloadContext *context in _contexts.allValues) {
        if (context.kind == LCMultiDownloadContextKindSegment &&
            context.blockIndex >= 0 && context.receivedLength > 0 &&
            context.receivedLength < context.expectedLength) {
            _partialBlockBytes[@(context.blockIndex)] =
                @(context.receivedLength);
        }
    }
    for (LCUpdaterMultiDownloadContext *context in _pendingRetryContexts) {
        if (context.blockIndex >= 0 && context.receivedLength > 0 &&
            context.receivedLength < context.expectedLength) {
            _partialBlockBytes[@(context.blockIndex)] =
                @(context.receivedLength);
        }
    }
    // Invalidate every other in-flight block of this attempt.
    _generation++;
    [_pendingRetryContexts removeAllObjects];
    NSArray<LCUpdaterMultiDownloadContext *> *inFlight = _contexts.allValues;
    [_contexts removeAllObjects];
    for (LCUpdaterMultiDownloadContext *context in inFlight) {
        [context.task cancel];
    }
    if (_stage == LCMultiDownloadStageMulti &&
        _workerCount > kLCMultiDownloadSecondWorkerCount) {
        [self startMultiWithWorkerCount:kLCMultiDownloadSecondWorkerCount];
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
    self.finishedMirror = YES;
    NSArray<LCUpdaterMultiDownloadCompletionBlock> *completions = [_completionBlocks copy];
    [_progressBlocks removeAllObjects];
    [_completionBlocks removeAllObjects];
    [_callbackLock unlock];

    _generation++; // stale tasks / pending retries become no-ops
    [_pendingRetryContexts removeAllObjects];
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

    // Capsule wording mirrors the original capsule's status line
    // (下载中 45% / 已暂停 / 连接中), never a bare stuck 0%: connecting
    // until the first byte, downloaded bytes when the size is unknown.
    BOOL paused = self.paused;
    NSString *capsuleStatus;
    NSString *capsuleSize;
    double capsuleProgress;
    if (final) {
        capsuleStatus = @"下载中 100%";
        capsuleSize = LCMultiDownloadFormatBytes((double)MAX(_totalLength, _downloadedBytes));
        capsuleProgress = 1.0;
    } else if (_downloadedBytes <= 0) {
        capsuleStatus = paused ? @"已暂停" : @"连接中";
        capsuleSize = _totalLength > 0
            ? LCMultiDownloadFormatBytes((double)_totalLength) : @"";
        capsuleProgress = -1.0;
    } else if (_totalLength > 0) {
        capsuleStatus = paused
            ? [NSString stringWithFormat:@"已暂停 %.0f%%", progress * 100.0]
            : (_currentSpeed > 0
               ? [NSString stringWithFormat:@"下载中 %.0f%% · %@/s",
                  progress * 100.0, LCMultiDownloadFormatBytes(_currentSpeed)]
               : [NSString stringWithFormat:@"下载中 %.0f%%", progress * 100.0]);
        capsuleSize = [NSString stringWithFormat:@"%@ / %@",
                       LCMultiDownloadFormatBytes((double)_downloadedBytes),
                       LCMultiDownloadFormatBytes((double)_totalLength)];
        capsuleProgress = progress;
    } else {
        capsuleStatus = paused ? @"已暂停" : @"下载中";
        capsuleSize = [NSString stringWithFormat:@"已下载 %@",
                       LCMultiDownloadFormatBytes((double)_downloadedBytes)];
        capsuleProgress = -1.0;
    }
    self.lastCapsuleStatus = capsuleStatus;
    self.lastCapsuleSize = capsuleSize;
    self.lastCapsuleProgress = capsuleProgress;

    [_callbackLock lock];
    NSArray<LCUpdaterMultiDownloadProgressBlock> *blocks = [_progressBlocks copy];
    [_callbackLock unlock];
    LCUpdaterMultiDownload *owner = _owner;
    dispatch_async(dispatch_get_main_queue(), ^{
        [owner capsuleUpdateOnMainForJob:self
                                progress:capsuleProgress
                                sizeText:capsuleSize
                              statusText:capsuleStatus
                                  paused:paused];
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
    // Warm the capsule icon now, before the probe/first progress
    // tick puts the capsule on screen; a cache hit is a no-op and
    // a miss shares the one fetch with the capsule itself.
    LCMultiCapsuleIconLoad(iconURL, nil);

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

- (void)togglePauseForURL:(NSURL * _Nullable)url {
    if (![url isKindOfClass:[NSURL class]]) {
        return;
    }
    LCUpdaterMultiDownloadJob *job = nil;
    @synchronized (self) {
        job = _jobs[url.absoluteString];
    }
    [job togglePause];
}

- (BOOL)isPausedURL:(NSURL * _Nullable)url {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    @synchronized (self) {
        LCUpdaterMultiDownloadJob *job = _jobs[url.absoluteString];
        return job && !job.finishedMirror && job.paused;
    }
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
        LCUpdaterMultiDownloadJob *job = _jobs[url.absoluteString];
        return job && !job.finishedMirror;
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
        // Skip finished-but-not-yet-unregistered jobs: handing over
        // to one left the capsule showing the finished job forever
        // (its capsule update early-returns, its jobDidFinish then
        // finds a mismatched key and also returns).
        LCUpdaterMultiDownloadJob *next = nil;
        @synchronized (self) {
            for (LCUpdaterMultiDownloadJob *candidate in self.jobs.allValues) {
                if (!candidate.finishedMirror) { next = candidate; break; }
            }
        }
        if (next) {
            // Preset the key so a finish racing this handover is
            // recognised by capsuleUpdateOnMainForJob and hides
            // the capsule instead of stranding it.
            self.capsuleJobKey = next.key;
            [self capsuleUpdateOnMainForJob:next
                                   progress:next.lastCapsuleProgress
                                   sizeText:next.lastCapsuleSize ?: @""
                                 statusText:next.lastCapsuleStatus ?: @"连接中"
                                     paused:next.paused];
        } else {
            [self capsuleHideOnMain];
        }
    });
}

- (void)capsuleUpdateOnMainForJob:(LCUpdaterMultiDownloadJob *)job
                         progress:(double)progress
                         sizeText:(NSString *)sizeText
                       statusText:(NSString *)statusText
                           paused:(BOOL)paused {
    if (job.finishedMirror) {
        // Stale progress tick after finishing must not re-show it;
        // if it still owns the capsule (handover race), hide it.
        if ([self.capsuleJobKey isEqualToString:job.key]) {
            self.capsuleJobKey = nil;
            [self capsuleHideOnMain];
        }
        return;
    }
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
        __weak typeof(self) weakSelf = self;
        _capsuleView.onPause = ^{
            [weakSelf capsulePauseTapped];
        };
        _capsuleView.onClose = ^{
            [weakSelf capsuleCloseTapped];
        };
    }
    if (_capsuleView.superview != window) {
        [_capsuleView removeFromSuperview];
        [window addSubview:_capsuleView];
        UILayoutGuide *safeArea = window.safeAreaLayoutGuide;
        // Full width (12pt margins both sides), moved up clear of the
        // tab bar and the source page's floating menu button (48pt at
        // trailing -18, bottom -68, so its top edge sits at -116):
        // capsule bottom at -124 leaves an 8pt gap above that button
        // instead of covering it or the tab icons.
        [NSLayoutConstraint activateConstraints:@[
            [_capsuleView.leadingAnchor constraintEqualToAnchor:safeArea.leadingAnchor
                                                       constant:12.0],
            [_capsuleView.trailingAnchor constraintEqualToAnchor:safeArea.trailingAnchor
                                                        constant:-12.0],
            [_capsuleView.bottomAnchor constraintEqualToAnchor:safeArea.bottomAnchor
                                                      constant:-124.0],
            [_capsuleView.heightAnchor constraintEqualToConstant:68.0],
        ]];
    }
    [_capsuleView updateWithName:job.name ?: @"正在下载"
                        sizeText:sizeText ?: @""
                      statusText:statusText ?: @"连接中"
                        progress:progress
                          paused:paused
                         iconURL:job.iconURL
                          jobKey:job.key];
    if (_capsuleView.alpha < 1.0) {
        [UIView animateWithDuration:0.25 animations:^{
            self->_capsuleView.alpha = 1.0;
        }];
    }
}

- (LCUpdaterMultiDownloadJob * _Nullable)capsuleJob {
    if (!self.capsuleJobKey) {
        return nil;
    }
    @synchronized (self) {
        return _jobs[self.capsuleJobKey];
    }
}

- (void)capsulePauseTapped {
    [[self capsuleJob] togglePause];
}

- (void)capsuleCloseTapped {
    // Cancel only: jobDidFinish hides the capsule (or hands it to the
    // next job). The NSURLErrorCancelled completion must not fall back
    // to the host download — see LCUpdaterService.
    [[self capsuleJob] cancel];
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
