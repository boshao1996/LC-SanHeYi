// LCAppUpdater — release-notes translation (user-supplied API key).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTranslation.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>

static NSString * const kKeychainService = @"LCAppUpdater";
static NSString * const kKeychainAccount = @"TranslationAPIKey";
static NSString * const kFallbackKey = @"LCAppUpdaterTranslationAPIKey";
// Stored custom base URL only. Preset providers ignore it; it is
// never written when a preset is selected (see SetBaseURL).
static NSString * const kBaseURLKey = @"LCAppUpdaterTranslationBaseURL";
// Per-provider model: LCAppUpdaterTranslationModel.<provider>.
// The legacy single LCAppUpdaterTranslationModel key is not read.
static NSString * const kModelKeyPrefix = @"LCAppUpdaterTranslationModel.";
// Per-provider bound origin (scheme/host/port/path) for the saved
// key: LCAppUpdaterTranslationKeyHost.<provider>. This key must
// stay OUT of any config-backup whitelist: restoring a backup must
// not be able to rebind a stored key to a restored base URL.
static NSString * const kKeyHostKeyPrefix = @"LCAppUpdaterTranslationKeyHost.";
// Per-provider authoritative key store ("keychain" / "fallback"):
// LCAppUpdaterTranslationKeyStore.<provider>. Also never backed up.
static NSString * const kKeyStoreKeyPrefix = @"LCAppUpdaterTranslationKeyStore.";
static NSString * const kProviderKey = @"LCAppUpdaterTranslationProvider";
static NSString * const kOpenAIBaseURL = @"https://api.openai.com/v1";
static const NSUInteger kCacheLimit = 200;

static NSString *LCTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

#pragma mark - Providers

static BOOL LCIsPresetProvider(NSString *provider) {
    return [provider isEqualToString:@"openai"] ||
           [provider isEqualToString:@"deepseek"] ||
           [provider isEqualToString:@"qwen"];
}

/// Validate a provider value from defaults/UI: known values pass
/// (lowercased), anything else becomes custom — never a preset
/// whose host a restored config could pair with a foreign key.
static NSString *LCValidatedProvider(NSString *provider) {
    NSString *normalized = LCTrimmed(provider).lowercaseString;
    if (LCIsPresetProvider(normalized) ||
        [normalized isEqualToString:@"custom"]) {
        return normalized;
    }
    return @"custom";
}

NSString *LCUpdaterTranslationProviderBaseURL(NSString *provider) {
    if ([provider isEqualToString:@"deepseek"]) {
        return @"https://api.deepseek.com";
    }
    if ([provider isEqualToString:@"qwen"]) {
        return @"https://dashscope.aliyuncs.com/compatible-mode/v1";
    }
    if ([provider isEqualToString:@"openai"]) {
        return kOpenAIBaseURL;
    }
    return nil; // custom/unknown: no preset base
}

static NSString *LCDefaultModelForProvider(NSString *provider) {
    if ([provider isEqualToString:@"deepseek"]) {
        return @"deepseek-chat";
    }
    if ([provider isEqualToString:@"qwen"]) {
        return @"qwen-turbo";
    }
    if ([provider isEqualToString:@"openai"]) {
        return @"gpt-4o-mini";
    }
    return nil; // custom: user must choose
}

#pragma mark - Base URL validation

