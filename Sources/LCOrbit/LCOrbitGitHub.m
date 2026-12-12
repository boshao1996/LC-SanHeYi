#import "LCOrbitGitHub.h"
#import "LCOrbitHost.h"

static NSError *GHError(NSInteger code,NSString *message) {
    return [NSError errorWithDomain:@"LCOrbit.GitHub" code:code
                          userInfo:@{NSLocalizedDescriptionKey:message}];
}
static BOOL GHFail(NSError **error,NSInteger code,NSString *message) {
    if(error) *error=GHError(code,message);
    return NO;
}
static BOOL GHAPIURL(NSURL *url) {
    return [url.scheme.lowercaseString isEqualToString:@"https"] &&
        [url.host.lowercaseString isEqualToString:@"api.github.com"] &&
        (!url.port || url.port.integerValue==443) && !url.user && !url.password && !url.fragment;
}

@interface LCOrbitGitHubSessionDelegate : NSObject <NSURLSessionTaskDelegate>
@end
@implementation LCOrbitGitHubSessionDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    if(!GHAPIURL(request.URL)) {completionHandler(nil);return;}
    NSMutableURLRequest *next=[request mutableCopy];
    // Anonymous access: never carry an Authorization header.
    [next setValue:nil forHTTPHeaderField:@"Authorization"];
    next.HTTPShouldHandleCookies=NO;
    completionHandler(next);
}
@end

@implementation LCOrbitGitHub
+ (NSMutableURLRequest *)requestForURL:(NSURL *)url timeout:(NSTimeInterval)timeout error:(NSError **)error {
    if(!GHAPIURL(url)) {
        GHFail(error,6,@"GitHub 请求仅允许通过 HTTPS 访问 api.github.com。");return nil;
    }
    NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:timeout];
    request.HTTPShouldHandleCookies=NO;
    [request setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"LCFloatingMenu" forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"2022-11-28" forHTTPHeaderField:@"X-GitHub-Api-Version"];
    return request;
}
+ (void)performRequest:(NSURLRequest *)request
           completion:(void (^)(NSData *,NSHTTPURLResponse *,NSError *))completion {
    if(!GHAPIURL(request.URL) || ![request.HTTPMethod isEqualToString:@"GET"]) {
        completion(nil,nil,GHError(6,@"GitHub 请求仅允许通过 HTTPS 读取 api.github.com。"));return;
    }
    NSMutableURLRequest *safe=[request mutableCopy];
    safe.HTTPShouldHandleCookies=NO;
    [safe setValue:nil forHTTPHeaderField:@"Authorization"];
    NSURLSessionConfiguration *configuration=NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.HTTPCookieStorage=nil;
    configuration.URLCredentialStorage=nil;
    configuration.URLCache=nil;
    NSURLSession *session=[NSURLSession sessionWithConfiguration:configuration
        delegate:[LCOrbitGitHubSessionDelegate new] delegateQueue:nil];
    [[session dataTaskWithRequest:safe completionHandler:^(NSData *data,NSURLResponse *response,NSError *error) {
        [session finishTasksAndInvalidate];
        // Do not forward networking userInfo (which can contain the request).
        NSError *failure=error?GHError(error.code,@"GitHub 请求失败，请检查网络连接后重试。"):nil;
        completion(data,[response isKindOfClass:NSHTTPURLResponse.class]?(NSHTTPURLResponse *)response:nil,failure);
    }] resume];
}
+ (NSString *)messageForStatusCode:(NSInteger)status {
    if(status==401) return @"GitHub 拒绝访问（401），请稍后重试。";
    if(status==403) return @"GitHub 拒绝访问，可能是请求额度已用完，请稍后重试。";
    if(status==429) return @"GitHub 请求过于频繁，请稍后重试。";
    return [NSString stringWithFormat:@"GitHub 请求未成功（HTTP %ld），请稍后重试。",(long)status];
}
@end
