#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCATThemePackInspection : NSObject
@property (nonatomic, copy) NSString *packName;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *packDescription;
@property (nonatomic, copy) NSString *summaryBadges;
@property (nonatomic, strong, nullable) UIImage *previewImage;
@property (nonatomic, copy) NSDictionary *manifest;
@property (nonatomic, copy) NSDictionary<NSString *, NSData *> *validatedEntries;
@end

@interface LCATThemePackManager : NSObject

// Validates format, paths, extensions, sizes (zero code execution) and parses manifest + preview.
+ (nullable LCATThemePackInspection *)inspectThemePackAtURL:(NSURL *)fileURL
                                                      error:(NSError * _Nullable * _Nullable)error;

// Applies an already-inspected theme pack into LCAnimeTheme's plugin directory & updates LCATSettingsStore.
+ (BOOL)applyInspectedThemePack:(LCATThemePackInspection *)inspection
                          error:(NSError * _Nullable * _Nullable)error;

// Exports current theme config, backgrounds, font, mascot, voices, BGM, and preview PNG into a .lctheme file.
+ (nullable NSURL *)exportCurrentThemePackWithName:(NSString *)packName
                                            author:(NSString *)author
                                      previewImage:(nullable UIImage *)previewImage
                                             error:(NSError * _Nullable * _Nullable)error;

// Exports / imports ALL per-game icons, covers, custom display names, bios, categories & sort order (.lcbackup).
+ (nullable NSURL *)exportGamesCustomizationBackupWithError:(NSError * _Nullable * _Nullable)error;
+ (BOOL)importGamesCustomizationBackupAtURL:(NSURL *)fileURL
                           restoredCountOut:(NSUInteger * _Nullable)restoredCountOut
                                      error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
