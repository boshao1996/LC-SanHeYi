#import "LCATAudioAndMascot.h"
#import "LCATCommon.h"
#import "LCATThemeModel.h"
#import "LCATGlassAndDecor.h"
#import "LCATBackgroundEngine.h"
#import "LCATEmbeddedAssets.h"
#import <AVFoundation/AVFoundation.h>
#import <WebKit/WebKit.h>

NSString *const LCATBGMStateDidChangeNotification = @"LCATBGMStateDidChangeNotification";

#pragma mark - LCATBGMManager

@interface LCATBGMManager () <AVAudioPlayerDelegate>
@property (nonatomic, strong, nullable) AVAudioPlayer *bgmPlayer;
@property (nonatomic, strong, nullable) AVAudioPlayer *voicePlayer;
@property (nonatomic, strong, nullable) NSTimer *fadeTimer;
@property (nonatomic) NSInteger currentTrackIndex;
@property (nonatomic) BOOL suspended;
@property (nonatomic) BOOL userPaused;
@end

@implementation LCATBGMManager

+ (instancetype)shared {
    static LCATBGMManager *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [LCATBGMManager new]; });
    return inst;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

- (void)configureAmbientAudioSession {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *err = nil;
    [session setCategory:AVAudioSessionCategoryAmbient
             withOptions:AVAudioSessionCategoryOptionMixWithOthers
                   error:&err];
    [session setActive:YES error:&err];
}

- (void)deactivateAudioSession {
    NSError *err = nil;
    [[AVAudioSession sharedInstance] setActive:NO
                                   withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                         error:&err];
}

- (void)invalidateFadeTimer {
    if (self.fadeTimer) {
        [self.fadeTimer invalidate];
        self.fadeTimer = nil;
    }
}

- (NSArray<NSString *> *)validTrackFullPaths {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    NSString *dir = LCATSubdirectory(@"BGM");
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSString *rel in store.bgmTrackFiles) {
        if (!LCATIsSafeRelativePath(rel)) continue;
        NSString *p = [dir stringByAppendingPathComponent:rel];
        if ([NSFileManager.defaultManager fileExistsAtPath:p]) [paths addObject:p];
    }
    return paths;
}

- (void)reloadFromSettingsAndPlayIfForeground {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (self.suspended || self.userPaused || !store.bgmEnabled || store.ultraMinimalMode) {
        if (!self.userPaused) [self stopPlayerWithFade:NO releaseSession:YES];
        [NSNotificationCenter.defaultCenter postNotificationName:LCATBGMStateDidChangeNotification object:self];
        return;
    }
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;

    NSArray<NSString *> *tracks = [self validTrackFullPaths];
    if (tracks.count == 0) {
        [self stopPlayerWithFade:NO releaseSession:YES];
        return;
    }
    if (self.bgmPlayer && self.bgmPlayer.isPlaying) {
        self.bgmPlayer.numberOfLoops = store.bgmSingleLoop ? -1 : 0;
        [self updateVolumeLive:store.bgmVolume];
        return;
    }
    if (self.currentTrackIndex < 0 || self.currentTrackIndex >= (NSInteger)tracks.count) {
        self.currentTrackIndex = store.bgmShuffle ? (NSInteger)arc4random_uniform((uint32_t)tracks.count) : 0;
    }
    [self playTrackAtPath:tracks[(NSUInteger)self.currentTrackIndex]];
}

- (void)playTrackAtPath:(NSString *)path {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    [self invalidateFadeTimer];
    [self.bgmPlayer stop];
    self.bgmPlayer = nil;

    [self configureAmbientAudioSession];
    NSError *err = nil;
    AVAudioPlayer *player = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path] error:&err];
    if (!player || err) {
        LCATLog(@"Failed to load BGM track: %@", err.localizedDescription ?: @"unknown");
        return;
    }
    player.delegate = self;
    player.numberOfLoops = store.bgmSingleLoop ? -1 : 0;
    CGFloat targetVol = (CGFloat)LCATClamp(store.bgmVolume, 0.0, 1.0);
    player.volume = store.bgmFadeEnabled ? 0.0 : targetVol;
    [player prepareToPlay];
    [player play];
    self.bgmPlayer = player;
    self.userPaused = NO;
    [NSNotificationCenter.defaultCenter postNotificationName:LCATBGMStateDidChangeNotification object:self];

    if (store.bgmFadeEnabled && targetVol > 0.01) {
        __weak typeof(self) weakSelf = self;
        __block NSInteger step = 0;
        self.fadeTimer = [NSTimer scheduledTimerWithTimeInterval:0.05 repeats:YES block:^(NSTimer *timer) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.bgmPlayer || strongSelf.suspended) {
                [timer invalidate];
                return;
            }
            step++;
            CGFloat t = MIN(1.0, step / 16.0);
            strongSelf.bgmPlayer.volume = targetVol * t;
            if (step >= 16) [timer invalidate];
        }];
    }
}

