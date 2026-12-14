// LC-SanHeYi — see LCDownloadProgressUI.h. Transplanted from
// vaeann/LiveContainer pre-release LCSourceInstallButton.swift
// (ring) and LCDownloadView.swift DownloadCapsule (bottom bar): capsule
// HStack spacing 10, 34pt icon radius 8, 4pt progress bar,
// subheadline semibold name, caption status, 26pt tertiary-fill
// circle pause/cancel buttons.
#import "LCDownloadProgressUI.h"

NSString * const LCDownloadProgressDidChangeNotification =
    @"LCDownloadProgressDidChangeNotification";

#pragma mark - Ring

@implementation LCDownloadRingView {
    CAShapeLayer *_track;
    CAShapeLayer *_arc;
    UIImageView *_glyph;
    UIActivityIndicatorView *_spinner;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _ringTint = [UIColor systemBlueColor];
        _track = [CAShapeLayer layer];
        _track.fillColor = [UIColor clearColor].CGColor;
        _track.strokeColor = [[UIColor secondaryLabelColor]
            colorWithAlphaComponent:0.25].CGColor;
        _track.lineWidth = 2.5;
        _arc = [CAShapeLayer layer];
        _arc.fillColor = [UIColor clearColor].CGColor;
        _arc.lineWidth = 2.5;
        _arc.lineCap = kCALineCapRound;
        _arc.strokeStart = 0;
        _arc.strokeEnd = 0;
        [self.layer addSublayer:_track];
        [self.layer addSublayer:_arc];
        _glyph = [[UIImageView alloc] init];
        _glyph.contentMode = UIViewContentModeCenter;
        [self addSubview:_glyph];
        _spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        _spinner.hidesWhenStopped = YES;
        _spinner.transform = CGAffineTransformMakeScale(0.7, 0.7);
        [self addSubview:_spinner];
        self.accessibilityTraits = UIAccessibilityTraitButton;
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat side = MIN(30, MIN(self.bounds.size.width, self.bounds.size.height));
    if (side <= 2.5) return; // zero frame during cell setup: no negative-radius arc
    CGRect box = CGRectMake((self.bounds.size.width - side) / 2,
                            (self.bounds.size.height - side) / 2, side, side);
    UIBezierPath *circle = [UIBezierPath
        bezierPathWithArcCenter:CGPointMake(side / 2, side / 2)
                         radius:side / 2 - 1.25
                     startAngle:-M_PI_2 endAngle:M_PI * 1.5 clockwise:YES];
    for (CAShapeLayer *layer in @[_track, _arc]) {
        layer.frame = box;
        layer.path = circle.CGPath;
    }
    _glyph.frame = self.bounds;
    _spinner.center = CGPointMake(CGRectGetMidX(self.bounds),
                                  CGRectGetMidY(self.bounds));
    [self refresh];
}
- (void)setPhase:(LCDownloadPhase)phase { _phase = phase; [self refresh]; }
- (void)setProgress:(double)progress { _progress = progress; [self refresh]; }
- (void)setPaused:(BOOL)paused { _paused = paused; [self refresh]; }
- (void)setRingTint:(UIColor *)ringTint { _ringTint = ringTint; [self refresh]; }
- (void)refresh {
    _arc.strokeColor = _ringTint.CGColor;
    _glyph.tintColor = _ringTint;
    NSString *symbol = nil;
    CGFloat glyphSize = 9;
    switch (_phase) {
        case LCDownloadPhaseQueued:
            symbol = @"ellipsis"; glyphSize = 10;
            _glyph.tintColor = [UIColor secondaryLabelColor];
            _arc.strokeEnd = 0;
            break;
        case LCDownloadPhaseDownloading:
            symbol = _paused ? @"play.fill" : @"pause.fill";
            _arc.strokeEnd = _progress < 0 ? 0
                : MIN(MAX(_progress, 0), 1);
            break;
        case LCDownloadPhaseInstalling:
            _arc.strokeEnd = 1;
            break;
        default:
            _arc.strokeEnd = 0;
            break;
    }
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration
        configurationWithPointSize:glyphSize weight:UIImageSymbolWeightBold];
    _glyph.image = symbol
        ? [UIImage systemImageNamed:symbol withConfiguration:cfg] : nil;
    if (_phase == LCDownloadPhaseInstalling) {
        [_spinner startAnimating];
    } else {
        [_spinner stopAnimating];
    }
    self.accessibilityLabel = _phase == LCDownloadPhaseQueued
        ? @"等待下载" : (_paused ? @"继续下载" : @"暂停下载");
}
@end

#pragma mark - Bottom capsule

@interface LCDownloadCapsuleView : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *sizeLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIView *barTrack;
@property (nonatomic, strong) UIView *barFill;
@property (nonatomic, strong) UIButton *pauseButton;
@property (nonatomic, strong) UIButton *cancelButton;
@end

