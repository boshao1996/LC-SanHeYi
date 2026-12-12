#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/// Anonymous GitHub API access for plugin update checks/downloads.
@interface LCOrbitGitHub : NSObject
+ (nullable NSMutableURLRequest *)requestForURL:(NSURL *)url timeout:(NSTimeInterval)timeout
                                        error:(NSError * _Nullable * _Nullable)error;
+ (void)performRequest:(NSURLRequest *)request
           completion:(void (^)(NSData * _Nullable, NSHTTPURLResponse * _Nullable, NSError * _Nullable))completion;
/// Downloads only the official plugin release; progress is delivered on the session queue.
+ (void)downloadReleaseAsset:(NSURL *)browserURL
                    progress:(void (^)(int64_t received, int64_t expected))progress
                  completion:(void (^)(NSData * _Nullable, NSHTTPURLResponse * _Nullable, NSError * _Nullable))completion;
+ (NSString *)messageForStatusCode:(NSInteger)status;
@end
NS_ASSUME_NONNULL_END
