#import "LCATIconNormalizer.h"
#import <CoreGraphics/CoreGraphics.h>

@implementation LCATIconNormalizer

+ (NSCache<NSString *, UIImage *> *)sharedCache {
    static NSCache<NSString *, UIImage *> *cache = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 140;
    });
    return cache;
}

+ (void)clearCache {
    [[self sharedCache] removeAllObjects];
}

+ (UIImage *)uprightImage:(UIImage *)image {
    if (!image) return nil;
    if (image.imageOrientation == UIImageOrientationUp && image.CGImage != NULL) {
        return image;
    }
    CGSize sz = image.size;
    if (sz.width < 1.0 || sz.height < 1.0) return image;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.scale = image.scale > 0 ? image.scale : 1.0;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    return [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
        [image drawInRect:CGRectMake(0, 0, sz.width, sz.height)];
    }];
}

+ (UIColor *)dominantEdgeColorForImage:(UIImage *)image {
    if (!image.CGImage) return [UIColor colorWithWhite:0.96 alpha:1.0];
    const NSUInteger dim = 24;
    uint8_t buf[dim * dim * 4];
    memset(buf, 0, sizeof(buf));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, dim, dim, 8, dim * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return [UIColor colorWithWhite:0.96 alpha:1.0];
    CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
    CGContextDrawImage(ctx, CGRectMake(0, 0, dim, dim), image.CGImage);
    CGContextRelease(ctx);

    double rSum = 0, gSum = 0, bSum = 0;
    NSUInteger count = 0;
    for (NSUInteger y = 0; y < dim; y++) {
        for (NSUInteger x = 0; x < dim; x++) {
            if (y > 1 && y < dim - 2 && x > 1 && x < dim - 2) continue;
            NSUInteger idx = (y * dim + x) * 4;
            uint8_t a = buf[idx + 3];
            if (a < 220) continue;
            rSum += buf[idx];
            gSum += buf[idx + 1];
            bSum += buf[idx + 2];
            count++;
        }
    }
    if (count == 0) return [UIColor colorWithWhite:0.96 alpha:1.0];
    return [UIColor colorWithRed:(rSum / count) / 255.0
                           green:(gSum / count) / 255.0
                            blue:(bSum / count) / 255.0
                           alpha:1.0];
}

+ (CGRect)detectTrimNormalizedRectForCGImage:(CGImageRef)cgImage {
    if (!cgImage) return CGRectMake(0, 0, 1, 1);
    const NSInteger dim = 128;
    uint8_t *buf = (uint8_t *)calloc((size_t)(dim * dim * 4), 1);
    if (!buf) return CGRectMake(0, 0, 1, 1);

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, dim, dim, 8, dim * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) {
        free(buf);
        return CGRectMake(0, 0, 1, 1);
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, dim, dim), cgImage);
    CGContextRelease(ctx);

    // 1. Check transparent padding across FULL border strips (ignore pre-rounded corners!)
    const uint8_t alphaThresh = 16;
    NSInteger topEmpty = 0, bottomEmpty = 0, leftEmpty = 0, rightEmpty = 0;

    for (NSInteger y = 0; y < dim / 4; y++) {
        BOOL rowOpaque = NO;
        for (NSInteger x = dim / 6; x < dim - dim / 6; x++) {
            if (buf[(y * dim + x) * 4 + 3] > alphaThresh) { rowOpaque = YES; break; }
        }
        if (rowOpaque) break;
        topEmpty++;
    }
    for (NSInteger y = dim - 1; y >= dim - dim / 4; y--) {
        BOOL rowOpaque = NO;
        for (NSInteger x = dim / 6; x < dim - dim / 6; x++) {
            if (buf[(y * dim + x) * 4 + 3] > alphaThresh) { rowOpaque = YES; break; }
        }
        if (rowOpaque) break;
        bottomEmpty++;
    }
    for (NSInteger x = 0; x < dim / 4; x++) {
        BOOL colOpaque = NO;
        for (NSInteger y = dim / 6; y < dim - dim / 6; y++) {
            if (buf[(y * dim + x) * 4 + 3] > alphaThresh) { colOpaque = YES; break; }
        }
        if (colOpaque) break;
        leftEmpty++;
    }
    for (NSInteger x = dim - 1; x >= dim - dim / 4; x--) {
        BOOL colOpaque = NO;
        for (NSInteger y = dim / 6; y < dim - dim / 6; y++) {
            if (buf[(y * dim + x) * 4 + 3] > alphaThresh) { colOpaque = YES; break; }
        }
        if (colOpaque) break;
        rightEmpty++;
    }

    NSInteger minTransBand = MIN(MIN(topEmpty, bottomEmpty), MIN(leftEmpty, rightEmpty));
    NSInteger maxTransBand = MAX(MAX(topEmpty, bottomEmpty), MAX(leftEmpty, rightEmpty));
    if (minTransBand >= 3 && maxTransBand <= 16) {
        // Leave ~1.5% safety margin (~2px) and cap auto zoom at 1.12x
        NSInteger inset = MAX(1, minTransBand - 2);
        CGFloat norm = (CGFloat)inset / (CGFloat)dim;
        CGFloat span = MAX(1.0 / 1.12, 1.0 - 2.0 * norm);
        CGFloat origin = (1.0 - span) * 0.5;
        free(buf);
        return CGRectMake(origin, origin, span, span);
    }

    // 2. Conservative white-frame detection (requires uniform 4-side white band + interior contrast step)
    NSInteger whiteRingThickness = 0;
    for (NSInteger ring = 0; ring < 8; ring++) {
        NSInteger whiteCount = 0;
        NSInteger totalCount = 0;
        for (NSInteger x = ring; x < dim - ring; x++) {
            NSInteger ys[2] = { ring, dim - 1 - ring };
            for (int k = 0; k < 2; k++) {
                NSInteger idx = (ys[k] * dim + x) * 4;
                uint8_t r = buf[idx], g = buf[idx + 1], b = buf[idx + 2], a = buf[idx + 3];
                uint8_t maxC = MAX(r, MAX(g, b)), minC = MIN(r, MIN(g, b));
                totalCount++;
                if (a > 240 && r > 242 && g > 242 && b > 242 && (maxC - minC) < 12) {
                    whiteCount++;
                }
            }
        }
        for (NSInteger y = ring + 1; y < dim - 1 - ring; y++) {
            NSInteger xs[2] = { ring, dim - 1 - ring };
            for (int k = 0; k < 2; k++) {
                NSInteger idx = (y * dim + xs[k]) * 4;
                uint8_t r = buf[idx], g = buf[idx + 1], b = buf[idx + 2], a = buf[idx + 3];
                uint8_t maxC = MAX(r, MAX(g, b)), minC = MIN(r, MIN(g, b));
                totalCount++;
                if (a > 240 && r > 242 && g > 242 && b > 242 && (maxC - minC) < 12) {
                    whiteCount++;
                }
            }
        }
        if (totalCount > 0 && ((double)whiteCount / (double)totalCount) >= 0.96) {
            whiteRingThickness++;
        } else {
            break;
        }
    }

    if (whiteRingThickness >= 2 && whiteRingThickness <= 7) {
        // Verify interior edge just inside the white ring is NOT uniformly white (avoid shrinking white-bg icons)
        NSInteger innerRing = whiteRingThickness + 2;
        NSInteger nonWhiteInner = 0, innerTotal = 0;
        for (NSInteger x = innerRing; x < dim - innerRing; x += 2) {
            NSInteger idx = (innerRing * dim + x) * 4;
            uint8_t r = buf[idx], g = buf[idx + 1], b = buf[idx + 2];
            innerTotal++;
            if (r < 226 || g < 226 || b < 226) nonWhiteInner++;
        }
        if (innerTotal > 0 && ((double)nonWhiteInner / (double)innerTotal) >= 0.45) {
            CGFloat norm = (CGFloat)whiteRingThickness / (CGFloat)dim;
            CGFloat span = MAX(1.0 / 1.10, 1.0 - 2.0 * norm);
            CGFloat origin = (1.0 - span) * 0.5;
            free(buf);
            return CGRectMake(origin, origin, span, span);
        }
    }

    free(buf);
    return CGRectMake(0, 0, 1, 1);
}