/// Parse and validate a base URL string: http/https, a host, and
/// no userinfo, query, or fragment (credentials or parameters in
/// the base would leak/redirect the Authorization header).
static NSURL *LCValidatedBaseURL(NSString *baseURL) {
    NSString *base = LCTrimmed(baseURL);
    if (!base ||
        [base rangeOfCharacterFromSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:base];
    NSString *scheme = url.scheme.lowercaseString;
    if (!url || !([scheme isEqualToString:@"https"] ||
                  [scheme isEqualToString:@"http"]) ||
        !url.host.length || url.user.length || url.password.length ||
        url.query.length || url.fragment.length) {
        return nil;
    }
    return url;
}

static NSString *LCStripTrailingSlashes(NSString *value) {
    while ([value hasSuffix:@"/"]) {
        value = [value substringToIndex:value.length - 1];
    }
    return value;
}

/// Base-URL equality ignoring trailing slashes and scheme/host
/// case (path stays case-sensitive).
static BOOL LCBaseURLsEqual(NSString *a, NSString *b) {
    NSURL *urlA = LCValidatedBaseURL(a);
    NSURL *urlB = LCValidatedBaseURL(b);
    if (!urlA || !urlB) {
        return NO;
    }
    return [urlA.scheme.lowercaseString isEqualToString:urlB.scheme.lowercaseString] &&
           [urlA.host.lowercaseString isEqualToString:urlB.host.lowercaseString] &&
           ((urlA.port == nil && urlB.port == nil) ||
            [urlA.port isEqual:urlB.port]) &&
           [LCStripTrailingSlashes(urlA.path ?: @"")
               isEqualToString:LCStripTrailingSlashes(urlB.path ?: @"")];
}

NSString *LCUpdaterTranslationOriginForBaseURL(NSString *baseURL) {
    NSURL *url = LCValidatedBaseURL(baseURL);
    if (!url) {
        return nil;
    }
    NSString *scheme = url.scheme.lowercaseString;
    NSNumber *port = url.port ?:
        ([scheme isEqualToString:@"https"] ? @443 : @80);
    // percentEncodedPath keeps %2F distinct from a real separator,
    // so an encoded path cannot alias the bound plain path.
    NSString *path = LCStripTrailingSlashes(
        [NSURLComponents componentsWithURL:url
                 resolvingAgainstBaseURL:NO].percentEncodedPath ?: @"");
    return [NSString stringWithFormat:@"%@://%@:%@%@",
        scheme, url.host.lowercaseString, port, path];
}

NSString *LCUpdaterTranslationAuthoritativeKeyStore(NSString *marker,
                                                    BOOL fallbackPresent) {
    if ([marker isEqualToString:@"keychain"] ||
        [marker isEqualToString:@"fallback"]) {
        return marker;
    }
    // No marker: a fallback copy only exists when the last write
    // failed to reach the Keychain, so it is newer than any
    // Keychain item left behind by an earlier save.
    return fallbackPresent ? @"fallback" : @"keychain";
}

NSString *LCUpdaterTranslationProvider(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *saved = LCTrimmed([defaults stringForKey:kProviderKey]);
    if (saved) {
        return LCValidatedProvider(saved);
    }
    // Nothing stored (pre-provider build or fresh install): derive
    // from a stored base if there is one, else default to openai.
    NSString *storedBase = LCTrimmed([defaults stringForKey:kBaseURLKey]);
    if (!storedBase) {
        return @"openai";
    }
    for (NSString *provider in @[@"openai", @"deepseek", @"qwen"]) {
        if (LCBaseURLsEqual(storedBase,
                            LCUpdaterTranslationProviderBaseURL(provider))) {
            return provider;
        }
    }
    return @"custom";
}

void LCUpdaterTranslationSetProvider(NSString *provider) {
    // Only the selection changes. The stored custom base is left
    // untouched: presets ignore it, and switching back to custom
    // restores the user's own custom endpoint (whose key is bound
    // to that host, so nothing leaks in either direction).
    [[NSUserDefaults standardUserDefaults]
        setObject:LCValidatedProvider(provider) forKey:kProviderKey];
}

NSString *LCUpdaterTranslationBaseURL(void) {
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *preset = LCUpdaterTranslationProviderBaseURL(provider);
    if (preset) {
        return preset; // stored base is ignored for presets
    }
    NSString *stored = LCTrimmed([[NSUserDefaults standardUserDefaults]
        stringForKey:kBaseURLKey]);
    // Custom: only the explicitly stored base, and only if valid.
    // Empty/invalid means no endpoint — never another host.
    return LCValidatedBaseURL(stored) ? stored : nil;
}

void LCUpdaterTranslationSetBaseURL(NSString *url) {
    url = LCTrimmed(url);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *preset = LCUpdaterTranslationProviderBaseURL(provider);
    if (!url) {
        if (!preset) {
            [defaults removeObjectForKey:kBaseURLKey]; // clear custom
        }
        // Empty while preset: no-op, stay on the preset and keep
        // any stored custom base for a later switch to custom.
        return;
    }
    if (!LCValidatedBaseURL(url)) {
        return; // invalid (userinfo/query/fragment/...): store nothing
    }
    if (preset && LCBaseURLsEqual(url, preset)) {
        return; // re-entering the preset base: no-op, stay preset
    }
    if (preset) {
        // A non-preset URL entered while a preset is selected is a
        // custom endpoint. The preset's key remains bound to the
        // preset host and will not be sent to this host.
        [defaults setObject:@"custom" forKey:kProviderKey];
    }
    [defaults setObject:url forKey:kBaseURLKey];
}

NSURL *LCUpdaterTranslationEndpoint(NSString *baseURL) {
    if (!LCValidatedBaseURL(baseURL)) {
        return nil;
    }
    NSString *base = LCStripTrailingSlashes(LCTrimmed(baseURL));
    if (![base hasSuffix:@"/chat/completions"]) {
        base = [base stringByAppendingString:@"/chat/completions"];
    }
    return LCValidatedBaseURL(base);
}

#pragma mark - Model (per provider)

NSString *LCUpdaterTranslationModel(void) {
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *saved = LCTrimmed([[NSUserDefaults standardUserDefaults]
        stringForKey:[kModelKeyPrefix stringByAppendingString:provider]]);
    return saved ?: LCDefaultModelForProvider(provider);
}

void LCUpdaterTranslationSetModel(NSString *model) {
    model = LCTrimmed(model);
    NSString *key = [kModelKeyPrefix stringByAppendingString:
        LCUpdaterTranslationProvider()];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (model) {
        [defaults setObject:model forKey:key];
    } else {
        [defaults removeObjectForKey:key];
    }
}

#pragma mark - API key (origin-bound)

static NSString *LCKeychainAccountForProvider(NSString *provider) {
    return [NSString stringWithFormat:@"%@.%@", kKeychainAccount, provider];
}

static NSString *LCFallbackKeyForProvider(NSString *provider) {
    return [NSString stringWithFormat:@"%@.%@", kFallbackKey, provider];
}

static NSString *LCKeyHostKeyForProvider(NSString *provider) {
    return [NSString stringWithFormat:@"%@%@", kKeyHostKeyPrefix, provider];
}

static NSString *LCKeyStoreKeyForProvider(NSString *provider) {
    return [NSString stringWithFormat:@"%@%@", kKeyStoreKeyPrefix, provider];
}

static NSMutableDictionary *LCKeychainQueryForAccount(NSString *account) {
    return [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: account,
    } mutableCopy];
}

