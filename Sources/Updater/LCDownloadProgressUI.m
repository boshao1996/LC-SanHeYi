// LC-SanHeYi — see LCDownloadProgressUI.h. Ring + bottom capsule
// reproduce the host download UI's visual effect only (30pt ring,
// capsule spacing 10, 34pt icon radius 8, 4pt progress bar,
// subheadline semibold name, caption status, 26pt tertiary-fill
// circle pause/cancel buttons); state comes from this plugin's
// own download-bar watch, no host code is hooked or transplanted.
#import "LCDownloadProgressUI.h"
#import "LCUpdaterModel.h" // LCSHA256Hex, for the icon disk cache key

// Batch 2 (download progress) only. Without bit 2 of
// LC_BATCH_MASK this whole file compiles to the inert stubs at
// the bottom: no +load/constructor, no observers, no timer or
// polling, no window traversal -- only the class symbols remain
// so other files can keep referencing them.
#if (LC_BATCH_MASK & 2)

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
        [self refresh];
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
    // Geometry only here. Refreshing (glyph image / spinner state)
    // from layoutSubviews can invalidate layout again and loop
    // while cells are being laid out during a download tap.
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
        // Material card chrome, matching the host capsule look.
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

#pragma mark - Manager (plugin's own download-bar watch, no host hooks)

// Data source is the plugin's original approach, same as the
// LCDownloadBar* icon watch in LCUpdaterService: while a job this
// plugin triggered is active, poll the host download bar's status
// line (0.5s) and parse percent / size / paused / installing from
// its text. No host class is hooked, no constructor runs at load;
// the manager is created lazily and noteInstall is deferred one
// runloop turn so nothing touches the window inside the tap
// handler that posts the host install notification.

@interface LCDownloadProgressManager ()
@property (nonatomic, copy, nullable) NSString *activeBundleID;
@property (nonatomic, copy, nullable) NSString *activeName;
@property (nonatomic, assign) LCDownloadPhase activePhase;
@property (nonatomic, assign) double progress;
@property (nonatomic, assign) BOOL paused;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, copy) NSString *sizeText;
@end