- (void)updateVolumeLive:(CGFloat)volume {
    [self invalidateFadeTimer];
    if (self.bgmPlayer) {
        self.bgmPlayer.volume = (CGFloat)LCATClamp(volume, 0.0, 1.0);
    }
}

- (void)playNextTrack {
    NSArray<NSString *> *tracks = [self validTrackFullPaths];
    if (tracks.count == 0) return;
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (store.bgmShuffle && tracks.count > 1) {
        NSInteger next = self.currentTrackIndex;
        for (int tries = 0; tries < 5 && next == self.currentTrackIndex; tries++) {
            next = (NSInteger)arc4random_uniform((uint32_t)tracks.count);
        }
        self.currentTrackIndex = next;
    } else {
        self.currentTrackIndex = (self.currentTrackIndex + 1) % (NSInteger)tracks.count;
    }
    [self playTrackAtPath:tracks[(NSUInteger)self.currentTrackIndex]];
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)flag {
    if (player == self.bgmPlayer && !self.suspended && [LCATSettingsStore shared].bgmEnabled) {
        [self playNextTrack];
    } else if (player == self.voicePlayer) {
        self.voicePlayer = nil;
    }
}

- (void)stopPlayerWithFade:(BOOL)fade releaseSession:(BOOL)releaseSession {
    [self invalidateFadeTimer];
    if (!self.bgmPlayer) {
        if (releaseSession && !self.voicePlayer) [self deactivateAudioSession];
        return;
    }
    if (!fade || !self.bgmPlayer.isPlaying) {
        [self.bgmPlayer stop];
        self.bgmPlayer = nil;
        if (releaseSession && !self.voicePlayer) [self deactivateAudioSession];
        return;
    }
    AVAudioPlayer *dying = self.bgmPlayer;
    self.bgmPlayer = nil;
    CGFloat startVol = dying.volume;
    __block NSInteger step = 0;
    [NSTimer scheduledTimerWithTimeInterval:0.03 repeats:YES block:^(NSTimer *timer) {
        step++;
        CGFloat t = MAX(0.0, 1.0 - step / 8.0);
        dying.volume = startVol * t;
        if (step >= 8) {
            [dying stop];
            [timer invalidate];
            if (releaseSession && !self.bgmPlayer && !self.voicePlayer) {
                [self deactivateAudioSession];
            }
        }
    }];
}

- (void)stopImmediatelyForGameLaunch {
    self.suspended = YES;
    [self invalidateFadeTimer];
    [self.bgmPlayer stop];
    self.bgmPlayer = nil;
    [self.voicePlayer stop];
    self.voicePlayer = nil;
    [self deactivateAudioSession];
    [NSNotificationCenter.defaultCenter postNotificationName:LCATBGMStateDidChangeNotification object:self];
}

- (void)suspendForBackground {
    self.suspended = YES;
    [self stopPlayerWithFade:NO releaseSession:YES];
    [self stopVoice];
}

- (void)resumeForForeground {
    self.suspended = NO;
    [self reloadFromSettingsAndPlayIfForeground];
}

- (void)togglePlayPause {
    if (self.bgmPlayer.isPlaying) {
        self.userPaused = YES;
        [self.bgmPlayer pause];
    } else if (self.bgmPlayer) {
        self.userPaused = NO;
        [self configureAmbientAudioSession];
        [self.bgmPlayer play];
    } else {
        self.userPaused = NO;
        [self reloadFromSettingsAndPlayIfForeground];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:LCATBGMStateDidChangeNotification object:self];
}