/// Origin of the current effective base URL, or nil when there is
/// no effective endpoint.
static NSString *LCEffectiveOrigin(void) {
    return LCUpdaterTranslationOriginForBaseURL(
        LCUpdaterTranslationBaseURL());
}

NSString *LCUpdaterTranslationAPIKeyRead(void) {
    NSString *provider = LCUpdaterTranslationProvider();
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // Origin gate first: a key is usable only for the exact
    // scheme/host/port/path it was entered for. No binding
    // (legacy host-only/unbound key) or a different current origin
    // (provider/base changed, backup restored with a downgraded
    // scheme, moved port or new path on the same host) means no
    // key — the user re-enters it for this origin.
    NSString *effectiveOrigin = LCEffectiveOrigin();
    NSString *boundOrigin = LCTrimmed([defaults
        stringForKey:LCKeyHostKeyForProvider(provider)]);
    if (!effectiveOrigin.length || !boundOrigin.length ||
        ![boundOrigin isEqualToString:effectiveOrigin]) {
        return nil;
    }
    NSString *fallback = LCTrimmed([defaults
        stringForKey:LCFallbackKeyForProvider(provider)]);
    NSString *store = LCUpdaterTranslationAuthoritativeKeyStore(
        LCTrimmed([defaults stringForKey:LCKeyStoreKeyForProvider(provider)]),
        fallback != nil);
    if ([store isEqualToString:@"fallback"]) {
        // The last save could not reach the Keychain; the fallback
        // copy is the current key and any Keychain item is stale.
        return fallback;
    }
    NSMutableDictionary *query = LCKeychainQueryForAccount(
        LCKeychainAccountForProvider(provider));
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query,
                                          &result);
    if (status == errSecSuccess && result) {
        NSData *data = CFBridgingRelease(result);
        NSString *key = LCTrimmed([[NSString alloc] initWithData:data
                                                        encoding:NSUTF8StringEncoding]);
        if (key) {
            return key;
        }
    } else if (result) {
        CFRelease(result);
    }
    // Keychain is authoritative but unreadable/empty right now.
    // A fallback copy here would be stale (a successful Keychain
    // save removes it; the marker says it is not current), so it
    // must not shadow the Keychain key. Legacy single-account
    // storage is likewise never read: no provider/origin binding.
    return nil;
}

