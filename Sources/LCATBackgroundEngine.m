#import "LCATBackgroundEngine.h"
#import "LCATCommon.h"
#import "LCATGlassAndDecor.h"
#import <ImageIO/ImageIO.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMotion/CoreMotion.h>
#import <QuartzCore/QuartzCore.h>

static dispatch_queue_t LCATMediaDecodeQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("com.lcanimetheme.media.decode", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

static UIImage *LCATDecodeDownsampledImageSync(NSString *filePath, CGFloat maxPixelDim, BOOL allowAnimated) {
    if (filePath.length == 0) return nil;
    NSURL *url = [NSURL fileURLWithPath:filePath];
    NSDictionary *srcOpts = @{(__bridge NSString *)kCGImageSourceShouldCache: @NO};
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, (__bridge CFDictionaryRef)srcOpts);
    if (!src) return nil;

    NSUInteger count = CGImageSourceGetCount(src);
    NSString *ext = filePath.pathExtension.lowercaseString;
    // 低功耗/极简零动画：GIF 只取第一帧静态图，不解多帧动画。
    BOOL isAnimatedGIF = (allowAnimated && [ext isEqualToString:@"gif"] && count > 1);

    if (isAnimatedGIF) {
        // Memory-budgeted animated GIF decode (cap frames <= 48 and dimension <= 900px)
        NSUInteger maxFrames = MIN(count, (NSUInteger)48);
        NSUInteger stride = MAX((NSUInteger)1, count / maxFrames);
        CGFloat gifCap = MIN(maxPixelDim, 900.0);
        NSDictionary *thumbOpts = @{
            (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
            (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
            (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
            (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(MAX(256.0, gifCap))
        };
        NSMutableArray<UIImage *> *frames = [NSMutableArray arrayWithCapacity:maxFrames];
        NSTimeInterval totalDuration = 0.0;
        for (NSUInteger i = 0; i < count && frames.count < maxFrames; i += stride) {
            CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, i, (__bridge CFDictionaryRef)thumbOpts);
            if (!cg) continue;
            [frames addObject:[UIImage imageWithCGImage:cg]];
            CGImageRelease(cg);

            NSDictionary *props = (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(src, i, NULL);
            NSDictionary *gifDict = props[(__bridge NSString *)kCGImagePropertyGIFDictionary];
            NSNumber *delay = gifDict[(__bridge NSString *)kCGImagePropertyGIFUnclampedDelayTime]
                           ?: gifDict[(__bridge NSString *)kCGImagePropertyGIFDelayTime];
            double d = delay ? delay.doubleValue : 0.08;
            if (d < 0.02) d = 0.08;
            totalDuration += d * stride;
        }
        CFRelease(src);
        if (frames.count == 0) return nil;
        if (frames.count == 1) return frames.firstObject;
        return [UIImage animatedImageWithImages:frames duration:MAX(0.4, totalDuration)];
    }

    NSDictionary *thumbOpts = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(MAX(320.0, maxPixelDim))
    };
    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)thumbOpts);
    CFRelease(src);
    if (!cgImg) return nil;
    UIImage *img = [UIImage imageWithCGImage:cgImg];
    CGImageRelease(cgImg);
    return img;
}

static NSMutableDictionary<NSString *, UIImage *> *LCATPrewarmCache = nil;
static NSMutableDictionary<NSString *, dispatch_group_t> *LCATPrewarmGroups = nil;
static dispatch_queue_t LCATPrewarmLockQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("com.lcanimetheme.prewarm.lock", DISPATCH_QUEUE_SERIAL);
        LCATPrewarmCache = [NSMutableDictionary dictionary];
        LCATPrewarmGroups = [NSMutableDictionary dictionary];
    });
    return q;
}