@implementation LCDownloadCapsuleView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        // Material card chrome, vaeann downloadCapsuleChrome look.
        UIVisualEffectView *bg = [[UIVisualEffectView alloc]
            initWithEffect:[UIBlurEffect
                effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        bg.layer.cornerRadius = 20;
        bg.layer.cornerCurve = kCACornerCurveContinuous;
        bg.clipsToBounds = YES;
        bg.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:bg];
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.15;
        self.layer.shadowRadius = 12;
        self.layer.shadowOffset = CGSizeMake(0, 4);

        _iconView = [[UIImageView alloc] init];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.layer.cornerRadius = 8;
        _iconView.clipsToBounds = YES;
        _iconView.backgroundColor = [UIColor tertiarySystemFillColor];
        _iconView.tintColor = [UIColor secondaryLabelColor];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;

        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        _nameLabel.font = [UIFont systemFontOfSize:_nameLabel.font.pointSize
                                            weight:UIFontWeightSemibold];
        _nameLabel.numberOfLines = 1;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _sizeLabel = [[UILabel alloc] init];
        _sizeLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        _sizeLabel.textColor = [UIColor secondaryLabelColor];
        _sizeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_sizeLabel setContentHuggingPriority:UILayoutPriorityRequired
                                       forAxis:UILayoutConstraintAxisHorizontal];

        _statusLabel = [[UILabel alloc] init];
        _statusLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        _statusLabel.textColor = [UIColor secondaryLabelColor];
        _statusLabel.numberOfLines = 1;
        _statusLabel.translatesAutoresizingMaskIntoConstraints = NO;

        _barTrack = [[UIView alloc] init];
        _barTrack.backgroundColor = [[UIColor secondaryLabelColor]
            colorWithAlphaComponent:0.2];
        _barTrack.layer.cornerRadius = 2;
        _barTrack.clipsToBounds = YES;
        _barTrack.translatesAutoresizingMaskIntoConstraints = NO;
        _barFill = [[UIView alloc] init];
        _barFill.backgroundColor = [UIColor systemBlueColor];
        _barFill.layer.cornerRadius = 2;
        [_barTrack addSubview:_barFill];

        _pauseButton = [self circleButton:@"pause.fill" label:@"暂停下载"];
        _cancelButton = [self circleButton:@"xmark" label:@"取消下载"];

        for (UIView *v in @[_iconView, _nameLabel, _sizeLabel, _barTrack,
                            _statusLabel, _pauseButton, _cancelButton]) {
            [self addSubview:v];
        }
        [NSLayoutConstraint activateConstraints:@[
            [bg.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [bg.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [bg.topAnchor constraintEqualToAnchor:self.topAnchor],
            [bg.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:12],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:34],
            [_iconView.heightAnchor constraintEqualToConstant:34],
            [_nameLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:10],
            [_nameLabel.topAnchor constraintEqualToAnchor:self.topAnchor constant:10],
            [_sizeLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:_nameLabel.trailingAnchor constant:8],
            [_sizeLabel.firstBaselineAnchor constraintEqualToAnchor:_nameLabel.firstBaselineAnchor],
            [_barTrack.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_barTrack.topAnchor constraintEqualToAnchor:_nameLabel.bottomAnchor constant:4],
            [_barTrack.heightAnchor constraintEqualToConstant:4],
            [_statusLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_statusLabel.topAnchor constraintEqualToAnchor:_barTrack.bottomAnchor constant:4],
            [_statusLabel.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-10],
            [_pauseButton.leadingAnchor constraintEqualToAnchor:_sizeLabel.trailingAnchor constant:10],
            [_pauseButton.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_pauseButton.widthAnchor constraintEqualToConstant:26],
            [_pauseButton.heightAnchor constraintEqualToConstant:26],
            [_cancelButton.leadingAnchor constraintEqualToAnchor:_pauseButton.trailingAnchor constant:8],
            [_cancelButton.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_cancelButton.widthAnchor constraintEqualToConstant:26],
            [_cancelButton.heightAnchor constraintEqualToConstant:26],
            [_cancelButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-12],
            [_barTrack.trailingAnchor constraintEqualToAnchor:_pauseButton.leadingAnchor constant:-10],
            [_statusLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_pauseButton.leadingAnchor constant:-10],
        ]];
    }
    return self;
}
- (UIButton *)circleButton:(NSString *)symbol label:(NSString *)label {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration
        configurationWithPointSize:11 weight:UIImageSymbolWeightBold];
    [b setImage:[UIImage systemImageNamed:symbol withConfiguration:cfg]
       forState:UIControlStateNormal];
    b.tintColor = [UIColor secondaryLabelColor];
    b.backgroundColor = [UIColor tertiarySystemFillColor];
    b.layer.cornerRadius = 13;
    b.accessibilityLabel = label;
    b.translatesAutoresizingMaskIntoConstraints = NO;
    return b;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    // Width is set by the manager from progress; keep the fill a
    // plain frame so it animates with the 0.3s ease-out below.
}
- (void)setBarProgress:(double)progress {
    CGFloat w = self.barTrack.bounds.size.width;
    CGFloat target = progress < 0 ? w * 0.3
        : w * MIN(MAX(progress, 0), 1);
    [UIView animateWithDuration:0.3 delay:0
                        options:UIViewAnimationOptionCurveEaseOut |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.barFill.frame = CGRectMake(0, 0, target,
                                        self.barTrack.bounds.size.height);
    } completion:nil];
}
@end