void LCUpdaterTranslationAPIKeyWrite(NSString *key) {
    key = LCTrimmed(key);
    NSString *provider = LCUpdaterTranslationProvider();
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *fallbackKey = LCFallbackKeyForProvider(provider);
    NSString *keyHostKey = LCKeyHostKeyForProvider(provider);
    NSString *keyStoreKey = LCKeyStoreKeyForProvider(provider);
    if (!key) {
        SecItemDelete((__bridge CFDictionaryRef)LCKeychainQueryForAccount(
            LCKeychainAccountForProvider(provider)));
        // Legacy single-account cleanup (never read anymore).
        SecItemDelete((__bridge CFDictionaryRef)
            LCKeychainQueryForAccount(kKeychainAccount));
        [defaults removeObjectForKey:fallbackKey];
        [defaults removeObjectForKey:kFallbackKey];
        [defaults removeObjectForKey:keyHostKey];
        [defaults removeObjectForKey:keyStoreKey];
        return;
    }
    // Bind to the origin effective right now. With no effective
    // base (custom, none set) the key is stored unbound and stays
    // unreadable until re-entered after a base exists — binding
    // lazily on first read would let a restored base claim it.
    NSString *effectiveOrigin = LCEffectiveOrigin();
    if (effectiveOrigin.length) {
        [defaults setObject:effectiveOrigin forKey:keyHostKey];
    } else {
        [defaults removeObjectForKey:keyHostKey];
    }
    NSMutableDictionary *query = LCKeychainQueryForAccount(
        LCKeychainAccountForProvider(provider));
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: [key dataUsingEncoding:NSUTF8StringEncoding],
        (__bridge id)kSecAttrAccessible:
            (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
                                    (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (status == errSecSuccess) {
        [defaults setObject:@"keychain" forKey:keyStoreKey];
        [defaults removeObjectForKey:fallbackKey];
        [defaults removeObjectForKey:kFallbackKey];
    } else {
        // Never lose the key: fall back like the GitHub token
        // does — and make the fallback authoritative. Delete the
        // old Keychain item so it cannot shadow the new key, and
        // record the store in case the delete also fails.
        SecItemDelete((__bridge CFDictionaryRef)query);
        [defaults setObject:key forKey:fallbackKey];
        [defaults setObject:@"fallback" forKey:keyStoreKey];
    }
}

#pragma mark - Redirect-safe session

/// Strips the Authorization header when a redirect would carry it
/// to a different host/port or downgrade https->http. (A manually
/// set Authorization header is otherwise replayed by URLSession.)
@interface LCRedirectGuard : NSObject <NSURLSessionTaskDelegate>
@end

@implementation LCRedirectGuard

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
              newRequest:(NSURLRequest *)request
       completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    NSURL *original = task.originalRequest.URL;
    NSURL *target = request.URL;
    BOOL sameHost = [original.host.lowercaseString
        isEqualToString:target.host.lowercaseString];
    BOOL downgrade = [original.scheme.lowercaseString isEqualToString:@"https"] &&
                     [target.scheme.lowercaseString isEqualToString:@"http"];
    NSNumber *originalPort = original.port ?:
        ([original.scheme.lowercaseString isEqualToString:@"https"] ? @443 : @80);
    NSNumber *targetPort = target.port ?:
        ([target.scheme.lowercaseString isEqualToString:@"https"] ? @443 : @80);
    BOOL samePort = [originalPort isEqual:targetPort];
    if (sameHost && samePort && !downgrade) {
        completionHandler(request);
        return;
    }
    NSMutableURLRequest *stripped = [request mutableCopy];
    [stripped setValue:nil forHTTPHeaderField:@"Authorization"];
    completionHandler(stripped);
}

@end

/// One-shot session with the redirect guard. The caller must call
/// finishTasksAndInvalidate from the task completion handler.
static NSURLSession *LCGuardedSession(void) {
    return [NSURLSession
        sessionWithConfiguration:[NSURLSessionConfiguration defaultSessionConfiguration]
                        delegate:[[LCRedirectGuard alloc] init]
                   delegateQueue:nil];
}

/// HTTP status, or -1 when the response is not an HTTP response
/// (never cast blindly: a non-HTTP response has no statusCode).
static NSInteger LCHTTPStatus(NSURLResponse *response) {
    return [response isKindOfClass:[NSHTTPURLResponse class]]
        ? ((NSHTTPURLResponse *)response).statusCode : -1;
}

static BOOL LCIsHTTPSuccess(NSInteger status) {
    return status >= 200 && status < 300;
}

#pragma mark - Response parsing

static id LCParseJSON(NSData *data) {
    return data.length
        ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
        : nil;
}

/// API error message from a parsed body, or nil when the body has
/// no error field. Handles {"error":{"message":...}} and
/// {"error":"..."}; other shapes are a generic API error.
static NSString *LCAPIErrorMessage(NSDictionary *parsed) {
    id error = parsed[@"error"];
    if (!error || [error isKindOfClass:[NSNull class]]) {
        return nil;
    }
    if ([error isKindOfClass:[NSDictionary class]]) {
        return LCTrimmed(error[@"message"]) ?: @"API error";
    }
    if ([error isKindOfClass:[NSString class]]) {
        return LCTrimmed(error) ?: @"API error";
    }
    return @"API error";
}

NSString *LCUpdaterTranslationParseResponse(NSData *data,
                                            NSString **errorMessage) {
    id parsed = LCParseJSON(data);
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        if (errorMessage) {
            *errorMessage = @"Invalid response";
        }
        return nil;
    }
    NSString *apiError = LCAPIErrorMessage(parsed);
    if (apiError) {
        if (errorMessage) {
            *errorMessage = apiError;
        }
        return nil;
    }
    id choices = parsed[@"choices"];
    if (![choices isKindOfClass:[NSArray class]]) {
        if (errorMessage) {
            *errorMessage = @"Invalid response";
        }
        return nil;
    }
    if (!((NSArray *)choices).count) {
        if (errorMessage) {
            *errorMessage = @"Empty translation";
        }
        return nil;
    }
    id first = ((NSArray *)choices).firstObject;
    if (![first isKindOfClass:[NSDictionary class]]) {
        if (errorMessage) {
            *errorMessage = @"Invalid response";
        }
        return nil;
    }
    // Truncated output must never be presented or cached as a
    // complete translation, even when partial content is present.
    id finishReason = first[@"finish_reason"];
    if ([finishReason isKindOfClass:[NSString class]] &&
        [finishReason isEqualToString:@"length"]) {
        if (errorMessage) {
            *errorMessage = @"Translation truncated (output limit reached)";
        }
        return nil;
    }
    id message = first[@"message"];
    if (![message isKindOfClass:[NSDictionary class]]) {
        if (errorMessage) {
            *errorMessage = @"Invalid response";
        }
        return nil;
    }
    id content = message[@"content"];
    NSString *text = nil;
    if ([content isKindOfClass:[NSString class]]) {
        text = LCTrimmed(content);
    } else if ([content isKindOfClass:[NSArray class]]) {
        // Array of content parts: join the text parts in order.
        NSMutableString *joined = [NSMutableString string];
        for (id part in (NSArray *)content) {
            if (![part isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            id type = part[@"type"];
            if ([type isKindOfClass:[NSString class]] &&
                ![type isEqualToString:@"text"] &&
                ![type isEqualToString:@"output_text"]) {
                continue;
            }
            if ([part[@"text"] isKindOfClass:[NSString class]]) {
                [joined appendString:part[@"text"]];
            }
        }
        text = LCTrimmed(joined);
    } else if (content && ![content isKindOfClass:[NSNull class]]) {
        if (errorMessage) {
            *errorMessage = @"Invalid response";
        }
        return nil;
    }
    if (!text && errorMessage) {
        *errorMessage = @"Empty translation";
    }
    return text;
}

NSArray<NSString *> *LCUpdaterTranslationParseModels(NSData *data,
                                                     NSString **errorMessage) {
    id parsed = LCParseJSON(data);
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        if (errorMessage) {
            *errorMessage = @"Invalid response";
        }
        return nil;
    }
    NSString *apiError = LCAPIErrorMessage(parsed);
    if (apiError) {
        if (errorMessage) {
            *errorMessage = apiError;
        }
        return nil;
    }
    id entries = parsed[@"data"];
    if (![entries isKindOfClass:[NSArray class]]) {
        if (errorMessage) {
            *errorMessage = @"Invalid response";
        }
        return nil;
    }
    NSMutableArray<NSString *> *models = [NSMutableArray array];
    for (id entry in (NSArray *)entries) {
        if (![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *modelId = LCTrimmed(entry[@"id"]);
        if (modelId && ![models containsObject:modelId]) {
            [models addObject:modelId];
        }
    }
    if (!models.count) {
        if (errorMessage) {
            *errorMessage = @"No models returned";
        }
        return nil;
    }
    [models sortUsingSelector:@selector(localizedStandardCompare:)];
    return models;
}

/// User-presentable failure for a non-2xx / unparseable response,
/// preferring the API's own error text when present.
static NSString *LCFailureMessage(NSInteger status, NSString *detail) {
    // Generic parse failures add nothing next to the status; only
    // the API's own error text is worth appending.
    if ([detail isEqualToString:@"Invalid response"] ||
        [detail isEqualToString:@"Empty translation"] ||
        [detail isEqualToString:@"No models returned"]) {
        detail = nil;
    }
    if (status < 0) {
        return detail.length ? detail : @"Invalid response";
    }
    return [NSString stringWithFormat:@"HTTP %ld%@",
        (long)status,
        detail.length ? [NSString stringWithFormat:@": %@", detail] : @""];
}

void LCUpdaterTranslationFetchModels(
        void (^completion)(NSArray<NSString *> *, NSString *)) {
    void (^finish)(NSArray<NSString *> *, NSString *) =
        ^(NSArray<NSString *> *models, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(models, error);
            }
        });
    };
    // Capture base/key now (the key read is gated on this base's
    // host): a settings change mid-flight must not pair this key
    // with a different host.
    NSString *base = LCUpdaterTranslationBaseURL();
    if (!base) {
        finish(nil, @"No API base URL configured");
        return;
    }
    NSString *apiKey = LCUpdaterTranslationAPIKeyRead();
    if (!apiKey) {
        finish(nil, @"No API key configured");
        return;
    }
    NSString *modelsBase = LCStripTrailingSlashes(base);
    if ([modelsBase hasSuffix:@"/chat/completions"]) {
        modelsBase = [modelsBase substringToIndex:
            modelsBase.length - @"/chat/completions".length];
    }
    NSURL *url = LCValidatedBaseURL(
        [modelsBase stringByAppendingString:@"/models"]);
    if (!url) {
        finish(nil, @"Invalid API base URL");
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 30;
    [request setValue:[@"Bearer " stringByAppendingString:apiKey]
        forHTTPHeaderField:@"Authorization"];
    NSURLSession *session = LCGuardedSession();
    [[session dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *networkError) {
        [session finishTasksAndInvalidate];
        if (networkError) {
            finish(nil, networkError.localizedDescription);
            return;
        }
        NSInteger status = LCHTTPStatus(response);
        NSString *parseError = nil;
        NSArray<NSString *> *models =
            LCUpdaterTranslationParseModels(data, &parseError);
        if (!LCIsHTTPSuccess(status)) {
            finish(nil, LCFailureMessage(status, parseError));
            return;
        }
        if (!models) {
            finish(nil, parseError ?: @"Invalid response");
            return;
        }
        finish(models, nil);
    }] resume];
}

