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

FOUNDATION_EXPORT LCATGridMetrics LCATComputeGridMetrics(CGSize availableSize,
                                                          BOOL isPad,
                                                          BOOL minimal,
                                                          LCATSettingsStore *settings);

FOUNDATION_EXPORT NSInteger LCATBannerTileColumns(CGSize availableSize, BOOL isPad);
FOUNDATION_EXPORT NSInteger LCATFolderTileColumns(CGSize availableSize, BOOL isPad);

NS_ASSUME_NONNULL_END
