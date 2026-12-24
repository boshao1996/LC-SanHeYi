// LCAppUpdater — data models and defensive parsing helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterVersion;
FOUNDATION_EXPORT NSString * const LCUpdaterJSONSourceDefaultsKey;   // LCAltStoreSourceURLs
FOUNDATION_EXPORT NSString * const LCUpdaterGitHubReposDefaultsKey;  // LCAppUpdaterGitHubRepos
FOUNDATION_EXPORT NSString * const LCUpdaterAppBindingsDefaultsKey;  // LCAppUpdaterAppBindings
/// Disabled JSON sources, stored as plain URL strings. Same defaults key
/// the vaeann LiveContainer fork uses for its manage-sources toggles, so
/// switching a source off here also switches it off on the host page
/// (the JSON source list itself is already shared via
/// LCAltStoreSourceURLs).
FOUNDATION_EXPORT NSString * const LCUpdaterDisabledJSONSourcesDefaultsKey; // LCDisabledSourceURLs
/// Disabled GitHub repos (plugin-only sources), lowercase full names.
FOUNDATION_EXPORT NSString * const LCUpdaterDisabledGitHubReposDefaultsKey; // LCAppUpdaterDisabledGitHubRepos
FOUNDATION_EXPORT NSString * const LCUpdaterInstallNotificationName; // InstallAppNotification
FOUNDATION_EXPORT NSString * const LCUpdaterJSONCacheDirectoryName;  // AltStoreSourceCache

#ifdef __cplusplus
extern "C" {
#endif

NSString * _Nullable LCSafeString(id _Nullable value);
NSArray * _Nullable LCSafeArray(id _Nullable value);
NSDictionary * _Nullable LCSafeDictionary(id _Nullable value);
NSNumber * _Nullable LCSafeNumber(id _Nullable value);
NSDate * _Nullable LCSafeDate(id _Nullable value);
NSURL * _Nullable LCSafeURL(id _Nullable value, NSURL * _Nullable baseURL);
NSString *LCSHA256Hex(NSString *string);
NSString *LCSHA256HexOfData(NSData *data);

/// Semantic-ish comparison: strips a leading "v", compares numeric components
/// (so 1.10.2 > 1.2.9), then an optional pre-release suffix (1.2.3-beta < 1.2.3),
/// then a build-number tie-breaker when provided.
NSComparisonResult LCCompareVersions(NSString * _Nullable a,
                                     NSString * _Nullable aBuild,
                                     NSString * _Nullable b,
                                     NSString * _Nullable bBuild);

/// YES when the left version is strictly older than the right.
BOOL LCVersionIsOlder(NSString * _Nullable installed,
                      NSString * _Nullable installedBuild,
                      NSString * _Nullable latest,
                      NSString * _Nullable latestBuild);

/// YES when both sides parsed as numeric versions (not just "nightly" vs "3.8.0").
BOOL LCVersionsAreComparable(NSString * _Nullable a, NSString * _Nullable b);

#ifdef __cplusplus
}
#endif

@interface LCInstalledApp : NSObject
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, copy) NSString *folderName;
@property (nonatomic, copy) NSString *bundlePath;
@property (nonatomic, copy, nullable) NSString *remark;
@property (nonatomic, assign) BOOL isShared;
@property (nonatomic, assign) BOOL isHidden;
@property (nonatomic, assign) BOOL isLocked;
@property (nonatomic, strong, nullable) UIImage *icon;
- (NSString *)secondaryLabel; // bundle ID, folder, remark
@end

@interface LCSourceVersion : NSObject
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, strong, nullable) NSDate *releaseDate;
@property (nonatomic, copy, nullable) NSString *localizedDescription;
@property (nonatomic, strong, nullable) NSURL *downloadURL;
@property (nonatomic, strong, nullable) NSNumber *size;
@property (nonatomic, copy, nullable) NSString *sourceName;
@property (nonatomic, strong, nullable) NSURL *sourceURL;
@property (nonatomic, copy, nullable) NSString *assetName;
@property (nonatomic, assign) BOOL prerelease;
- (NSString *)displayVersion;
- (BOOL)matchesInstalled:(LCInstalledApp *)app;
@end