void LCATPrewarmImageAtPath(NSString *filePath, CGFloat maxPixelDimension) {
    if (filePath.length == 0) return;
    NSString *ext = filePath.pathExtension.lowercaseString;
    if ([ext isEqualToString:@"mp4"] || [ext isEqualToString:@"mov"] || [ext isEqualToString:@"m4v"]) return;
    if (![NSFileManager.defaultManager fileExistsAtPath:filePath]) return;

    NSString *key = [filePath copy];
    __block dispatch_group_t grp = nil;
    dispatch_sync(LCATPrewarmLockQueue(), ^{
        if (LCATPrewarmCache[key] || LCATPrewarmGroups[key]) return;
        grp = dispatch_group_create();
        dispatch_group_enter(grp);
        LCATPrewarmGroups[key] = grp;
    });
    if (!grp) return;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCATSettingsStore *st = [LCATSettingsStore shared];
        UIImage *img = LCATDecodeDownsampledImageSync(key, maxPixelDimension,
                                                     !st.lowPowerMode && !st.ultraMinimalMode);
        dispatch_sync(LCATPrewarmLockQueue(), ^{
            if (img) LCATPrewarmCache[key] = img;
            [LCATPrewarmGroups removeObjectForKey:key];
        });
        dispatch_group_leave(grp);
    });
}

UIImage * _Nullable LCATConsumePrewarmedImageAtPath(NSString *filePath, NSTimeInterval maxWaitSeconds) {
    if (filePath.length == 0) return nil;
    __block UIImage *hit = nil;
    __block dispatch_group_t pending = nil;
    dispatch_sync(LCATPrewarmLockQueue(), ^{
        hit = LCATPrewarmCache[filePath];
        if (hit) {
            [LCATPrewarmCache removeObjectForKey:filePath];
        } else {
            pending = LCATPrewarmGroups[filePath];
        }
    });
    if (hit) return hit;
    if (pending && maxWaitSeconds > 0.001) {
        dispatch_group_wait(pending, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(maxWaitSeconds * NSEC_PER_SEC)));
        dispatch_sync(LCATPrewarmLockQueue(), ^{
            hit = LCATPrewarmCache[filePath];
            if (hit) [LCATPrewarmCache removeObjectForKey:filePath];
        });
    }
    return hit;
}

void LCATPurgePrewarmedImages(void) {
    dispatch_async(LCATPrewarmLockQueue(), ^{
        [LCATPrewarmCache removeAllObjects];
    });
}

void LCATLoadDownsampledImageAsync(NSString *filePath, CGFloat maxPixelDimension, void (^completion)(UIImage * _Nullable)) {
    if (!completion) return;
    if (filePath.length == 0) {
        completion(nil);
        return;
    }
    NSString *pathCopy = [filePath copy];
    dispatch_async(LCATMediaDecodeQueue(), ^{
        LCATSettingsStore *st = [LCATSettingsStore shared];
        UIImage *img = LCATDecodeDownsampledImageSync(pathCopy, maxPixelDimension,
                                                     !st.lowPowerMode && !st.ultraMinimalMode);
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(img);
        });
    });
}

#pragma mark - LCATBackgroundEngineView

@interface LCATBackgroundEngineView ()
@property (nonatomic, strong) CAGradientLayer *presetGradientLayer;
@property (nonatomic, strong) CALayer *ambientHaloLeft;
@property (nonatomic, strong) CALayer *ambientHaloRight;

@property (nonatomic, strong) UIView *mediaTransformContainer;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) AVQueuePlayer *videoPlayer;
@property (nonatomic, strong) AVPlayerLooper *videoLooper;
@property (nonatomic, strong) AVPlayerLayer *videoLayer;

@property (nonatomic, strong) UIVisualEffectView *blurEffectView;
@property (nonatomic, strong) UIView *brightnessOverlayView;
@property (nonatomic, strong) LCATDecorOverlayView *decorOverlay;

@property (nonatomic, strong, nullable) CMMotionManager *motionManager;
@property (nonatomic) CGPoint motionParallaxOffset;
@property (nonatomic) CGFloat scrollParallaxY;