#pragma mark - Cache

NSString *LCUpdaterTranslationCacheKey(NSString *text, NSString *provider,
                                       NSString *model,
                                       NSString *targetLanguage) {
    NSString *material = [NSString stringWithFormat:@"%@\n%@\n%@\n%@",
        provider ?: @"", model ?: @"", targetLanguage ?: @"", text ?: @""];
    NSData *data = [material dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSDictionary *LCReadCacheFile(NSURL *url) {
    NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data
                                                        options:0 error:nil] : nil;
    return [parsed isKindOfClass:[NSDictionary class]] ? parsed : nil;
}

static NSURL *LCCacheFileURL(void) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSURL *caches = [files
        URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    if (!caches) return nil;
    // 插件缓存统一收进 Caches/LC-SanHeYi/（AltStoreSourceCache 是与
    // 宿主共享的源缓存，不动）。v2: provider-scoped keys; pre-v2
    // entries (which could hold truncated output cached as complete)
    // are never read again.
    NSURL *directory = [caches URLByAppendingPathComponent:@"LC-SanHeYi"
                                               isDirectory:YES];
    [files createDirectoryAtURL:directory withIntermediateDirectories:YES
                     attributes:nil error:nil];
    NSURL *current = [directory URLByAppendingPathComponent:
        @"LCAppUpdaterTranslationCache.v2.json"];
    NSURL *legacy = [caches URLByAppendingPathComponent:
        @"LCAppUpdaterTranslationCache.v2.json"];
    if ([files fileExistsAtPath:legacy.path]) {
        if (![files fileExistsAtPath:current.path]) {
            // 旧文件整体迁移到新位置。
            [files moveItemAtURL:legacy toURL:current error:nil];
        } else {
            // 两处都有：旧条目并入新文件（新文件同键优先），再删旧文件，
            // 不丢任何已缓存翻译。
            NSMutableDictionary *merged =
                [NSMutableDictionary dictionaryWithDictionary:
                    LCReadCacheFile(legacy) ?: @{}];
            [merged addEntriesFromDictionary:LCReadCacheFile(current) ?: @{}];
            NSData *data = [NSJSONSerialization dataWithJSONObject:merged
                                                           options:0 error:nil];
            if (data && [data writeToURL:current atomically:YES]) {
                [files removeItemAtURL:legacy error:nil];
            }
        }
    }
    return current;
}

static NSMutableDictionary<NSString *, NSString *> *LCLoadCache(void) {
    NSDictionary *parsed = LCReadCacheFile(LCCacheFileURL());
    NSMutableDictionary<NSString *, NSString *> *cache =
        [NSMutableDictionary dictionary];
    if ([parsed isKindOfClass:[NSDictionary class]]) {
        // Keep string->string entries only; anything else in the
        // file (corruption, tampering) is dropped, never trusted.
        for (id key in (NSDictionary *)parsed) {
            id value = parsed[key];
            if ([key isKindOfClass:[NSString class]] &&
                [value isKindOfClass:[NSString class]]) {
                cache[key] = value;
            }
        }
    }
    return cache;
}

static void LCSaveCache(NSDictionary<NSString *, NSString *> *cache) {
    NSURL *url = LCCacheFileURL();
    if (!url) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:cache
                                                   options:0 error:nil];
    [data writeToURL:url atomically:YES];
}

