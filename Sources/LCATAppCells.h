#import <UIKit/UIKit.h>
#import "LCATHostBridge.h"
#import "LCATThemeModel.h"

NS_ASSUME_NONNULL_BEGIN

// Shared base cell handling elastic press highlight, iOS SpringBoard jiggle edit mode,
// native UIContextMenu lifted targeted-preview geometry, and badges.
@interface LCATBaseAppCell : UICollectionViewCell
@property (nonatomic, copy, nullable) NSString *representedKey;
@property (nonatomic) BOOL darkWallContext;
@property (nonatomic) BOOL needsTextShadowContext;
@property (nonatomic) CGFloat targetIconSizeOverride;
// 配置来源布局：启动器按 effective 布局注入（精选两段都读精选配置、
// 横幅/文件夹读 effective 配置）；为空时读单元格自身布局配置。
@property (nonatomic, strong, nullable) NSNumber *configLayoutMode;

- (void)configureWithEntry:(LCATAppEntry *)entry
                gameConfig:(LCATGameCustomConfig *)gameConfig
                      icon:(nullable UIImage *)icon
                     cover:(nullable UIImage *)cover
                  settings:(LCATSettingsStore *)settings
                isSelected:(BOOL)isSelected;
- (void)updateIconImage:(UIImage *)icon;
- (void)updateCoverImage:(nullable UIImage *)cover;

// Native iOS UIContextMenu / Drag preview target (iconClipView for Desktop/Minimal, glass card for Card/Poster/Cover/Banner).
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

// Layout 2: Anime Game Card Mode (4:5 Liquid Glass Card with cover + icon + bio)
@interface LCATAnimeCardCell : LCATBaseAppCell
@end

// Layout 3: Horizontal Game Cover Mode (Console-style 16:10 cover carousel)
@interface LCATHorizontalCoverCell : LCATBaseAppCell
@end

// Layout 4: Large Poster Showcase Mode (Editorial 2:3 vertical game poster)
@interface LCATLargePosterCell : LCATBaseAppCell
@end

// Layout 5: Minimalist Icon Mode (Ultra-clean floating iOS squircle icons without text)
@interface LCATMinimalIconCell : LCATBaseAppCell
@end

// Layout 6: Banner Tile Mode (2.8:1 wide horizontal tile with left icon/info + right cover blend)
@interface LCATBannerTileCell : LCATBaseAppCell
@end

// Layout 7: Collection Folder Cell (2x2 miniature icon grid inside a frosted iOS folder tile)
@interface LCATFolderCell : UICollectionViewCell
@property (nonatomic, copy, nullable) NSString *folderKey;
@property (nonatomic, strong, nullable) NSNumber *configLayoutMode;
- (void)configureWithTitle:(NSString *)title
                   entries:(NSArray<LCATAppEntry *> *)entries
                 iconImages:(NSArray<UIImage *> *)icons
                totalCount:(NSUInteger)totalCount
                  settings:(LCATSettingsStore *)settings
                isDarkWall:(BOOL)isDarkWall
           needsTextShadow:(BOOL)needsTextShadow;
@end

NS_ASSUME_NONNULL_END
