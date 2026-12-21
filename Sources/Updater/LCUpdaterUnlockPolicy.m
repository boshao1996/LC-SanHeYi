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
               @"是", @"锁定", @"已锁定", @"需要解锁", @"paid", @"vip"] containsObject:text]) {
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
        @"requiresunlock", @"requires_unlock", @"needpay", @"need_pay",
        @"ispaid", @"is_paid", @"paid", @"isvip", @"vip"]];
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
    // Userinfo is refused outright: an unlock/pay/source URL carrying
    // embedded credentials is never a legitimate manifest entry, and
    // accepting it would leak those credentials to the endpoint and
    // (for a source) silently fail authorization-key derivation.
    return [url.scheme.lowercaseString isEqualToString:@"https"] &&
           url.host.length > 0 && url.user.length == 0 &&
           url.password.length == 0;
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
    NSString *hostForKey = [host containsString:@":"]
        ? [NSString stringWithFormat:@"[%@]", host] : host;
    NSMutableString *key =
        [NSMutableString stringWithFormat:@"unlock:v1:https://%@", hostForKey];
    NSInteger port = components.port.integerValue;
    if (port > 0 && port != 443) {
        [key appendFormat:@":%ld", (long)port];
    }
    NSString *path = components.percentEncodedPath ?: @"";
    // Normalize percent-encoded unreserved characters (%61 -> a) and
    // uppercase remaining hex, and drop trailing slashes: /appstore,
    // /appstore/ and /%61ppstore are the same endpoint, and a user
    // re-adding the source with a trailing slash must not silently
    // lose the unlock authorization (and re-consume a code).
    {
        NSMutableString *norm = [NSMutableString stringWithCapacity:path.length];
        for (NSUInteger i = 0; i < path.length; i++) {
            unichar c = [path characterAtIndex:i];
            if (c == '%' && i + 2 < path.length) {
                NSString *hex = [path substringWithRange:NSMakeRange(i + 1, 2)];
                NSScanner *scan = [NSScanner scannerWithString:hex];
                unsigned int byte = 0;
                if ([scan scanHexInt:&byte] && scan.atEnd) {
                    BOOL unreserved = (byte >= 'A' && byte <= 'Z') ||
                        (byte >= 'a' && byte <= 'z') ||
                        (byte >= '0' && byte <= '9') || byte == '-' ||
                        byte == '.' || byte == '_' || byte == '~';
                    if (unreserved) {
                        [norm appendFormat:@"%c", (char)byte];
                    } else {
                        [norm appendFormat:@"%%%02X", byte];
                    }
                    i += 2;
                    continue;
                }
            }
            [norm appendFormat:@"%C", c];
        }
        path = norm;
        while (path.length > 1 && [path hasSuffix:@"/"]) {
            path = [path substringToIndex:path.length - 1];
        }
    }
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

/// Some manifests template the endpoint as …/{udid}/… or
/// …?u={udid}&c={code} instead of a bare udid= item. Substitute the
/// strict-encoded values; returns nil when no placeholder is present.
static NSURL *LCUpdaterURLBySubstitutingPlaceholders(NSURL *url,
                                                     NSString *udid,
                                                     NSString *code) {
    NSString *absolute = url.absoluteString ?: @"";
    NSString *lower = absolute.lowercaseString;
    BOOL hasUDID = [lower containsString:@"{udid}"] ||
                   [lower containsString:@"%7budid%7d"];
    BOOL hasCode = code.length &&
                   ([lower containsString:@"{code}"] ||
                    [lower containsString:@"%7bcode%7d"]);
    if (!hasUDID && !hasCode) {
        return nil;
    }
    NSMutableString *out = [absolute mutableCopy];
    for (NSString *token in @[@"{udid}", @"{UDID}", @"%7Budid%7D",
                              @"%7BUDID%7D", @"%7budid%7d"]) {
        [out replaceOccurrencesOfString:token
                             withString:LCUpdaterStrictQueryEncode(udid ?: @"")
                                options:0 range:NSMakeRange(0, out.length)];
    }
    if (code.length) {
        for (NSString *token in @[@"{code}", @"{CODE}", @"%7Bcode%7D",
                                  @"%7BCODE%7D", @"%7bcode%7d"]) {
            [out replaceOccurrencesOfString:token
                                 withString:LCUpdaterStrictQueryEncode(code)
                                    options:0 range:NSMakeRange(0, out.length)];
        }
    }
    return [NSURL URLWithString:out];
}

