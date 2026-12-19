// LCAppUpdater — installed apps, JSON / GitHub sources, and install trigger.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterModel.h"

NS_ASSUME_NONNULL_BEGIN

/// Posted (main queue, object = LCUpdaterSnapshot) as each stale source
/// finishes refreshing, so open source pages can swap in that one source
/// instead of waiting for every source and reloading wholesale.
FOUNDATION_EXPORT NSString * const LCUpdaterSnapshotDidRefreshNotification;

@interface LCUpdaterService : NSObject
+ (instancetype)sharedService;

@property (atomic, strong, nullable, readonly) LCUpdaterSnapshot *latestSnapshot;
/// Upstream 1.5.23 notification evaluation: a refresh leg is running.
@property (atomic, assign, readonly) BOOL refreshInFlight;

- (NSArray<LCInstalledApp *> *)scanInstalledApps;

/// Data-container folders for an app (Documents/Data/Application/<UUID>),
/// matched by LCContainerInfo.plist's appIdentifier and by the app's
/// LCDataUUID. Empty when the app has no data on disk.
- (NSArray<NSString *> *)dataContainerPathsForApp:(LCInstalledApp *)app;

/// Uninstalls an installed app: deletes the .app bundle, and when
/// deleteData is YES also its data containers and their keychain items
/// (alias = container folder name, all five item classes, mirroring
/// LiveContainer's LCUtils.removeAppKeychain labelling).
- (void)uninstallInstalledApp:(LCInstalledApp *)app deleteData:(BOOL)deleteData completion:(void (^)(BOOL success, NSString *message))completion;

- (NSArray<NSURL *> *)jsonSourceURLs;
- (nullable NSError *)addJSONSourceURLString:(NSString *)raw;
- (void)removeJSONSourceURL:(NSURL *)url;

/// Per-source on/off switch (manage-sources page). A disabled source is
/// skipped by snapshot builds entirely: it does not appear on the source
/// page and does not participate in update checks. JSON state shares the
/// host fork's LCDisabledSourceURLs defaults key.
- (BOOL)isJSONSourceEnabled:(NSURL *)url;
- (void)setJSONSource:(NSURL *)url enabled:(BOOL)enabled;
- (BOOL)isGitHubRepoEnabled:(LCGitHubRepo *)repo;
- (void)setGitHubRepo:(LCGitHubRepo *)repo enabled:(BOOL)enabled;

/// Disk-cache status (name / app count / icon) for display rows of
/// sources that are not in the latest snapshot (e.g. disabled ones).
/// No network; may parse a large cached source, so call off the main
/// thread. Nil when nothing usable is cached.
- (nullable LCSourceStatus *)cachedDisplayStatusForJSONSourceURL:(NSURL *)url;
- (nullable LCSourceStatus *)cachedDisplayStatusForGitHubRepo:(LCGitHubRepo *)repo;

/// Drag-reorder persistence: `ordered` is the visible (enabled) sources
/// in their new order; disabled sources keep their stored slots.
- (void)reorderJSONSourceURLs:(NSArray<NSURL *> *)ordered;
- (void)reorderGitHubRepos:(NSArray<LCGitHubRepo *> *)ordered;

- (NSArray<LCGitHubRepo *> *)gitHubRepos;
- (nullable NSError *)addGitHubRepoFromInput:(NSString *)input;
- (void)removeGitHubRepo:(LCGitHubRepo *)repo;
- (void)saveGitHubRepo:(LCGitHubRepo *)repo;

/// Manual app bindings (1.5.1): an installed app with no automatic
/// bundle-ID match can be bound to a source. Stored in NSUserDefaults
/// under LCAppUpdaterAppBindings, keyed by lowercase bundle ID; value
/// {kind: github|json, repo (github fullName) | url (JSON source URL),
/// sourceName, appName}. A binding only overrides matching — the bound
/// source must still exist in the snapshot library, otherwise the app
/// simply stays unmatched.
- (nullable NSDictionary *)appBindingForBundleIdentifier:(NSString *)bundleIdentifier;
- (void)saveAppBinding:(NSDictionary *)binding forBundleIdentifier:(NSString *)bundleIdentifier;
- (void)removeAppBindingForBundleIdentifier:(NSString *)bundleIdentifier;