@property (nonatomic, copy, nullable) NSString *activeMediaPath;
@property (nonatomic, copy, nullable) NSString *temporaryGameBgPath;
@property (nonatomic, strong, nullable) UIColor *temporaryAccentColor;
@property (nonatomic) NSUInteger decodeGeneration;
@property (nonatomic) BOOL isSuspended;
@property (nonatomic) BOOL lastWasLandscape;
@property (nonatomic, readwrite) BOOL effectiveBackgroundIsDark;
@property (nonatomic, readwrite) BOOL effectiveBackgroundNeedsTextShadow;
@property (nonatomic, copy, nullable) NSString *lastAnalyzedKey;
@end

@implementation LCATBackgroundEngineView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.clipsToBounds = YES;
        self.userInteractionEnabled = NO;

        _presetGradientLayer = [CAGradientLayer layer];
        _presetGradientLayer.startPoint = CGPointMake(0.15, 0.0);
        _presetGradientLayer.endPoint = CGPointMake(0.85, 1.0);
        [self.layer addSublayer:_presetGradientLayer];

        _ambientHaloLeft = [CALayer layer];
        _ambientHaloRight = [CALayer layer];
        [self.layer addSublayer:_ambientHaloLeft];
        [self.layer addSublayer:_ambientHaloRight];

        _mediaTransformContainer = [UIView new];
        _mediaTransformContainer.clipsToBounds = YES;
        [self addSubview:_mediaTransformContainer];

        _imageView = [UIImageView new];
        _imageView.contentMode = UIViewContentModeScaleAspectFill;
        _imageView.clipsToBounds = YES;
        [_mediaTransformContainer addSubview:_imageView];

        _blurEffectView = [[UIVisualEffectView alloc] initWithEffect:nil];
        _blurEffectView.alpha = 0.0;
        _blurEffectView.hidden = YES;
        [self addSubview:_blurEffectView];

        _brightnessOverlayView = [UIView new];
        _brightnessOverlayView.backgroundColor = UIColor.clearColor;
        [self addSubview:_brightnessOverlayView];


        _decorOverlay = [LCATDecorOverlayView new];
        _decorOverlay.hidden = YES;
        [self addSubview:_decorOverlay];

        // 播放中进/出系统低电量也要即时暂停/恢复，不能只靠启动与 reload 门控。
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(powerStateDidChange:)
                                                     name:NSProcessInfoPowerStateDidChangeNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:NSProcessInfoPowerStateDidChangeNotification
                                                  object:nil];
    [self teardownVideoPlayer];
    [self stopParallaxMotion];
}

- (void)powerStateDidChange:(NSNotification *)note {
    if (NSProcessInfo.processInfo.isLowPowerModeEnabled) {
        [self.videoPlayer pause];
        return;
    }
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (self.videoPlayer && !self.isSuspended && !store.lowPowerMode && !store.ultraMinimalMode) {
        [self.videoPlayer play];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    if (CGRectIsEmpty(b)) return;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.presetGradientLayer.frame = b;

    CGFloat haloSz = MAX(b.size.width, b.size.height) * 0.72;
    self.ambientHaloLeft.frame = CGRectMake(-haloSz * 0.28, -haloSz * 0.18, haloSz, haloSz);
    self.ambientHaloLeft.cornerRadius = haloSz * 0.5;
    self.ambientHaloRight.frame = CGRectMake(b.size.width - haloSz * 0.65, haloSz * 0.08, haloSz, haloSz);
    self.ambientHaloRight.cornerRadius = haloSz * 0.5;

    [CATransaction commit];

    self.blurEffectView.frame = b;
    self.brightnessOverlayView.frame = b;
    self.decorOverlay.frame = b;

    [self layoutMediaTransform];

    BOOL nowLandscape = b.size.width > b.size.height;
    if (nowLandscape != self.lastWasLandscape) {
        self.lastWasLandscape = nowLandscape;
        if (!self.isSuspended) {
            [self reloadMediaForCurrentOrientationAnimated:NO];
        }
    }
}

- (void)layoutMediaTransform {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    CGRect b = self.bounds;
    if (CGRectIsEmpty(b)) return;

    // Slight bleed margin when parallax is enabled so edges never expose empty strips
    CGFloat bleed = (store.parallaxEnabled && !store.ultraMinimalMode && !store.lowPowerMode) ? 26.0 : 0.0;
    CGRect baseFrame = CGRectInset(b, -bleed, -bleed);
    self.mediaTransformContainer.transform = CGAffineTransformIdentity;
    self.mediaTransformContainer.frame = baseFrame;
    self.imageView.frame = self.mediaTransformContainer.bounds;
    if (self.videoLayer) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.videoLayer.frame = self.mediaTransformContainer.bounds;
        [CATransaction commit];
    }

    // 裁剪模式真正区分：铺满裁剪忽略缩放/偏移、居中铺满；
    // 完整适应同样不应用偏移（整图居中）；只有自由偏移才应用缩放/偏移滑杆。
    BOOL freeTransform = (store.backgroundCropMode == LCATCropModeCustomTransform);
    CGFloat scale = freeTransform ? (CGFloat)LCATClamp(store.backgroundScale, 1.0, 2.5) : 1.0;
    CGFloat tx = (freeTransform ? store.backgroundOffsetX * b.size.width * 0.5 : 0.0) + self.motionParallaxOffset.x;
    CGFloat ty = (freeTransform ? store.backgroundOffsetY * b.size.height * 0.5 : 0.0) + self.motionParallaxOffset.y + self.scrollParallaxY;
    CGAffineTransform t = CGAffineTransformTranslate(CGAffineTransformIdentity, tx, ty);
    t = CGAffineTransformScale(t, scale, scale);
    self.mediaTransformContainer.transform = t;
}

