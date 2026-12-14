// LC-SanHeYi — see LCDownloadProgressUI.h. Metrics copied from
// vaeann/LiveContainer LCSourceInstallButton.swift (ring) and
// LCDownloadView.swift DownloadCapsule (bottom bar): capsule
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

#pragma mark - Manager (mirror host capsule state)

@interface LCDownloadProgressManager ()
@property (nonatomic, copy, nullable) NSString *activeBundleID;
@property (nonatomic, copy, nullable) NSString *activeName;
@property (nonatomic, assign) LCDownloadPhase activePhase;
@property (nonatomic, assign) double progress;
@property (nonatomic, assign) BOOL paused;
@property (nonatomic, copy) NSString *statusText;
@property (nonatomic, copy) NSString *sizeText;
@end

@implementation LCDownloadProgressManager {
    NSMutableArray<NSString *> *_queuedBundleIDs;
    NSMutableDictionary<NSString *, NSString *> *_namesByBundleID;
    NSURL *_activeIconURL;
    UIImage *_activeIcon;
    NSTimer *_timer;
    NSDate *_deadline;
    NSDate *_lastSeen;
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
    }
    return self;
}
- (void)noteInstallStartedBundleID:(NSString *)bundleID
                              name:(NSString *)name
                           iconURL:(NSURL *)iconURL {
    [self noteInstallStartedDeferredBundleID:bundleID name:name iconURL:iconURL];
}
- (void)noteInstallStartedDeferredBundleID:(NSString *)bundleID
                                      name:(NSString *)name
                                   iconURL:(NSURL *)iconURL {
    // Always defer to the next main-runloop turn: the caller posts the
    // host install notification right after this returns, and doing the
    // window traversal + capsule insertion synchronously inside the tap
    // handler (mid presentation/dismissal) crashed on download tap.
    {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self noteInstallStartedNowBundleID:bundleID name:name iconURL:iconURL];
        });
        return;
    }
}
- (void)noteInstallStartedNowBundleID:(NSString *)bundleID
                                 name:(NSString *)name
                              iconURL:(NSURL *)iconURL {
    if (bundleID.length && name.length) _namesByBundleID[bundleID] = name;
    if (!_activeBundleID.length && _activePhase == LCDownloadPhaseNone) {
        _activeBundleID = [bundleID copy];
        _activeName = [name copy];
        _activeIconURL = iconURL;
        _activeIcon = nil;
        _activePhase = LCDownloadPhaseDownloading;
        _progress = -1;
        _paused = NO;
        _statusText = @"正在下载";
        _sizeText = @"";
        [self loadActiveIcon];
    } else if (bundleID.length &&
               ![bundleID isEqualToString:_activeBundleID] &&
               ![_queuedBundleIDs containsObject:bundleID]) {
        [_queuedBundleIDs addObject:bundleID];
    }
    _deadline = [NSDate dateWithTimeIntervalSinceNow:15 * 60];
    _lastSeen = nil;
    [self startTimer];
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
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES
        block:^(__unused NSTimer *t) { [self poll]; }];
    _timer.tolerance = 0.1;
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    [self poll];
}
- (void)finishActive {
    // Next queued job becomes active; its real phase arrives via
    // the host capsule title/status on the next polls.
    NSString *next = _queuedBundleIDs.firstObject;
    if (next) [_queuedBundleIDs removeObjectAtIndex:0];
    _activeBundleID = [next copy];
    _activeName = next ? _namesByBundleID[next] : nil;
    _activeIcon = nil;
    _activeIconURL = nil;
    _activePhase = next ? LCDownloadPhaseDownloading : LCDownloadPhaseNone;
    _progress = -1;
    _paused = NO;
    _statusText = next ? @"正在下载" : @"";
    _sizeText = @"";
    _lastSeen = nil;
    if (!next) {
        [_timer invalidate]; _timer = nil;
        [_capsule removeFromSuperview]; _capsule = nil;
    }
    [self broadcastIfChanged];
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

#pragma mark Host capsule reading

static void LCCollectTextViews(UIView *view, NSMutableArray<UIView *> *out) {
    // Iterative with a cap: recursive traversal of the whole SwiftUI
    // window every poll risks deep-stack crashes.
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:view];
    while (stack.count && out.count < 600) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        NSString *text = nil;
        if ([v isKindOfClass:[UILabel class]]) text = ((UILabel *)v).text;
        if (!text.length) text = v.accessibilityLabel;
        if (text.length) [out addObject:v];
        [stack addObjectsFromArray:v.subviews];
    }
}
static NSString *LCTextOf(UIView *view) {
    if ([view isKindOfClass:[UILabel class]] && ((UILabel *)view).text.length)
        return ((UILabel *)view).text;
    return view.accessibilityLabel ?: @"";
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
static BOOL LCInControl(UIView *view, UIView *window) {
    for (UIView *v = view; v && v != window; v = v.superview) {
        if ([v isKindOfClass:[UIControl class]]) return YES;
    }
    return NO;
}
- (UIWindow *)keyWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow && !w.hidden) return w;
        }
    }
    return nil;
}
/// The host capsule: bottom-anchored wide bar holding a status
/// label, never our own capsule or a source card.
- (UIView *)findHostBarInWindow:(UIWindow *)window
                     statusText:(NSString **)statusOut
                          title:(NSString **)titleOut
                       sizeText:(NSString **)sizeOut {
    NSMutableArray<UIView *> *labels = [NSMutableArray array];
    LCCollectTextViews(window, labels);
    for (UIView *label in labels) {
        if (_capsule && [label isDescendantOfView:_capsule]) continue;
        NSString *text = LCTextOf(label);
        if (!LCIsStatusText(text) || LCInControl(label, window)) continue;
        BOOL inCell = NO;
        for (UIView *v = label; v && v != window; v = v.superview) {
            if ([v isKindOfClass:[UICollectionViewCell class]] ||
                [v isKindOfClass:[UITableViewCell class]]) { inCell = YES; break; }
        }
        if (inCell) continue;
        UIView *best = nil;
        for (UIView *v = label.superview; v && v != window; v = v.superview) {
            if ([v isKindOfClass:[UIScrollView class]] ||
                [v isKindOfClass:[UICollectionViewCell class]] ||
                [v isKindOfClass:[UITableViewCell class]]) continue;
            CGRect r = [v convertRect:v.bounds toView:window];
            if (r.size.width >= window.bounds.size.width * 0.8 &&
                r.size.height >= 48 && r.size.height <= 110 &&
                CGRectGetMinY(r) > window.bounds.size.height * 0.55) {
                best = v;
            }
        }
        if (!best) continue;
        // Title = topmost non-status label; size = "x / y" label.
        NSString *title = nil, *size = nil;
        CGFloat bestY = CGFLOAT_MAX;
        NSMutableArray<UIView *> *barLabels = [NSMutableArray array];
        LCCollectTextViews(best, barLabels);
        for (UIView *l in barLabels) {
            if (LCInControl(l, window)) continue;
            NSString *t = [LCTextOf(l) stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!t.length || LCIsStatusText(t)) continue;
            if ([t containsString:@" / "] &&
                ([t containsString:@"MB"] || [t containsString:@"KB"] ||
                 [t containsString:@"GB"])) { size = t; continue; }
            if ([t containsString:@"%"]) continue;
            CGFloat y = [l convertRect:l.bounds toView:window].origin.y;
            if (y < bestY) { bestY = y; title = t; }
        }
        if (statusOut) *statusOut = text;
        if (titleOut) *titleOut = title;
        if (sizeOut) *sizeOut = size;
        return best;
    }
    return nil;
}
- (void)poll {
    if (_deadline && [NSDate date].timeIntervalSince1970 >
            _deadline.timeIntervalSince1970) {
        [self finishActive];
        return;
    }
    UIWindow *window = [self keyWindow];
    NSString *status = nil, *title = nil, *size = nil;
    UIView *bar = window ? [self findHostBarInWindow:window
                                          statusText:&status
                                               title:&title
                                            sizeText:&size] : nil;
    _hostBar = bar;
    if (!bar) {
        if (_lastSeen &&
            [[NSDate date] timeIntervalSinceDate:_lastSeen] > 5) {
            [self finishActive]; // bar shown then gone: done/cancelled
        }
        [self updateCapsule];
        return;
    }
    _lastSeen = [NSDate date];
    // Title switch = next queued job owns the bar now.
    if (title.length && _activeName.length &&
        ![title isEqualToString:_activeName]) {
        NSString *nextBid = nil;
        for (NSString *bid in _queuedBundleIDs) {
            if ([_namesByBundleID[bid] isEqualToString:title]) {
                nextBid = bid; break;
            }
        }
        if (nextBid) {
            [_queuedBundleIDs removeObject:nextBid];
            _activeBundleID = [nextBid copy];
            _activeName = [title copy];
            _activeIcon = nil;
        } else if (!_queuedBundleIDs.count) {
            _activeName = [title copy]; // foreign task: mirror as-is
        }
    }
    BOOL installing = [status containsString:@"安装"] ||
        [status localizedCaseInsensitiveContainsString:@"installing"];
    _activePhase = installing ? LCDownloadPhaseInstalling
                              : LCDownloadPhaseDownloading;
    _paused = [status containsString:@"暂停"] || [status containsString:@"暫停"] ||
        [status localizedCaseInsensitiveContainsString:@"paused"];
    // Percent anywhere in the status line ("下载中 13% · 还剩…").
    double pct = -1;
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"([0-9]+(?:\\.[0-9]+)?)\\s*%"
                             options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:status options:0
        range:NSMakeRange(0, status.length)];
    if (m) pct = [[status substringWithRange:[m rangeAtIndex:1]] doubleValue] / 100.0;
    _progress = pct;
    _sizeText = size ?: @"";
    // Card status line, vaeann lcSourceInstallStatusText shape.
    if (installing) {
        _statusText = @"正在安装";
    } else if (_sizeText.length) {
        _statusText = [NSString stringWithFormat:@"%@ · %@",
            _paused ? @"已暂停" : @"正在下载", _sizeText];
    } else {
        _statusText = _paused ? @"已暂停" : @"正在下载";
    }
    [self broadcastIfChanged];
    [self updateCapsule];
}