#pragma mark - Manager (vaeann DownloadHelper state, transplanted)

// Transplanted from vaeann/LiveContainer (pre-release / nightly,
// the build WU runs) instead of mirroring its capsule:
//   LCDownloadView.swift      DownloadHelper + DownloadCapsule
//   LCSourceInstallButton.swift  ring + lcSourceInstallStatusText
// The host owns the transfer; its DownloadHelper is a Swift
// ObservableObject with no @objc surface, but its
// URLSessionDownloadDelegate methods are ObjC-visible, so the
// exact byte counts / finish / error the helper itself publishes
// are read by hooking those three delegate methods on the host
// class. Phase model matches LCSourceInstallPhase
// (queued/downloading/installing) plus isPaused; status text is
// lcSourceInstallStatusText with the host's own localized strings.
// Pause/cancel still go through the host capsule's buttons so the
// host's own pauseDownload()/cancel() (and its cancel
// confirmation) run unchanged — those two are Swift-only and
// cannot be called from ObjC.

#import <objc/runtime.h>
#import "LCUpdaterCore.h"

static NSString *LCHostLoc(NSString *key, NSString *fallback) {
    NSString *value = NSLocalizedStringFromTableInBundle(
        key, nil, [NSBundle mainBundle], nil);
    return [value isEqualToString:key] ? fallback : value;
}
static NSString *LCFormatBytes(int64_t bytes) {
    // vaeann formatBytes: KB/MB/GB, file count style.
    NSByteCountFormatter *formatter = [[NSByteCountFormatter alloc] init];
    formatter.allowedUnits = NSByteCountFormatterUseKB |
        NSByteCountFormatterUseMB | NSByteCountFormatterUseGB;
    formatter.countStyle = NSByteCountFormatterCountStyleFile;
    return [formatter stringFromByteCount:bytes];
}

@interface LCDownloadProgressManager ()
@property (nonatomic, copy, nullable) NSString *activeBundleID;
@property (nonatomic, copy, nullable) NSString *activeName;
@property (nonatomic, assign) LCDownloadPhase activePhase;
@property (nonatomic, assign) double progress;
@property (nonatomic, assign) BOOL paused;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, copy) NSString *sizeText;
- (void)hostDidWriteBytes:(int64_t)written total:(int64_t)total
                     task:(NSURLSessionDownloadTask *)task;
- (void)hostDidFinishTask:(NSURLSessionDownloadTask *)task;
- (void)hostDidCompleteTask:(NSURLSessionTask *)task error:(NSError *)error;
@end

// Original DownloadHelper delegate IMPs, called through after
// recording the same values the helper publishes.
static void (*LCOrigDidWrite)(id, SEL, NSURLSession *,
    NSURLSessionDownloadTask *, int64_t, int64_t, int64_t);
static void (*LCOrigDidFinish)(id, SEL, NSURLSession *,
    NSURLSessionDownloadTask *, NSURL *);
static void (*LCOrigDidComplete)(id, SEL, NSURLSession *,
    NSURLSessionTask *, NSError *);

static void LCDidWrite(id self, SEL _cmd, NSURLSession *session,
        NSURLSessionDownloadTask *task, int64_t bytesWritten,
        int64_t totalWritten, int64_t totalExpected) {
    [[LCDownloadProgressManager sharedManager]
        hostDidWriteBytes:totalWritten total:totalExpected task:task];
    if (LCOrigDidWrite) LCOrigDidWrite(self, _cmd, session, task,
                                       bytesWritten, totalWritten,
                                       totalExpected);
}
static void LCDidFinish(id self, SEL _cmd, NSURLSession *session,
        NSURLSessionDownloadTask *task, NSURL *location) {
    [[LCDownloadProgressManager sharedManager] hostDidFinishTask:task];
    if (LCOrigDidFinish) LCOrigDidFinish(self, _cmd, session, task, location);
}
static void LCDidComplete(id self, SEL _cmd, NSURLSession *session,
        NSURLSessionTask *task, NSError *error) {
    [[LCDownloadProgressManager sharedManager]
        hostDidCompleteTask:task error:error];
    if (LCOrigDidComplete) LCOrigDidComplete(self, _cmd, session, task, error);
}