- (void)updateScrollParallaxOffset:(CGFloat)scrollOffsetY {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (!store.parallaxEnabled || store.ultraMinimalMode || store.lowPowerMode) {
        if (fabs(self.scrollParallaxY) > 0.1) {
            self.scrollParallaxY = 0;
            [self layoutMediaTransform];
        }
        return;
    }
    self.scrollParallaxY = (CGFloat)LCATClamp(-scrollOffsetY * 0.06, -18.0, 18.0);
    [self layoutMediaTransform];
}

- (void)reloadFromSettings {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    LCATThemePreset *preset = [store activePreset];

    // Update base preset canvas & dual ambient halos (Kaname Rāna amber + sapphire on default theme!)
    UIColor *top = preset.canvasTopColor;
    UIColor *bot = preset.canvasBottomColor;
    UIColor *accent = self.temporaryAccentColor ?: [store resolvedPrimaryColor];
    self.presetGradientLayer.colors = @[(id)top.CGColor, (id)bot.CGColor];

    // 预设图案（各主题 decorMotif）不依赖要乐奈开关：关要乐奈时显示预设图案，
    // 开时换成要乐奈元素；环境光晕仍是要乐奈专属。极简模式全关。
    BOOL showDecor = !store.ultraMinimalMode;
    BOOL showHalos = store.ranaDecorationsEnabled && !store.ultraMinimalMode;
    self.ambientHaloLeft.hidden = !showHalos;
    self.ambientHaloRight.hidden = !showHalos;
    if (showHalos) {
        self.ambientHaloLeft.backgroundColor = [preset.secondaryColor colorWithAlphaComponent:preset.isDark ? 0.12 : 0.14].CGColor;
        self.ambientHaloRight.backgroundColor = [accent colorWithAlphaComponent:preset.isDark ? 0.12 : 0.13].CGColor;
    }

    // Only instantiate and render UIVisualEffectView when blur > 0.01 (avoids real-time GPU Gaussian blur pass)
    CGFloat blurAlpha = store.ultraMinimalMode ? 0.0 : (CGFloat)LCATClamp(store.backgroundBlur, 0.0, 1.0);
    if (blurAlpha > 0.01) {
        UIBlurEffectStyle blurStyle = preset.isDark ? UIBlurEffectStyleSystemThinMaterialDark : UIBlurEffectStyleSystemThinMaterialLight;
        self.blurEffectView.effect = [UIBlurEffect effectWithStyle:blurStyle];
        self.blurEffectView.alpha = blurAlpha;
        self.blurEffectView.hidden = NO;
    } else {
        self.blurEffectView.effect = nil;
        self.blurEffectView.alpha = 0.0;
        self.blurEffectView.hidden = YES;
    }
    self.mediaTransformContainer.alpha = (CGFloat)LCATClamp(store.backgroundOpacity, 0.0, 1.0);

    if (store.backgroundBrightness < -0.005) {
        self.brightnessOverlayView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:fabs(store.backgroundBrightness) * 1.4];
    } else if (store.backgroundBrightness > 0.005) {
        self.brightnessOverlayView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:store.backgroundBrightness * 1.2];
    } else if ([self resolvedMediaPathForCurrentOrientation].length > 0) {
        // Subtle readability veil over wallpaper without needing GPU blur
        self.brightnessOverlayView.backgroundColor = preset.isDark
            ? [UIColor colorWithWhite:0.0 alpha:0.18]
            : [UIColor colorWithWhite:1.0 alpha:0.14];
    } else {
        self.brightnessOverlayView.backgroundColor = UIColor.clearColor;
    }

    switch (store.backgroundCropMode) {
        case LCATCropModeAspectFit:
            self.imageView.contentMode = UIViewContentModeScaleAspectFit;
            if (self.videoLayer) self.videoLayer.videoGravity = AVLayerVideoGravityResizeAspect;
            break;
        case LCATCropModeAspectFill:
        case LCATCropModeCustomTransform:
        default:
            self.imageView.contentMode = UIViewContentModeScaleAspectFill;
            if (self.videoLayer) self.videoLayer.videoGravity = AVLayerVideoGravityResizeAspectFill;
            break;
    }

    if (showDecor) {
        [self.decorOverlay applyPreset:preset accentColor:accent ranaDecorMode:store.ranaDecorationsEnabled];
    }
    self.decorOverlay.hidden = !showDecor;

    [self layoutMediaTransform];
    if (!self.isSuspended) {
        [self reloadMediaForCurrentOrientationAnimated:NO];
        [self updateParallaxMotion];
        [self recomputeWallpaperReadability];
    }
}

