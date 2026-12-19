// LCAppUpdater — locked (paid) JSON source unlock protocol.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUnlockPolicy.h"

static BOOL LCUpdaterLockValueIsTrue(id value) {
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value boolValue];
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
        if ([@[@"1", @"true", @"yes", @"y", @"on", @"lock", @"locked",
               @"是", @"锁定", @"已锁定", @"需要解锁"] containsObject:text]) {
            return YES;
        }
        // Numeric strings above zero ("2", …) count as locked too;
        // "0" / "false" / "否" stay unlocked.
        NSScanner *scanner = [NSScanner scannerWithString:text];
        double number = 0;
        return [scanner scanDouble:&number] && scanner.atEnd && number > 0;
    }
    return NO;
}

BOOL LCUpdaterSourceAppIsLocked(NSDictionary *appDictionary) {
    if (![appDictionary isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    // Key spelling varies by source backend (lock / isLock / IS_LOCKED /
    // needUnlock …): match case-insensitively, and any true marker wins
    // over a stale false one (lock=0 next to isLocked=1 is still locked;
    // the caller additionally requires an empty downloadURL).
    NSSet<NSString *> *lockKeys = [NSSet setWithArray:@[
        @"lock", @"locked", @"islock", @"is_locked", @"needunlock",
        @"need_unlock", @"unlockrequired", @"unlock_required",
        @"isvip", @"vip"]];
    for (id rawKey in appDictionary) {
        if (![rawKey isKindOfClass:[NSString class]]) continue;
        if ([lockKeys containsObject:[(NSString *)rawKey lowercaseString]] &&
            LCUpdaterLockValueIsTrue(appDictionary[rawKey])) {
            return YES;
        }
    }
    return NO;
}

static NSString *LCUpdaterTrimmed(NSString *value) {
    return [value isKindOfClass:[NSString class]]
        ? [value stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
}

BOOL LCUpdaterURLIsHTTPS(NSURL *url) {
    return [url.scheme.lowercaseString isEqualToString:@"https"] &&
           url.host.length > 0;
}

BOOL LCUpdaterPayURLIsAllowed(NSURL *url) {
    return LCUpdaterURLIsHTTPS(url);
}

NSString *LCUpdaterUnlockAuthorizationKey(NSURL *url) {
    if (!LCUpdaterURLIsHTTPS(url)) {
        return nil;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components || components.percentEncodedUser.length ||
        components.percentEncodedPassword.length) {
        // Userinfo is never part of an authorization identity (and
        // must not be copied into the unlocked-sources list).
        return nil;
    }
    NSString *host = url.host.lowercaseString;
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    if (host.length == 0) {
        return nil;
    }
    NSMutableString *key =
        [NSMutableString stringWithFormat:@"unlock:v1:https://%@", host];
    NSInteger port = components.port.integerValue;
    if (port > 0 && port != 443) {
        [key appendFormat:@":%ld", (long)port];
    }
    NSString *path = components.percentEncodedPath ?: @"";
    [key appendString:path.length ? path : @"/"];
    NSString *query = components.percentEncodedQuery ?: @"";
    if (query.length) {
        [key appendFormat:@"?%@", query];
    }
    return key;
}

/// Strict query-value encoding: only RFC 3986 unreserved characters
/// stay literal. NSURLQueryItem leaves '+' literal, which PHP (the
/// usual unlock.php backend) decodes as a space, corrupting codes
/// and UDIDs that contain it; '&', '=', '#', '%' and friends must
/// not break out of the value either.
static NSString *LCUpdaterStrictQueryEncode(NSString *value) {
    NSData *bytes = [value dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *raw = bytes.bytes;
    NSMutableString *out = [NSMutableString stringWithCapacity:bytes.length];
    for (NSUInteger i = 0; i < bytes.length; i++) {
        unsigned char c = raw[i];
        BOOL unreserved = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                          (c >= '0' && c <= '9') || c == '-' || c == '.' ||
                          c == '_' || c == '~';
        if (unreserved) {
            [out appendFormat:@"%c", c];
        } else {
            [out appendFormat:@"%%%02X", c];
        }
    }
    return out;
}

/// Query string with the named items set to the given (raw) values:
/// existing items keep their order and encoding, a named item's
/// value is replaced (duplicates collapse to the first), missing
/// names append in the order given. Names match case-insensitively
/// after percent-decoding the stored name.
static NSString *LCUpdaterQueryBySettingItems(NSString *query,
                                              NSArray<NSString *> *names,
                                              NSDictionary<NSString *, NSString *> *values) {
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    NSMutableSet<NSString *> *written = [NSMutableSet set];
    for (NSString *item in [query componentsSeparatedByString:@"&"]) {
        if (item.length == 0) {
            continue;
        }
        NSString *rawName = [item componentsSeparatedByString:@"="].firstObject ?: @"";
        NSString *name = [rawName stringByRemovingPercentEncoding] ?: rawName;
        NSString *match = nil;
        for (NSString *candidate in names) {
            if ([name caseInsensitiveCompare:candidate] == NSOrderedSame) {
                match = candidate;
                break;
            }
        }
        if (!match) {
            [items addObject:item];
        } else if (![written containsObject:match]) {
            [written addObject:match];
            [items addObject:[NSString stringWithFormat:@"%@=%@",
                match, LCUpdaterStrictQueryEncode(values[match] ?: @"")]];
        }
        // Later duplicates of a set item are dropped.
    }
    for (NSString *name in names) {
        if (![written containsObject:name]) {
            [items addObject:[NSString stringWithFormat:@"%@=%@",
                name, LCUpdaterStrictQueryEncode(values[name] ?: @"")]];
        }
    }
    return [items componentsJoinedByString:@"&"];
}

static NSURL *LCUpdaterURLBySettingQueryItems(NSURL *url,
                                              NSArray<NSString *> *names,
                                              NSDictionary<NSString *, NSString *> *values) {
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components) {
        return nil;
    }
    NSString *query = LCUpdaterQueryBySettingItems(
        components.percentEncodedQuery ?: @"", names, values);
    // Assemble the string directly instead of assigning
    // percentEncodedQuery: the strict %2B encoding must survive
    // verbatim, not be normalized back to a literal '+'.
    NSString *absolute = url.absoluteString ?: @"";
    NSString *fragment = @"";
    NSRange hash = [absolute rangeOfString:@"#"];
    if (hash.location != NSNotFound) {
        fragment = [absolute substringFromIndex:hash.location];
        absolute = [absolute substringToIndex:hash.location];
    }
    NSRange question = [absolute rangeOfString:@"?"];
    NSString *base = question.location == NSNotFound
        ? absolute : [absolute substringToIndex:question.location];
    return [NSURL URLWithString:
        [NSString stringWithFormat:@"%@?%@%@", base, query, fragment]];
}

NSURL *LCUpdaterURLByAppendingUDID(NSURL *url, NSString *udid) {
    NSString *trimmed = LCUpdaterTrimmed(udid);
    if (!url || trimmed.length == 0) {
        return url;
    }
    // Replace, never keep: an empty or stale udid already in the
    // configured URL must not shadow the stored device UDID.
    return LCUpdaterURLBySettingQueryItems(url, @[@"udid"],
                                           @{@"udid": trimmed}) ?: url;
}

NSURL *LCUpdaterUnlockRedeemURL(NSURL *unlockURL, NSString *udid, NSString *code) {
    NSString *trimmedUDID = LCUpdaterTrimmed(udid);
    NSString *trimmedCode = LCUpdaterTrimmed(code);
    if (!LCUpdaterURLIsHTTPS(unlockURL) || trimmedUDID.length == 0 ||
        trimmedCode.length == 0) {
        // HTTPS only: the UDID and unlock code never travel in clear.
        return nil;
    }
    // Manifest shape "unlock.php?udid=": the empty value is filled;
    // a pre-filled udid/code is replaced by the entered one.
    return LCUpdaterURLBySettingQueryItems(unlockURL, @[@"udid", @"code"],
        @{@"udid": trimmedUDID, @"code": trimmedCode});
}

BOOL LCUpdaterUnlockRedirectIsAllowed(NSURL *originalURL, NSURL *redirectURL) {
    if (!originalURL || !redirectURL) {
        return NO;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:originalURL resolvingAgainstBaseURL:NO];
    BOOL hasUDID = NO;
    BOOL hasCode = NO;
    for (NSURLQueryItem *item in components.queryItems ?: @[]) {
        if ([item.name caseInsensitiveCompare:@"udid"] == NSOrderedSame) {
            hasUDID = YES;
        } else if ([item.name caseInsensitiveCompare:@"code"] == NSOrderedSame) {
            hasCode = YES;
        }
    }
    if (!hasUDID && !hasCode) {
        return YES;
    }
    if (!LCUpdaterURLIsHTTPS(redirectURL)) {
        return NO;
    }
    if (hasCode &&
        [redirectURL.host.lowercaseString
            compare:originalURL.host.lowercaseString ?: @"" ] != NSOrderedSame) {
        return NO;
    }
    return YES;
}

static BOOL LCUpdaterUnlockMessageIsNegated(NSString *message) {
    NSString *lower = message.lowercaseString ?: @"";
    for (NSString *negation in @[@"不成功", @"未成功", @"没有成功",
                                 @"解锁失败", @"兑换失败", @"激活失败",
                                 @"unsuccessful", @"not successful",
                                 @"failed", @"failure"]) {
        if ([lower containsString:negation]) {
            return YES;
        }
    }
    return NO;
}

/// Anchored exact success messages for msg-only servers: the whole
/// message (trimmed, trailing punctuation stripped) must be one of
/// these, so "不成功" / "unsuccessful" / "解锁码不存在，兑换成功后…"
/// can never slip through as a substring match.
static BOOL LCUpdaterUnlockMessageIsExactSuccess(NSString *message) {
    NSString *text = LCUpdaterTrimmed(message) ?: @"";
    NSCharacterSet *punctuation =
        [NSCharacterSet characterSetWithCharactersInString:@"。.!！~～ "];
    while (text.length &&
           [punctuation characterIsMember:[text characterAtIndex:text.length - 1]]) {
        text = [text substringToIndex:text.length - 1];
    }
    text = text.lowercaseString;
    return [@[
        @"成功", @"解锁成功", @"兑换成功", @"激活成功", @"操作成功",
        @"已解锁", @"解锁完成", @"兑换完成",
        @"success", @"succeeded", @"successful", @"unlock success",
        @"unlock successful", @"unlocked", @"ok",
    ] containsObject:text];
}

BOOL LCUpdaterParseUnlockResponseWithStatus(NSData *data,
                                            NSInteger statusCode,
                                            NSString **message) {
    id json = data.length
        ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
        : nil;
    NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    NSString *msg = [dict[@"msg"] isKindOfClass:[NSString class]] ? dict[@"msg"] : nil;
    if (msg.length == 0) {
        msg = [dict[@"message"] isKindOfClass:[NSString class]] ? dict[@"message"] : nil;
    }
    BOOL success = NO;
    if (statusCode >= 200 && statusCode < 300 && dict) {
        id code = dict[@"code"];
        if (code != nil && ![code isKindOfClass:[NSNull class]]) {
            // An explicit code decides: only 1 / "1" succeeds, and a
            // negated message overrides even that contradiction.
            BOOL codeSuccess = NO;
            if ([code isKindOfClass:[NSNumber class]]) {
                codeSuccess = [(NSNumber *)code integerValue] == 1;
            } else if ([code isKindOfClass:[NSString class]]) {
                codeSuccess = [LCUpdaterTrimmed(code) isEqualToString:@"1"];
            }
            success = codeSuccess && !LCUpdaterUnlockMessageIsNegated(msg);
        } else {
            success = LCUpdaterUnlockMessageIsExactSuccess(msg);
        }
    }
    if (message) {
        *message = msg.length ? msg : nil;
    }
    return success;
}

BOOL LCUpdaterParseUnlockResponse(NSData *data, NSString **message) {
    return LCUpdaterParseUnlockResponseWithStatus(data, 200, message);
}
