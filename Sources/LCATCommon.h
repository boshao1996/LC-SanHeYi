#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifndef LCSTRENGTHEN_VERSION
#define LCSTRENGTHEN_VERSION "3.4"
#endif
#define LCAT_VERSION @LCSTRENGTHEN_VERSION
#ifndef LCAT_BUILD_COMMIT
#define LCAT_BUILD_COMMIT @"dev"
#endif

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

// Force-remove a file/tree: already-gone counts as success (stale list
// entries), and on failure the tree is made owner-writable first (IPA
// bundles often ship 0555 dirs / 0444 files, which makes a plain
// removeItem fail with “未能移除…”) then removal is retried once.
// Symlinks are never followed for the permission pass.
FOUNDATION_EXPORT BOOL LCATRemoveItemForcefully(NSString *path, NSError * _Nullable * _Nullable error);
// Make a bundle tree (and its parent) owner-writable without deleting it,
// so LiveContainer's own replace/remove step can unlink read-only IPA
// contents. Symlinks are never followed.
FOUNDATION_EXPORT void LCATMakeTreeOwnerWritable(NSString *path);

// Strict path validation (blocks traversal, absolute paths, control chars)
FOUNDATION_EXPORT BOOL LCATIsSafeRelativePath(NSString *path);
FOUNDATION_EXPORT NSString *LCATSanitizeFolderKey(NSString *rawKey);

// Semantic version compare: returns NSOrderedAscending / Same / Descending
FOUNDATION_EXPORT NSComparisonResult LCATCompareVersions(NSString *a, NSString *b);

// Hex color parsing & relative luminance math (Foundation-only for unit testing)
FOUNDATION_EXPORT BOOL LCATParseHexRGB(NSString *hex, double *rOut, double *gOut, double *bOut, double *aOut);
FOUNDATION_EXPORT NSString *LCATFormatHexRGB(double r, double g, double b);
FOUNDATION_EXPORT double LCATRelativeLuminance(double r, double g, double b);

NS_ASSUME_NONNULL_END