- (void)recomputeWallpaperReadability {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    LCATThemePreset *preset = [store activePreset];
    UIImage *img = self.imageView.image;
    CGFloat bgOpacity = (CGFloat)LCATClamp(store.backgroundOpacity, 0.0, 1.0);
    CGFloat br = (CGFloat)LCATClamp(store.backgroundBrightness, -0.5, 0.5);
    NSString *key = [NSString stringWithFormat:@"%@|%@|%.2f|%.2f|%d",
                     self.activeMediaPath ?: @"-", preset.presetId, bgOpacity, br, img ? 1 : 0];
    if ([self.lastAnalyzedKey isEqualToString:key]) return;
    self.lastAnalyzedKey = key;

    CGFloat rCanvas = 0.9, gCanvas = 0.9, bCanvas = 0.9, aCanvas = 1.0;
    [preset.canvasBottomColor getRed:&rCanvas green:&gCanvas blue:&bCanvas alpha:&aCanvas];
    double canvasLum = LCATRelativeLuminance(rCanvas, gCanvas, bCanvas);

    if (!img.CGImage || bgOpacity < 0.05) {
        BOOL newDark = preset.isDark || canvasLum < 0.42;
        BOOL changed = (newDark != self.effectiveBackgroundIsDark) || self.effectiveBackgroundNeedsTextShadow;
        self.effectiveBackgroundIsDark = newDark;
        self.effectiveBackgroundNeedsTextShadow = NO;
        if (changed && self.onVisualLuminanceDidChange) self.onVisualLuminanceDidChange();
        return;
    }

    CGImageRef cg = img.CGImage;
    NSString *expectedKey = key;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        const NSUInteger dim = 24;
        uint8_t buf[dim * dim * 4];
        memset(buf, 0, sizeof(buf));
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(buf, dim, dim, 8, dim * 4, cs,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGColorSpaceRelease(cs);
        double avgLum = canvasLum;
        double varLum = 0.0;
        if (ctx) {
            CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
            CGContextDrawImage(ctx, CGRectMake(0, 0, dim, dim), cg);
            CGContextRelease(ctx);
            double sum = 0.0, sumSq = 0.0;
            NSUInteger cnt = 0;
            // Weight lower 70% slightly more where labels sit
            for (NSUInteger y = dim / 4; y < dim; y++) {
                for (NSUInteger x = 0; x < dim; x++) {
                    NSUInteger idx = (y * dim + x) * 4;
                    double r = buf[idx] / 255.0;
                    double g = buf[idx + 1] / 255.0;
                    double b = buf[idx + 2] / 255.0;
                    double lum = LCATRelativeLuminance(r, g, b);
                    double blended = lum * bgOpacity + canvasLum * (1.0 - bgOpacity);
                    if (br < -0.005) {
                        blended *= (1.0 - MIN(0.7, fabs(br) * 1.4));
                    } else if (br > 0.005) {
                        double va = MIN(0.6, br * 1.2);
                        blended = blended * (1.0 - va) + va;
                    }
                    sum += blended;
                    sumSq += blended * blended;
                    cnt++;
                }
            }
            if (cnt > 0) {
                avgLum = sum / cnt;
                varLum = MAX(0.0, (sumSq / cnt) - avgLum * avgLum);
            }
        }
        BOOL isDark = (avgLum < 0.48);
        BOOL needsShadow = isDark || (varLum > 0.030);
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || ![strongSelf.lastAnalyzedKey isEqualToString:expectedKey]) return;
            BOOL changed = (strongSelf.effectiveBackgroundIsDark != isDark) ||
                           (strongSelf.effectiveBackgroundNeedsTextShadow != needsShadow);
            strongSelf.effectiveBackgroundIsDark = isDark;
            strongSelf.effectiveBackgroundNeedsTextShadow = needsShadow;
            if (changed && strongSelf.onVisualLuminanceDidChange) {
                strongSelf.onVisualLuminanceDidChange();
            }
        });
    });
}