static BOOL LCTextHas(NSString *text, NSArray<NSString *> *needles) {
    for (NSString *n in needles) {
        if ([text containsString:n]) return YES;
    }
    return NO;
}
static BOOL LCIsBarStatusText(NSString *text) {
    // Full status phrases only, never a bare verb (same rule as
    // LCIsDownloadBarStatusText in LCUpdaterService: bare 安装/下载
    // also matches the same-bundle alert rows).
    return LCTextHas(text, @[@"正在下载", @"正在下載", @"下载中", @"下載中",
        @"正在安装", @"正在安裝", @"安装中", @"安裝中",
        @"已暂停", @"已暫停", @"暂停中", @"暫停中",
        @"等待下载", @"等待下載", @"等待安装", @"等待安裝",
        @"正在校验", @"正在校驗", @"正在签名", @"正在簽名"]) ||
        [text localizedCaseInsensitiveContainsString:@"downloading"] ||
        [text localizedCaseInsensitiveContainsString:@"installing"] ||
        [text localizedCaseInsensitiveContainsString:@"paused"] ||
        [text localizedCaseInsensitiveContainsString:@"waiting to download"] ||
        [text localizedCaseInsensitiveContainsString:@"waiting to install"] ||
        [text localizedCaseInsensitiveContainsString:@"verifying"] ||
        [text localizedCaseInsensitiveContainsString:@"signing"];
}
static NSString *LCViewText(UIView *view) {
    if ([view isKindOfClass:[UILabel class]] &&
        ((UILabel *)view).text.length) {
        return ((UILabel *)view).text;
    }
    return view.accessibilityLabel ?: @"";
}
static NSString *LCNormalizedName(NSString *name) {
    NSString *text = [name stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString ?: @"";
    if ([text hasSuffix:@".ipa"]) {
        text = [text substringToIndex:text.length - 4];
    }
    return [[text componentsSeparatedByCharactersInSet:
        NSCharacterSet.whitespaceCharacterSet] componentsJoinedByString:@""];
}

@implementation LCDownloadProgressManager {
    NSMutableArray<NSString *> *_queuedBundleIDs;
    NSMutableDictionary<NSString *, NSString *> *_namesByBundleID;
    NSMutableDictionary<NSString *, NSURL *> *_iconURLsByBundleID;
    NSUInteger _noteGeneration; // bumped by hostCancelAll
    // bundleID -> cancel time, for single-job cancels: a delayed
    // noteInstall scheduled before the cancel must not register
    // (revive) the cancelled job when its delay fires.
    NSMutableDictionary<NSString *, NSDate *> *_cancelledNoteDates;
    NSURL *_activeIconURL;
    UIImage *_activeIcon;
    NSTimer *_timer;
    NSDate *_deadline;
    NSDate *_barLastSeen;
    NSDate *_queuedSince;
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
        _cancelledNoteDates = [NSMutableDictionary dictionary];
        _namesByBundleID = [NSMutableDictionary dictionary];
        _iconURLsByBundleID = [NSMutableDictionary dictionary];
        _progress = -1;
        _statusText = @"";
        _sizeText = @"";
#if LC_DL_ENABLED
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        // Host capsule cancel drains the whole queue.
        [nc addObserver:self selector:@selector(hostCancelAll)
                   name:@"InstallCancelAllNotification" object:nil];
        // Host source-row cancel of a waiting job.
        [nc addObserver:self selector:@selector(hostCancelJob:)
                   name:@"InstallCancelJobNotification" object:nil];
#endif
    }
    return self;
}
- (void)hostCancelAll {
    _noteGeneration++; // drop noteInstall calls still in their delay
    [_queuedBundleIDs removeAllObjects];
    [self finishActive];
    [_namesByBundleID removeAllObjects];
    [_iconURLsByBundleID removeAllObjects];
}
- (void)hostCancelJob:(NSNotification *)note {
    NSString *bid = [note.object isKindOfClass:[NSString class]]
        ? note.object : nil;
    if (bid.length) _cancelledNoteDates[bid] = [NSDate date];
    if (bid && [bid isEqualToString:_activeBundleID]) {
        // The waiting job being cancelled is the tracked active
        // one: finish it instead of leaving a queued ring up
        // until the 60s never-appeared timeout.
        [self finishActive];
        return;
    }
    if (bid) {
        [_queuedBundleIDs removeObject:bid];
        [_namesByBundleID removeObjectForKey:bid];
        [_iconURLsByBundleID removeObjectForKey:bid];
    }
    [self refreshStatusText];
    [self broadcastIfChanged];
}

#pragma mark Job bookkeeping

- (void)noteInstallStartedBundleID:(NSString *)bundleID
                              name:(NSString *)name
                           iconURL:(NSURL *)iconURL {
#if !LC_DL_ENABLED
    (void)bundleID; (void)name; (void)iconURL;
    return; // variant A: progress UI fully inert
#else
    // The caller posts the host install notification first. Wait
    // for the host queue/capsule presentation to settle before
    // registering, polling the window, or inserting our capsule;
    // doing any of that in the tap turn crashed on device even
    // with the manager inert in variant A (ring views in cells
    // were the other shared piece, now created lazily).
    NSUInteger generation = _noteGeneration;
    NSDate *scheduledAt = [NSDate date];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation != self->_noteGeneration) return; // cancelled meanwhile
        NSDate *cancelledAt = bundleID.length
            ? self->_cancelledNoteDates[bundleID] : nil;
        if (cancelledAt &&
            [cancelledAt compare:scheduledAt] != NSOrderedAscending) {
            // This job was cancelled during the delay: do not
            // revive it. A later re-install schedules after the
            // cancel time and passes this check.
            [self->_cancelledNoteDates removeObjectForKey:bundleID];
            return;
        }
        [self noteInstallStartedNowBundleID:bundleID name:name
                                    iconURL:iconURL];
    });