NSString *LCUpdaterTranslationCached(NSString *text, NSString *targetLanguage) {
    if (!text.length) {
        return nil;
    }
    NSString *model = LCUpdaterTranslationModel();
    if (!model) {
        return nil;
    }
    NSString *key = LCUpdaterTranslationCacheKey(
        text, LCUpdaterTranslationProvider(), model, targetLanguage);
    return LCTrimmed(LCLoadCache()[key]);
}

void LCUpdaterTranslationClearCache(void) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSURL *current = LCCacheFileURL();
    if (current) [files removeItemAtURL:current error:nil];
    // Also drop the legacy-location v2 file (if migration could not
    // move it) and the unreachable pre-v2 cache file if present.
    NSURL *caches = [files URLsForDirectory:NSCachesDirectory
                                  inDomains:NSUserDomainMask].firstObject;
    if (caches) {
        [files removeItemAtURL:[caches URLByAppendingPathComponent:
            @"LCAppUpdaterTranslationCache.v2.json"] error:nil];
        [files removeItemAtURL:[caches URLByAppendingPathComponent:
            @"LCAppUpdaterTranslationCache.json"] error:nil];
    }
}

static void LCStoreTranslation(NSString *text, NSString *targetLanguage,
                               NSString *provider, NSString *model,
                               NSString *translated) {
    NSMutableDictionary *cache = LCLoadCache();
    cache[LCUpdaterTranslationCacheKey(text, provider, model,
                                       targetLanguage)] = translated;
    while (cache.count > kCacheLimit) {
        [cache removeObjectForKey:cache.allKeys.firstObject];
    }
    LCSaveCache(cache);
}