- (nullable NSString *)resolvedMediaPathForCurrentOrientation {
    if (self.temporaryGameBgPath.length > 0 && [NSFileManager.defaultManager fileExistsAtPath:self.temporaryGameBgPath]) {
        return self.temporaryGameBgPath;
    }
    LCATSettingsStore *store = [LCATSettingsStore shared];
    BOOL landscape = self.bounds.size.width > self.bounds.size.height;
    NSString *rel = landscape ? (store.landscapeBackgroundPath ?: store.portraitBackgroundPath)
                              : (store.portraitBackgroundPath ?: store.landscapeBackgroundPath);
    if (rel.length == 0 || !LCATIsSafeRelativePath(rel)) return nil;
    NSString *full = [LCATSubdirectory(@"Backgrounds") stringByAppendingPathComponent:rel];
    return [NSFileManager.defaultManager fileExistsAtPath:full] ? full : nil;
}

- (void)reloadMediaForCurrentOrientationAnimated:(BOOL)animated {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    NSString *path = [self resolvedMediaPathForCurrentOrientation];
    if (path == nil) {
        [self teardownVideoPlayer];
        self.activeMediaPath = nil;
        self.imageView.image = nil;
        return;
    }

    if ([self.activeMediaPath isEqualToString:path] && (self.imageView.image != nil || self.videoPlayer != nil)) {
        // 低功耗/极简刚开启而画面上还是 GIF 动画帧：落到下面重新解静态首帧。
        BOOL gifAnimating = (store.lowPowerMode || store.ultraMinimalMode) &&
                            self.imageView.image.images.count > 1;
        BOOL videoRunning = (store.lowPowerMode || store.ultraMinimalMode) && self.videoPlayer != nil;
        if (!gifAnimating && !videoRunning) {
            // Resume only outside guest suspension and system Low Power Mode;
            // reload must never restart a wallpaper Low Power Mode paused.
            if (self.videoPlayer && NSProcessInfo.processInfo.isLowPowerModeEnabled) {
                [self.videoPlayer pause];
            } else if (self.videoPlayer && !self.isSuspended) {
                [self.videoPlayer play];
            }
            return;
        }
        self.activeMediaPath = nil;
    }
    self.activeMediaPath = path;
    NSString *ext = path.pathExtension.lowercaseString;
    BOOL isVideo = [ext isEqualToString:@"mp4"] || [ext isEqualToString:@"mov"] || [ext isEqualToString:@"m4v"];

    if (isVideo) {
        if (store.ultraMinimalMode || store.lowPowerMode) {
            // In low power / minimal mode, extract single crisp poster frame instead of running video decoder
            [self teardownVideoPlayer];
            NSUInteger gen = ++self.decodeGeneration;
            dispatch_async(LCATMediaDecodeQueue(), ^{
                AVAsset *asset = [AVAsset assetWithURL:[NSURL fileURLWithPath:path]];
                AVAssetImageGenerator *genImg = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
                genImg.appliesPreferredTrackTransform = YES;
                genImg.maximumSize = CGSizeMake(1400, 1400);
                CGImageRef cg = [genImg copyCGImageAtTime:kCMTimeZero actualTime:NULL error:nil];
                UIImage *frame = cg ? [UIImage imageWithCGImage:cg] : nil;
                if (cg) CGImageRelease(cg);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (self.decodeGeneration == gen && !self.isSuspended) {
                        self.imageView.image = frame;
                    }
                });
            });
            return;
        }
        self.imageView.image = nil;
        [self startVideoWallpaperAtPath:path];
        return;
    }

    [self teardownVideoPlayer];
    NSUInteger gen = ++self.decodeGeneration;
    UIImage *prewarmed = LCATConsumePrewarmedImageAtPath(path, animated ? 0.0 : 0.05);
    if (prewarmed && (store.lowPowerMode || store.ultraMinimalMode) && prewarmed.images.count > 1) {
        prewarmed = prewarmed.images.firstObject; // 低功耗/极简：预热的 GIF 动画只用首帧
    }
    if (prewarmed) {
        self.imageView.image = prewarmed;
        [self recomputeWallpaperReadability];
        return;
    }
    CGFloat screenMaxPx = MAX(UIScreen.mainScreen.bounds.size.width, UIScreen.mainScreen.bounds.size.height) * UIScreen.mainScreen.scale;
    CGFloat capPx = MIN(2200.0, MAX(1200.0, screenMaxPx));
    __weak typeof(self) weakSelf = self;
    LCATLoadDownsampledImageAsync(path, capPx, ^(UIImage * _Nullable img) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.decodeGeneration != gen || strongSelf.isSuspended) return;
        strongSelf.imageView.image = img;
    });
}