static BOOL LCHooksInstalled = NO;
static void LCInstallDownloadHooks(void) {
    if (LCHooksInstalled) return;
    Class cls = NSClassFromString(@"LiveContainerSwiftUI.DownloadHelper");
    if (!cls) cls = NSClassFromString(
        @"_TtC18LiveContainerSwiftUI14DownloadHelper");
    SEL writeSel = @selector(URLSession:downloadTask:didWriteData:
        totalBytesWritten:totalBytesExpectedToWrite:);
    if (!cls || ![cls instancesRespondToSelector:writeSel]) {
        // Fallback: any loaded *DownloadHelper with the delegate
        // surface (module name differs across host builds).
        int count = objc_getClassList(NULL, 0);
        Class *classes = (Class *)malloc(sizeof(Class) * MAX(count, 1));
        count = objc_getClassList(classes, count);
        for (int i = 0; i < count && !cls; i++) {
            NSString *name = NSStringFromClass(classes[i]);
            if ([name hasSuffix:@"DownloadHelper"] &&
                [classes[i] instancesRespondToSelector:writeSel]) {
                cls = classes[i];
            }
        }
        free(classes);
    }
    if (!cls) return; // official LC: no helper, plugin UI stays idle
    struct { SEL sel; IMP imp; IMP *orig; } hooks[] = {
        { writeSel, (IMP)LCDidWrite, (IMP *)&LCOrigDidWrite },
        { @selector(URLSession:downloadTask:didFinishDownloadingToURL:),
          (IMP)LCDidFinish, (IMP *)&LCOrigDidFinish },
        { @selector(URLSession:task:didCompleteWithError:),
          (IMP)LCDidComplete, (IMP *)&LCOrigDidComplete },
    };
    for (int i = 0; i < 3; i++) {
        Method m = class_getInstanceMethod(cls, hooks[i].sel);
        if (m) *hooks[i].orig = method_setImplementation(m, hooks[i].imp);
    }
    LCHooksInstalled = LCOrigDidWrite != NULL;
}

__attribute__((constructor))
static void LCDownloadProgressEntry(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!LCUpdaterIsHostUI()) return;
        LCInstallDownloadHooks();
        // Touch the manager so its notification observers exist
        // before the first download starts.
        [LCDownloadProgressManager sharedManager];
    });
}

@implementation LCDownloadProgressManager {
    NSMutableArray<NSString *> *_queuedBundleIDs;
    NSMutableDictionary<NSString *, NSString *> *_namesByBundleID;
    NSURL *_activeIconURL;
    UIImage *_activeIcon;
    NSTimer *_timer;
    NSDate *_deadline;
    NSDate *_foreignSince;    // active job adopted from host, no bundle
    NSDate *_installingSince;
    NSDate *_pauseVerifyAt;   // cancelled error: pause or cancel?
    int _capsuleAbsentPolls;
    __weak NSURLSessionTask *_activeTask;
    LCDownloadCapsuleView *_capsule;
    __weak UIView *_hostBar;
    NSString *_lastBroadcast;
}
+ (instancetype)sharedManager {
    static LCDownloadProgressManager *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[self alloc] init]; });
    return inst;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _queuedBundleIDs = [NSMutableArray array];
        _namesByBundleID = [NSMutableDictionary dictionary];
        _progress = -1;
        _statusText = @"";
        _sizeText = @"";
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        // vaeann: capsule cancel drains the whole queue.
        [nc addObserver:self selector:@selector(hostCancelAll)
                   name:@"InstallCancelAllNotification" object:nil];
        // vaeann: source-row cancel of a waiting job.
        [nc addObserver:self selector:@selector(hostCancelJob:)
                   name:@"InstallCancelJobNotification" object:nil];
    }
    return self;
}
- (void)hostCancelAll {
    [_queuedBundleIDs removeAllObjects];
    [self finishActive];
}
- (void)hostCancelJob:(NSNotification *)note {
    NSString *bid = [note.object isKindOfClass:[NSString class]]
        ? note.object : nil;
    if (bid) [_queuedBundleIDs removeObject:bid];
    [self refreshStatusText];
    [self broadcastIfChanged];
}

#pragma mark Job bookkeeping (vaeann sourceInstallStates model)