- (BOOL)hasValidTracks {
    return [self validTrackFullPaths].count > 0;
}

- (BOOL)isPlaying {
    return self.bgmPlayer.isPlaying;
}

- (nullable NSString *)currentTrackDisplayName {
    NSArray<NSString *> *tracks = [self validTrackFullPaths];
    if (tracks.count == 0) return nil;
    NSUInteger idx = (self.currentTrackIndex >= 0 && self.currentTrackIndex < (NSInteger)tracks.count) ? (NSUInteger)self.currentTrackIndex : 0;
    return tracks[idx].lastPathComponent;
}

- (void)playVoiceAtPath:(NSString *)fullPath {
    if (self.suspended || fullPath.length == 0 || ![NSFileManager.defaultManager fileExistsAtPath:fullPath]) return;
    [self stopVoice];
    [self configureAmbientAudioSession];
    NSError *err = nil;
    AVAudioPlayer *vp = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:fullPath] error:&err];
    if (!vp || err) return;
    vp.delegate = self;
    vp.volume = 0.9;
    [vp prepareToPlay];
    [vp play];
    self.voicePlayer = vp;
}

- (void)stopVoice {
    if (self.voicePlayer) {
        [self.voicePlayer stop];
        self.voicePlayer = nil;
    }
}

@end

#pragma mark - LCATMiniBGMPillView

@interface LCATMiniBGMPillView ()
@property (nonatomic, strong) LCATGlassView *glass;
@property (nonatomic, strong) UIImageView *noteIcon;
@property (nonatomic, strong) UILabel *trackLabel;
@property (nonatomic, strong) UIButton *playPauseBtn;
@property (nonatomic, strong) UIButton *nextBtn;
@end

@implementation LCATMiniBGMPillView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        _glass = [[LCATGlassView alloc] initWithCornerRadius:17.0];
        _glass.interactiveGlass = YES;
        [self addSubview:_glass];

        _noteIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"music.note"]];
        _noteIcon.contentMode = UIViewContentModeScaleAspectFit;
        [_glass.contentView addSubview:_noteIcon];

        _trackLabel = [UILabel new];
        _trackLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [_glass.contentView addSubview:_trackLabel];

        _playPauseBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [_playPauseBtn addTarget:self action:@selector(tapPlayPause) forControlEvents:UIControlEventTouchUpInside];
        [_glass.contentView addSubview:_playPauseBtn];

        _nextBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        [_nextBtn setImage:[UIImage systemImageNamed:@"forward.end.fill"] forState:UIControlStateNormal];
        [_nextBtn addTarget:self action:@selector(tapNext) forControlEvents:UIControlEventTouchUpInside];
        [_glass.contentView addSubview:_nextBtn];

        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshAppearanceAndState) name:LCATBGMStateDidChangeNotification object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.glass.frame = self.bounds;
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    self.noteIcon.frame = CGRectMake(10, (h - 14) * 0.5, 14, 14);
    self.nextBtn.frame = CGRectMake(w - 30, 2, 26, h - 4);
    self.playPauseBtn.frame = CGRectMake(CGRectGetMinX(self.nextBtn.frame) - 28, 2, 26, h - 4);
    CGFloat labelX = CGRectGetMaxX(self.noteIcon.frame) + 6;
    self.trackLabel.frame = CGRectMake(labelX, 0, MAX(20, CGRectGetMinX(self.playPauseBtn.frame) - labelX - 4), h);
}