#pragma mark - Translate

BOOL LCUpdaterTextNeedsTranslation(NSString *text,
                                   NSString *targetLanguage) {
    NSUInteger cjk = 0, latin = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ((c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF) ||
            (c >= 0x3040 && c <= 0x30FF) || (c >= 0xAC00 && c <= 0xD7AF)) {
            cjk++;
        } else if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) {
            latin++;
        }
    }
    if (cjk + latin < 8) {
        return NO;
    }
    BOOL targetChinese = [targetLanguage.lowercaseString
        containsString:@"chinese"];
    // Dominant script already matches the target: nothing to do
    // (e.g. English notes in an English UI must not "translate"
    // into identical English).
    return targetChinese ? (latin > cjk) : (cjk > latin);
}

NSArray<NSString *> *LCUpdaterTranslationChunks(NSString *text,
                                                NSUInteger maxLength) {
    if (!text.length) {
        return @[];
    }
    if (maxLength < 200) {
        maxLength = 200;
    }
    NSMutableArray<NSString *> *chunks = [NSMutableArray array];
    NSString *rest = text;
    while (rest.length > maxLength) {
        NSRange window = NSMakeRange(0, maxLength);
        NSRange cut = [rest rangeOfString:@"\n\n"
                                  options:NSBackwardsSearch range:window];
        if (cut.location == NSNotFound || cut.location < maxLength / 3) {
            cut = [rest rangeOfString:@"\n"
                              options:NSBackwardsSearch range:window];
        }
        if (cut.location == NSNotFound || cut.location < maxLength / 3) {
            cut = [rest rangeOfString:@" "
                              options:NSBackwardsSearch range:window];
        }
        NSUInteger end = (cut.location == NSNotFound ||
                          cut.location < maxLength / 3)
            ? maxLength : cut.location;
        // Never split a surrogate pair.
        if (end > 0 && end < rest.length) {
            unichar c = [rest characterAtIndex:end - 1];
            if (c >= 0xD800 && c <= 0xDBFF) {
                end--;
            }
        }
        NSString *chunk = [[rest substringToIndex:end]
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (chunk.length) {
            [chunks addObject:chunk];
        }
        rest = [[rest substringFromIndex:end]
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    if (rest.length) {
        [chunks addObject:rest];
    }
    return chunks;
}

/// One chat-completions request for a single chunk. A truncated
/// (finish_reason=length) chunk is split in half and retried, so
/// a long changelog is translated completely instead of failing
/// or silently dropping its tail.
static void LCTranslateChunk(NSString *chunk, NSURL *endpoint,
                             NSString *apiKey, NSString *model,
                             NSString *targetLanguage,
                             void (^completion)(NSString *, NSString *)) {
    NSDictionary *body = @{
        @"model": model,
        @"temperature": @0,
        // Generous output budget per chunk; chunks are capped at
        // ~4000 source characters so this never truncates a
        // faithful translation on mainstream providers.
        @"max_tokens": @4096,
        @"messages": @[
            @{@"role": @"system",
              @"content": [NSString stringWithFormat:
                  @"Translate the user's release notes into %@ completely. "
                  @"Translate every sentence; do not omit, summarize, or "
                  @"truncate anything. Preserve Markdown formatting "
                  @"exactly (headings, lists, links, code blocks), "
                  @"version numbers and URLs. Output only the translation.",
                  targetLanguage ?: @"Simplified Chinese"]},
            @{@"role": @"user", @"content": chunk},
        ],
    };
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:endpoint];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 120;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:[@"Bearer " stringByAppendingString:apiKey]
        forHTTPHeaderField:@"Authorization"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body
                                                       options:0 error:nil];
    NSURLSession *session = LCGuardedSession();
    [[session dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *networkError) {
        [session finishTasksAndInvalidate];
        if (networkError) {
            completion(nil, networkError.localizedDescription);
            return;
        }
        NSInteger status = LCHTTPStatus(response);
        NSString *parseError = nil;
        NSString *translated = LCUpdaterTranslationParseResponse(data, &parseError);
        if (!LCIsHTTPSuccess(status)) {
            completion(nil, LCFailureMessage(status, parseError));
            return;
        }
        if (!translated) {
            BOOL truncated = [parseError containsString:@"truncated"];
            if (truncated && chunk.length > 800) {
                NSArray<NSString *> *halves =
                    LCUpdaterTranslationChunks(chunk, chunk.length / 2 + 1);
                if (halves.count > 1) {
                    NSMutableArray<NSString *> *parts =
                        [NSMutableArray array];
                    __block NSUInteger index = 0;
                    __block void (^next)(void);
                    void (^step)(void) = ^{
                        if (index >= halves.count) {
                            completion([parts componentsJoinedByString:@"\n\n"],
                                       nil);
                            return;
                        }
                        LCTranslateChunk(halves[index++], endpoint, apiKey,
                                         model, targetLanguage,
                            ^(NSString *part, NSString *error) {
                            if (!part) {
                                completion(nil, error);
                                return;
                            }
                            [parts addObject:part];
                            next();
                        });
                    };
                    next = step;
                    step();
                    return;
                }
            }
            completion(nil, parseError ?: @"Empty translation");
            return;
        }
        completion(translated, nil);
    }] resume];
}