- (void)noteInstallStartedBundleID:(NSString *)bundleID
                              name:(NSString *)name
                           iconURL:(NSURL *)iconURL {
    // Deferred one runloop turn: the caller posts the host install
    // notification right after this returns; touching the window
    // synchronously inside the tap handler crashed on download tap.
    dispatch_async(dispatch_get_main_queue(), ^{
        LCInstallDownloadHooks();
        [self noteInstallStartedNowBundleID:bundleID name:name
                                    iconURL:iconURL];
    });
}
- (void)noteInstallStartedNowBundleID:(NSString *)bundleID
                                 name:(NSString *)name
                              iconURL:(NSURL *)iconURL {
    if (bundleID.length && name.length) _namesByBundleID[bundleID] = name;
    BOOL adoptForeign = _activePhase != LCDownloadPhaseNone &&
        !_activeBundleID.length && _foreignSince &&
        [[NSDate date] timeIntervalSinceDate:_foreignSince] < 15;
    if (_activePhase == LCDownloadPhaseNone || adoptForeign) {
        // vaeann: queued ring first; downloading when the queue
        // processor starts the job (first delegate write here).
        if (!adoptForeign) {
            _activePhase = LCDownloadPhaseQueued;
            _progress = -1;
            _paused = NO;
        }
        _activeBundleID = [bundleID copy];
        _activeName = [name copy];
        _activeIconURL = iconURL;
        _activeIcon = nil;
        _foreignSince = nil;
        [self loadActiveIcon];
    } else if (bundleID.length &&
               ![bundleID isEqualToString:_activeBundleID] &&
               ![_queuedBundleIDs containsObject:bundleID]) {
        [_queuedBundleIDs addObject:bundleID];
    }
    _deadline = [NSDate dateWithTimeIntervalSinceNow:15 * 60];
    [self startTimer];
    [self refreshStatusText];
    [self broadcastIfChanged];
}
- (void)loadActiveIcon {
    NSURL *url = _activeIconURL;
    if (!url) return;
    NSString *bid = _activeBundleID;
    [[[NSURLSession sharedSession] dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
            UIImage *img = data.length ? [UIImage imageWithData:data] : nil;
            if (!img) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([self->_activeBundleID isEqualToString:bid]) {
                    self->_activeIcon = img;
                    [self updateCapsule];
                }
            });
        }] resume];
}
- (LCDownloadPhase)phaseForBundleID:(NSString *)bundleID {
    if (!bundleID.length) return LCDownloadPhaseNone;
    if ([bundleID isEqualToString:_activeBundleID]) return _activePhase;
    if ([_queuedBundleIDs containsObject:bundleID])
        return LCDownloadPhaseQueued;
    return LCDownloadPhaseNone;
}
- (void)startTimer {
    if (_timer) return;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES
        block:^(__unused NSTimer *t) { [self poll]; }];
    _timer.tolerance = 0.1;
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}
- (void)finishActive {
    // Next queued job becomes active in queued phase until its
    // first delegate write (vaeann setSourceInstallState order).
    NSString *next = _queuedBundleIDs.firstObject;
    if (next) [_queuedBundleIDs removeObjectAtIndex:0];
    _activeBundleID = [next copy];
    _activeName = next ? _namesByBundleID[next] : nil;
    _activeIcon = nil;
    _activeIconURL = nil;
    _activeTask = nil;
    _foreignSince = nil;
    _installingSince = nil;
    _pauseVerifyAt = nil;
    _capsuleAbsentPolls = 0;
    _activePhase = next ? LCDownloadPhaseQueued : LCDownloadPhaseNone;
    _progress = -1;
    _paused = NO;
    if (!next) {
        [_timer invalidate]; _timer = nil;
        [_capsule removeFromSuperview]; _capsule = nil;
    }
    [self refreshStatusText];
    [self broadcastIfChanged];
}
/// lcSourceInstallStatusText + capsule sizeText, host strings.
- (void)refreshStatusText {
    switch (_activePhase) {
        case LCDownloadPhaseQueued:
            _statusText = LCHostLoc(@"lc.sources.status.queued", @"等待下载");
            _sizeText = @"";
            break;
        case LCDownloadPhaseInstalling:
            _statusText = LCHostLoc(@"lc.sources.status.installing", @"正在安装");
            _sizeText = @"";
            break;
        case LCDownloadPhaseDownloading: {
            NSString *base = _paused
                ? LCHostLoc(@"lc.sources.status.paused", @"已暂停")
                : LCHostLoc(@"lc.sources.status.downloading", @"正在下载");
            _statusText = _sizeText.length
                ? [NSString stringWithFormat:@"%@ · %@", base, _sizeText]
                : base;
            break;
        }
        default:
            _statusText = @"";
            _sizeText = @"";
            break;
    }
}
- (void)broadcastIfChanged {
    NSString *key = [NSString stringWithFormat:@"%@|%ld|%.3f|%d|%@|%@|%@",
        _activeBundleID ?: @"", (long)_activePhase, _progress, _paused,
        _statusText, _sizeText,
        [_queuedBundleIDs componentsJoinedByString:@","]];
    if ([key isEqualToString:_lastBroadcast]) return;
    _lastBroadcast = key;
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LCDownloadProgressDidChangeNotification
                      object:self];
    [self updateCapsule];
}

#pragma mark Host DownloadHelper delegate state

