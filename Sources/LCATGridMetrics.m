#import "LCATGridMetrics.h"


NSInteger LCATBannerTileColumns(CGSize availableSize, BOOL isPad) {
    CGFloat w = availableSize.width;
    if (isPad && w >= 920.0) return 3;
    if (w >= 540.0) return 2;
    return 1;
}

NSInteger LCATFolderTileColumns(CGSize availableSize, BOOL isPad) {
    CGFloat w = availableSize.width;
    if (isPad && w >= 960.0) return 5;
    if (w >= 640.0) return 4;
    if (w >= 500.0) return 3;
    return 2;
}
