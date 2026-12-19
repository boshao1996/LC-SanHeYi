#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCATThemeModel.h"

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    NSInteger columns;
    CGFloat iconSize;
    CGFloat columnWidth;
    CGFloat horizontalMargin;
    CGFloat rowSpacing;
    CGFloat titleSpacing;
    CGFloat titleFontSize;
    CGFloat titleHeight;
    CGFloat itemHeight;
} LCATGridMetrics;

// 密度缩放：标准档恒为 1.0（不改现有视觉默认），紧凑/宽松才缩放。
// 现有网格路径（启动器尺寸/间距、单元格图标）与 LCATComputeGridMetrics 共用。
FOUNDATION_EXPORT CGFloat LCATLayoutDensityIconScale(LCATLayoutDensity density);
FOUNDATION_EXPORT CGFloat LCATLayoutDensitySpacingScale(LCATLayoutDensity density);

FOUNDATION_EXPORT LCATGridMetrics LCATComputeGridMetrics(CGSize availableSize,
                                                          BOOL isPad,
                                                          BOOL minimal,
                                                          LCATSettingsStore *settings);

FOUNDATION_EXPORT NSInteger LCATBannerTileColumns(CGSize availableSize, BOOL isPad);
FOUNDATION_EXPORT NSInteger LCATFolderTileColumns(CGSize availableSize, BOOL isPad);

NS_ASSUME_NONNULL_END