- (void)hostDidWriteBytes:(int64_t)written total:(int64_t)total
                     task:(NSURLSessionDownloadTask *)task {
    // Delegate queue is .main in vaeann; stay safe anyway.
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self hostDidWriteBytes:written total:total task:task];
        });
        return;
    }
    if (_activePhase == LCDownloadPhaseInstalling ||
        (_activeTask && task != _activeTask &&
         _activePhase == LCDownloadPhaseDownloading && !_paused)) {
        // A new transfer while the previous job installs (or was
        // replaced): the queue processor moved on.
        [self finishActive];
    }
    if (_activePhase == LCDownloadPhaseNone) {
        // Download started from the host's own source page:
        // adopt it so plugin pages still show the capsule.
        _activeName = [task.originalRequest.URL.lastPathComponent
            stringByDeletingPathExtension];
        _foreignSince = [NSDate date];
        _deadline = [NSDate dateWithTimeIntervalSinceNow:15 * 60];
        [self startTimer];
    }
    _activeTask = task;
    _activePhase = LCDownloadPhaseDownloading;
    _paused = NO;
    _pauseVerifyAt = nil;
    _installingSince = nil;
    // vaeann: downloadProgress = written/expected, 0 if unknown;
    // capsule goes indeterminate when totalSize == 0.
    _progress = total > 0 ? MIN(MAX((double)written / total, 0), 1) : -1;
    _sizeText = total > 0
        ? [NSString stringWithFormat:@"%@ / %@",
              LCFormatBytes(written), LCFormatBytes(total)]
        : LCFormatBytes(written);
    [self refreshStatusText];
    [self broadcastIfChanged];
}
- (void)hostDidFinishTask:(NSURLSessionDownloadTask *)task {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self hostDidFinishTask:task];
        });
        return;
    }
    if (_activePhase != LCDownloadPhaseDownloading) return;
    // vaeann: isInstallingPhase + .installing ring until the
    // queue processor clears the job.
    _activePhase = LCDownloadPhaseInstalling;
    _progress = -1; // install % lives on the helper, not delegate
    _installingSince = [NSDate date];
    _capsuleAbsentPolls = 0;
    [self refreshStatusText];
    [self broadcastIfChanged];
}
- (void)hostDidCompleteTask:(NSURLSessionTask *)task error:(NSError *)error {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self hostDidCompleteTask:task error:error];
        });
        return;
    }
    if (!error) return; // finish already moved us to installing
    if (_activePhase == LCDownloadPhaseNone) return;
    if (error.code == NSURLErrorCancelled &&
        _activePhase == LCDownloadPhaseDownloading) {
        // Pause and cancel both surface as a cancelled task
        // (pauseDownload cancels producing resume data). Our own
        // pause tap already flipped _paused; a host-capsule pause
        // is verified one-shot in poll, not by mirroring text.
        if (_paused) return;
        _pauseVerifyAt = [NSDate date];
        [self startTimer];
        return;
    }
    [self finishActive];
}

#pragma mark Poll (deadline + installing end + pause verify only)

