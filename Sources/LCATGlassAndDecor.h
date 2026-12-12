#import <UIKit/UIKit.h>
#import "LCATThemeModel.h"

NS_ASSUME_NONNULL_BEGIN

// Checks runtime support for iOS 26/27 Liquid Glass (UIGlassEffect / _UISolariumEnabled).
FOUNDATION_EXPORT BOOL LCATIsNativeLiquidGlassAvailable(void);

// Unified haptic feedback honoring LCATSettingsStore.shared.hapticStrength.
FOUNDATION_EXPORT void LCATHapticImpact(UIImpactFeedbackStyle style, CGFloat baseIntensity);
FOUNDATION_EXPORT void LCATHapticSelection(void);

// Soft luminous tap glow pulse for buttons (respects animationsEnabled & animButtonGlowEnabled).
FOUNDATION_EXPORT void LCATAnimateButtonGlow(UIView *view, UIColor *glowColor);

// Liquid Glass surface view: uses real iOS 26/27 UIGlassEffect via dynamic reflection when enabled & available,
// with a multi-layer specular translucent glass fallback on iOS 15-18.
@interface LCATGlassView : UIView
@property (nonatomic, readonly) UIView *contentView;
@property (nonatomic) CGFloat cornerRadius;
@property (nonatomic) BOOL interactiveGlass;
@property (nonatomic) BOOL borderless; // 去描边：无边框线、无高光 rim、底色更弱
@property (nonatomic) BOOL enhancedRim; // Liquid Glass 边缘折射高光（渐变 rim，仅胶囊/桌面卡片开启，控性能）
@property (nonatomic) CGFloat specularBoost; // 动态高光强度倍率，默认 1
- (void)setGlassPressed:(BOOL)pressed animated:(BOOL)animated; // 按压时高光增强，松开回落

- (instancetype)initWithCornerRadius:(CGFloat)cornerRadius;
- (void)applyThemeWithTint:(nullable UIColor *)tintColor
               borderColor:(nullable UIColor *)borderColor
                   opacity:(CGFloat)opacity
                   isDark:(BOOL)isDark
              glassEnabled:(BOOL)glassEnabled
         preferNativeGlass:(BOOL)preferNativeGlass
            glassIntensity:(CGFloat)intensity;
@end

// Subtle anime UI corner ornament / filigree overlay (Genshin/HSR/Blue Archive aesthetic + Kaname Rāna elements).
@interface LCATDecorOverlayView : UIView
- (void)applyPreset:(LCATThemePreset *)preset
        accentColor:(UIColor *)accentColor
      ranaDecorMode:(BOOL)ranaDecorMode;
@end

// Custom font loader & manager (supports system / rounded / serif / imported TTF & OTF via CoreText).
@interface LCATFontManager : NSObject
+ (instancetype)shared;
- (BOOL)registerCustomFontAtRelativePath:(nullable NSString *)relativePath;
- (UIFont *)fontOfSize:(CGFloat)size weight:(UIFontWeight)weight;
- (nullable NSString *)activeCustomFontPostScriptName;
@end

// Readable contrast helper: guarantees crisp text over glass or game posters.
FOUNDATION_EXPORT UIColor *LCATReadableTextColorOverColor(UIColor *backgroundColor, UIColor *preferredColor);

// Fast vibrant dominant-color extractor for smart game card / backdrop glow (16x16 CG sample + cache).
FOUNDATION_EXPORT UIColor * _Nullable LCATExtractDominantColorForImage(UIImage * _Nullable image, NSString * _Nullable cacheKey);
FOUNDATION_EXPORT void LCATPurgeDominantColorCache(void);

// Styles UIButton with current LCATButtonStyle + Liquid Glass / Anime Rim / Soft Pastel / Minimal look.
FOUNDATION_EXPORT void LCATStyleButton(UIButton *button,
                                       LCATButtonStyle style,
                                       UIColor *primary,
                                       UIColor *textColor,
                                       BOOL isDark);

NS_ASSUME_NONNULL_END