+ (UIImage *)normalizedIconForImage:(UIImage *)rawImage
                           cacheKey:(nullable NSString *)cacheKey
                     trimOuterBands:(BOOL)trimOuterBands {
    if (!rawImage) return nil;
    NSString *fullKey = cacheKey.length
        ? [NSString stringWithFormat:@"%@|trim=%d", cacheKey, trimOuterBands ? 1 : 0]
        : nil;
    if (fullKey) {
        UIImage *cached = [[self sharedCache] objectForKey:fullKey];
        if (cached) return cached;
    }

    UIImage *upright = [self uprightImage:rawImage];
    CGSize sz = upright.size;
    CGFloat w = sz.width, h = sz.height;
    if (w < 1.0 || h < 1.0) return upright;

    CGFloat ratio = w / h;
    BOOL nearSquare = (ratio >= 0.90 && ratio <= 1.10);
    UIImage *result = upright;

    if (!nearSquare) {
        CGFloat side = MAX(w, h);
        UIColor *padColor = [self dominantEdgeColorForImage:upright];
        UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
        fmt.scale = upright.scale > 0 ? upright.scale : 1.0;
        fmt.opaque = YES;
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side) format:fmt];
        result = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [padColor setFill];
            [ctx fillRect:CGRectMake(0, 0, side, side)];
            [upright drawInRect:CGRectMake((side - w) * 0.5, (side - h) * 0.5, w, h)];
        }];
    } else if (trimOuterBands && upright.CGImage) {
        CGRect normRect = [self detectTrimNormalizedRectForCGImage:upright.CGImage];
        if (normRect.size.width < 0.995) {
            CGFloat pxW = CGImageGetWidth(upright.CGImage);
            CGFloat pxH = CGImageGetHeight(upright.CGImage);
            CGRect cropPx = CGRectMake(floor(normRect.origin.x * pxW),
                                       floor(normRect.origin.y * pxH),
                                       floor(normRect.size.width * pxW),
                                       floor(normRect.size.height * pxH));
            CGImageRef sub = CGImageCreateWithImageInRect(upright.CGImage, cropPx);
            if (sub) {
                result = [UIImage imageWithCGImage:sub scale:upright.scale orientation:UIImageOrientationUp];
                CGImageRelease(sub);
            }
        }
    }

    if (fullKey && result) {
        [[self sharedCache] setObject:result forKey:fullKey];
    }
    return result;
}

@end