- (UIWindow *)keyWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow && !w.hidden) return w;
        }
    }
    return nil;
}
static BOOL LCIsStatusText(NSString *text) {
    return [text containsString:@"下载中"] || [text containsString:@"下載中"] ||
        [text containsString:@"正在下载"] || [text containsString:@"正在下載"] ||
        [text containsString:@"安装中"] || [text containsString:@"安裝中"] ||
        [text containsString:@"正在安装"] || [text containsString:@"正在安裝"] ||
        [text containsString:@"已暂停"] || [text containsString:@"已暫停"] ||
        [text localizedCaseInsensitiveContainsString:@"downloading"] ||
        [text localizedCaseInsensitiveContainsString:@"installing"] ||
        [text localizedCaseInsensitiveContainsString:@"paused"];
}
/// Host capsule presence/status, used only to resolve the two
/// states the delegate cannot report: pause-vs-cancel and
/// installing-finished. Never used for progress numbers.
- (UIView *)findHostBarInWindow:(UIWindow *)window
                     statusText:(NSString **)statusOut {
    NSMutableArray<UIView *> *stack =
        [NSMutableArray arrayWithObject:window];
    int seen = 0;
    while (stack.count && seen < 600) {
        UIView *v = stack.lastObject; [stack removeLastObject]; seen++;
        if (_capsule && [v isDescendantOfView:_capsule]) continue;
        NSString *text = [v isKindOfClass:[UILabel class]]
            ? ((UILabel *)v).text : v.accessibilityLabel;
        if (text.length && LCIsStatusText(text)) {
            BOOL bad = NO;
            for (UIView *a = v; a && a != window; a = a.superview) {
                if ([a isKindOfClass:[UIControl class]] ||
                    [a isKindOfClass:[UICollectionViewCell class]] ||
                    [a isKindOfClass:[UITableViewCell class]]) {
                    bad = YES; break;
                }
            }
            if (!bad) {
                for (UIView *a = v.superview; a && a != window;
                     a = a.superview) {
                    if ([a isKindOfClass:[UIScrollView class]]) continue;
                    CGRect r = [a convertRect:a.bounds toView:window];
                    if (r.size.width >= window.bounds.size.width * 0.8 &&
                        r.size.height >= 48 && r.size.height <= 110 &&
                        CGRectGetMinY(r) > window.bounds.size.height * 0.55) {
                        if (statusOut) *statusOut = text;
                        return a;
                    }
                }
            }
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return nil;
}
- (void)poll {
    if (_deadline && [[NSDate date] compare:_deadline] == NSOrderedDescending) {
        [self finishActive];
        return;
    }
    UIWindow *window = [self keyWindow];
    if (_pauseVerifyAt &&
        [[NSDate date] timeIntervalSinceDate:_pauseVerifyAt] > 0.6) {
        _pauseVerifyAt = nil;
        NSString *status = nil;
        UIView *bar = window ? [self findHostBarInWindow:window
                                              statusText:&status] : nil;
        _hostBar = bar;
        BOOL hostPaused = [status containsString:@"暂停"] ||
            [status containsString:@"暫停"] ||
            [status localizedCaseInsensitiveContainsString:@"paused"];
        if (bar && hostPaused) {
            _paused = YES;
            [self refreshStatusText];
            [self broadcastIfChanged];
        } else if (!bar) {
            [self finishActive]; // cancelled, capsule gone
        }
        // Bar present but not paused: next job already owns it;
        // its first delegate write drives the state.
    }
    if (_activePhase == LCDownloadPhaseInstalling && _installingSince &&
        [[NSDate date] timeIntervalSinceDate:_installingSince] > 3) {
        // Installing ends when the host capsule leaves (success
        // card / session end) — two absent polls to avoid churn.
        // Only judge absence on the host window itself; a guest
        // app window legitimately has no host capsule.
        UIViewController *top = window.rootViewController;
        while (top.presentedViewController) top = top.presentedViewController;
        NSString *topCls = NSStringFromClass([top class]);
        BOOL hostWindow = [topCls containsString:@"HostingController"] ||
            [self pluginPageOnTopInWindow:window];
        UIView *bar = (window && hostWindow)
            ? [self findHostBarInWindow:window statusText:nil] : nil;
        _hostBar = bar;
        if (!hostWindow) {
            _capsuleAbsentPolls = 0;
        } else if (bar) {
            _capsuleAbsentPolls = 0;
        } else if (++_capsuleAbsentPolls >= 2) {
            [self finishActive];
            return;
        }
    }
    [self updateCapsule];
}

#pragma mark Pause / cancel (host capsule buttons run host code)

- (NSArray<UIControl *> *)hostButtons {
    UIView *bar = _hostBar;
    if (!bar || !bar.window) {
        UIWindow *window = [self keyWindow];
        bar = window ? [self findHostBarInWindow:window statusText:nil] : nil;
        _hostBar = bar;
    }
    if (!bar) return @[];
    NSMutableArray<UIControl *> *buttons = [NSMutableArray array];
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:bar];
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        if ([v isKindOfClass:[UIControl class]] && v != bar &&
            v.bounds.size.width <= 60 && v.bounds.size.height <= 60) {
            [buttons addObject:(UIControl *)v];
            continue;
        }
        [stack addObjectsFromArray:v.subviews];
    }
    UIWindow *window = bar.window;
    [buttons sortUsingComparator:^NSComparisonResult(UIControl *a, UIControl *b) {
        CGFloat ax = [a convertRect:a.bounds toView:window].origin.x;
        CGFloat bx = [b convertRect:b.bounds toView:window].origin.x;
        return ax < bx ? NSOrderedAscending
            : (ax > bx ? NSOrderedDescending : NSOrderedSame);
    }];
    return buttons;
}
- (void)togglePause {
    if (_activePhase != LCDownloadPhaseDownloading) return;
    NSArray<UIControl *> *buttons = [self hostButtons];
    if (!buttons.count) return;
    BOOL targetPaused = !_paused;
    [buttons.firstObject sendActionsForControlEvents:UIControlEventTouchUpInside];
    // Optimistic, vaeann ring flips on isPaused; delegate writes
    // (resume) or the cancelled-task path (pause) confirm it.
    _paused = targetPaused;
    _pauseVerifyAt = nil;
    [self refreshStatusText];
    [self broadcastIfChanged];
    // SwiftUI plain buttons may ignore sendActions: if no
    // delegate activity confirms the flip, activate directly.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self->_paused == targetPaused &&
            self->_activePhase == LCDownloadPhaseDownloading) {
            UIControl *fresh = [self hostButtons].firstObject;
            if (fresh && fresh.window) [fresh accessibilityActivate];
        }
    });
}
- (void)cancel {
    // Last (right) button; host asks its own confirmation, then
    // InstallCancelAllNotification / cancelled task ends the job.
    UIControl *button = [self hostButtons].lastObject;
    if (!button) return;
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIControl *fresh = [self hostButtons].lastObject;
        if (fresh && fresh.window &&
            self->_activePhase != LCDownloadPhaseNone) {
            // Only re-activate if the first tap clearly did
            // nothing (no confirmation sheet presented).
            UIViewController *top = [self keyWindow].rootViewController;
            if (!top.presentedViewController) [fresh accessibilityActivate];
        }
    });
}