#endif
}
- (void)noteInstallStartedNowBundleID:(NSString *)bundleID
                                 name:(NSString *)name
                              iconURL:(NSURL *)iconURL {
    if (bundleID.length && name.length) _namesByBundleID[bundleID] = name;
    if (bundleID.length && iconURL) _iconURLsByBundleID[bundleID] = iconURL;
    if (_activePhase == LCDownloadPhaseNone) {
        _activePhase = LCDownloadPhaseQueued;
        _queuedSince = [NSDate date];
        _progress = -1;
        _paused = NO;
        _activeBundleID = [bundleID copy];
        _activeName = [name copy];
        _activeIconURL = iconURL;
        _activeIcon = nil;
        _capsule.iconView.image = nil; // not the previous job's icon
        _barLastSeen = nil;
#if LC_DL_CAPSULE_ENABLED
        [self loadActiveIcon];
#endif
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
/// Synchronous disk-cache hit from the manager / source-grid icon
/// caches (192px thumbnails), same keys those loaders write. The
/// capsule used to fetch from the network every job, so the arrow
/// placeholder flashed until the fetch landed even though the list
/// page had just shown -- and cached -- that exact icon.
- (UIImage *)cachedActiveIcon {
    NSString *key = _activeIconURL.absoluteString;
    if (!key.length) return nil;
    NSString *caches = NSSearchPathForDirectoriesInDomains(
        NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    if (!caches.length) return nil;
    NSUInteger h = 5381; // djb2, same as LCSGHashString
    const char *cstr = key.UTF8String;
    if (cstr) while (*cstr) h = ((h << 5) + h) + (unsigned char)(*cstr++);
    NSArray<NSString *> *paths = @[
        [[caches stringByAppendingPathComponent:@"LC-SanHeYi/icons"]
            stringByAppendingPathComponent:
                [LCSHA256Hex(key) stringByAppendingString:@".img"]],
        [[caches stringByAppendingPathComponent:
                @"LC-SanHeYi/source-grid-icons"]
            stringByAppendingPathComponent:
                [[NSString stringWithFormat:@"%016lx", (unsigned long)h]
                    stringByAppendingString:@".img"]]];
    for (NSString *path in paths) {
        NSDictionary *attrs = [[NSFileManager defaultManager]
            attributesOfItemAtPath:path error:nil];
        unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
        if (!size || size > 1024 * 1024) continue;
        UIImage *image = [UIImage imageWithContentsOfFile:path];
        if (image) return image;
    }
    return nil;
}
- (void)loadActiveIcon {
    NSURL *url = _activeIconURL;
    if (!url) return;
    UIImage *cached = [self cachedActiveIcon];
    if (cached) {
        _activeIcon = cached;
        [self updateCapsule];
        return;
    }
    [[[NSURLSession sharedSession] dataTaskWithURL:url
        completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
            NSInteger status = [r isKindOfClass:[NSHTTPURLResponse class]]
                ? [(NSHTTPURLResponse *)r statusCode] : 0;
            UIImage *img = (data.length && data.length <= 5 * 1024 * 1024 &&
                            !e && (status == 0 || (status >= 200 && status < 300)))
                ? [UIImage imageWithData:data] : nil;
            if (!img) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([self->_activeIconURL isEqual:url]) {
                    self->_activeIcon = img;
                    [self updateCapsule];
                }
            });
        }] resume];
}
- (LCDownloadPhase)phaseForBundleID:(NSString *)bundleID {
#if !LC_DL_RING_ENABLED
    (void)bundleID;
    return LCDownloadPhaseNone; // variants A/C: cards never change
#else
    if (!bundleID.length) return LCDownloadPhaseNone;
    if ([bundleID isEqualToString:_activeBundleID]) return _activePhase;
    if ([_queuedBundleIDs containsObject:bundleID])
        return LCDownloadPhaseQueued;
    return LCDownloadPhaseNone;
#endif
}
- (void)startTimer {
    if (_timer) return;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.75 repeats:YES
        block:^(__unused NSTimer *t) { [self poll]; }];
    _timer.tolerance = 0.1;
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}
- (void)finishActive {
    NSString *finished = _activeBundleID;
    NSString *next = _queuedBundleIDs.firstObject;
    if (next) [_queuedBundleIDs removeObjectAtIndex:0];
    _activeBundleID = [next copy];
    _activeName = next ? _namesByBundleID[next] : nil;
    _activeIcon = nil;
    // Promoted job keeps its own icon (previously dropped, so the
    // capsule showed the arrow placeholder for every queued job).
    _activeIconURL = next ? _iconURLsByBundleID[next] : nil;
    _capsule.iconView.image = nil;
    _barLastSeen = nil;
    _activePhase = next ? LCDownloadPhaseQueued : LCDownloadPhaseNone;
    _queuedSince = next ? [NSDate date] : nil;
    // Fresh deadline per job: the old one dated from the last
    // noteInstall, so a long first job left the promoted job
    // seconds before the poll finished it as timed out.
    _deadline = next ? [NSDate dateWithTimeIntervalSinceNow:15 * 60] : nil;
    _progress = -1;
    _paused = NO;
    if (finished) {
        [_namesByBundleID removeObjectForKey:finished];
        [_iconURLsByBundleID removeObjectForKey:finished];
    }
    if (next) {
        [_namesByBundleID removeObjectForKey:next];
        [_iconURLsByBundleID removeObjectForKey:next];
    }
    if (!next) {
        [_timer invalidate]; _timer = nil;
        [_capsule removeFromSuperview]; _capsule = nil;
    }
#if LC_DL_CAPSULE_ENABLED
    if (next) [self loadActiveIcon];
#endif
    [self refreshStatusText];
    [self broadcastIfChanged];
}
- (void)refreshStatusText {
    switch (_activePhase) {
        case LCDownloadPhaseQueued:
            _statusText = @"等待下载";
            _sizeText = @"";
            break;
        case LCDownloadPhaseInstalling:
            _statusText = @"正在安装";
            _sizeText = @"";
            break;
        case LCDownloadPhaseDownloading: {
            NSString *base = _paused ? @"已暂停" : @"正在下载";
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

#pragma mark Host bar watch (original plugin approach)

- (UIWindow *)keyWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow && !w.hidden) return w;
        }
    }
    return nil;
}
/// Find the host download capsule by its status line, with the
/// same ancestor criteria as the original icon watch (bottom-
/// anchored, wide, short, contains the arrow/icon placeholder),
/// and never inside a cell or control (source cards carry their
/// own status line while downloading). Iterative, capped.
- (UIView *)findHostBarInWindow:(UIWindow *)window
                     statusText:(NSString **)statusOut
                          title:(NSString **)titleOut {
    NSMutableArray<UIView *> *stack =
        [NSMutableArray arrayWithObject:window];
    int seen = 0;
    while (stack.count && seen < 400) {
        UIView *v = stack.lastObject; [stack removeLastObject]; seen++;
        if (_capsule && [v isDescendantOfView:_capsule]) continue;
        // Never walk the source/update lists: thousands of cells,
        // their own status lines, and layout churn during the tap.
        // The host capsule is outside those scroll views.
        if (v != window && ([v isKindOfClass:[UICollectionView class]] ||
                            [v isKindOfClass:[UITableView class]])) {
            continue;
        }
        NSString *text = LCViewText(v);
        if (text.length && LCIsBarStatusText(text)) {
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
                    if (r.size.width >= window.bounds.size.width * 0.55 &&
                        r.size.height >= 40 && r.size.height <= 140 &&
                        CGRectGetMinY(r) > window.bounds.size.height * 0.5) {
                        if (statusOut) *statusOut = text;
                        if (titleOut) *titleOut = [self barTitle:a
                                                          window:window];
                        return a;
                    }
                }
            }
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return nil;
}
- (NSString *)barTitle:(UIView *)bar window:(UIWindow *)window {
    // Topmost non-status, non-size label, never in a control
    // (same rule as LCDownloadBarTitle in LCUpdaterService).
    NSMutableArray<UIView *> *stack =
        [NSMutableArray arrayWithObject:bar];
    NSString *best = nil;
    CGFloat bestY = CGFLOAT_MAX;
    int seen = 0;
    while (stack.count && seen < 200) {
        UIView *v = stack.lastObject; [stack removeLastObject]; seen++;
        NSString *text = [LCViewText(v)
            stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (text.length && !LCIsBarStatusText(text) &&
            ![text containsString:@"%"] &&
            !([text containsString:@" / "] &&
              LCTextHas(text, @[@"KB", @"MB", @"GB"]))) {
            BOOL inControl = NO;
            for (UIView *a = v; a && a != window; a = a.superview) {
                if ([a isKindOfClass:[UIControl class]]) {
                    inControl = YES; break;
                }
            }
            if (!inControl) {
                CGFloat y = [v convertRect:v.bounds
                                    toView:window].origin.y;
                if (y < bestY) { bestY = y; best = text; }
            }
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return best;
}
- (void)applyBarStatus:(NSString *)status {
    BOOL paused = LCTextHas(status, @[@"暂停", @"暫停"]) ||
        [status localizedCaseInsensitiveContainsString:@"paused"];
    BOOL installing = LCTextHas(status,
        @[@"安装", @"安裝", @"校验", @"校驗", @"签名", @"簽名"]) ||
        [status localizedCaseInsensitiveContainsString:@"installing"] ||
        [status localizedCaseInsensitiveContainsString:@"verifying"] ||
        [status localizedCaseInsensitiveContainsString:@"signing"];
    BOOL waiting = LCTextHas(status, @[@"等待"]) ||
        [status localizedCaseInsensitiveContainsString:@"waiting"];
    // Percent, e.g. "下载中 13% · 5.4 MB / 39.9 MB · 还剩…".
    double percent = -1;
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"(\\d+(?:\\.\\d+)?)\\s*%"
                             options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:status options:0
        range:NSMakeRange(0, status.length)];
    if (m && m.numberOfRanges > 1) {
        percent = [[status substringWithRange:[m rangeAtIndex:1]]
            doubleValue] / 100.0;
    }
    // Size pair, e.g. "5.4 MB / 39.9 MB".
    NSString *size = @"";
    NSRegularExpression *sre = [NSRegularExpression
        regularExpressionWithPattern:
            @"[\\d.]+\\s*(?:KB|MB|GB)\\s*/\\s*[\\d.]+\\s*(?:KB|MB|GB)"
                             options:0 error:nil];
    NSTextCheckingResult *sm = [sre firstMatchInString:status options:0
        range:NSMakeRange(0, status.length)];
    if (sm) size = [status substringWithRange:sm.range];

    if (installing && !waiting) {
        _activePhase = LCDownloadPhaseInstalling;
        _progress = -1;
        _paused = NO;
    } else if (waiting && _activePhase == LCDownloadPhaseQueued) {
        // Still queued behind / inside the host queue.
    } else {
        _activePhase = LCDownloadPhaseDownloading;
        _paused = paused;
        if (percent >= 0) _progress = MIN(MAX(percent, 0), 1);
        if (size.length) _sizeText = size;
    }
    [self refreshStatusText];
    [self broadcastIfChanged];
}
- (void)poll {
    if (_activePhase == LCDownloadPhaseNone) return;
    if (_deadline && [[NSDate date] compare:_deadline] == NSOrderedDescending) {
        [self finishActive];
        return;
    }
    UIWindow *window = [self keyWindow];
    NSString *status = nil, *title = nil;
    UIView *bar = window ? [self findHostBarInWindow:window
                                          statusText:&status
                                               title:&title] : nil;
    _hostBar = bar;
    if (bar) {
        // A bar for a different task: ours is still queued behind
        // it, or already finished and the queue moved on.
        NSString *want = LCNormalizedName(_activeName);
        NSString *got = LCNormalizedName(title);
        BOOL mine = !want.length || !got.length ||
            [got containsString:want] || [want containsString:got];
        if (mine) {
            _barLastSeen = [NSDate date];
            [self applyBarStatus:status];
        } else if (_activePhase == LCDownloadPhaseDownloading ||
                   _activePhase == LCDownloadPhaseInstalling) {
            [self finishActive];
            return;
        }
        // Queued + foreign bar: keep waiting. The foreign bar is
        // proof the host queue is busy, so it must not trip the
        // 60s never-appeared timeout below.
        _queuedSince = [NSDate date];
    } else {
        NSDate *now = [NSDate date];
        if (_barLastSeen &&
            [now timeIntervalSinceDate:_barLastSeen] > 5) {
            // Bar was up and left: job done / cancelled.
            [self finishActive];
            return;
        }
        if (!_barLastSeen && _queuedSince &&
            [now timeIntervalSinceDate:_queuedSince] > 60) {
            // Never appeared (prompt cancelled etc.): don't leave
            // a queued ring/capsule stuck forever.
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
        bar = window ? [self findHostBarInWindow:window
                                      statusText:nil title:nil] : nil;
        _hostBar = bar;
    }
    if (!bar) return @[];
    NSMutableArray<UIControl *> *buttons = [NSMutableArray array];
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:bar];
    int seen = 0;
    while (stack.count && seen < 200) {
        UIView *v = stack.lastObject; [stack removeLastObject]; seen++;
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
    NSString *targetBundleID = [_activeBundleID copy];
    UIControl *button = [self hostButtons].firstObject;
    if (!button) return;
    BOOL targetPaused = !_paused;
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    // Optimistic flip; the next bar poll confirms from its text.
    _paused = targetPaused;
    [self refreshStatusText];
    [self broadcastIfChanged];
    // SwiftUI plain buttons may ignore sendActions: if the bar
    // text still disagrees shortly after, activate directly.
    // (The old check compared the optimistic _paused flag, which
    // is always == target until a poll corrects it, so it fired
    // exactly when sendActions had worked -- toggling back -- and
    // never when it had failed. Read the bar text instead.)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        // Identity check: the delayed补刀 must only land on the
        // job it was aimed at, not whatever job is active now.
        if (self->_activePhase != LCDownloadPhaseDownloading ||
            ![self->_activeBundleID isEqualToString:targetBundleID]) return;
        UIWindow *window = [self keyWindow];
        NSString *status = nil;
        UIView *bar = window ? [self findHostBarInWindow:window
                                              statusText:&status
                                                   title:nil] : nil;
        if (!bar || !status.length) return;
        BOOL hostPaused = LCTextHas(status, @[@"暂停", @"暫停"]) ||
            [status localizedCaseInsensitiveContainsString:@"paused"];
        if (hostPaused != targetPaused) {
            UIControl *fresh = [self hostButtons].firstObject;
            if (fresh && fresh.window) [fresh accessibilityActivate];
        }
    });
}
- (void)cancel {
    // Last (right) button; host asks its own confirmation, then
    // InstallCancelAllNotification / bar leaving ends the job.
    NSString *targetBundleID = [_activeBundleID copy];
    UIControl *button = [self hostButtons].lastObject;
    if (!button) return;
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIControl *fresh = [self hostButtons].lastObject;
        if (fresh && fresh.window &&
            self->_activePhase != LCDownloadPhaseNone &&
            [self->_activeBundleID isEqualToString:targetBundleID]) {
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
#if !LC_DL_CAPSULE_ENABLED
    [_capsule removeFromSuperview]; // variants A/B: no capsule
    return;
#else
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
            // Full width already; bottom -124 matches the multi-download
            // capsule: clear of the tab bar and the source page floating
            // menu button (top edge at -116), 8pt gap above it.
            [_capsule.bottomAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.bottomAnchor constant:-124],
        ]];
    }
    [window bringSubviewToFront:_capsule];
    _capsule.nameLabel.text = _activeName ?: @"";
    BOOL downloading = _activePhase == LCDownloadPhaseDownloading;
    _capsule.sizeLabel.text = downloading ? _sizeText : @"";
    _capsule.sizeLabel.hidden = !downloading || _sizeText.length == 0;
    NSMutableString *status = [NSMutableString string];
    if (_activePhase == LCDownloadPhaseInstalling) {
        [status appendString:@"安装中"];
    } else if (_activePhase == LCDownloadPhaseQueued) {
        [status appendString:@"等待下载"];
    } else if (_progress >= 0) {
        [status appendFormat:@"%@ %ld%%",
            _paused ? @"已暂停" : @"下载中",
            (long)lround(_progress * 100)];
    } else {
        [status appendString:_paused ? @"已暂停" : @"下载中"];
    }
    if (_queuedBundleIDs.count) {
        [status appendFormat:@" · 还剩 %lu 个",
            (unsigned long)_queuedBundleIDs.count];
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
        if (_capsule.iconView.image != _activeIcon) {
            _capsule.iconView.image = _activeIcon;
        }
    } else if (!_capsule.iconView.image) {
        _capsule.iconView.image = [UIImage systemImageNamed:@"arrow.down"];
    }
    [_capsule layoutIfNeeded];
    [_capsule setBarProgress:downloading ? _progress : -1];
#endif
}
@end

#else // !(LC_BATCH_MASK & 2): inert stubs, baseline behaviour.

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

#endif // (LC_BATCH_MASK & 2)
