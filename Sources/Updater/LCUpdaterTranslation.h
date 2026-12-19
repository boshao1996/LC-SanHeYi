// LCAppUpdater — release-notes translation (user-supplied API key).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Scheme: the user brings their own OpenAI-compatible API key. The
// key lives in the Keychain (service "LCAppUpdater", account
// "TranslationAPIKey.<provider>", AfterFirstUnlockThisDeviceOnly;
// UserDefaults fallback only when the Keychain is unavailable in
// the host process, same as the GitHub token).
//
// Host binding (the key must never reach a host the user did not
// enter it for):
//   * Preset providers (openai/deepseek/qwen) ALWAYS use their
//     preset base URL. Any stored base URL is ignored while a
//     preset is selected, so a config-backup restore (which writes
//     provider/base/model defaults directly) cannot redirect a
//     preset provider's key.
//   * The custom provider uses only the explicitly stored custom
//     base URL. An empty custom base means NO endpoint (nil) —
//     there is never a fallback to api.openai.com.
//   * When a key is written, the effective base ORIGIN at that
//     moment — scheme, host, port and path, normalized — is
//     recorded per provider in UserDefaults
//     (LCAppUpdaterTranslationKeyHost.<provider> — deliberately
//     NOT part of any config-backup whitelist). A key is only
//     returned while the current effective origin still matches
//     the bound origin exactly. Host alone is not enough: a
//     config-backup restore (or a manual edit) that keeps the
//     host but downgrades https->http, moves the port, or points
//     the path elsewhere must not receive the key. Missing/
//     mismatched binding (including a legacy host-only binding)
//     reads as "no key"; the user re-enters the key for the new
//     origin. A key entered before any custom base URL is set
//     stays unusable until re-entered after the base URL exists.
//   * Which store holds the current key is tracked explicitly
//     (LCAppUpdaterTranslationKeyStore.<provider>, also never in
//     a backup): a Keychain write failure falls back to
//     UserDefaults AND marks the fallback authoritative, deleting
//     the old Keychain item, so the stale Keychain copy can never
//     shadow the newer fallback key on read.
//   * Redirects that change host/port or downgrade https->http
//     have the Authorization header stripped before following.
//
// Models are per provider (LCAppUpdaterTranslationModel.<provider>;
// defaults gpt-4o-mini / deepseek-chat / qwen-turbo; custom has no
// default). Translations are cached on disk keyed by
// SHA-256(provider + model + target language + source text), so
// re-opening the same notes never re-bills the user's key, and the
// same model name on two providers never collides. Truncated
// (finish_reason=length) output is an error and is never cached.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Saved API key for the current provider (trimmed), or nil when
/// none is saved OR the key's bound origin does not match the
/// current effective base origin (see origin binding above).
NSString * _Nullable LCUpdaterTranslationAPIKeyRead(void);
/// Save a key for the current provider, binding it to the current
/// effective base origin (nil/empty clears the key, its origin
/// binding, its store marker, and any legacy storage). A key saved
/// while there is no effective base URL (custom provider with no
/// base) is stored unbound and reads back as nil until re-entered
/// once a base URL exists.
void LCUpdaterTranslationAPIKeyWrite(NSString * _Nullable key);

/// Effective OpenAI-compatible base URL: the preset URL for
/// preset providers (stored base ignored), the explicitly stored
/// custom base for the custom provider, or nil when the custom
/// provider has no (valid) base configured. Never falls back to
/// another provider's host.
NSString * _Nullable LCUpdaterTranslationBaseURL(void);
/// Set the base URL. Behaviour:
///   * Empty while a preset is selected: no-op (stays on the
///     preset; any stored custom base is preserved untouched).
///   * Empty while custom is selected: clears the custom base.
///   * A URL equal to the current preset's base while that preset
///     is selected: no-op (stays on the preset, stored custom
///     base preserved).
///   * Any other valid URL while a preset is selected: switches
///     the provider to custom and stores the URL as the custom
///     base (the preset's key stays bound to the preset host and
///     is not sent to the new host).
///   * While custom is selected: stores the URL as the custom
///     base, even if it equals some preset's base.
///   * Invalid URLs (non-http(s), no host, userinfo, query, or
///     fragment) are rejected: no-op, nothing is stored.
void LCUpdaterTranslationSetBaseURL(NSString * _Nullable url);

/// Model for the current provider: the per-provider saved model,
/// else the provider default (openai gpt-4o-mini, deepseek
/// deepseek-chat, qwen qwen-turbo), else nil (custom with no
/// model chosen — translation then fails until one is set).
NSString * _Nullable LCUpdaterTranslationModel(void);
/// Save a model for the current provider only (nil/empty clears
/// the saved value, reverting to the provider default / nil).
void LCUpdaterTranslationSetModel(NSString * _Nullable model);