/// Auto-detect: GitHub repo URL / `owner/repo` → GitHub source; otherwise JSON.
- (nullable NSError *)addSourceFromInput:(NSString *)input;

/// Upstream 1.5.23: stored device UDID for locked-source unlocking
/// (sent only over HTTPS, only to the exact source URL redeemed).
- (nullable NSString *)deviceUDID;
/// UDID redeemed for this exact source (per-source storage;
/// legacy authorizations fall back to the global UDID).
- (nullable NSString *)deviceUDIDForSourceURL:(NSURL *)url;
- (BOOL)isUnlockedJSONSource:(NSURL *)url;
/// Clear only this source's unlock authorization (per-source UDID entry
/// included) plus its unlocked-payload and parsed caches. The source
/// itself, the global device UDID and other sources are untouched.
- (void)clearUnlockAuthorizationForSourceURL:(NSURL *)url;
/// Redeem unlock code: GET unlockURL + udid + code (HTTPS only,
/// redirect-guarded). On success the exact sourceURL is authorized
/// for ?udid= refreshes and the locked cache is dropped.
- (void)redeemUnlockCode:(NSString *)code
                    udid:(NSString *)udid
               unlockURL:(NSURL *)unlockURL
               sourceURL:(NSURL *)sourceURL
              completion:(void (^)(BOOL success, NSString * _Nullable message))completion;

- (void)refreshAllWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion;

/// 1.5.17: like refreshAllWithCompletion:, but a source whose shared cache
/// file is younger than the TTL (15 min) is not re-fetched. This is what the
/// launch/foreground refresh and source-list changes use, so opening the
/// plugin or LiveContainer no longer re-downloads every source.
- (void)refreshAllIfNeededWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion;

/// 1.5.17: builds a snapshot from the caches already on disk (no network)
/// and installs it when nothing is loaded yet — instant first paint after a
/// relaunch, offline included. Runs off the main thread; completion is on
/// the main queue.
- (void)loadCachedSnapshotWithCompletion:(void (^ _Nullable)(LCUpdaterSnapshot * _Nullable snapshot))completion;

/// Reload only one source (network + cache fallback) and merge its status into
/// the latest snapshot, instead of re-fetching every source. If there is no
/// latest snapshot yet, this falls back to a full refresh.
- (void)refreshSingleSourceWithStatus:(LCSourceStatus *)status
                           completion:(void (^)(LCUpdaterSnapshot *snapshot))completion;

/// Fetch a source once WITHOUT adding it, for the Add Source preview.
/// On success returns a short human-readable preview (name + app/version count).
- (void)previewSourceFromInput:(NSString *)input
                    completion:(void (^)(NSString * _Nullable title, NSString * _Nullable detail, NSError * _Nullable error))completion;

/// Dismiss-aware install is handled by the UI. This posts
/// `InstallAppNotification` with url/name/iconURL/bundleID/version
/// (the URL-scheme route drops all metadata, so it is not used;
/// preferURLScheme is kept for call-site compatibility only).
- (void)triggerInstallOfURL:(NSURL *)downloadURL preferURLScheme:(BOOL)preferURLScheme;
/// Source-page install: identity is known at tap time, so the host must
/// replace an installed same-bundle app directly (no choice prompt).
- (void)triggerSourceInstallOfURL:(NSURL *)downloadURL
                         bundleID:(nullable NSString *)bundleID
                             name:(nullable NSString *)name
                          iconURL:(nullable NSURL *)iconURL
                          version:(nullable NSString *)version;

+ (BOOL)inputLooksLikeGitHubRepo:(NSString *)input;
@end

NS_ASSUME_NONNULL_END
