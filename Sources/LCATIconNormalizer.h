#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCATIconNormalizer : NSObject

/// Returns a clean square upright icon image suitable for native iOS squircle masking.
/// Handles orientation normalization, non-square padding using median border color,
/// transparent border trimming (preserving pre-rounded icons), and conservative outer white-frame removal.
+ (UIImage *)normalizedIconForImage:(UIImage *)rawImage
                           cacheKey:(nullable NSString *)cacheKey
                     trimOuterBands:(BOOL)trimOuterBands;

/// Samples the outer border pixels of an image to infer a harmonious fallback pad color.
+ (UIColor *)dominantEdgeColorForImage:(UIImage *)image;

+ (void)clearCache;

@end

NS_ASSUME_NONNULL_END