- (void)startVideoWallpaperAtPath:(NSString *)path {
    [self teardownVideoPlayer];
    NSURL *url = [NSURL fileURLWithPath:path];
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    AVQueuePlayer *player = [AVQueuePlayer playerWithPlayerItem:item];
    player.muted = YES;
    player.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    player.preventsDisplaySleepDuringVideoPlayback = NO;
    AVPlayerLooper *looper = [AVPlayerLooper playerLooperWithPlayer:player templateItem:item];

    AVPlayerLayer *layer = [AVPlayerLayer playerLayerWithPlayer:player];
    layer.frame = self.mediaTransformContainer.bounds;
    layer.videoGravity = ([LCATSettingsStore shared].backgroundCropMode == LCATCropModeAspectFit)
        ? AVLayerVideoGravityResizeAspect : AVLayerVideoGravityResizeAspectFill;
    [self.mediaTransformContainer.layer addSublayer:layer];

    self.videoPlayer = player;
    self.videoLooper = looper;
    self.videoLayer = layer;
    // 系统低电量模式暂停视频壁纸（留首帧）；播放中切换由 powerStateDidChange: 处理。
    if (NSProcessInfo.processInfo.isLowPowerModeEnabled) [player pause];
    else [player play];
}

- (void)teardownVideoPlayer {
    if (self.videoPlayer) {
        [self.videoPlayer pause];
        [self.videoPlayer removeAllItems];
    }
    [self.videoLooper disableLooping];
    [self.videoLayer removeFromSuperlayer];
    self.videoPlayer = nil;
    self.videoLooper = nil;
    self.videoLayer = nil;
}