- (void)refreshAppearanceAndState {
    LCATSettingsStore *s = [LCATSettingsStore shared];
    LCATBGMManager *bgm = [LCATBGMManager shared];
    BOOL visible = s.showMiniBGMController && s.bgmEnabled && [bgm hasValidTracks] && s.layoutMode != LCATLayoutModeNativeList && !s.ultraMinimalMode;
    self.hidden = !visible;
    if (!visible) return;

    LCATThemePreset *p = [s activePreset];
    UIColor *primary = [s resolvedPrimaryColor];
    UIColor *textColor = [s resolvedTextColor];
    [self.glass applyThemeWithTint:p.cardTintColor borderColor:primary opacity:MIN(0.90, s.cardOpacity + 0.10)
                            isDark:p.isDark glassEnabled:s.liquidGlassEnabled
                 preferNativeGlass:s.preferNativeLiquidGlass glassIntensity:s.glassIntensity];

    self.noteIcon.tintColor = primary;
    self.playPauseBtn.tintColor = textColor;
    self.nextBtn.tintColor = textColor;
    NSString *title = [[bgm currentTrackDisplayName] stringByDeletingPathExtension] ?: @"背景音乐";
    self.trackLabel.text = title;
    self.trackLabel.font = [[LCATFontManager shared] fontOfSize:11.5 weight:UIFontWeightMedium];
    self.trackLabel.textColor = textColor;
    [self.playPauseBtn setImage:[UIImage systemImageNamed:bgm.isPlaying ? @"pause.fill" : @"play.fill"] forState:UIControlStateNormal];
}

- (void)tapPlayPause {
    LCATHapticSelection();
    [[LCATBGMManager shared] togglePlayPause];
}

- (void)tapNext {
    LCATHapticSelection();
    [[LCATBGMManager shared] playNextTrack];
}

@end

#pragma mark - LCATMascotView

@interface LCATMascotView ()
@property (nonatomic, strong) UIView *spriteContainer;
@property (nonatomic, strong) UIImageView *spriteImageView;
@property (nonatomic, strong, nullable) WKWebView *live2DWebView;
@property (nonatomic, strong) LCATGlassView *bubbleView;
@property (nonatomic, strong) UILabel *bubbleLabel;
@property (nonatomic, strong) UIPanGestureRecognizer *panGesture;
@property (nonatomic, strong) UITapGestureRecognizer *tapGesture;
@property (nonatomic, strong, nullable) NSTimer *bubbleHideTimer;
@property (nonatomic) NSUInteger dialogueCursor;
@property (nonatomic) NSUInteger voiceCursor;
@property (nonatomic) BOOL greetingShownThisSession;
@property (nonatomic) BOOL suspended;
@property (nonatomic) NSUInteger loadGeneration;
@end

@implementation LCATMascotView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = NO;

        _spriteContainer = [UIView new];
        _spriteContainer.backgroundColor = UIColor.clearColor;
        [self addSubview:_spriteContainer];

        _spriteImageView = [UIImageView new];
        _spriteImageView.contentMode = UIViewContentModeScaleAspectFit;
        _spriteImageView.userInteractionEnabled = YES;
        [_spriteContainer addSubview:_spriteImageView];

        _bubbleView = [[LCATGlassView alloc] initWithCornerRadius:14.0];
        _bubbleView.alpha = 0.0;
        _bubbleView.hidden = YES;
        _bubbleView.userInteractionEnabled = NO;
        [self addSubview:_bubbleView];

        _bubbleLabel = [UILabel new];
        _bubbleLabel.numberOfLines = 0;
        _bubbleLabel.textAlignment = NSTextAlignmentCenter;
        [_bubbleView.contentView addSubview:_bubbleLabel];

        _tapGesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleMascotTap:)];
        [_spriteContainer addGestureRecognizer:_tapGesture];

        _panGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleMascotPan:)];
        _panGesture.enabled = NO;
        [_spriteContainer addGestureRecognizer:_panGesture];
    }
    return self;
}

- (void)dealloc {
    [self.bubbleHideTimer invalidate];
    [self teardownLive2D];
}

// Strict hit-test passthrough: touches outside the mascot sprite pass straight to app icons & buttons!
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (self.hidden || self.alpha < 0.05 || !store.mascotEnabled) return nil;
    // When positioned behind apps, don't intercept unless drag-edit mode is active
    if (!store.mascotAboveApps && !self.dragEditModeEnabled) return nil;
    CGPoint inSprite = [self convertPoint:point toView:self.spriteContainer];
    if (CGRectContainsPoint(self.spriteContainer.bounds, inSprite)) {
        return self.spriteContainer;
    }
    return nil;
}

