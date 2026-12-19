#import <UIKit/UIKit.h>
#import "LCATThemeModel.h"

NS_ASSUME_NONNULL_BEGIN

/// Unified iOS SpringBoard-grade application icon renderer.
/// Uses dual neutral black ambient/contact shadows (no background alpha leakage),
/// continuous squircle clipping, 1-physical-pixel adaptive border, subtle top sheen,
/// dark highlight press overlay (never reducing icon alpha), and clean JIT/Lock badges.
@interface LCATIconView : UIView

@property (nonatomic, strong, readonly) UIView *iconClipView;
@property (nonatomic, strong, readonly) UIImageView *imageView;

- (void)configureWithImage:(nullable UIImage *)image
                  cacheKey:(nullable NSString *)cacheKey
                    accent:(UIColor *)accent
                  settings:(LCATSettingsStore *)settings
                isDarkWall:(BOOL)isDarkWall
                 needsJIT:(BOOL)needsJIT
                  isLocked:(BOOL)isLocked
               minimalMode:(BOOL)minimalMode;

// layoutConfig 非空时圆角/描边/发光/JIT 标记读该布局配置（横幅/精选等
// effective 布局与选中布局不一致时不串配置）；为空读当前选中布局。
- (void)configureWithImage:(nullable UIImage *)image
                  cacheKey:(nullable NSString *)cacheKey
                    accent:(UIColor *)accent
                  settings:(LCATSettingsStore *)settings
              layoutConfig:(nullable LCATLayoutConfig *)layoutConfig
                isDarkWall:(BOOL)isDarkWall
                 needsJIT:(BOOL)needsJIT
                  isLocked:(BOOL)isLocked
               minimalMode:(BOOL)minimalMode;

- (void)updateRawImage:(nullable UIImage *)image cacheKey:(nullable NSString *)cacheKey trimOuterBands:(BOOL)trim;

- (void)setPressed:(BOOL)pressed animated:(BOOL)animated;
- (void)resetPressStateImmediately;
- (CGFloat)currentCornerRadius;

@end

NS_ASSUME_NONNULL_END
