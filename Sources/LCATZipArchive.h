#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const LCATZipErrorDomain;

typedef NS_ENUM(NSInteger, LCATZipErrorCode) {
    LCATZipErrorInvalidFormat = 1001,
    LCATZipErrorUnsafePath = 1002,
    LCATZipErrorDisallowedExtension = 1003,
    LCATZipErrorSizeLimitExceeded = 1004,
    LCATZipErrorTooManyEntries = 1005,
    LCATZipErrorDecompressionFailed = 1006,
    LCATZipErrorCRCMismatch = 1007,
    LCATZipErrorIOFailed = 1008
};

@interface LCATZipLimits : NSObject
@property (nonatomic) NSUInteger maxEntries;
@property (nonatomic) uint64_t maxSingleFileBytes;
@property (nonatomic) uint64_t maxTotalUncompressedBytes;
@property (nonatomic) BOOL enforceThemePackExtensionAllowlist;
+ (instancetype)defaultThemePackLimits;
@end

// Zero-dependency standard ZIP archive reader/writer backed by Apple system libz.
@interface LCATZipArchive : NSObject
+ (BOOL)createZipAtURL:(NSURL *)zipURL
          fromEntries:(NSDictionary<NSString *, NSData *> *)entries
                error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSDictionary<NSString *, NSData *> *)readEntriesFromZipAtURL:(NSURL *)zipURL
                                                                  limits:(LCATZipLimits *)limits
                                                                   error:(NSError * _Nullable * _Nullable)error;

+ (BOOL)extractZipAtURL:(NSURL *)zipURL
          toDirectoryURL:(NSURL *)destDir
                  limits:(LCATZipLimits *)limits
                   error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