#pragma mark Pause / cancel forwarding

/// Host capsule buttons, left-to-right: pause (downloading only)
/// then cancel. SwiftUI buttons surface as UIControls; fall back
/// to accessibility activation when no control is found.
- (NSArray<UIControl *> *)hostButtons {
    UIView *bar = _hostBar;
    if (!bar) {
        UIWindow *window = [self keyWindow];
        bar = window ? [self findHostBarInWindow:window statusText:nil
                                           title:nil sizeText:nil] : nil;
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
        return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
    }];
    return buttons;
}
- (void)tapHostButtonAtIndex:(NSInteger)index fromEnd:(BOOL)fromEnd {
    NSArray<UIControl *> *buttons = [self hostButtons];
    if (!buttons.count) return;
    NSInteger i = fromEnd ? (NSInteger)buttons.count - 1 - index : index;
    if (i < 0 || i >= (NSInteger)buttons.count) return;
    UIControl *button = buttons[i];
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    // SwiftUI plain buttons often ignore sendActions; activation
    // is the reliable path when the state does not flip.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self poll];
    });
}
- (void)togglePause {
    if (_activePhase != LCDownloadPhaseDownloading) return;
    // Pause is the first (left) button while downloading.
    NSArray<UIControl *> *buttons = [self hostButtons];
    if (!buttons.count) return;
    UIControl *pause = buttons.firstObject;
    BOOL wasPaused = _paused;
    [pause sendActionsForControlEvents:UIControlEventTouchUpInside];
    // SwiftUI plain buttons may ignore sendActions: if the
    // paused state has not flipped shortly after, activate.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self poll];
        if (self->_paused == wasPaused &&
            self->_activePhase == LCDownloadPhaseDownloading) {
            UIControl *fresh = [self hostButtons].firstObject;
            if (fresh && fresh.window) [fresh accessibilityActivate];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [self poll];
            });
        }
    });
}
- (void)cancel {
    // Cancel is always the last (right) button; the host asks
    // for confirmation itself, exactly like its own capsule.
    [self tapHostButtonAtIndex:0 fromEnd:YES];
}

