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

static UIImage *LCATDecodeDownsampledImageSync(NSString *filePath, CGFloat maxPixelDim) {
    if (filePath.length == 0) return nil;
    NSURL *url = [NSURL fileURLWithPath:filePath];
    NSDictionary *srcOpts = @{(__bridge NSString *)kCGImageSourceShouldCache: @NO};
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, (__bridge CFDictionaryRef)srcOpts);
    if (!src) return nil;

    NSUInteger count = CGImageSourceGetCount(src);
    NSString *ext = filePath.pathExtension.lowercaseString;
    BOOL isAnimatedGIF = ([ext isEqualToString:@"gif"] && count > 1);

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
        UIImage *img = LCATDecodeDownsampledImageSync(key, maxPixelDimension);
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
        UIImage *img = LCATDecodeDownsampledImageSync(pathCopy, maxPixelDimension);
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(img);
        });
    });
}

#pragma mark - Procedural Crisp Particle Sprite Factory

static UIImage *LCATCreateParticleSprite(LCATParticleType type, UIColor *primary, UIColor *accent) {
    CGSize sz = CGSizeMake(36, 36);
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:sz];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef c = ctx.CGContext;
        CGFloat cx = 18, cy = 18;
        switch (type) {
            case LCATParticleTypeRanaMatcha: {
                // Delicate 4-point star + tiny mint paw dot
                UIBezierPath *star = [UIBezierPath bezierPath];
                for (int i = 0; i < 8; i++) {
                    CGFloat a = (CGFloat)(i * M_PI / 4.0);
                    CGFloat rad = (i % 2 == 0) ? 13.0 : 3.2;
                    CGPoint pt = CGPointMake(cx + cos(a) * rad, cy + sin(a) * rad);
                    if (i == 0) [star moveToPoint:pt]; else [star addLineToPoint:pt];
                }
                [star closePath];
                [[UIColor.whiteColor colorWithAlphaComponent:0.95] setFill];
                [star fill];
                break;
            }
            case LCATParticleTypeSakura: {
                // Notched sakura petal
                UIBezierPath *p = [UIBezierPath bezierPath];
                [p moveToPoint:CGPointMake(cx, 31)];
                [p addCurveToPoint:CGPointMake(7, 13) controlPoint1:CGPointMake(7, 25) controlPoint2:CGPointMake(5, 18)];
                [p addQuadCurveToPoint:CGPointMake(cx - 2, 7) controlPoint:CGPointMake(11, 5)];
                [p addLineToPoint:CGPointMake(cx, 11)];
                [p addLineToPoint:CGPointMake(cx + 2, 7)];
                [p addQuadCurveToPoint:CGPointMake(29, 13) controlPoint:CGPointMake(25, 5)];
                [p addCurveToPoint:CGPointMake(cx, 31) controlPoint1:CGPointMake(31, 18) controlPoint2:CGPointMake(29, 25)];
                [p closePath];
                [[UIColor colorWithRed:1.0 green:0.84 blue:0.90 alpha:0.95] setFill];
                [p fill];
                break;
            }
            case LCATParticleTypeSpiderLily: {
                UIBezierPath *p = [UIBezierPath bezierPath];
                [p moveToPoint:CGPointMake(cx, 32)];
                [p addCurveToPoint:CGPointMake(cx, 4) controlPoint1:CGPointMake(10, 22) controlPoint2:CGPointMake(12, 10)];
                [p addCurveToPoint:CGPointMake(cx, 32) controlPoint1:CGPointMake(24, 10) controlPoint2:CGPointMake(26, 22)];
                [p closePath];
                [[UIColor colorWithRed:0.95 green:0.22 blue:0.35 alpha:0.92] setFill];
                [p fill];
                break;
            }
            case LCATParticleTypeSnowflake: {
                [[UIColor.whiteColor colorWithAlphaComponent:0.92] setStroke];
                CGContextSetLineWidth(c, 2.0);
                CGContextSetLineCap(c, kCGLineCapRound);
                for (int i = 0; i < 6; i++) {
                    CGContextSaveGState(c);
                    CGContextTranslateCTM(c, cx, cy);
                    CGContextRotateCTM(c, (CGFloat)(i * M_PI / 3.0));
                    CGContextMoveToPoint(c, 0, 0);
                    CGContextAddLineToPoint(c, 0, -13);
                    CGContextMoveToPoint(c, 0, -8);
                    CGContextAddLineToPoint(c, -3.5, -10.5);
                    CGContextMoveToPoint(c, 0, -8);
                    CGContextAddLineToPoint(c, 3.5, -10.5);
                    CGContextStrokePath(c);
                    CGContextRestoreGState(c);
                }
                break;
            }
            case LCATParticleTypeButterfly: {
                UIBezierPath *b = [UIBezierPath bezierPath];
                [b appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(5, 7, 12, 11)]];
                [b appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(19, 7, 12, 11)]];
                [b appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(8, 17, 9, 10)]];
                [b appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(19, 17, 9, 10)]];
                [[UIColor colorWithRed:0.86 green:0.78 blue:1.0 alpha:0.92] setFill];
                [b fill];
                break;
            }
            case LCATParticleTypeStarlight:
            case LCATParticleTypeMoonMist:
            case LCATParticleTypeEmeraldFirefly:
            case LCATParticleTypeDawnMotes:
            default: {
                // Soft glowing orb
                CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
                NSArray *colors = @[
                    (id)[UIColor.whiteColor colorWithAlphaComponent:0.95].CGColor,
                    (id)[UIColor.whiteColor colorWithAlphaComponent:0.45].CGColor,
                    (id)[UIColor.whiteColor colorWithAlphaComponent:0.0].CGColor
                ];
                CGFloat locs[3] = {0.0, 0.38, 1.0};
                CGGradientRef grad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, locs);
                CGContextDrawRadialGradient(c, grad, CGPointMake(cx, cy), 0, CGPointMake(cx, cy), 16, 0);
                CGGradientRelease(grad);
                CGColorSpaceRelease(cs);
                break;
            }
        }
    }];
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
@property (nonatomic, strong) CAEmitterLayer *particleEmitter;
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

        _particleEmitter = [CAEmitterLayer layer];
        _particleEmitter.hidden = YES;
        [self.layer addSublayer:_particleEmitter];

        _decorOverlay = [LCATDecorOverlayView new];
        _decorOverlay.hidden = YES;
        [self addSubview:_decorOverlay];
    }
    return self;
}