#pragma mark Capsule presentation

/// Only show our capsule while a plugin page is on top; on the
/// host's own tabs its capsule is already visible (no doubling).
- (BOOL)pluginPageOnTopInWindow:(UIWindow *)window {
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    NSString *cls = NSStringFromClass([top class]);
    return [cls hasPrefix:@"LCUpdater"] || [cls hasPrefix:@"LCSG"] ||
           [cls hasPrefix:@"LCAT"];
}
- (void)updateCapsule {
    static BOOL updating = NO;
    if (updating) return;
    updating = YES;
    [self updateCapsuleNow];
    updating = NO;
}
- (void)updateCapsuleNow {
    UIWindow *window = [self keyWindow];
    BOOL show = window && _activePhase != LCDownloadPhaseNone &&
        [self pluginPageOnTopInWindow:window];
    if (!show) {
        [_capsule removeFromSuperview];
        return;
    }
    if (!_capsule) {
        _capsule = [[LCDownloadCapsuleView alloc] init];
        [_capsule.pauseButton addTarget:self action:@selector(togglePause)
                       forControlEvents:UIControlEventTouchUpInside];
        [_capsule.cancelButton addTarget:self action:@selector(cancel)
                        forControlEvents:UIControlEventTouchUpInside];
        _capsule.translatesAutoresizingMaskIntoConstraints = NO;
    }
    if (_capsule.superview != window) {
        [_capsule removeFromSuperview];
        [window addSubview:_capsule];
        [NSLayoutConstraint activateConstraints:@[
            [_capsule.leadingAnchor constraintEqualToAnchor:window.leadingAnchor constant:12],
            [_capsule.trailingAnchor constraintEqualToAnchor:window.trailingAnchor constant:-12],
            [_capsule.bottomAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.bottomAnchor constant:-12],
        ]];
    }
    [window bringSubviewToFront:_capsule];
    _capsule.nameLabel.text = _activeName ?: @"";
    BOOL downloading = _activePhase == LCDownloadPhaseDownloading;
    _capsule.sizeLabel.text = downloading ? _sizeText : @"";
    _capsule.sizeLabel.hidden = !downloading || _sizeText.length == 0;
    // vaeann DownloadCapsule status line + remaining suffix.
    NSMutableString *status = [NSMutableString string];
    if (_activePhase == LCDownloadPhaseInstalling) {
        [status appendString:LCHostLoc(@"lc.download.installing", @"安装中")];
    } else if (_activePhase == LCDownloadPhaseQueued) {
        [status appendString:LCHostLoc(@"lc.sources.status.queued", @"等待下载")];
    } else if (_progress >= 0) {
        [status appendFormat:@"%@ %ld%%",
            _paused ? LCHostLoc(@"lc.download.paused", @"已暂停")
                    : LCHostLoc(@"lc.download.downloading", @"下载中"),
            (long)lround(_progress * 100)];
    } else {
        [status appendString:_paused
            ? LCHostLoc(@"lc.download.paused", @"已暂停")
            : LCHostLoc(@"lc.download.downloading", @"下载中")];
    }
    if (_queuedBundleIDs.count) {
        NSString *fmt = LCHostLoc(@"lc.download.queuedRemaining %lld",
                                  @"还剩 %lld 个");
        [status appendFormat:@" · %@",
            [NSString stringWithFormat:fmt,
                (long long)_queuedBundleIDs.count]];
    }
    _capsule.statusLabel.text = status;
    _capsule.pauseButton.hidden = !downloading;
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration
        configurationWithPointSize:11 weight:UIImageSymbolWeightBold];
    [_capsule.pauseButton setImage:[UIImage
        systemImageNamed:_paused ? @"play.fill" : @"pause.fill"
       withConfiguration:cfg] forState:UIControlStateNormal];
    _capsule.pauseButton.accessibilityLabel =
        _paused ? @"继续下载" : @"暂停下载";
    if (_activeIcon) {
        _capsule.iconView.image = _activeIcon;
    } else if (!_capsule.iconView.image) {
        _capsule.iconView.image = [UIImage systemImageNamed:@"arrow.down"];
    }
    [_capsule layoutIfNeeded];
    [_capsule setBarProgress:downloading ? _progress : -1];
}
@end