- (void)applyTemporaryGameBackgroundPath:(nullable NSString *)fullFilePath
                              themeColor:(nullable UIColor *)accentColor
                                animated:(BOOL)animated {
    self.temporaryGameBgPath = fullFilePath;
    self.temporaryAccentColor = accentColor;
    [self reloadFromSettings];
    if (!self.isSuspended) {
        [self reloadMediaForCurrentOrientationAnimated:animated];
    }
}

- (void)clearTemporaryGameBackgroundAnimated:(BOOL)animated {
    if (!self.temporaryGameBgPath && !self.temporaryAccentColor) return;
    self.temporaryGameBgPath = nil;
    self.temporaryAccentColor = nil;
    [self reloadFromSettings];
    if (!self.isSuspended) {
        [self reloadMediaForCurrentOrientationAnimated:animated];
    }
}

#pragma mark - Gyro Parallax

- (void)updateParallaxMotion {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (self.isSuspended || !store.parallaxEnabled || store.ultraMinimalMode || store.lowPowerMode || NSProcessInfo.processInfo.isLowPowerModeEnabled) {
        [self stopParallaxMotion];
        return;
    }
    if (self.motionManager.isDeviceMotionActive) return;
    if (!self.motionManager) self.motionManager = [CMMotionManager new];
    if (!self.motionManager.isDeviceMotionAvailable) return;
    self.motionManager.deviceMotionUpdateInterval = 1.0 / 15.0;
    __weak typeof(self) weakSelf = self;
    [self.motionManager startDeviceMotionUpdatesToQueue:NSOperationQueue.mainQueue withHandler:^(CMDeviceMotion *motion, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.isSuspended || !motion) return;
        CGFloat dx = (CGFloat)LCATClamp(motion.gravity.x * 12.0, -12.0, 12.0);
        CGFloat dy = (CGFloat)LCATClamp((motion.gravity.y + 0.5) * 10.0, -10.0, 10.0);
        if (fabs(dx - strongSelf.motionParallaxOffset.x) < 0.45 &&
            fabs(dy - strongSelf.motionParallaxOffset.y) < 0.45) {
            return;
        }
        strongSelf.motionParallaxOffset = CGPointMake(dx, dy);
        [strongSelf layoutMediaTransform];
    }];
}

- (void)stopParallaxMotion {
    if (self.motionManager.isDeviceMotionActive) {
        [self.motionManager stopDeviceMotionUpdates];
    }
    self.motionParallaxOffset = CGPointZero;
}

#pragma mark - Performance Guards

- (void)suspendForBackgroundOrGameLaunch:(BOOL)purgeDecodedTextures {
    self.isSuspended = YES;
    self.decodeGeneration++;
    [self stopParallaxMotion];
    if (purgeDecodedTextures) {
        // Memory warning only: actually release decoded media.
        [self teardownVideoPlayer];
        self.imageView.image = nil;
        self.activeMediaPath = nil;
    } else {
        // Opening a guest app must not strip the theme background: keep the
        // decoded image (and paused video) so the launcher neither flashes
        // blank on launch nor comes back without its wallpaper.
        [self.videoPlayer pause];
    }
}

- (void)resumeForForeground {
    // Also reload when the suspended flag was already cleared but the media
    // never came back (e.g. its async decode finished while suspended and
    // was discarded) -- otherwise the background stays missing for good.
    BOOL mediaMissing = ([self resolvedMediaPathForCurrentOrientation].length > 0 &&
                         self.imageView.image == nil && self.videoPlayer == nil);
    if (!self.isSuspended && !mediaMissing) return;
    self.isSuspended = NO;
    [self reloadFromSettings];
}

@end