- (void)setDragEditModeEnabled:(BOOL)dragEditModeEnabled {
    _dragEditModeEnabled = dragEditModeEnabled;
    self.panGesture.enabled = dragEditModeEnabled;
    self.spriteContainer.layer.borderWidth = dragEditModeEnabled ? 1.5 : 0.0;
    self.spriteContainer.layer.borderColor = [LCATSettingsStore.shared.resolvedPrimaryColor colorWithAlphaComponent:0.8].CGColor;
    self.spriteContainer.layer.cornerRadius = dragEditModeEnabled ? 16.0 : 0.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self layoutMascotGeometry];
}

- (void)layoutMascotGeometry {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    if (w < 40 || h < 40) return;

    CGFloat scale = (CGFloat)LCATClamp(store.mascotScale, 0.35, 1.8);
    CGFloat baseH = MIN(w, h) * 0.44 * scale;
    CGFloat aspect = 0.62;
    if (self.spriteImageView.image && self.spriteImageView.image.size.height > 1) {
        aspect = (CGFloat)LCATClamp(self.spriteImageView.image.size.width / self.spriteImageView.image.size.height, 0.38, 1.5);
    }
    CGFloat spriteW = baseH * aspect;
    CGFloat spriteH = baseH;

    CGFloat cx = (CGFloat)LCATClamp(store.mascotPosX, 0.10, 0.90) * w;
    CGFloat cy = (CGFloat)LCATClamp(store.mascotPosY, 0.18, 0.88) * h;

    self.spriteContainer.bounds = CGRectMake(0, 0, spriteW, spriteH);
    self.spriteContainer.center = CGPointMake(cx, cy);
    self.spriteImageView.frame = self.spriteContainer.bounds;
    if (self.live2DWebView) {
        self.live2DWebView.frame = self.spriteContainer.bounds;
    }

    // Position speech bubble neatly above the mascot, kept safely inside screen bounds
    CGFloat maxBubbleW = MIN(220.0, w - 36.0);
    CGSize textSz = [self.bubbleLabel sizeThatFits:CGSizeMake(maxBubbleW - 22.0, 120.0)];
    CGFloat bw = MAX(96.0, textSz.width + 22.0);
    CGFloat bh = MAX(36.0, textSz.height + 16.0);
    CGFloat bx = (CGFloat)LCATClamp(cx - bw * 0.5, 14.0, MAX(14.0, w - bw - 14.0));
    CGFloat by = MAX(self.safeAreaInsets.top + 56.0, cy - spriteH * 0.5 - bh - 10.0);
    self.bubbleView.frame = CGRectMake(bx, by, bw, bh);
    self.bubbleLabel.frame = CGRectInset(self.bubbleView.bounds, 11.0, 8.0);
}

- (void)reloadFromSettings {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    self.hidden = !store.mascotEnabled;
    if (!store.mascotEnabled || self.suspended) {
        [self stopBreathingAnimation];
        [self teardownLive2D];
        return;
    }

    self.spriteContainer.alpha = (CGFloat)LCATClamp(store.mascotOpacity, 0.1, 1.0);
    LCATThemePreset *preset = [store activePreset];
    [self.bubbleView applyThemeWithTint:preset.cardTintColor
                            borderColor:[store resolvedCardBorderColor]
                                opacity:0.86
                                 isDark:preset.isDark
                           glassEnabled:store.liquidGlassEnabled
                      preferNativeGlass:store.preferNativeLiquidGlass
                         glassIntensity:store.glassIntensity];
    self.bubbleLabel.font = [[LCATFontManager shared] fontOfSize:12.5 weight:UIFontWeightMedium];
    self.bubbleLabel.textColor = [store resolvedTextColor];

    // Check optional local Live2D HTML bundle first (Phase 3 extensible bridge)
    if (store.mascotLive2DHTMLPath.length > 0 && LCATIsSafeRelativePath(store.mascotLive2DHTMLPath) && !store.ultraMinimalMode && !store.lowPowerMode) {
        NSString *htmlFull = [LCATSubdirectory(@"Mascot/Live2D") stringByAppendingPathComponent:store.mascotLive2DHTMLPath];
        if ([NSFileManager.defaultManager fileExistsAtPath:htmlFull]) {
            [self mountLive2DAtPath:htmlFull];
            self.spriteImageView.hidden = YES;
            [self layoutMascotGeometry];
            return;
        }
    }
    [self teardownLive2D];
    self.spriteImageView.hidden = NO;

    NSString *fullImg = nil;
    if (store.mascotImagePath.length > 0 && LCATIsSafeRelativePath(store.mascotImagePath)) {
        NSString *cand = [LCATSubdirectory(@"Mascot") stringByAppendingPathComponent:store.mascotImagePath];
        if ([NSFileManager.defaultManager fileExistsAtPath:cand]) fullImg = cand;
    }

    if (fullImg) {
        UIImage *prewarmed = LCATConsumePrewarmedImageAtPath(fullImg, 0.035);
        if (prewarmed) {
            self.spriteImageView.image = prewarmed;
            [self layoutMascotGeometry];
        } else {
            NSUInteger gen = ++self.loadGeneration;
            __weak typeof(self) weakSelf = self;
            LCATLoadDownsampledImageAsync(fullImg, 900.0, ^(UIImage * _Nullable img) {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf || strongSelf.loadGeneration != gen || strongSelf.suspended) return;
                strongSelf.spriteImageView.image = img ?: LCATRanaAvatarIcon();
                [strongSelf layoutMascotGeometry];
            });
        }
    } else {
        // Fallback crisp embedded Kaname Rāna emblem if user enables mascot before picking custom PNG
        self.spriteImageView.image = LCATRanaAvatarIcon();
        [self layoutMascotGeometry];
    }

    [self updateBreathingAnimation];
}

