#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCATCropAspectPreset) {
    LCATCropAspectPresetPortraitScreen = 0,
    LCATCropAspectPresetLandscapeScreen = 1,
    LCATCropAspectPresetOriginal = 2,
    LCATCropAspectPresetRatio16x9 = 3,
    LCATCropAspectPresetRatio16x10 = 4,
    LCATCropAspectPresetRatio4x3 = 5,
    LCATCropAspectPresetRatio3x4 = 6,
    LCATCropAspectPresetRatio1x1 = 7
};

@interface LCATImageCropViewController : UIViewController

@property (nonatomic, copy) void (^onCropComplete)(UIImage *croppedImage);
@property (nonatomic, copy, nullable) void (^onCropCancel)(void);

- (instancetype)initWithImage:(UIImage *)image
                        title:(NSString *)title
                 defaultRatio:(LCATCropAspectPreset)defaultRatio
              maxOutputPixels:(CGFloat)maxOutputPixels;

@end

NS_ASSUME_NONNULL_END
