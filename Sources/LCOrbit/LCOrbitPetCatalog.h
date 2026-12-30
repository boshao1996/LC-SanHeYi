#import <Foundation/Foundation.h>
#import "LCOrbitPetArchive.h"

NS_ASSUME_NONNULL_BEGIN

/// Codex Pets 网络兜底：直连优先，失败依次换通用 HTTPS 前缀代理。
/// 仅对 codex-pets.net 生效，其他地址只返回原地址。
NSArray<NSURL *> *LCOrbitPetFallbackURLs(NSURL *url);
NSMutableURLRequest *LCOrbitPetRequest(NSURL *url);
NSMutableURLRequest *LCOrbitPetRequestWithTimeout(NSURL *url, NSTimeInterval timeout);

@interface LCOrbitPetCatalog : NSObject

@property(nonatomic,readonly) BOOL isDownloading;

- (void)fetchCodexPage:(NSInteger)page
                 query:(nullable NSString *)query
            completion:(void (^)(NSArray<NSDictionary *> * _Nullable entries,
                                 NSInteger page,
                                 NSInteger totalPages,
                                 NSError * _Nullable error))completion;

- (void)fetchClawdCatalogWithCompletion:(void (^)(NSArray<NSDictionary *> * _Nullable entries,
                                                  NSError * _Nullable error))completion;

- (void)downloadAndInstallEntry:(NSDictionary *)entry
                       progress:(void (^ _Nullable)(double fraction, int64_t receivedBytes, int64_t expectedBytes))progress
                     completion:(void (^)(LCOrbitInstalledPet * _Nullable installed,
                                          BOOL cancelled,
                                          NSError * _Nullable error))completion;

- (void)downloadAndInstallCustomURL:(NSURL *)customURL
                           progress:(void (^ _Nullable)(double fraction, int64_t receivedBytes, int64_t expectedBytes))progress
                         completion:(void (^)(LCOrbitInstalledPet * _Nullable installed,
                                              BOOL cancelled,
                                              NSError * _Nullable error))completion;

- (void)cancelActiveDownload;
/// 取消进行中的目录请求并使旧回调失效（切换源时调用）。
- (void)cancelCatalogFetch;

@end

NS_ASSUME_NONNULL_END