- (void)dealloc {
    [self teardownVideoPlayer];
    [self stopParallaxMotion];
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

    self.particleEmitter.frame = b;
    self.particleEmitter.emitterPosition = CGPointMake(b.size.width * 0.5, -12.0);
    self.particleEmitter.emitterSize = CGSizeMake(b.size.width * 1.15, 2.0);
    self.particleEmitter.emitterShape = kCAEmitterLayerLine;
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

    CGFloat scale = (CGFloat)LCATClamp(store.backgroundScale, 1.0, 2.5);
    CGFloat tx = store.backgroundOffsetX * b.size.width * 0.5 + self.motionParallaxOffset.x;
    CGFloat ty = store.backgroundOffsetY * b.size.height * 0.5 + self.motionParallaxOffset.y + self.scrollParallaxY;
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

    // Ambient halos only when decorative mode is active; keep canvas clean and minimalist otherwise
    BOOL showDecor = store.ranaDecorationsEnabled && !store.ultraMinimalMode;
    self.ambientHaloLeft.hidden = !showDecor;
    self.ambientHaloRight.hidden = !showDecor;
    if (showDecor) {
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
        [self rebuildParticles];
        [self updateParallaxMotion];
    }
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
        if (animated && [store effectiveAnimationsEnabled] && store.animBgCrossfadeEnabled) {
            [UIView transitionWithView:self.imageView duration:[store effectiveDuration:0.32] options:UIViewAnimationOptionTransitionCrossDissolve animations:^{
                self.imageView.image = nil;
            } completion:nil];
        } else {
            self.imageView.image = nil;
        }
        return;
    }

    if ([self.activeMediaPath isEqualToString:path] && (self.imageView.image != nil || self.videoPlayer != nil)) {
        return;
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
    if (prewarmed) {
        self.imageView.image = prewarmed;
        return;
    }
    CGFloat screenMaxPx = MAX(UIScreen.mainScreen.bounds.size.width, UIScreen.mainScreen.bounds.size.height) * UIScreen.mainScreen.scale;
    CGFloat capPx = MIN(2200.0, MAX(1200.0, screenMaxPx));
    __weak typeof(self) weakSelf = self;
    LCATLoadDownsampledImageAsync(path, capPx, ^(UIImage * _Nullable img) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.decodeGeneration != gen || strongSelf.isSuspended) return;
        if (animated && [store effectiveAnimationsEnabled] && store.animBgCrossfadeEnabled) {
            [UIView transitionWithView:strongSelf.imageView
                              duration:[store effectiveDuration:0.35]
                               options:UIViewAnimationOptionTransitionCrossDissolve
                            animations:^{ strongSelf.imageView.image = img; }
                            completion:nil];
        } else {
            strongSelf.imageView.image = img;
        }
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
    [player play];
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

#pragma mark - Particles

- (void)rebuildParticles {
    LCATSettingsStore *store = [LCATSettingsStore shared];
    if (self.isSuspended || ![store effectiveParticlesEnabled]) {
        self.particleEmitter.birthRate = 0.0;
        self.particleEmitter.emitterCells = nil;
        self.particleEmitter.hidden = YES;
        return;
    }
    self.particleEmitter.hidden = NO;

    LCATThemePreset *preset = [store activePreset];
    LCATParticleType type = store.particleType;
    CGFloat speedMul = (CGFloat)LCATClamp(store.particleSpeed, 0.3, 2.0);
    CGFloat birth = (CGFloat)LCATClamp(store.particleDensity / 10.0, 0.4, 8.0);

    UIImage *sprite = LCATCreateParticleSprite(type, preset.primaryColor, preset.accentColor);
    CAEmitterCell *cell = [CAEmitterCell emitterCell];
    cell.contents = (__bridge id)sprite.CGImage;
    cell.birthRate = birth;
    cell.lifetime = (type == LCATParticleTypeStarlight || type == LCATParticleTypeEmeraldFirefly) ? 6.5 : 10.0;
    cell.lifetimeRange = 2.5;
    cell.velocity = 26.0 * speedMul;
    cell.velocityRange = 18.0 * speedMul;
    cell.yAcceleration = (type == LCATParticleTypeEmeraldFirefly || type == LCATParticleTypeDawnMotes) ? -4.0 : 8.0 * speedMul;
    cell.xAcceleration = (type == LCATParticleTypeSakura || type == LCATParticleTypeButterfly) ? 6.0 : 0.0;
    cell.emissionLongitude = (CGFloat)M_PI;
    cell.emissionRange = (CGFloat)(M_PI * 0.45);
    cell.scale = 0.28;
    cell.scaleRange = 0.16;
    cell.alphaSpeed = -0.09;
    cell.spin = (type == LCATParticleTypeSakura || type == LCATParticleTypeSpiderLily || type == LCATParticleTypeSnowflake) ? 0.9 : 0.2;
    cell.spinRange = 0.7;

    if (type == LCATParticleTypeRanaMatcha) {
        // Dual heterochromia amber & sapphire sparkles plus matcha glow
        CAEmitterCell *amber = [cell copy];
        amber.color = [UIColor colorWithRed:0.93 green:0.75 blue:0.28 alpha:0.85].CGColor;
        amber.birthRate = birth * 0.45;
        CAEmitterCell *blue = [cell copy];
        blue.color = [UIColor colorWithRed:0.38 green:0.58 blue:0.96 alpha:0.85].CGColor;
        blue.birthRate = birth * 0.45;
        CAEmitterCell *mint = [cell copy];
        mint.color = [UIColor colorWithRed:0.47 green:0.87 blue:0.55 alpha:0.85].CGColor;
        mint.birthRate = birth * 0.55;
        self.particleEmitter.emitterCells = @[mint, amber, blue];
    } else {
        if (type == LCATParticleTypeEmeraldFirefly) {
            cell.color = [UIColor colorWithRed:0.45 green:0.96 blue:0.72 alpha:0.85].CGColor;
        } else if (type == LCATParticleTypeDawnMotes) {
            cell.color = [UIColor colorWithRed:1.0 green:0.84 blue:0.46 alpha:0.82].CGColor;
        } else if (type == LCATParticleTypeStarlight) {
            cell.color = [UIColor colorWithRed:0.72 green:0.88 blue:1.0 alpha:0.85].CGColor;
        } else if (type == LCATParticleTypeMoonMist) {
            cell.color = [UIColor colorWithRed:0.86 green:0.80 blue:1.0 alpha:0.78].CGColor;
        }
        self.particleEmitter.emitterCells = @[cell];
    }
    self.particleEmitter.birthRate = 1.0;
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
    self.particleEmitter.birthRate = 0.0;
    self.particleEmitter.emitterCells = nil;
    self.particleEmitter.hidden = YES;
    [self stopParallaxMotion];
    [self teardownVideoPlayer];
    if (purgeDecodedTextures) {
        self.imageView.image = nil;
        self.activeMediaPath = nil;
    }
}

- (void)resumeForForeground {
    if (!self.isSuspended) return;
    self.isSuspended = NO;
    [self reloadFromSettings];
}

@end