#pragma mark Capsule presentation

/// Only mirror the capsule while a plugin page is on top; on the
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
    // Only mirror once the host bar has been seen: inserting our
    // capsule into the window during the tap / presentation churn
    // (before the host even starts) is the crash path being avoided.
    BOOL show = window && _activePhase != LCDownloadPhaseNone &&
        _lastSeen != nil &&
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
    _capsule.sizeLabel.text = _sizeText;
    _capsule.sizeLabel.hidden = _sizeText.length == 0;
    NSMutableString *status = [NSMutableString string];
    if (_activePhase == LCDownloadPhaseInstalling) {
        [status appendString:@"安装中"];
    } else if (_progress >= 0) {
        [status appendFormat:@"%@ %ld%%", _paused ? @"已暂停" : @"下载中",
            (long)lround(_progress * 100)];
    } else {
        [status appendString:_paused ? @"已暂停" : @"下载中"];
    }
    if (_queuedBundleIDs.count) {
        [status appendFormat:@" · 还剩 %lu 个",
            (unsigned long)_queuedBundleIDs.count];
    }
    _capsule.statusLabel.text = status;
    _capsule.pauseButton.hidden =
        _activePhase != LCDownloadPhaseDownloading;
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
    [_capsule setBarProgress:_progress];
}
@end