- (void)mountLive2DAtPath:(NSString *)htmlFullPath {
    if (self.live2DWebView) return;
    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.allowsInlineMediaPlayback = YES;
    WKWebView *wv = [[WKWebView alloc] initWithFrame:self.spriteContainer.bounds configuration:cfg];
    wv.opaque = NO;
    wv.backgroundColor = UIColor.clearColor;
    wv.scrollView.backgroundColor = UIColor.clearColor;
    wv.scrollView.scrollEnabled = NO;
    wv.userInteractionEnabled = NO;
    NSURL *fileURL = [NSURL fileURLWithPath:htmlFullPath];
    [wv loadFileURL:fileURL allowingReadAccessToURL:fileURL.URLByDeletingLastPathComponent];
    [self.spriteContainer addSubview:wv];
    self.live2DWebView = wv;
}

- (void)teardownLive2D {
    if (self.live2DWebView) {
        [self.live2DWebView stopLoading];
        [self.live2DWebView removeFromSuperview];
        self.live2DWebView = nil;
    }
}

- (void)updateBreathingAnimation {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (self.suspended || !store.mascotEnabled || !store.mascotBreathingEnabled || ![store effectiveAnimationsEnabled] || store.lowPowerMode) {
        [self stopBreathingAnimation];
        return;
    }
    if ([self.spriteImageView.layer animationForKey:@"lcatBreath"]) return;
    CABasicAnimation *breath = [CABasicAnimation animationWithKeyPath:@"transform.scale.y"];
    breath.fromValue = @(0.985);
    breath.toValue = @(1.018);
    breath.duration = 2.4;
    breath.autoreverses = YES;
    breath.repeatCount = HUGE_VALF;
    breath.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.spriteImageView.layer addAnimation:breath forKey:@"lcatBreath"];

    CABasicAnimation *bob = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
    bob.fromValue = @(-2.0);
    bob.toValue = @(2.5);
    bob.duration = 2.4;
    bob.autoreverses = YES;
    bob.repeatCount = HUGE_VALF;
    bob.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [self.spriteImageView.layer addAnimation:bob forKey:@"lcatBob"];
}

- (void)stopBreathingAnimation {
    [self.spriteImageView.layer removeAnimationForKey:@"lcatBreath"];
    [self.spriteImageView.layer removeAnimationForKey:@"lcatBob"];
}

- (NSString *)timeBucketKey {
    NSInteger hour = [[NSCalendar currentCalendar] component:NSCalendarUnitHour fromDate:NSDate.date];
    if (hour >= 5 && hour < 8) return @"dawn";
    if (hour >= 8 && hour < 12) return @"morning";
    if (hour >= 12 && hour < 17) return @"afternoon";
    if (hour >= 17 && hour < 22) return @"evening";
    return @"night";
}

