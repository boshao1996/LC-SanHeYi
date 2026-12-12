#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifndef LCSTRENGTHEN_VERSION
#define LCSTRENGTHEN_VERSION "2"
#endif
#define LCAT_VERSION @LCSTRENGTHEN_VERSION
#ifndef LCAT_BUILD_COMMIT
#define LCAT_BUILD_COMMIT @"dev"
#endif

FOUNDATION_EXPORT NSString *const LCATGitHubRepo;
FOUNDATION_EXPORT NSString *const LCATSettingsDidChangeNotification;
FOUNDATION_EXPORT NSString *const LCATGameConfigsDidChangeNotification;
FOUNDATION_EXPORT NSString *const LCATPrepareForGameLaunchNotification;

static inline double LCATClamp(double val, double lo, double hi) {
    if (isnan(val) || isinf(val)) return lo;
    return val < lo ? lo : (val > hi ? hi : val);
}

FOUNDATION_EXPORT NSString *LCATSupportDirectory(void);
FOUNDATION_EXPORT NSString *LCATSubdirectory(NSString *relativePath);
FOUNDATION_EXPORT NSString *LCATLogFilePath(void);
FOUNDATION_EXPORT void LCATLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
FOUNDATION_EXPORT NSString *LCATLoadedDylibName(void);

// Strict path validation (blocks traversal, absolute paths, control chars)
FOUNDATION_EXPORT BOOL LCATIsSafeRelativePath(NSString *path);
FOUNDATION_EXPORT BOOL LCATIsAllowedThemePackExtension(NSString *ext);
FOUNDATION_EXPORT NSString *LCATSanitizeFolderKey(NSString *rawKey);

// Semantic version compare: returns NSOrderedAscending / Same / Descending
FOUNDATION_EXPORT NSComparisonResult LCATCompareVersions(NSString *a, NSString *b);

// Hex color parsing & relative luminance math (Foundation-only for unit testing)
FOUNDATION_EXPORT BOOL LCATParseHexRGB(NSString *hex, double *rOut, double *gOut, double *bOut, double *aOut);
FOUNDATION_EXPORT NSString *LCATFormatHexRGB(double r, double g, double b);
FOUNDATION_EXPORT double LCATRelativeLuminance(double r, double g, double b);
FOUNDATION_EXPORT double LCATContrastRatio(double l1, double l2);

NS_ASSUME_NONNULL_END