void LCUpdaterTranslateText(NSString *text, NSString *targetLanguage,
                            void (^completion)(NSString *, NSString *)) {
    void (^finish)(NSString *, NSString *) = ^(NSString *translated,
                                               NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(translated, error);
            }
        });
    };
    if (!text.length) {
        finish(nil, @"Nothing to translate");
        return;
    }
    // Capture provider/base/key/model now: a settings change
    // mid-flight must not pair this key with a different host or
    // cache the result under a different provider/model.
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *base = LCUpdaterTranslationBaseURL();
    NSString *model = LCUpdaterTranslationModel();
    if (!model) {
        finish(nil, @"No model configured");
        return;
    }
    NSString *cached = LCTrimmed(LCLoadCache()[
        LCUpdaterTranslationCacheKey(text, provider, model, targetLanguage)]);
    if (cached) {
        finish(cached, nil);
        return;
    }
    if (!base) {
        finish(nil, @"No API base URL configured");
        return;
    }
    NSString *apiKey = LCUpdaterTranslationAPIKeyRead();
    if (!apiKey) {
        finish(nil, @"No API key configured");
        return;
    }
    NSURL *endpoint = LCUpdaterTranslationEndpoint(base);
    if (!endpoint) {
        finish(nil, @"Invalid API base URL");
        return;
    }
    NSArray<NSString *> *chunks = LCUpdaterTranslationChunks(text, 4000);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    __block NSUInteger index = 0;
    __block void (^next)(void);
    void (^step)(void) = ^{
        if (index >= chunks.count) {
            NSString *translated =
                [parts componentsJoinedByString:@"\n\n"];
            if (!translated.length) {
                finish(nil, @"Empty translation");
                return;
            }
            LCStoreTranslation(text, targetLanguage, provider, model,
                               translated);
            finish(translated, nil);
            return;
        }
        LCTranslateChunk(chunks[index++], endpoint, apiKey, model,
                         targetLanguage,
            ^(NSString *part, NSString *error) {
            if (!part) {
                finish(nil, error);
                return;
            }
            [parts addObject:part];
            next();
        });
    };
    next = step;
    step();
}