- (void)showTimeOfDayGreetingIfAppropriate {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (!store.mascotEnabled || self.suspended || self.greetingShownThisSession) return;
    self.greetingShownThisSession = YES;
    NSString *key = [self timeBucketKey];
    NSString *msg = store.mascotTimeGreetings[key] ?: store.mascotDialogues.firstObject;
    if (msg.length > 0) {
        [self showSpeechBubbleText:msg];
    }
}

- (void)handleMascotTap:(UITapGestureRecognizer *)tap {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    LCATHapticImpact(UIImpactFeedbackStyleLight, 0.55);

    // Cute gentle bounce feedback
    if ([store effectiveAnimationsEnabled]) {
        [UIView animateWithDuration:0.12 animations:^{
            self.spriteContainer.transform = CGAffineTransformMakeScale(1.06, 0.94);
        } completion:^(BOOL finished) {
            [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.55 initialSpringVelocity:0.6 options:0 animations:^{
                self.spriteContainer.transform = CGAffineTransformIdentity;
            } completion:nil];
        }];
    }

    // Play next custom voice file if configured
    if (store.mascotVoiceFiles.count > 0) {
        NSString *rel = store.mascotVoiceFiles[self.voiceCursor % store.mascotVoiceFiles.count];
        self.voiceCursor++;
        if (LCATIsSafeRelativePath(rel)) {
            NSString *full = [LCATSubdirectory(@"Mascot/Voices") stringByAppendingPathComponent:rel];
            [[LCATBGMManager shared] playVoiceAtPath:full];
        }
    }

    // Show dialogue line (first tap shows time greeting or cycles custom dialogues)
    NSArray<NSString *> *lines = store.mascotDialogues;
    if (lines.count > 0) {
        NSString *line = lines[self.dialogueCursor % lines.count];
        self.dialogueCursor++;
        [self showSpeechBubbleText:line];
    }
}

- (void)handleMascotPan:(UIPanGestureRecognizer *)pan {
    CGPoint delta = [pan translationInView:self];
    [pan setTranslation:CGPointZero inView:self];
    CGFloat w = MAX(1.0, self.bounds.size.width);
    CGFloat h = MAX(1.0, self.bounds.size.height);
    LCATSettingsStore *store = [LCATSettingsStore shared];
    store.mascotPosX = (CGFloat)LCATClamp(store.mascotPosX + delta.x / w, 0.10, 0.90);
    store.mascotPosY = (CGFloat)LCATClamp(store.mascotPosY + delta.y / h, 0.18, 0.88);
    [self layoutMascotGeometry];
    if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        [store saveAndNotify];
    }
}

- (void)showSpeechBubbleText:(NSString *)text {
    [self.bubbleHideTimer invalidate];
    self.bubbleLabel.text = text;
    [self layoutMascotGeometry];
    self.bubbleView.hidden = NO;
    CGFloat dur = [LCATSettingsStore.shared effectiveDuration:0.24];
    self.bubbleView.transform = CGAffineTransformMakeScale(0.90, 0.90);
    [UIView animateWithDuration:dur animations:^{
        self.bubbleView.alpha = 1.0;
        self.bubbleView.transform = CGAffineTransformIdentity;
    }];
    __weak typeof(self) weakSelf = self;
    self.bubbleHideTimer = [NSTimer scheduledTimerWithTimeInterval:3.4 repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [UIView animateWithDuration:0.25 animations:^{
            strongSelf.bubbleView.alpha = 0.0;
        } completion:^(BOOL finished) {
            strongSelf.bubbleView.hidden = YES;
        }];
    }];
}

- (void)suspendForBackgroundOrGameLaunch:(BOOL)purgeTexture {
    self.suspended = YES;
    self.loadGeneration++;
    [self stopBreathingAnimation];
    [self.bubbleHideTimer invalidate];
    self.bubbleView.hidden = YES;
    [self teardownLive2D];
    if (purgeTexture) {
        self.spriteImageView.image = nil;
    }
}

- (void)resumeForForeground {
    if (!self.suspended) return;
    self.suspended = NO;
    [self reloadFromSettings];
}

@end