@interface LCSourceApp : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *developerName;
@property (nonatomic, copy, nullable) NSString *subtitle;
/// Source-provided category (全能签/LCSign sources carry it as `type`);
/// nil for AltStore/GitHub sources. Searchable, not a filter bucket.
@property (nonatomic, copy, nullable) NSString *category;
@property (nonatomic, copy, nullable) NSString *tintColorHex;
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, copy) NSArray<LCSourceVersion *> *versions; // newest first
@property (nonatomic, strong, nullable) LCSourceVersion *latestVersion;
@property (nonatomic, copy, nullable) NSString *sourceName;
@property (nonatomic, strong, nullable) NSURL *sourceURL;
@property (nonatomic, assign) BOOL isGitHub;
@property (nonatomic, copy, nullable) NSString *gitHubFullName;
/// Upstream 1.5.23: locked (paid) source app — downloadURL stays
/// empty until redeemed for this device UDID; UI shows 解锁.
@property (nonatomic, assign) BOOL locked;
@property (nonatomic, strong, nullable) NSURL *unlockURL;
@property (nonatomic, strong, nullable) NSURL *payURL;
/// Lowercase name/bundle/source/developer/subtitle joined once on a
/// background queue when the snapshot is built, so source-page search
/// is a single containsString: per app instead of lowercasing fields
/// on every keystroke.
@property (nonatomic, copy, nullable) NSString *searchIndexText;
@end

@interface LCAppUpdateMatch : NSObject
@property (nonatomic, strong) LCInstalledApp *installed;
@property (nonatomic, strong) LCSourceApp *sourceApp;
@property (nonatomic, copy) NSArray<LCSourceVersion *> *allVersions;
@property (nonatomic, assign) BOOL hasUpdate;
/// YES when this match comes from a manual app binding
/// (LCAppUpdaterAppBindings) rather than a bundle-ID match.
@property (nonatomic, assign) BOOL bound;
/// Manual GitHub link whose repo has no IPA yet: shown as linked,
/// never as unmatched (upstream 2.0).
@property (nonatomic, assign) BOOL linkedNoIPA;
@end

@interface LCSourceStatus : NSObject
@property (nonatomic, strong) NSURL *url;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) NSUInteger appCount;
@property (nonatomic, copy) NSArray<LCSourceApp *> *apps;
/// `apps` pre-sorted by name once (background, at snapshot build).
/// The source page must never re-sort thousands of apps on the main
/// thread when it appears or on each search keystroke.
@property (nonatomic, copy, nullable) NSArray<LCSourceApp *> *sortedApps;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic, assign) BOOL usedCache;
@property (nonatomic, strong, nullable) NSDate *lastRefresh;
@property (nonatomic, assign) BOOL isGitHub;
@property (nonatomic, copy, nullable) NSString *gitHubFullName;
@property (nonatomic, copy, nullable) NSString *boundBundleIdentifier;
/// Source-level icon (top-level iconURL / sourceicon), for source rows.
@property (nonatomic, strong, nullable) NSURL *iconURL;
/// Upstream 1.5.23 locked-source redeem / purchase entries.
@property (nonatomic, strong, nullable) NSURL *unlockURL;
@property (nonatomic, strong, nullable) NSURL *payURL;
/// YES when fetched (or read from unlocked cache) with device UDID.
@property (nonatomic, assign) BOOL unlockedFetch;
@end

@interface LCGitHubRepo : NSObject
@property (nonatomic, copy) NSString *owner;
@property (nonatomic, copy) NSString *repo;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *displayName;
@property (nonatomic, readonly) NSString *fullName;
@property (nonatomic, readonly) NSURL *pageURL;
- (NSDictionary *)dictionaryValue;
+ (nullable instancetype)fromDictionary:(id)dict;
+ (BOOL)parseInput:(NSString *)input owner:(NSString * _Nullable * _Nonnull)owner repo:(NSString * _Nullable * _Nonnull)repo;
@end

@interface LCUpdaterSnapshot : NSObject
@property (nonatomic, copy) NSArray<LCInstalledApp *> *installedApps;
@property (nonatomic, copy) NSArray<LCInstalledApp *> *unmatchedApps;
@property (nonatomic, copy) NSArray<LCAppUpdateMatch *> *updates;
@property (nonatomic, copy) NSArray<LCAppUpdateMatch *> *upToDate;
@property (nonatomic, copy) NSArray<LCSourceApp *> *library;
@property (nonatomic, copy) NSArray<LCSourceStatus *> *jsonStatuses;
@property (nonatomic, copy) NSArray<LCSourceStatus *> *gitHubStatuses;
/// JSON + GitHub statuses merged and sorted by name once at build time.
@property (nonatomic, copy, nullable) NSArray<LCSourceStatus *> *browseStatuses;
@property (nonatomic, strong, nullable) NSDate *refreshedAt;
@property (nonatomic, assign) NSUInteger updateCount;
@end

NS_ASSUME_NONNULL_END
