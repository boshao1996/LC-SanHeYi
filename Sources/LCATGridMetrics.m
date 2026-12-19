#import "LCATGridMetrics.h"

CGFloat LCATLayoutDensityIconScale(LCATLayoutDensity density) {
    switch (density) {
        case LCATLayoutDensityCompact: return 0.90;
        case LCATLayoutDensitySpacious: return 1.06;
        case LCATLayoutDensityStandard:
        default: return 1.0;
    }
}

CGFloat LCATLayoutDensitySpacingScale(LCATLayoutDensity density) {
    switch (density) {
        case LCATLayoutDensityCompact: return 0.75;
        case LCATLayoutDensitySpacious: return 1.25;
        case LCATLayoutDensityStandard:
        default: return 1.0;
    }
}

LCATGridMetrics LCATComputeGridMetrics(CGSize availableSize,
                                         BOOL isPad,
                                         BOOL minimal,
                                         LCATSettingsStore *settings) {
    CGFloat width = MAX(120.0, availableSize.width);
    CGFloat height = MAX(120.0, availableSize.height);
    BOOL landscape = width > height + 40.0;
    BOOL widePad = isPad && width >= 600.0;

    // Density multipliers
    CGFloat iconScale = LCATLayoutDensityIconScale(settings.layoutDensity);
    CGFloat pitchScale = 1.0, rowScale = LCATLayoutDensitySpacingScale(settings.layoutDensity), marginScale = 1.0;
    if (settings.layoutDensity == LCATLayoutDensityCompact) {
        pitchScale = 0.84; marginScale = 0.80;
    } else if (settings.layoutDensity == LCATLayoutDensitySpacious) {
        pitchScale = 1.14; marginScale = 1.18;
    }

    CGFloat iconSize, margin, minPitch, rowSpacing, titleSpacing, titleFontSize, titleHeight;
    NSInteger maxColumns;

    if (widePad) {
        iconSize = landscape ? 76.0 : 72.0;
        margin = landscape ? 28.0 : 24.0;
        minPitch = landscape ? 116.0 : 112.0;
        maxColumns = landscape ? 10 : 8;
        rowSpacing = landscape ? 32.0 : 30.0;
        titleSpacing = 6.0;
        titleFontSize = 13.0;
        titleHeight = 18.0;
    } else if (landscape && !isPad) {
        iconSize = 54.0;
        margin = 18.0;
        minPitch = 86.0;
        maxColumns = 8;
        rowSpacing = 16.0;
        titleSpacing = 4.0;
        titleFontSize = 11.5;
        titleHeight = 15.0;
    } else {
        iconSize = width < 360.0 ? 54.0 : (width >= 420.0 ? 64.0 : 60.0);
        margin = width < 360.0 ? 12.0 : 16.0;
        minPitch = width < 360.0 ? 72.0 : 80.0;
        maxColumns = isPad ? 6 : 4;
        rowSpacing = 24.0;
        titleSpacing = 5.0;
        titleFontSize = 12.0;
        titleHeight = 16.0;
    }

    if (minimal) {
        iconSize *= 0.86;
        minPitch *= 0.82;
        maxColumns += widePad ? 2 : 1;
        rowSpacing *= 0.75;
    }

    iconSize *= iconScale;
    minPitch *= pitchScale;
    margin *= marginScale;
    rowSpacing *= rowScale;

    // Optional explicit user overrides (> 0 means manual slider instead of Auto)
    if (settings.iconSize > 1.0) {
        iconSize = settings.iconSize * (minimal ? 0.88 : 1.0);
    }
    if (settings.itemSpacing > 1.0) {
        minPitch = iconSize + settings.itemSpacing * 1.4;
        rowSpacing = settings.itemSpacing + 6.0;
    }

    CGFloat usableWidth = MAX(40.0, width - 2.0 * margin);
    NSInteger columns;
    if (settings.columnsPerRow >= 1) { // 1 列是明确选择，不是自动

        NSInteger baseCols = settings.columnsPerRow;
        if (landscape && widePad && baseCols >= 2 && baseCols < 6) {
            baseCols = MIN(10, baseCols + 3);
        } else if (landscape && !isPad && baseCols >= 2 && baseCols < 6) {
            baseCols = MIN(8, baseCols + 2);
        }
        columns = MAX(1, MIN(12, baseCols));
    } else {
        columns = MAX(1, MIN(maxColumns, (NSInteger)floor(usableWidth / MAX(48.0, minPitch))));
    }

    CGFloat columnWidth = floor(usableWidth / (CGFloat)columns);
    iconSize = MIN(iconSize, MAX(36.0, columnWidth - 10.0));

    BOOL showNames = (!minimal && settings.showAppNames);
    if (!showNames) {
        titleSpacing = 0.0;
        titleHeight = 0.0;
    }

    CGFloat itemHeight = ceil(iconSize + titleSpacing + titleHeight + 6.0);

    return (LCATGridMetrics) {
        .columns = columns,
        .iconSize = floor(iconSize),
        .columnWidth = columnWidth,
        .horizontalMargin = floor(margin),
        .rowSpacing = floor(rowSpacing),
        .titleSpacing = titleSpacing,
        .titleFontSize = settings.fontSize > 1.0 && fabs(settings.fontSize - 13.0) > 0.5
            ? MIN(15.0, MAX(10.0, settings.fontSize - 1.0))
            : titleFontSize,
        .titleHeight = titleHeight,
        .itemHeight = itemHeight
    };
}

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