NSURL *LCUpdaterURLByAppendingUDID(NSURL *url, NSString *udid) {
    NSString *trimmed = LCUpdaterTrimmed(udid);
    if (!url || trimmed.length == 0) {
        return url;
    }
    NSURL *templated = LCUpdaterURLBySubstitutingPlaceholders(url, trimmed, nil);
    if (templated) {
        return templated;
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
    NSURL *templated = LCUpdaterURLBySubstitutingPlaceholders(
        unlockURL, trimmedUDID, trimmedCode);
    if (templated &&
        ![templated.absoluteString.lowercaseString containsString:@"{code}"] &&
        ![templated.absoluteString.lowercaseString containsString:@"{udid}"]) {
        return templated;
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
    // The authorization covers exactly the configured source host:
    // a cross-host redirect (www variant, CDN, tracker) must not
    // receive the UDID either, not just the unlock code.
    NSString *fromHost = originalURL.host.lowercaseString ?: @"";
    NSString *toHost = redirectURL.host.lowercaseString ?: @"";
    while ([fromHost hasSuffix:@"."]) {
        fromHost = [fromHost substringToIndex:fromHost.length - 1];
    }
    while ([toHost hasSuffix:@"."]) {
        toHost = [toHost substringToIndex:toHost.length - 1];
    }
    if ([toHost compare:fromHost] != NSOrderedSame) {
        return NO;
    }
    if (redirectURL.user.length || redirectURL.password.length) {
        return NO;
    }
    return YES;
}

static BOOL LCUpdaterUnlockMessageIsNegated(NSString *message) {
    NSString *lower = message.lowercaseString ?: @"";
    for (NSString *negation in @[@"不成功", @"未成功", @"没有成功",
                                 @"失败", @"不存在", @"无效", @"已过期",
                                 @"未解锁", @"没有解锁",
                                 @"unsuccessful", @"not successful",
                                 @"failed", @"failure", @"invalid",
                                 @"expired", @"not unlocked"]) {
        if ([lower containsString:negation]) {
            return YES;
        }
    }
    return NO;
}

/// Anchored exact success messages for msg-only servers: the whole
/// message (trimmed, trailing punctuation stripped) must be one of
/// these, so "不成功" / "unsuccessful" / "解锁码不存在，兑换成功后…"
/// can never slip through as a substring match. A leading/trailing
/// verdict token separated by punctuation is allowed — 91Sign
/// answers "ok，解锁成功", which the bare exact list missed and the
/// UI then titled 解锁失败 over the server's own success text.
static BOOL LCUpdaterUnlockMessageIsExactSuccess(NSString *message) {
    NSString *text = LCUpdaterTrimmed(message) ?: @"";
    while ([text hasPrefix:@"\uFEFF"]) {
        text = [text substringFromIndex:1];
    }
    text = LCUpdaterTrimmed(text) ?: @"";
    if (LCUpdaterUnlockMessageIsNegated(text)) {
        return NO;
    }
    NSCharacterSet *punctuation =
        [NSCharacterSet characterSetWithCharactersInString:@"。.!！~～，,；;：:、 "];
    while (text.length &&
           [punctuation characterIsMember:[text characterAtIndex:text.length - 1]]) {
        text = [text substringToIndex:text.length - 1];
    }
    text = text.lowercaseString;
    NSArray<NSString *> *exact = @[
        @"成功", @"解锁成功", @"兑换成功", @"激活成功", @"操作成功",
        @"已解锁", @"解锁完成", @"兑换完成",
        @"success", @"succeeded", @"successful", @"unlock success",
        @"unlock successful", @"unlocked", @"ok",
    ];
    if ([exact containsObject:text]) {
        return YES;
    }
    // Strip "ok，/success:/成功、" style verdict prefixes (and a
    // trailing ", ok"), requiring a separator so glued words like
    // "ok解锁失败" or "成功解锁失败" never normalize into a match.
    NSCharacterSet *separators =
        [NSCharacterSet characterSetWithCharactersInString:@"，,、；;：:|-—/ \t"];
    BOOL stripped = YES;
    while (stripped && text.length) {
        stripped = NO;
        for (NSString *token in @[@"ok", @"success", @"成功"]) {
            if (text.length > token.length && [text hasPrefix:token] &&
                [separators characterIsMember:[text characterAtIndex:token.length]]) {
                text = [text substringFromIndex:token.length];
                while (text.length &&
                       [separators characterIsMember:[text characterAtIndex:0]]) {
                    text = [text substringFromIndex:1];
                }
                if ([exact containsObject:text]) {
                    return YES;
                }
                stripped = text.length > 0;
                break;
            }
            if (text.length > token.length && [text hasSuffix:token] &&
                [separators characterIsMember:
                    [text characterAtIndex:text.length - token.length - 1]]) {
                text = [text substringToIndex:text.length - token.length];
                while (text.length &&
                       [separators characterIsMember:
                           [text characterAtIndex:text.length - 1]]) {
                    text = [text substringToIndex:text.length - 1];
                }
                if ([exact containsObject:text]) {
                    return YES;
                }
                stripped = text.length > 0;
                break;
            }
        }
    }
    return [exact containsObject:text];
}

BOOL LCUpdaterParseUnlockResponseWithStatus(NSData *data,
                                            NSInteger statusCode,
                                            NSString **message) {
    id json = data.length
        ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
        : nil;
    NSDictionary *dict = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    // Some backends nest the verdict: {"data":{"code":1,"msg":"…"}}.
    NSDictionary *nested = [dict[@"data"] isKindOfClass:[NSDictionary class]]
        ? dict[@"data"] : nil;
    NSString *msg = nil;
    for (NSDictionary *candidate in @[dict ?: @{}, nested ?: @{}]) {
        for (NSString *key in @[@"msg", @"message", @"info", @"error",
                                @"desc", @"description", @"tip"]) {
            if ([candidate[key] isKindOfClass:[NSString class]] &&
                [candidate[key] length]) {
                msg = candidate[key];
                break;
            }
        }
        if (msg.length) break;
    }
    if (!msg.length && [dict[@"data"] isKindOfClass:[NSString class]] &&
        [dict[@"data"] length]) {
        // {"data":"ok，解锁成功"} — verdict carried as a bare string.
        msg = dict[@"data"];
    }
    BOOL success = NO;
    if (statusCode >= 200 && statusCode < 300) {
        if (!dict) {
            // Plain-text verdicts ("解锁成功" / "success") from
            // minimal PHP endpoints: anchored exact match only.
            NSString *text = data.length
                ? [[NSString alloc] initWithData:data
                                        encoding:NSUTF8StringEncoding]
                : nil;
            success = LCUpdaterUnlockMessageIsExactSuccess(text);
            if (!msg.length && text.length && text.length <= 200) {
                msg = LCUpdaterTrimmed(text);
            }
        } else if (LCUpdaterUnlockMessageIsExactSuccess(msg)) {
            // The server's own anchored success wording ("ok，解锁成功")
            // decides even when its code convention differs from the
            // verified esign one (0 / "ok" / status-style backends
            // were titled 解锁失败 over a success message). Negated
            // wording never reaches here (matcher rejects it), and
            // non-anchored text still falls through to code/flag.
            success = YES;
        } else {
            id code = dict[@"code"] ?: nested[@"code"];
            id flag = dict[@"success"] ?: nested[@"success"] ?:
                      dict[@"status"] ?: nested[@"status"] ?:
                      dict[@"state"] ?: nested[@"state"] ?:
                      dict[@"result"] ?: nested[@"result"];
            if (code != nil && ![code isKindOfClass:[NSNull class]]) {
                // An explicit code decides. The verified esign
                // protocol is 1 = success / 0 = failure; 200 is
                // accepted for HTTP-style backends. A fractional
                // number (1.5) never counts, and a negated message
                // overrides even a success code.
                BOOL codeSuccess = NO;
                if ([code isKindOfClass:[NSNumber class]]) {
                    double value = [(NSNumber *)code doubleValue];
                    codeSuccess = value == 1.0 || value == 200.0;
                } else if ([code isKindOfClass:[NSString class]]) {
                    NSString *text = LCUpdaterTrimmed(code).lowercaseString;
                    codeSuccess = [@[@"1", @"200", @"ok", @"success",
                                     @"true", @"yes"] containsObject:text] ||
                                  LCUpdaterUnlockMessageIsExactSuccess(code);
                }
                success = codeSuccess &&
                          !LCUpdaterUnlockMessageIsNegated(msg);
            } else if (flag != nil && ![flag isKindOfClass:[NSNull class]]) {
                BOOL flagSuccess = NO;
                if ([flag isKindOfClass:[NSNumber class]]) {
                    flagSuccess = [(NSNumber *)flag boolValue];
                } else if ([flag isKindOfClass:[NSString class]]) {
                    NSString *text = LCUpdaterTrimmed(flag).lowercaseString;
                    flagSuccess = [@[@"1", @"200", @"true", @"yes", @"y",
                                     @"on", @"ok", @"success"]
                                      containsObject:text] ||
                                  LCUpdaterUnlockMessageIsExactSuccess(flag);
                }
                success = flagSuccess &&
                          !LCUpdaterUnlockMessageIsNegated(msg);
            } else {
                success = LCUpdaterUnlockMessageIsExactSuccess(msg);
            }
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

static BOOL LCUpdaterRawDownloadURLPresent(NSDictionary *dict) {
    for (NSString *key in @[@"downloadURL", @"downloadUrl",
                            @"download_url", @"ipaURL", @"ipaUrl",
                            @"ipa_url"]) {
        id value = dict[key];
        if ([value isKindOfClass:[NSString class]] &&
            [value stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]].length) {
            return YES;
        }
    }
    id versions = dict[@"versions"];
    if ([versions isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)versions) {
            if ([item isKindOfClass:[NSDictionary class]] &&
                LCUpdaterRawDownloadURLPresent((NSDictionary *)item)) {
                return YES;
            }
        }
    }
    return NO;
}

BOOL LCUpdaterUnlockPayloadProvesAuthorized(NSArray *rawApps) {
    if (![rawApps isKindOfClass:[NSArray class]]) {
        return NO;
    }
    for (id item in rawApps) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *dict = (NSDictionary *)item;
        if (LCUpdaterSourceAppIsLocked(dict) &&
            LCUpdaterRawDownloadURLPresent(dict)) {
            return YES;
        }
    }
    return NO;
}