/// Provider presets: @"openai" / @"deepseek" / @"qwen" / @"custom".
/// Unknown stored values (e.g. from a config-backup restore) read
/// as @"custom"; with nothing stored, a stored base matching a
/// preset derives that preset, any other stored base derives
/// custom, and no stored base defaults to openai. Selecting a
/// provider never rewrites the stored custom base URL; the API
/// key and model are stored per provider so switching providers
/// does not clobber them.
NSString *LCUpdaterTranslationProvider(void);
void LCUpdaterTranslationSetProvider(NSString * _Nullable provider);
/// Preset base URL for a provider, or nil for custom/unknown.
NSString * _Nullable LCUpdaterTranslationProviderBaseURL(NSString * _Nullable provider);

/// Fetch model ids from GET {base}/models with the saved key.
/// Provider/base/key are captured when the call starts. Completion
/// on the main queue; ids sorted, error user-presentable. Fails
/// without a request when there is no effective base URL or no
/// origin-bound key.
void LCUpdaterTranslationFetchModels(
    void (^completion)(NSArray<NSString *> * _Nullable models,
                       NSString * _Nullable errorMessage));

/// Normalized origin a key binds to for a base URL:
/// "scheme://host:port/path" (scheme/host lowercased, default port
/// filled in, trailing slashes stripped), or nil when the base URL
/// is invalid. Two bases share an origin only when scheme, host,
/// port AND path all match.
NSString * _Nullable LCUpdaterTranslationOriginForBaseURL(
    NSString * _Nullable baseURL);

/// Which store a key read must use, given the persisted store
/// marker (@"keychain" / @"fallback" / anything else) and whether
/// a fallback copy exists. An explicit marker wins. With no marker
/// (pre-marker build) a present fallback copy is the newer key —
/// it was only ever written when a Keychain write failed, and a
/// successful Keychain write removed it — so it wins over a stale
/// Keychain item; otherwise the Keychain is authoritative.
NSString *LCUpdaterTranslationAuthoritativeKeyStore(
    NSString * _Nullable marker, BOOL fallbackPresent);

/// Normalized chat-completions endpoint for a base URL (adds
/// /chat/completions unless already present; nil when invalid:
/// non-http(s), no host, or userinfo/query/fragment present).
NSURL * _Nullable LCUpdaterTranslationEndpoint(NSString * _Nullable baseURL);

/// Cache key for a translation (stable across launches; includes
/// the provider so identical model names on different providers
/// do not collide).
NSString *LCUpdaterTranslationCacheKey(NSString *text,
                                       NSString * _Nullable provider,
                                       NSString * _Nullable model,
                                       NSString * _Nullable targetLanguage);

/// Extract translated text from a chat-completions response body;
/// nil + error message when the body is an API error, malformed,
/// empty, or truncated (finish_reason=length). Content may be a
/// string or an array of text parts, which are joined.
NSString * _Nullable LCUpdaterTranslationParseResponse(NSData * _Nullable data,
                                                       NSString * _Nullable * _Nullable errorMessage);

/// Extract sorted model ids from a GET /models response body;
/// nil + error message when the body is an API error or malformed
/// (data must be an array; entries without a string id are
/// skipped, and a body yielding no ids is an error).
NSArray<NSString *> * _Nullable LCUpdaterTranslationParseModels(NSData * _Nullable data,
                                                                NSString * _Nullable * _Nullable errorMessage);

/// Cached translation for text into targetLanguage under the
/// current provider/model, or nil.
NSString * _Nullable LCUpdaterTranslationCached(NSString *text,
                                                NSString * _Nullable targetLanguage);
/// Drop every cached translation.
void LCUpdaterTranslationClearCache(void);

/// Whether text's dominant script differs from the target
/// language (CJK vs Latin heuristic), so auto-translation only
/// fires when it would actually change the language. Short or
/// script-neutral text (versions, URLs) returns NO.
BOOL LCUpdaterTextNeedsTranslation(NSString *text,
                                   NSString * _Nullable targetLanguage);

/// Split text into translation chunks of at most maxLength
/// characters, preferring paragraph/line/space boundaries so no
/// chunk is cut mid-sentence when avoidable. Joining the chunks
/// with a blank line reproduces the content (modulo boundary
/// whitespace).
NSArray<NSString *> *LCUpdaterTranslationChunks(NSString *text,
                                                NSUInteger maxLength);

/// Translate text (cache first). Provider/base/key/model are
/// captured when the call starts, and the result is cached under
/// the captured provider+model even if settings change mid-flight.
/// Completion on the main queue. Errors are user-presentable
/// messages (no base URL / model / key configured, HTTP status,
/// API error text, truncated output); the key is never logged.
void LCUpdaterTranslateText(NSString *text, NSString * _Nullable targetLanguage,
                            void (^completion)(NSString * _Nullable translated,
                                               NSString * _Nullable errorMessage));

NS_ASSUME_NONNULL_END
