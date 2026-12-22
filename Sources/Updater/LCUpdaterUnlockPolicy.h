// LCAppUpdater — locked (paid) JSON source unlock protocol.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Protocol (verified against a live esign-ecosystem source):
//   manifest:  { unlockURL: "https://host/unlock.php?udid=",
//                payURL: "https://…", apps: [{lock: "1", downloadURL: ""}] }
//   redeem:    GET <unlockURL><UDID>&code=<unlock code>
//              -> {"code":1,"msg":"…成功…"} / {"code":0,"msg":"解锁码不存在"}
//   after redeeming, re-fetching the source with ?udid=<UDID> returns
//   the same apps with downloadURL filled in.
//
// Transport/scope rules: the UDID and unlock code only ever travel
// over HTTPS. A redeem authorizes exactly the configured source URL
// it was redeemed for (scheme/host/port/path/query) — never a
// canonical variant (http, www, proxy-prefixed) of it.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// lock/locked/islock values arrive as "1"/"0", 1/0 or true/false.
BOOL LCUpdaterSourceAppIsLocked(NSDictionary * _Nullable appDictionary);

/// YES only for an https URL with a host: the only transport the
/// UDID / unlock code may use.
BOOL LCUpdaterURLIsHTTPS(NSURL * _Nullable url);

/// A payURL is opened in the browser as-is, so it must be https
/// with a host; any other scheme is refused, never opened.
BOOL LCUpdaterPayURLIsAllowed(NSURL * _Nullable url);

/// Exact unlock authorization identity for a configured source URL:
/// scheme/host/port/path/query as configured (scheme and host
/// case-normalized, default port dropped, www kept, userinfo
/// refused). nil for non-https URLs, which can never be authorized
/// to receive the UDID. Legacy canonical marks (no "unlock:v1:"
/// prefix) are not authorization keys and must be ignored.
NSString * _Nullable LCUpdaterUnlockAuthorizationKey(NSURL * _Nullable url);

/// Build the redeem URL: unlockURL may already end in "udid=" (the
/// common shape), carry other query items, or have no query at all.
/// The UDID and code are strict percent-encoded ('+' included, so a
/// PHP backend cannot decode it as a space). Returns nil when
/// unlockURL is not https or udid/code is unusable.
NSURL * _Nullable LCUpdaterUnlockRedeemURL(NSURL * _Nullable unlockURL,
                                          NSString * _Nullable udid,
                                          NSString * _Nullable code);

/// Set udid=<UDID> on a source URL, replacing any existing udid
/// value (empty or stale) instead of keeping it. The value is strict
/// percent-encoded. Returns the URL unchanged when udid is blank.
NSURL * _Nullable LCUpdaterURLByAppendingUDID(NSURL * _Nullable url,
                                             NSString * _Nullable udid);

/// Redirect guard for requests carrying the UDID / unlock code:
/// an https->http downgrade and any cross-host redirect are refused
/// whenever the original URL carries a udid or code item — the
/// authorization covers exactly the configured host. Other
/// redirects pass.
BOOL LCUpdaterUnlockRedirectIsAllowed(NSURL * _Nullable originalURL,
                                      NSURL * _Nullable redirectURL);

/// Parse a redeem response with its HTTP status. Success requires a
/// 2xx status AND either an explicit success code/flag (1 / "1" /
/// 200 / "ok", possibly nested under data, or
/// success/status/state/result) or — only when neither code nor
/// flag is present — an anchored exact success message ("解锁成功",
/// "ok，解锁成功", "success", …, JSON msg/data or plain text; a
/// separated ok/success/成功 verdict token is allowed). An explicit
/// failure code/flag wins over success wording; negations such as
/// 不成功 / 未成功 / unsuccessful never count. message receives the
/// server msg (or nil) either way.
BOOL LCUpdaterParseUnlockResponseWithStatus(NSData * _Nullable data,
                                            NSInteger statusCode,
                                            NSString * _Nullable * _Nullable message);

/// Status-less convenience (treated as HTTP 200); production redeem
/// must use the status-aware variant.
BOOL LCUpdaterParseUnlockResponse(NSData * _Nullable data,
                                  NSString * _Nullable * _Nullable message);

/// UDID-only recovery proof (upstream 1.5.24): a source payload
/// fetched with ?udid= proves the server already authorized this
/// UDID when every lock-flagged app carries a real http(s)
/// download URL. One open tier / free app proves nothing;
/// a lock-flagged app with an empty download URL proves the
/// opposite. Used before spending a code (already-used codes
/// must not be re-redeemed) and after a failed redeem.
BOOL LCUpdaterUnlockPayloadProvesAuthorized(NSArray * _Nullable rawApps);

/// YES when a source payload carries an unlock entry (top-level or
/// per-app unlockURL spelling) or any lock-flagged app. Used to gate
/// sending the UDID for re-add recovery: a plain source with no
/// unlock entry must never receive the device UDID.
BOOL LCUpdaterSourceDictionaryHasUnlockEntry(NSDictionary * _Nullable source);

/// Source-level recovery proof. The strict form is exactly
/// LCUpdaterUnlockPayloadProvesAuthorized on the apps array and is
/// the only form allowed BEFORE redeeming (it must never talk the
/// client out of sending a code). With allowAllDownloadable, a
/// payload that carries an unlock entry and whose every app already
/// has a download URL also proves authorization — for backends that
/// ship no lock flag at all (empty downloadURL + top-level
/// unlockURL is their locked shape, which the UI treats as locked),
/// the strict proof could never fire and an already-used code was
/// re-sent forever. The lenient form is only for AFTER a failed
/// redeem and for re-add recovery, never for preflight.
BOOL LCUpdaterUnlockPayloadProvesAuthorizedForSource(
    NSDictionary * _Nullable source, BOOL allowAllDownloadable);

NS_ASSUME_NONNULL_END
