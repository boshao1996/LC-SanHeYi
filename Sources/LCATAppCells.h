#import <UIKit/UIKit.h>
#import "LCATHostBridge.h"
#import "LCATThemeModel.h"

NS_ASSUME_NONNULL_BEGIN

// Shared base cell handling elastic press bounce, iOS SpringBoard jiggle edit mode,
// native UIContextMenu lifted targeted-preview geometry, and badges.
@interface LCATBaseAppCell : UICollectionViewCell
@property (nonatomic, copy, nullable) NSString *representedKey;
- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected;
- (void)updateIconImage:(UIImage *)icon;
- (void)updateCoverImage:(nullable UIImage *)cover;

// Native iOS UIContextMenu / Drag preview target (icon squircle for Desktop/Minimal, glass card for Card/Poster/Cover).
- (UIView *)contextMenuPreviewTargetView;
- (CGFloat)contextMenuPreviewCornerRadius;

// Authentic iOS SpringBoard Jiggle Edit Mode (asynchronous wobble + frosted top-left minus badge).
- (void)setJiggleEditing:(BOOL)editing
                   phase:(CFTimeInterval)phase
         showDeleteBadge:(BOOL)showDelete
          onDeleteTapped:(nullable void (^)(void))onDelete;
@end

// Layout 1: iOS Desktop Grid Mode (Authentic SpringBoard squircle grid)
@interface LCATDesktopGridCell : LCATBaseAppCell
@end

// Layout 2: Anime Game Card Mode (HSR / Genshin Liquid Glass Card with cover + icon + bio + badges)
@interface LCATAnimeCardCell : LCATBaseAppCell
@end

// Layout 3: Horizontal Game Cover Mode (Console-style 16:9 cover carousel)
@interface LCATHorizontalCoverCell : LCATBaseAppCell
@end

// Layout 4: Large Poster Showcase Mode (Editorial 2:3 vertical game poster)
@interface LCATLargePosterCell : LCATBaseAppCell
@end

// Layout 5: Minimalist Icon Mode (Ultra-clean floating icons)
@interface LCATMinimalIconCell : LCATBaseAppCell
@end

NS_ASSUME_NONNULL_END
