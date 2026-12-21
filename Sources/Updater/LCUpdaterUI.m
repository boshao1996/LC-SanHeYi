// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUI.h"
#import "LCATGlassAlert.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterService.h"
#import "LCDownloadProgressUI.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCOrbitStorage.h"
#import "LCATGlassAndDecor.h"
#import "LCATThemeModel.h"

// 由网格模块提供：合并后更新通道统一由 LCStrengthen 负责。
extern NSString *LCStrengthenCurrentVersion(void);
#import "LCUpdaterTweaks.h"
#import "LCUpdaterNotifications.h"
#import "LCUpdaterTranslation.h"
#import "LCUpdaterUnlockPolicy.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <ImageIO/ImageIO.h>

// Entries since 1.5.18: the sources grid overlay (LCUpdaterSourceGrid.m)
// plus the long-press tab-bar fallback. No floating pill on the Apps page.

#pragma mark - Helpers

void LCUpdaterMaybeTranslateText(NSString *text,
                                 void (^completion)(NSString *translated)) {
    if (!text.length || !completion) return;
    NSString *target = LCUpdaterUsesEnglish() ? @"en" : @"zh";
    if (!LCUpdaterTranslationAPIKeyRead().length ||
        !LCUpdaterTextNeedsTranslation(text, target)) return;
    NSString *cached = LCUpdaterTranslationCached(text, target);
    if (cached.length) { completion(cached); return; }
    LCUpdaterTranslateText(text, target,
        ^(NSString *translated, NSString *errorMessage) {
            (void)errorMessage;
            if (translated.length) completion(translated);
        });
}

/// Topmost presented controller under host, or nil when host is
/// not in a window / is mid-dismissal. Presenting on a host that
/// already presents something silently drops the alert (and its
/// completion), which read as "tap 解锁, nothing happens".
static UIViewController *LCUpdaterUnlockPresenter(UIViewController *host) {
    if (!host || !host.view.window || host.isBeingDismissed) {
        return nil;
    }
    UIViewController *top = host;
    while (top.presentedViewController &&
           !top.presentedViewController.isBeingDismissed) {
        top = top.presentedViewController;
    }
    return top;
}

void LCUpdaterPresentUnlock(UIViewController *host, NSString *appName,
                            NSURL *unlockURL, NSURL *payURL,
                            NSURL *sourceURL,
                            void (^completion)(BOOL success)) {
    UIViewController *presenter = LCUpdaterUnlockPresenter(host);
    if (!presenter ||
        [NSStringFromClass([presenter class]) hasPrefix:@"LCATGlassAlert"]) {
        // Already showing an alert (double-tap) or host is gone.
        if (completion) completion(NO);
        return;
    }
    if (!LCUpdaterURLIsHTTPS(unlockURL)) {
        // Marker-only locked apps may carry just a purchase link:
        // offer it instead of a dead-end HTTPS error.
        LCATGlassAlertController *fail = [LCATGlassAlertController
            alertControllerWithTitle:LCLocalized(@"解锁失败，请检查解锁码后重试。")
            message:LCLocalized(@"解锁需要 HTTPS 地址。")
            preferredStyle:LCATGlassAlertStyleAlert];
        if (LCUpdaterPayURLIsAllowed(payURL)) {
            [fail addAction:[LCATGlassAlertAction
                actionWithTitle:LCLocalized(@"购买解锁码")
                style:LCATGlassAlertActionStyleDefault
                handler:^(__unused LCATGlassAlertAction *action) {
                    [UIApplication.sharedApplication openURL:payURL
                        options:@{} completionHandler:nil];
                }]];
        }
        [fail addAction:[LCATGlassAlertAction
            actionWithTitle:LCLocalized(@"好")
            style:LCATGlassAlertActionStyleDefault handler:nil]];
        [presenter presentViewController:fail animated:YES completion:nil];
        if (completion) completion(NO);
        return;
    }
    LCATGlassAlertController *alert = [LCATGlassAlertController
        alertControllerWithTitle:appName.length
            ? [NSString stringWithFormat:@"%@ · %@", LCLocalized(@"解锁"), appName]
            : LCLocalized(@"解锁应用")
        message:LCLocalized(@"输入 UDID 和解锁码兑换，成功后刷新源并可直接安装。UDID 只会通过 HTTPS 发给这个源。")
        preferredStyle:LCATGlassAlertStyleAlert];
    NSString *storedUDID = [[LCUpdaterService sharedService]
        deviceUDIDForSourceURL:sourceURL];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"UDID";
        field.text = storedUDID;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = LCLocalized(@"解锁码");
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak UIViewController *weakHost = host;
    if (LCUpdaterPayURLIsAllowed(payURL)) {
        [alert addAction:[LCATGlassAlertAction
            actionWithTitle:LCLocalized(@"购买解锁码")
            style:LCATGlassAlertActionStyleDefault
            handler:^(__unused LCATGlassAlertAction *action) {
                [UIApplication.sharedApplication openURL:payURL
                    options:@{} completionHandler:nil];
                if (completion) completion(NO);
            }]];
    }
    [alert addAction:[LCATGlassAlertAction
        actionWithTitle:LCLocalized(@"取消")
        style:LCATGlassAlertActionStyleCancel
        handler:^(__unused LCATGlassAlertAction *action) {
            if (completion) completion(NO);
        }]];
    __weak LCATGlassAlertController *weakAlert = alert;
    LCATGlassAlertAction *redeem = [LCATGlassAlertAction
        actionWithTitle:LCLocalized(@"兑换")
        style:LCATGlassAlertActionStyleDefault
        handler:^(__unused LCATGlassAlertAction *action) {
            LCATGlassAlertController *strongAlert = weakAlert;
            NSString *udid = strongAlert.textFields.count > 0
                ? strongAlert.textFields[0].text : @"";
            NSString *code = strongAlert.textFields.count > 1
                ? strongAlert.textFields[1].text : @"";
            // Immediate feedback: redeem = UDID proof fetch +
            // redeem request (+ proof again on failure) + source
            // refresh, which on a slow source is tens of seconds.
            // Without a wait alert the input alert just vanished
            // and the submit read as "没反应".
            LCATGlassAlertController *wait = [LCATGlassAlertController
                alertControllerWithTitle:LCLocalized(@"解锁")
                message:LCLocalized(@"正在兑换，请稍候。")
                preferredStyle:LCATGlassAlertStyleAlert];
            wait.showsActivityIndicator = YES;
            UIViewController *waitPresenter =
                LCUpdaterUnlockPresenter(weakHost) ?:
                LCUpdaterUnlockPresenter(LCUpdaterHostTopViewController());
            if (waitPresenter) {
                [waitPresenter presentViewController:wait
                                            animated:YES completion:nil];
            }
            // Result must always surface: dismiss the wait alert
            // first, then present on the topmost controller
            // (host may be gone by the time a slow redeem ends;
            // previously the result was silently dropped then,
            // and a clean success never showed a popup at all).
            __block BOOL unlockResultShown = NO;
            void (^showResult)(NSString *, NSString *) =
                ^(NSString *title, NSString *message) {
                if (unlockResultShown) return;
                unlockResultShown = YES;
                void (^present)(void) = ^{
                    UIViewController *presenter =
                        LCUpdaterUnlockPresenter(weakHost) ?:
                        LCUpdaterUnlockPresenter(
                            LCUpdaterHostTopViewController());
                    if (!presenter) return;
                    LCATGlassAlertController *result =
                        [LCATGlassAlertController
                            alertControllerWithTitle:title
                            message:message
                            preferredStyle:LCATGlassAlertStyleAlert];
                    [result addAction:[LCATGlassAlertAction
                        actionWithTitle:LCLocalized(@"好")
                        style:LCATGlassAlertActionStyleDefault
                        handler:nil]];
                    [presenter presentViewController:result
                                            animated:YES completion:nil];
                };
                if (wait.presentingViewController) {
                    [wait dismissViewControllerAnimated:YES
                                             completion:present];
                } else {
                    present();
                }
            };
            // Watchdog: whatever stage stalls (proof / redeem /
            // refresh-all), a result popup lands by ~100s saying
            // so, instead of an endless spinner. Late completions
            // are ignored by the unlockResultShown guard.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(100 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                showResult(LCLocalized(@"解锁失败，请检查解锁码后重试。"),
                    LCLocalized(@"兑换超时（已等约 100 秒），解锁码可能已生效，请稍后刷新源查看按钮状态。"));
            });
            [[LCUpdaterService sharedService]
                redeemUnlockCode:code udid:udid
                       unlockURL:unlockURL sourceURL:sourceURL
                      completion:^(BOOL success, NSString *message) {
                if (!success) {
                    showResult(
                        LCLocalized(@"解锁失败，请检查解锁码后重试。"),
                        message);
                    if (completion) completion(NO);
                    return;
                }
                wait.message = LCLocalized(@"正在刷新源…");
                [[LCUpdaterService sharedService]
                    refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
                    [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
                    [[NSNotificationCenter defaultCenter]
                        postNotificationName:LCUpdaterSnapshotDidRefreshNotification
                                      object:snapshot];
                    // Redeem succeeded but the refreshed source
                    // still returns no download links (server
                    // delay, UDID mismatch, source error): say so
                    // instead of silently leaving red 解锁 buttons
                    // that read as "the code did nothing".
                    LCSourceStatus *status = nil;
                    for (LCSourceStatus *item in snapshot.jsonStatuses ?: @[]) {
                        if ([item.url.absoluteString
                                isEqualToString:sourceURL.absoluteString]) {
                            status = item;
                            break;
                        }
                    }
                    BOOL anyLocked = NO;
                    for (LCSourceApp *app in status.apps ?: @[]) {
                        if (app.locked) anyLocked = YES;
                    }
                    if (!status || anyLocked || status.apps.count == 0 ||
                        status.errorMessage.length) {
                        showResult(LCLocalized(@"解锁成功"),
                            status.errorMessage.length
                                ? status.errorMessage
                                : LCLocalized(@"兑换成功，但源仍未返回下载地址，请稍后刷新源。"));
                    } else {
                        showResult(LCLocalized(@"解锁成功"),
                                   LCLocalized(@"已解锁。"));
                    }
                    if (completion) completion(YES);
                }];
            }];
        }];
    [alert addAction:redeem];
    alert.preferredAction = redeem;
    [presenter presentViewController:alert animated:YES completion:nil];
}

static const void *kLCVersionAssocKey = &kLCVersionAssocKey;

static NSString *LCFormatDate(NSDate *date) {
    if (!date) {
        return nil;
    }
    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = [NSLocale localeWithLocaleIdentifier:LCUpdaterUsesEnglish() ? @"en_US" : @"zh_CN"];
        fmt.dateStyle = NSDateFormatterMediumStyle;
        fmt.timeStyle = NSDateFormatterNoStyle;
    });
    return [fmt stringFromDate:date];
}

static NSString *LCFormatSize(NSNumber *size) {
    if (!size) {
        return nil;
    }
    return [NSByteCountFormatter stringFromByteCount:size.longLongValue countStyle:NSByteCountFormatterCountStyleFile];
}

/// 1.5.1: exact refresh time with seconds — "11月30日 11:02:33" /
/// "Nov 30, 11:02:33 AM". LCFormatDate (date only) stays untouched
/// for release dates.
static NSString *LCFormatRefreshDateTime(NSDate *date) {
    if (!date) { return nil; }
    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSLocale *locale = [NSLocale localeWithLocaleIdentifier:LCUpdaterUsesEnglish() ? @"en_US" : @"zh_CN"];
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = locale;
        fmt.dateFormat = [NSDateFormatter dateFormatFromTemplate:@"MMM d HH:mm:ss" options:0 locale:locale];
    });
    return [fmt stringFromDate:date];
}

/// 1.5.1: relative elapsed time with minutes and seconds — "25秒前",
/// "3分12秒前", "2小时15分前", "3天前" / "25s ago", "3m 12s ago", ...
static NSString *LCFormatRelativeAgo(NSDate *date) {
    if (!date) { return nil; }
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSinceDate:date];
    if (elapsed < 0) { elapsed = 0; }
    if (elapsed < 60) {
        return LCLocalizedFormat(@"%lu秒前", (unsigned long)elapsed);
    }
    if (elapsed < 3600) {
        NSUInteger minutes = (NSUInteger)(elapsed / 60);
        NSUInteger seconds = (NSUInteger)elapsed % 60;
        return LCLocalizedFormat(@"%lu分%lu秒前", (unsigned long)minutes, (unsigned long)seconds);
    }
    if (elapsed < 86400) {
        NSUInteger hours = (NSUInteger)(elapsed / 3600);
        NSUInteger minutes = ((NSUInteger)elapsed % 3600) / 60;
        return LCLocalizedFormat(@"%lu小时%lu分前", (unsigned long)hours, (unsigned long)minutes);
    }
    NSUInteger days = (NSUInteger)(elapsed / 86400);
    return LCLocalizedFormat(@"%lu天前", (unsigned long)days);
}

/// 1.5.1: "11月30日 11:02:33（3分12秒前）" — exact time first, relative second.
static NSString *LCFormatRefreshText(NSDate *date) {
    if (!date) { return nil; }
    NSString *exact = LCFormatRefreshDateTime(date);
    NSString *ago = LCFormatRelativeAgo(date);
    if (exact.length && ago.length) {
        return [NSString stringWithFormat:@"%@（%@）", exact, ago];
    }
    return exact ?: ago;
}

// Haptics: light impact for taps/drag-snaps, notification for completed work.
static void LCUpdaterLightHaptic(void) {
    if (@available(iOS 10.0, *)) {
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [gen prepare];
        [gen impactOccurred];
    }
}
static void LCUpdaterNotifyHaptic(BOOL success) {
    if (@available(iOS 10.0, *)) {
        UINotificationFeedbackGenerator *gen = [[UINotificationFeedbackGenerator alloc] init];
        [gen prepare];
        [gen notificationOccurred:success ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
    }
}

// First line of release notes, for list rows: no newlines, truncated.
static NSString *LCUpdaterFirstLineOfNotes(NSString *notes) {
    NSString *text = [(notes ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) { return nil; }
    NSRange nl = [text rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]];
    if (nl.location != NSNotFound) { text = [text substringToIndex:nl.location]; }
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (text.length > 80) { text = [[text substringToIndex:80] stringByAppendingString:@"\u2026"]; }
    return text.length ? text : nil;
}

// First few content lines of release notes, for alert excerpts: the
// full text lives behind "View Full Notes", so the alert only needs a
// taste — 3 items max, 300 chars max. Heading lines (更新内容 etc.)
// don't count toward the 3, otherwise the excerpt shows only 2 items;
// a trailing ……等N项 says how much more the full notes hold. Counting
// stops at a 功能总览 heading so old releases don't inflate N.
static NSString *LCUpdaterFirstLinesOfNotes(NSString *notes, NSUInteger maxLines) {
    NSString *text = [(notes ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0 || maxLines == 0) { return nil; }
    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    NSUInteger total = 0;
    for (NSString *line in lines) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length == 0) { continue; }
        NSString *bare = trimmed;
        while ([bare hasPrefix:@"#"]) { bare = [bare substringFromIndex:1]; }
        bare = [bare stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        while ([bare hasSuffix:@"："] || [bare hasSuffix:@":"]) {
            bare = [bare substringToIndex:bare.length - 1];
        }
        if ([bare isEqualToString:@"功能总览"]) { break; }
        BOOL heading = [trimmed hasPrefix:@"#"] ||
            [@[@"更新内容", @"更新说明", @"本版更新", @"What's Changed",
               @"What’s Changed", @"Changes", @"Features", @"Fixes"]
                containsObject:bare];
        if (heading) { continue; }
        total++;
        if (kept.count < maxLines) { [kept addObject:trimmed]; }
    }
    if (kept.count == 0) { return nil; }
    NSString *out = [kept componentsJoinedByString:@"\n"];
    if (total > kept.count) {
        out = [out stringByAppendingFormat:@"\n\u2026\u2026等 %lu 项",
               (unsigned long)total];
    }
    if (out.length > 300) { out = [[out substringToIndex:300] stringByAppendingString:@"\u2026"]; }
    return out.length ? out : nil;
}

// Pending install queue (Update All) with automatic chaining.
// One confirmation queues the whole batch; installs are handed to
// LiveContainer one at a time and the next starts by itself once the
// current one lands — no per-item confirmation, no trip back into the
// plugin. The plugin runs inside the host process, so a lightweight
// watcher can observe completion two ways:
//   1. the installed app's version on disk flips to the target version
//      (scanInstalledApps reads Info.plist, the same source the update
//      list uses), and
//   2. the host install UI (any presented sheet/alert) goes away.
// Success = version flipped AND (install UI gone OR a settle grace
// elapsed, in case LC keeps a success alert up). Failure = install UI
// came and went with the version unchanged (cancelled/failed), or a
// generous per-item timeout: the chain stops, the item goes back to
// the head of the queue, and the user is told — it never retries in a
// loop and never re-hands an item it already handed over.
// State is persisted (queue + active item + auto flag) so a host
// restart mid-batch resumes instead of stranding the queue.
static NSString * const kPendingInstallQueueKey = @"LCAppUpdaterPendingInstallQueue";
static NSString * const kActiveInstallKey = @"LCAppUpdaterActiveInstall";
static NSString * const kAutoInstallChainKey = @"LCAppUpdaterAutoInstallChain";
static void LCUpdaterChainLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void LCUpdaterChainLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[LCUpdaterChain] %@", message);
}
// One queue slot per app: bundle ID when known, display name for legacy
// entries written before the bundle field existed. Identity used to be
// bundle|url, so the same app queued again with a newer download URL
// stacked a second entry — banner said 3 while only 2 could update.
static NSString *LCUpdaterInstallEntryKey(NSDictionary *entry) {
    NSString *bundle = LCSafeString(entry[@"bundle"]);
    if (bundle.length) { return [@"bundle:" stringByAppendingString:bundle]; }
    return [@"name:" stringByAppendingString:LCSafeString(entry[@"name"]) ?: @""];
}
static NSArray<NSDictionary *> *LCUpdaterPendingInstallQueue(void) {
    NSArray *stored = [[NSUserDefaults standardUserDefaults] arrayForKey:kPendingInstallQueueKey];
    // Migration cleanup on every read: drop malformed entries and
    // collapse duplicates per app, keeping the LAST (newest) entry.
    NSMutableArray *out = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *indexByKey = [NSMutableDictionary dictionary];
    for (id item in stored ?: @[]) {
        NSDictionary *d = LCSafeDictionary(item);
        if (!d || !LCSafeString(d[@"url"]).length) { continue; }
        NSString *key = LCUpdaterInstallEntryKey(d);
        NSNumber *existing = indexByKey[key];
        if (existing) {
            out[existing.unsignedIntegerValue] = d;
        } else {
            indexByKey[key] = @(out.count);
            [out addObject:d];
        }
    }
    if (out.count != (stored ?: @[]).count) {
        LCUpdaterChainLog(@"queue normalized %lu -> %lu entries",
                          (unsigned long)(stored ?: @[]).count, (unsigned long)out.count);
    }
    return out;
}
static void LCUpdaterSavePendingInstallQueue(NSArray<NSDictionary *> *queue) {
    [[NSUserDefaults standardUserDefaults] setObject:queue ?: @[] forKey:kPendingInstallQueueKey];
}
static NSDictionary *LCUpdaterActiveInstall(void) {
    NSDictionary *d = LCSafeDictionary([[NSUserDefaults standardUserDefaults] dictionaryForKey:kActiveInstallKey]);
    return (d && LCSafeString(d[@"url"]).length) ? d : nil;
}
static void LCUpdaterSaveActiveInstall(NSDictionary *entry) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (entry) { [defaults setObject:entry forKey:kActiveInstallKey]; }
    else { [defaults removeObjectForKey:kActiveInstallKey]; }
}
static BOOL LCUpdaterAutoInstallChainActive(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kAutoInstallChainKey];
}
static void LCUpdaterSetAutoInstallChainActive(BOOL active) {
    [[NSUserDefaults standardUserDefaults] setBool:active forKey:kAutoInstallChainKey];
}
// Update All confirms the CURRENT batch: the queue becomes exactly
// that batch (deduped per app, minus the one already installing).
// Appending to whatever a previous batch left behind is how stale
// entries stacked up and the banner count drifted from the list.
static void LCUpdaterEnqueuePendingInstalls(NSArray<NSDictionary *> *items) {
    NSUInteger stale = LCUpdaterPendingInstallQueue().count;
    NSMutableArray *queue = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSDictionary *active = LCUpdaterActiveInstall();
    if (active) { [seen addObject:LCUpdaterInstallEntryKey(active)]; }
    for (NSDictionary *entry in items) {
        NSString *key = LCUpdaterInstallEntryKey(entry);
        if ([seen containsObject:key]) { continue; }
        [seen addObject:key];
        [queue addObject:entry];
    }
    LCUpdaterChainLog(@"enqueue batch %lu (replaced %lu stale queued)",
                      (unsigned long)queue.count, (unsigned long)stale);
    LCUpdaterSavePendingInstallQueue(queue);
}
static NSDictionary *LCUpdaterPopNextPendingInstall(void) {
    NSMutableArray *queue = [LCUpdaterPendingInstallQueue() mutableCopy];
    if (queue.count == 0) { return nil; }
    NSDictionary *next = queue.firstObject;
    [queue removeObjectAtIndex:0];
    LCUpdaterSavePendingInstallQueue(queue);
    return next;
}
static NSDictionary *LCUpdaterPendingInstallDict(NSString *name, NSString *bundle, NSString *from, NSString *to, NSURL *url) {
    if (!url) { return nil; }
    return @{@"name": name ?: @"", @"bundle": bundle ?: @"", @"from": from ?: @"",
             @"to": to ?: @"", @"url": url.absoluteString, @"attempts": @0};
}

static void LCDismissAndInstallApp(UIViewController *from, NSURL *url, NSString *bundleID, NSString *name, NSURL *iconURL, NSString *version);
static void LCUpdaterChainEnsureWatcher(void);
void LCUpdaterResumeAutoInstallChainIfNeeded(void);
static NSTimer *LCUpdaterChainTimer = nil;
static NSDate *LCUpdaterChainFlipDate = nil;
static NSDate *LCUpdaterChainBusyGoneDate = nil;
static BOOL LCUpdaterChainSawBusyUI = NO;
static NSUInteger LCUpdaterChainCompletedCount = 0;

static BOOL LCUpdaterHostInstallUIBusy(void) {
    UIViewController *top = LCUpdaterHostTopViewController();
    if (!top) { return NO; }
    // Our own glass alerts (incl. the Update All confirmation whose
    // handler runs while it is still topmost) are not host install UI;
    // counting them as busy wedged the chain: the stale active item
    // could never be released and every tap silently no-oped.
    if ([top isKindOfClass:[LCATGlassAlertController class]]) { return NO; }
    if ([top isKindOfClass:[UIAlertController class]]) { return YES; }
    // Our own manager UI reopened mid-chain is not the host installing.
    if ([NSStringFromClass([top class]) hasPrefix:@"LCUpdater"]) { return NO; }
    // Any presented controller while the plugin itself is dismissed is
    // the host's install sheet/progress (or an alert on top of it).
    return top.presentingViewController != nil;
}
static NSString *LCUpdaterInstalledVersionForEntry(NSDictionary *entry) {
    NSString *bundle = LCSafeString(entry[@"bundle"]);
    NSString *name = LCSafeString(entry[@"name"]);
    for (LCInstalledApp *app in [[LCUpdaterService sharedService] scanInstalledApps]) {
        if (bundle.length && [app.bundleIdentifier isEqualToString:bundle]) { return app.version; }
        if (!bundle.length && name.length && [app.displayName isEqualToString:name]) { return app.version; }
    }
    return nil;
}
static BOOL LCUpdaterEntryVersionLanded(NSDictionary *entry) {
    NSString *installed = LCUpdaterInstalledVersionForEntry(entry);
    NSString *to = LCSafeString(entry[@"to"]);
    if (!installed.length || !to.length) { return NO; }
    if (LCVersionsAreComparable(installed, to)) {
        return !LCVersionIsOlder(installed, nil, to, nil);
    }
    return [installed isEqualToString:to];
}
static void LCUpdaterChainStopWatcher(void) {
    [LCUpdaterChainTimer invalidate];
    LCUpdaterChainTimer = nil;
    LCUpdaterChainFlipDate = nil;
    LCUpdaterChainBusyGoneDate = nil;
    LCUpdaterChainSawBusyUI = NO;
}
// Reconcile persisted queue/active against the update list the user
// actually sees: entries whose app is no longer updatable are dropped,
// survivors are refreshed from the live match (newest URL/version), one
// slot per app. Runs on every snapshot regardless of chain state —
// skipping it while the chain flag was stuck on is what let a phantom
// third entry survive next to 2 real updates.
static void LCUpdaterReconcileInstallQueueWithSnapshot(LCUpdaterSnapshot *snapshot) {
    if (!snapshot) { return; }
    NSArray<LCAppUpdateMatch *> *updates = snapshot.updates ?: @[];
    // A refresh where every source failed yields an empty list that
    // proves nothing; keep the queue rather than wiping a real batch.
    if (updates.count == 0 && LCUpdaterPendingInstallQueue().count > 0) {
        BOOL anyError = NO;
        for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
            if (status.errorMessage.length) { anyError = YES; break; }
        }
        if (!anyError) {
            for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
                if (status.errorMessage.length) { anyError = YES; break; }
            }
        }
        if (anyError) {
            LCUpdaterChainLog(@"reconcile skipped: empty updates with source errors");
            return;
        }
    }
    NSMutableDictionary<NSString *, LCAppUpdateMatch *> *matchByKey = [NSMutableDictionary dictionary];
    for (LCAppUpdateMatch *match in updates) {
        NSString *bundle = match.installed.bundleIdentifier;
        if (bundle.length) { matchByKey[[@"bundle:" stringByAppendingString:bundle]] = match; }
        NSString *name = match.installed.displayName;
        if (name.length && !matchByKey[[@"name:" stringByAppendingString:name]]) {
            matchByKey[[@"name:" stringByAppendingString:name]] = match;
        }
    }
    NSDictionary * (^refreshed)(NSDictionary *) = ^NSDictionary *(NSDictionary *entry) {
        LCAppUpdateMatch *match = matchByKey[LCUpdaterInstallEntryKey(entry)];
        if (!match) {
            // Legacy name-only entry for an app that now has a bundle ID.
            NSString *name = LCSafeString(entry[@"name"]);
            if (name.length) { match = matchByKey[[@"name:" stringByAppendingString:name]]; }
        }
        if (!match) { return nil; }
        NSDictionary *fresh = LCUpdaterPendingInstallDict(match.installed.displayName,
                                                          match.installed.bundleIdentifier,
                                                          match.installed.version,
                                                          match.sourceApp.latestVersion.displayVersion,
                                                          match.sourceApp.latestVersion.downloadURL);
        if (!fresh) { return nil; }
        NSMutableDictionary *merged = [fresh mutableCopy];
        merged[@"attempts"] = entry[@"attempts"] ?: @0;
        if (entry[@"startedAt"]) { merged[@"startedAt"] = entry[@"startedAt"]; }
        return merged;
    };
    NSMutableArray *kept = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSDictionary *entry in LCUpdaterPendingInstallQueue()) {
        NSDictionary *fresh = refreshed(entry);
        if (!fresh) {
            LCUpdaterChainLog(@"reconcile drop queued %@ (not in update list)",
                              LCSafeString(entry[@"name"]) ?: @"?");
            continue;
        }
        NSString *key = LCUpdaterInstallEntryKey(fresh);
        if ([seen containsObject:key]) { continue; }
        [seen addObject:key];
        [kept addObject:fresh];
    }
    NSDictionary *active = LCUpdaterActiveInstall();
    if (active) {
        NSDictionary *fresh = refreshed(active);
        if (!fresh || LCUpdaterEntryVersionLanded(active)) {
            LCUpdaterChainLog(@"reconcile clear active %@ (%@)",
                              LCSafeString(active[@"name"]) ?: @"?",
                              fresh ? @"already landed" : @"not in update list");
            LCUpdaterSaveActiveInstall(nil);
            active = nil;
        } else {
            LCUpdaterSaveActiveInstall(fresh);
            // The active app must not also sit in the queue.
            NSString *activeKey = LCUpdaterInstallEntryKey(fresh);
            [kept filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *entry, __unused NSDictionary *bindings) {
                return ![LCUpdaterInstallEntryKey(entry) isEqualToString:activeKey];
            }]];
        }
    }
    LCUpdaterSavePendingInstallQueue(kept);
    if (kept.count == 0 && !LCUpdaterActiveInstall() && LCUpdaterAutoInstallChainActive()) {
        LCUpdaterChainLog(@"reconcile: nothing left, chain flag off");
        LCUpdaterSetAutoInstallChainActive(NO);
        LCUpdaterChainStopWatcher();
    }
}
// An active item with no install UI, no version flip and an old (or
// missing) start time is wedged — the host never took it, or took it
// and died. Release it back to the queue head so the next start
// re-hands it instead of every entry point silently no-oping on
// "active exists". Returns YES when an item was released.
static BOOL LCUpdaterChainReleaseStaleActive(NSTimeInterval staleAfter) {
    NSDictionary *active = LCUpdaterActiveInstall();
    if (!active || LCUpdaterHostInstallUIBusy() || LCUpdaterEntryVersionLanded(active)) {
        return NO;
    }
    NSTimeInterval startedAt = [active[@"startedAt"] doubleValue];
    NSTimeInterval elapsed = startedAt > 0
        ? [[NSDate date] timeIntervalSince1970] - startedAt : DBL_MAX;
    if (elapsed < staleAfter) { return NO; }
    LCUpdaterChainLog(@"release stale active %@ (elapsed %.0fs, attempts %ld)",
                      LCSafeString(active[@"name"]) ?: @"?", elapsed,
                      (long)[active[@"attempts"] integerValue]);
    LCUpdaterSaveActiveInstall(nil);
    NSMutableDictionary *retry = [active mutableCopy];
    [retry removeObjectForKey:@"startedAt"];
    NSMutableArray *queue = [LCUpdaterPendingInstallQueue() mutableCopy];
    NSString *key = LCUpdaterInstallEntryKey(retry);
    BOOL alreadyQueued = NO;
    for (NSDictionary *entry in queue) {
        if ([LCUpdaterInstallEntryKey(entry) isEqualToString:key]) { alreadyQueued = YES; break; }
    }
    if (!alreadyQueued) {
        [queue insertObject:retry atIndex:0];
        LCUpdaterSavePendingInstallQueue(queue);
    }
    return YES;
}
static void LCUpdaterChainPresentAlert(NSString *title, NSString *message, BOOL offerResume) {
    UIViewController *top = LCUpdaterHostTopViewController();
    // Present on the topmost controller (plugin UI included) instead
    // of silently dropping the alert when something is presented.
    while (top.presentedViewController &&
           ![top.presentedViewController isKindOfClass:[LCATGlassAlertController class]] &&
           ![top.presentedViewController isKindOfClass:[UIAlertController class]]) {
        top = top.presentedViewController;
    }
    if (!top || [top isKindOfClass:[LCATGlassAlertController class]] || [top isKindOfClass:[UIAlertController class]] || top.presentedViewController) {
        LCUpdaterChainLog(@"alert dropped (no presenter): %@", title);
        return;
    }
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleCancel handler:nil]];
    if (offerResume) {
        [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"继续更新") style:LCATGlassAlertActionStyleDefault
                                                handler:^(__unused LCATGlassAlertAction *action) {
            LCUpdaterSetAutoInstallChainActive(YES);
            LCUpdaterResumeAutoInstallChainIfNeeded();
        }]];
    }
    [top presentViewController:alert animated:YES completion:nil];
}
static void LCUpdaterChainFailActive(NSDictionary *active, NSString *reason) {
    LCUpdaterChainStopWatcher();
    LCUpdaterSetAutoInstallChainActive(NO);
    LCUpdaterSaveActiveInstall(nil);
    // Back to the head of the queue for a manual retry via the banner;
    // attempts is bumped so a stale-active resume never loops on it.
    NSMutableDictionary *retry = [active mutableCopy];
    retry[@"attempts"] = @([active[@"attempts"] integerValue] + 1);
    [retry removeObjectForKey:@"startedAt"];
    NSMutableArray *queue = [LCUpdaterPendingInstallQueue() mutableCopy];
    NSString *retryKey = LCUpdaterInstallEntryKey(retry);
    [queue filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *entry, __unused NSDictionary *bindings) {
        return ![LCUpdaterInstallEntryKey(entry) isEqualToString:retryKey];
    }]];
    [queue insertObject:retry atIndex:0];
    LCUpdaterSavePendingInstallQueue(queue);
    LCUpdaterChainLog(@"chain paused on %@: %@ (remaining %lu)",
                      LCSafeString(active[@"name"]) ?: @"?", reason,
                      (unsigned long)queue.count);
    NSUInteger remaining = queue.count;
    LCUpdaterChainPresentAlert(LCLocalized(@"全部更新已暂停"),
        [NSString stringWithFormat:LCLocalized(@"%@ %@，剩余 %lu 个未更新。回到插件点横幅可继续。"),
            LCSafeString(active[@"name"]) ?: @"", reason, (unsigned long)remaining], YES);
}
static void LCUpdaterChainStartNext(UIViewController *dismissFrom) {
    if (LCUpdaterActiveInstall()) {
        // Wedged active items used to make every tap a silent no-op.
        if (!LCUpdaterChainReleaseStaleActive(120)) {
            LCUpdaterChainLog(@"startNext skipped: %@ still installing",
                              LCSafeString(LCUpdaterActiveInstall()[@"name"]) ?: @"?");
            LCUpdaterChainEnsureWatcher();
            return;
        }
    }
    NSDictionary *next = LCUpdaterPopNextPendingInstall();
    if (!next) {
        LCUpdaterChainStopWatcher();
        LCUpdaterSetAutoInstallChainActive(NO);
        if (LCUpdaterChainCompletedCount > 1) {
            LCUpdaterChainPresentAlert(LCLocalized(@"全部更新完成"),
                [NSString stringWithFormat:LCLocalized(@"%lu 个应用已逐个更新完成。"),
                    (unsigned long)LCUpdaterChainCompletedCount], NO);
        }
        LCUpdaterChainCompletedCount = 0;
        return;
    }
    NSMutableDictionary *active = [next mutableCopy];
    active[@"startedAt"] = @([[NSDate date] timeIntervalSince1970]);
    LCUpdaterSaveActiveInstall(active);
    LCUpdaterChainFlipDate = nil;
    LCUpdaterChainBusyGoneDate = nil;
    LCUpdaterChainSawBusyUI = NO;
    NSURL *url = [NSURL URLWithString:LCSafeString(active[@"url"]) ?: @""];
    if (!url) {
        LCUpdaterChainFailActive(active, LCLocalized(@"下载链接无效"));
        return;
    }
    LCUpdaterChainLog(@"hand to LC: %@ %@ -> %@ (%@)",
                      LCSafeString(active[@"name"]) ?: @"?",
                      LCSafeString(active[@"from"]) ?: @"?",
                      LCSafeString(active[@"to"]) ?: @"?", url.absoluteString);
    if (dismissFrom) {
        LCDismissAndInstallApp(dismissFrom, url, LCSafeString(active[@"bundle"]),
                               LCSafeString(active[@"name"]), nil,
                               LCSafeString(active[@"to"]));
    } else {
        [[LCUpdaterService sharedService] triggerSourceInstallOfURL:url
                                                           bundleID:LCSafeString(active[@"bundle"])
                                                               name:LCSafeString(active[@"name"])
                                                            iconURL:nil
                                                            version:LCSafeString(active[@"to"])];
    }
    LCUpdaterChainEnsureWatcher();
}
static void LCUpdaterChainPoll(void) {
    NSDictionary *active = LCUpdaterActiveInstall();
    if (!active) {
        if (LCUpdaterAutoInstallChainActive() && LCUpdaterPendingInstallQueue().count > 0) {
            LCUpdaterChainStartNext(nil);
        } else {
            LCUpdaterChainStopWatcher();
        }
        return;
    }
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSince1970] - [active[@"startedAt"] doubleValue];
    BOOL busy = LCUpdaterHostInstallUIBusy();
    if (busy) {
        LCUpdaterChainSawBusyUI = YES;
        LCUpdaterChainBusyGoneDate = nil;
    } else if (LCUpdaterChainSawBusyUI && !LCUpdaterChainBusyGoneDate) {
        LCUpdaterChainBusyGoneDate = [NSDate date];
    }
    if (LCUpdaterEntryVersionLanded(active)) {
        if (!LCUpdaterChainFlipDate) { LCUpdaterChainFlipDate = [NSDate date]; }
        BOOL settled = !busy || [[NSDate date] timeIntervalSinceDate:LCUpdaterChainFlipDate] > 8;
        if (settled) {
            LCUpdaterSaveActiveInstall(nil);
            LCUpdaterChainCompletedCount += 1;
            [[LCUpdaterUI sharedUI] decrementBadgeCount];
            [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
                [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
                [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
            }];
            LCUpdaterChainFlipDate = nil;
            LCUpdaterChainBusyGoneDate = nil;
            LCUpdaterChainSawBusyUI = NO;
            if (LCUpdaterAutoInstallChainActive()) {
                LCUpdaterChainStartNext(nil);
            } else {
                LCUpdaterChainStopWatcher();
            }
        }
        return;
    }
    // Install UI came and went, version never flipped: cancelled/failed.
    if (LCUpdaterChainBusyGoneDate && elapsed > 20 &&
        [[NSDate date] timeIntervalSinceDate:LCUpdaterChainBusyGoneDate] > 10) {
        LCUpdaterChainFailActive(active, LCLocalized(@"安装未完成（可能已取消或失败）"));
        return;
    }
    // No install UI ever appeared (host install flow is not always a
    // presented sheet, so busy may never register) and nothing landed:
    // the handoff was swallowed. Re-hand once, then pause with a
    // visible reason instead of wedging for the full timeout.
    if (!busy && !LCUpdaterChainSawBusyUI && elapsed > 180) {
        if ([active[@"attempts"] integerValue] < 1 && LCUpdaterChainReleaseStaleActive(180)) {
            NSMutableArray *queue = [LCUpdaterPendingInstallQueue() mutableCopy];
            if (queue.count > 0) {
                NSMutableDictionary *head = [queue.firstObject mutableCopy];
                head[@"attempts"] = @([head[@"attempts"] integerValue] + 1);
                queue[0] = head;
                LCUpdaterSavePendingInstallQueue(queue);
            }
            if (LCUpdaterAutoInstallChainActive()) { LCUpdaterChainStartNext(nil); }
        } else {
            LCUpdaterChainFailActive(active, LCLocalized(@"安装未完成（可能已取消或失败）"));
        }
        return;
    }
    if (elapsed > 900) {
        LCUpdaterChainFailActive(active, LCLocalized(@"安装超时未完成"));
    }
}
static void LCUpdaterChainEnsureWatcher(void) {
    if (LCUpdaterChainTimer) { return; }
    LCUpdaterChainTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES
                                                            block:^(__unused NSTimer *timer) {
        LCUpdaterChainPoll();
    }];
    // Keep polling while the host scrolls its install UI.
    [[NSRunLoop mainRunLoop] addTimer:LCUpdaterChainTimer forMode:NSRunLoopCommonModes];
}
// Resume after host restart / foreground / plugin reopen. A stale active
// item whose install UI is gone and whose version never landed was
// interrupted (host died mid-install): re-hand it once, then give up to
// the failure path instead of looping.
void LCUpdaterResumeAutoInstallChainIfNeeded(void) {
    if (!LCUpdaterAutoInstallChainActive()) { return; }
    LCUpdaterChainReleaseStaleActive(120);
    NSDictionary *active = LCUpdaterActiveInstall();
    if (!active) {
        if (LCUpdaterPendingInstallQueue().count > 0 && !LCUpdaterHostInstallUIBusy()) {
            LCUpdaterChainStartNext(nil);
        }
        return;
    }
    if (LCUpdaterChainTimer) {
        // Watcher already running: still poll once so a landed/stale
        // item advances now instead of waiting for the next tick.
        LCUpdaterChainPoll();
        return;
    }
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSince1970] - [active[@"startedAt"] doubleValue];
    if (LCUpdaterEntryVersionLanded(active)) {
        LCUpdaterChainEnsureWatcher();
        LCUpdaterChainPoll();
        return;
    }
    if (elapsed > 120 && !LCUpdaterHostInstallUIBusy()) {
        if ([active[@"attempts"] integerValue] >= 1) {
            LCUpdaterChainFailActive(active, LCLocalized(@"安装被中断"));
            return;
        }
        NSMutableDictionary *retry = [active mutableCopy];
        retry[@"attempts"] = @([active[@"attempts"] integerValue] + 1);
        retry[@"startedAt"] = @([[NSDate date] timeIntervalSince1970]);
        LCUpdaterSaveActiveInstall(retry);
        NSURL *url = [NSURL URLWithString:LCSafeString(retry[@"url"]) ?: @""];
        if (url) {
            [[LCUpdaterService sharedService] triggerSourceInstallOfURL:url
                                                               bundleID:LCSafeString(retry[@"bundle"])
                                                                   name:LCSafeString(retry[@"name"])
                                                                iconURL:nil
                                                                version:LCSafeString(retry[@"to"])];
        }
    }
    LCUpdaterChainEnsureWatcher();
}

typedef NS_ENUM(NSInteger, LCPillStyle) {
    LCPillStylePrimary = 0,
    LCPillStyleSecondary,
    LCPillStyleNeutral,
    LCPillStyleUnlock
};

// Fixed sizes (v1.2.1, restored in 1.3.1): action pills are 68x30,
// type badges 54x20, "current" badges 40x20. Do not make these adaptive:
// the fixed column keeps rows aligned and matches the settled design.
static const CGFloat kActionPillWidth = 68.0;
static const CGFloat kActionPillHeight = 30.0;
static const CGFloat kActionPillRadius = 15.0;
static const CGFloat kTypeBadgeWidth = 54.0;
static const CGFloat kTypeBadgeHeight = 20.0;
static const CGFloat kCurrentBadgeWidth = 40.0;
static const CGFloat kCurrentBadgeHeight = 20.0;
static const CGFloat kAppIconSize = 48.0;
static const CGFloat kCellMargin = 16.0;
static const CGFloat kCellPaddingY = 12.0;
// 1.5.0: tighter vertical padding for app rows (LCUpdaterAppCell only);
// other cells keep kCellPaddingY.
static const CGFloat kAppCellPaddingY = 10.0;
static const CGFloat kIconTextGap = 12.0;
static const CGFloat kTextButtonGap = 10.0;
// Shared card palette from LCUpdaterSourceGrid.m (outside source page):
// 更新/已安装/软件源三页列表共用外面源页彩色大卡片配色。
extern void LCSGCardPalette(NSString *bundleIdentifier, NSString *tintColorHex,
                            UIColor **bgOut, UIColor **btnOut);
static NSString * const LCUpdaterSourcesDidChangeNotification = @"LCUpdaterSourcesDidChange";

// Tweaks tab view controllers (defined below the tab-wiring function;
// declared up here so presentManager can reference them).
@interface LCUpdaterTweakSourceViewController : UITableViewController <UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item
                  presetKind:(nullable NSString *)kind
                   presetURL:(nullable NSString *)url
                  presetRepo:(nullable NSString *)repo;
/// Version of the tweak just imported from this source (1.5.14): recorded
/// on save so the first update check compares against it instead of
/// treating the unknown version as an update.
@property (nonatomic, copy, nullable) NSString *presetInstalledVersion;
@property (nonatomic, copy, nullable) void (^onSaved)(void);
/// Called when the editor is dismissed either way (1.5.15): the import
/// flow chains its restart prompt behind this, so cancelling the editor
/// does not swallow the prompt. 1.5.16: also fires when the sheet is
/// dismissed interactively (swipe down), via the presentation controller
/// delegate — that path used to skip every callback.
@property (nonatomic, copy, nullable) void (^onDismissed)(void);
@end

@interface LCUpdaterTweakManageViewController : UITableViewController
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item onChange:(void (^)(void))onChange;
- (void)refreshFromDisk;
@end

@interface LCUpdaterTweaksViewController : UITableViewController <UIDocumentPickerDelegate>
- (instancetype)initWithFolder:(nullable NSString *)relativeFolderPath;
@end

@class LCUpdaterAddSourceViewController;
@class LCUpdaterSourceDetailViewController;

static void LCUpdaterPresentAddSource(UIViewController *host);
static void LCUpdaterOpenSourceManagement(UITabBarController *tabs);
static void LCUpdaterOpenSourceDetail(UITabBarController *tabs, LCSourceStatus *status);
static LCGitHubRepo *LCUpdaterRepoForStatus(LCSourceStatus *status);
static BOOL LCUpdaterStringContainsQuery(NSString *value, NSString *query);
static BOOL LCUpdaterMatchMatchesQuery(LCAppUpdateMatch *match, NSString *query);

/// Updater pages follow the global font setting (system / rounded /
/// serif / custom) via the theme font manager, then Dynamic Type scaling.
static UIFont *LCScaledFont(CGFloat size, UIFontWeight weight) {
    UIFont *font = [[LCATFontManager shared] fontOfSize:size weight:weight]
        ?: [UIFont systemFontOfSize:size weight:weight];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:font];
}

/// The FloatingMenu "auto check update" switch (LCFloatingMenu.autoCheckUpdate
/// in LCOrbit storage, default ON) also governs this manager: when off,
/// opening it does not auto-check the plugin update and no update banner
/// is shown. Manual "检查更新" always works.
static BOOL LCUpdaterAutoCheckEnabled(void) {
    id value = [LCOrbitStorage objectForKey:@"autoCheckUpdate" module:@"LCFloatingMenu"];
    return value ? [value boolValue] : YES;
}

static NSString *LCUpdaterSkippedVersion(void) {
    NSString *version = [[NSUserDefaults standardUserDefaults]
        stringForKey:@"LC-SanHeYi.skippedUpdateVersion"];
    return version.length ? version : nil;
}

static UIFont *LCScaledMono(CGFloat size, UIFontWeight weight) {
    UIFont *font = [UIFont monospacedDigitSystemFontOfSize:size weight:weight];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:font];
}

static NSAttributedString *LCVersionTransitionText(NSString *from, NSString *to, BOOL emphasizeNew) {
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] init];
    UIFont *font = LCScaledMono(13, UIFontWeightMedium);
    if (from.length) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:from attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: [UIColor secondaryLabelColor]
        }]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"  →  " attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: [UIColor tertiaryLabelColor]
        }]];
    }
    if (to.length) {
        UIColor *color = emphasizeNew ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:to attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: color
        }]];
    }
    return text;
}

// 1.5.3: render Markdown release notes line by line. The 1.5.2 attempt
// fed the whole text to NSAttributedString -initWithMarkdownString:,
// but Apple's parser stores block structure (headings, lists,
// paragraph breaks) as presentationIntent attributes, which UITextView
// and UILabel do NOT render — headings came out at body size, lists
// lost their bullets, and blocks ran together. So block structure is
// handled here (## headings, -/* lists, 1. lists, blank lines) and
// only inline formatting (bold, italic, code, links) goes through the
// parser, with .inlineOnlyPreservingWhitespace so nothing is consumed.
// Returns nil for empty text, so callers fall back to plain text.
// maxFontSize caps heading sizes (the cell preview is 13pt; pass 0
// for no cap on the full page). textColor may be nil.
static NSAttributedString *LCMarkdownAttributedString(NSString *notes, CGFloat maxFontSize, UIColor *textColor) {
    NSString *text = [notes stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedStringMarkdownParsingOptions *options = [[NSAttributedStringMarkdownParsingOptions alloc] init];
    options.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxInlineOnlyPreservingWhitespace;
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    BOOL firstLine = YES;
    for (NSString *rawLine in lines) {
        NSString *line = rawLine;
        CGFloat headingSize = 0;
        UIFontTextStyle headingStyle = UIFontTextStyleHeadline;
        BOOL isListItem = NO;
        // Heading: ^#{1,6} + space. Strip the markers, keep the text.
        NSUInteger hashes = 0;
        while (hashes < line.length && [line characterAtIndex:hashes] == '#') { hashes++; }
        if (hashes >= 1 && hashes <= 6 && hashes < line.length && [line characterAtIndex:hashes] == ' ') {
            if (hashes == 1) { headingSize = 24; headingStyle = UIFontTextStyleTitle1; }
            else if (hashes == 2) { headingSize = 20; headingStyle = UIFontTextStyleTitle2; }
            else if (hashes == 3) { headingSize = 18; headingStyle = UIFontTextStyleHeadline; }
            else { headingSize = 17; headingStyle = UIFontTextStyleHeadline; }
            line = [line substringFromIndex:hashes + 1];
        } else if ([line hasPrefix:@"- "] || [line hasPrefix:@"* "]) {
            // Unordered list: literal bullet; wrapped lines align under
            // the text via the paragraph indent below.
            isListItem = YES;
            line = [@"• " stringByAppendingString:[line substringFromIndex:2]];
        } else {
            // Ordered list: ^digits + ". " — keep the number as-is.
            NSUInteger i = 0;
            while (i < line.length && [line characterAtIndex:i] >= '0' && [line characterAtIndex:i] <= '9') { i++; }
            if (i > 0 && i + 1 < line.length && [line characterAtIndex:i] == '.' && [line characterAtIndex:i + 1] == ' ') {
                isListItem = YES;
            }
        }
        // Inline formatting only (bold, italic, code, links).
        NSError *error = nil;
        NSAttributedString *parsed = [[NSAttributedString alloc] initWithMarkdownString:line options:options baseURL:nil error:&error];
        NSMutableAttributedString *lineAttr;
        if (parsed && parsed.length > 0) {
            lineAttr = [parsed mutableCopy];
        } else {
            lineAttr = [[NSMutableAttributedString alloc] initWithString:line];
        }
        if (!firstLine) {
            [out appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
        }
        firstLine = NO;
        NSUInteger lineStart = out.length;
        [out appendAttributedString:lineAttr];
        NSRange lineRange = NSMakeRange(lineStart, out.length - lineStart);
        if (lineRange.length == 0) {
            continue;
        }
        if (headingSize > 0) {
            UIFont *headingFont = [[UIFontMetrics metricsForTextStyle:headingStyle] scaledFontForFont:[[LCATFontManager shared] fontOfSize:headingSize weight:UIFontWeightBold]];
            [out addAttribute:NSFontAttributeName value:headingFont range:lineRange];
        }
        if (isListItem) {
            NSMutableParagraphStyle *listStyle = [[NSMutableParagraphStyle alloc] init];
            listStyle.firstLineHeadIndent = 0;
            listStyle.headIndent = 16;
            listStyle.lineSpacing = 3.0;
            [out addAttribute:NSParagraphStyleAttributeName value:listStyle range:lineRange];
        }
    }
    NSRange full = NSMakeRange(0, out.length);
    if (full.length == 0) {
        return nil;
    }
    if (maxFontSize > 0) {
        NSMutableArray *oversized = [NSMutableArray array];
        [out enumerateAttribute:NSFontAttributeName inRange:full options:0 usingBlock:^(id value, NSRange range, BOOL *stop) {
            UIFont *font = (UIFont *)value;
            if ([font isKindOfClass:[UIFont class]] && font.pointSize > maxFontSize) {
                [oversized addObject:@{ @"range": [NSValue valueWithRange:range], @"font": font }];
            }
        }];
        for (NSDictionary *entry in oversized) {
            NSRange range = [entry[@"range"] rangeValue];
            UIFont *font = entry[@"font"];
            UIFont *capped = [UIFont fontWithDescriptor:[font.fontDescriptor fontDescriptorWithSize:maxFontSize] size:maxFontSize];
            if (capped) {
                [out addAttribute:NSFontAttributeName value:capped range:range];
            }
        }
    }
    if (textColor) {
        [out addAttribute:NSForegroundColorAttributeName value:textColor range:full];
    }
    return out;
}

static NSAttributedString *LCNotesAttributedString(NSString *notes) {
    NSString *text = [notes stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    if (text.length > 480) {
        text = [[text substringToIndex:480] stringByAppendingString:@"…"];
    }
    NSAttributedString *parsed = LCMarkdownAttributedString(text, 13.0, [UIColor secondaryLabelColor]);
    if (parsed) {
        return parsed;
    }
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3.0;
    style.lineBreakMode = NSLineBreakByWordWrapping;
    return [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: LCScaledFont(13, UIFontWeightRegular),
        NSForegroundColorAttributeName: [UIColor secondaryLabelColor],
        NSParagraphStyleAttributeName: style
    }];
}

@interface LCUpdaterActionButton : UIButton
@end
@implementation LCUpdaterActionButton
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.alpha = highlighted ? 0.72 : 1.0;
        self.transform = highlighted ? CGAffineTransformMakeScale(0.96, 0.96) : CGAffineTransformIdentity;
    } completion:nil];
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat extraY = MAX(0.0, (44.0 - CGRectGetHeight(self.bounds)) / 2.0);
    CGRect area = CGRectInset(self.bounds, -6.0, -extraY);
    return CGRectContainsPoint(area, point);
}
@end

static void LCStylePillButton(UIButton *button, NSString *title, LCPillStyle style) {
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitle:title forState:UIControlStateHighlighted];
    button.titleLabel.font = LCScaledFont(13, UIFontWeightSemibold);
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.8;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.layer.cornerRadius = kActionPillRadius;
    button.clipsToBounds = YES;
    UIColor *themePrimary = [[LCATSettingsStore shared] resolvedPrimaryColor];
    if (style == LCPillStylePrimary) {
        button.backgroundColor = themePrimary; // 下载/安装按钮跟主题主色
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateHighlighted];
    } else if (style == LCPillStyleSecondary) {
        button.backgroundColor = [themePrimary colorWithAlphaComponent:0.14];
        [button setTitleColor:themePrimary forState:UIControlStateNormal];
        [button setTitleColor:themePrimary forState:UIControlStateHighlighted];
    } else if (style == LCPillStyleUnlock) {
        // 锁定源统一红字解锁：浅红底 + 红字，和获取/更新/重装区分。
        UIColor *red = [UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0];
        button.backgroundColor = [red colorWithAlphaComponent:0.14];
        [button setTitleColor:red forState:UIControlStateNormal];
        [button setTitleColor:red forState:UIControlStateHighlighted];
    } else {
        button.backgroundColor = [UIColor tertiarySystemFillColor];
        [button setTitleColor:[UIColor labelColor] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor labelColor] forState:UIControlStateHighlighted];
    }
}

static void LCActivateFixedSize(UIView *view, CGFloat width, CGFloat height) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [view setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [view setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [NSLayoutConstraint activateConstraints:@[
        [view.widthAnchor constraintEqualToConstant:width],
        [view.heightAnchor constraintEqualToConstant:height]
    ]];
}

static UIButton *LCMakeSizedPill(NSString *title, LCPillStyle style, CGFloat width, CGFloat height, CGFloat radius) {
    UIButton *button = [LCUpdaterActionButton buttonWithType:UIButtonTypeCustom];
    LCStylePillButton(button, title, style);
    button.layer.cornerRadius = radius;
    // Fixed size; contentEdgeInsets is not used (deprecated in iOS 15).
    LCActivateFixedSize(button, width, height);
    return button;
}

static UIButton *LCMakePillButton(NSString *title, LCPillStyle style) {
    return LCMakeSizedPill(title, style, kActionPillWidth, kActionPillHeight, kActionPillRadius);
}

static UIButton *LCMakeCTAButton(NSString *title) {
    return LCMakeSizedPill(title, LCPillStylePrimary, 132.0, 36.0, 18.0);
}

static UIColor *LCTypeBadgeTint(BOOL github) {
    if (github) {
        return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
            if (traits.userInterfaceStyle == UIUserInterfaceStyleDark) {
                return [UIColor colorWithRed:0.55 green:0.76 blue:0.74 alpha:1.0];
            }
            return [UIColor colorWithRed:0.16 green:0.47 blue:0.50 alpha:1.0];
        }];
    }
    return [UIColor systemIndigoColor];
}

static void LCStyleTypeBadge(UILabel *badge, BOOL github) {
    badge.text = github ? @"GitHub" : @"JSON";
    badge.font = LCScaledFont(11, UIFontWeightSemibold);
    badge.textAlignment = NSTextAlignmentCenter;
    badge.adjustsFontForContentSizeCategory = YES;
    badge.layer.cornerRadius = 6.0;
    badge.clipsToBounds = YES;
    UIColor *tint = LCTypeBadgeTint(github);
    badge.textColor = tint;
    badge.backgroundColor = [tint colorWithAlphaComponent:0.14];
}

static void LCStyleCurrentBadge(UILabel *badge) {
    badge.text = LCLocalized(@"当前");
    badge.font = LCScaledFont(11, UIFontWeightSemibold);
    badge.textAlignment = NSTextAlignmentCenter;
    badge.adjustsFontForContentSizeCategory = YES;
    badge.textColor = [UIColor systemGreenColor];
    badge.backgroundColor = [[UIColor systemGreenColor] colorWithAlphaComponent:0.14];
    badge.layer.cornerRadius = 10.0;
    badge.clipsToBounds = YES;
}

static UISearchController *LCInstallSearch(UIViewController *vc, NSString *placeholder) {
    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = (id<UISearchResultsUpdating>)vc;
    search.obscuresBackgroundDuringPresentation = NO;
    search.automaticallyShowsCancelButton = YES;
    search.searchBar.placeholder = placeholder;
    search.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    vc.navigationItem.searchController = search;
    vc.navigationItem.hidesSearchBarWhenScrolling = NO;
    vc.definesPresentationContext = YES;
    return search;
}

static UIBarButtonItem *LCSymbolBarItem(NSString *symbol, NSString *fallbackTitle, id target, SEL action) {
    UIImage *image = [UIImage systemImageNamed:symbol];
    if (image) {
        return [[UIBarButtonItem alloc] initWithImage:image style:UIBarButtonItemStylePlain target:target action:action];
    }
    return [[UIBarButtonItem alloc] initWithTitle:fallbackTitle style:UIBarButtonItemStylePlain target:target action:action];
}

static UIImage *LCFallbackAppIcon(void) {
    UIImage *image = [UIImage systemImageNamed:@"app.fill"];
    if (!image) {
        image = [UIImage systemImageNamed:@"square.dashed"];
    }
    return image;
}

static void LCApplyIconBorder(UIImageView *view) {
    view.layer.borderWidth = 0.5;
    view.layer.borderColor = [UIColor separatorColor].CGColor;
}

static UIImageView *LCMakeAppIconView(void) {
    UIImageView *view = [[UIImageView alloc] init];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    view.layer.cornerRadius = 11.0;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.clipsToBounds = YES;
    view.contentMode = UIViewContentModeScaleAspectFill;
    view.backgroundColor = [UIColor tertiarySystemFillColor];
    LCApplyIconBorder(view);
    return view;
}

static void LCApplyIcon(UIImageView *view, UIImage *icon) {
    if (icon) {
        view.image = icon;
        view.tintColor = nil;
        view.contentMode = UIViewContentModeScaleAspectFill;
        view.backgroundColor = [UIColor tertiarySystemFillColor];
    } else {
        view.image = LCFallbackAppIcon();
        view.tintColor = [UIColor tertiaryLabelColor];
        view.contentMode = UIViewContentModeScaleAspectFit;
        view.backgroundColor = [UIColor tertiarySystemFillColor];
    }
    LCApplyIconBorder(view);
}

#pragma mark - Remote icon cache

@interface LCUpdaterIconLoader : NSObject
+ (instancetype)sharedLoader;
/// Synchronous memory-cache peek (nil on miss). Cells use this so a
/// reconfigure during download/update refresh shows the real icon in
/// the same turn instead of flashing the placeholder while the async
/// load round-trips through the loader queue.
- (UIImage * _Nullable)cachedIconForURL:(NSURL * _Nullable)url;
- (void)loadIconURL:(NSURL *)url completion:(void (^)(UIImage * _Nullable image))completion;
@end

@implementation LCUpdaterIconLoader {
    NSCache<NSString *, UIImage *> *_memory;
    NSURLSession *_session;
    dispatch_queue_t _queue;
    NSMutableDictionary<NSString *, NSMutableArray *> *_pending;
    NSString *_diskDirectory;
}

+ (instancetype)sharedLoader {
    static LCUpdaterIconLoader *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterIconLoader alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _memory = [[NSCache alloc] init];
        _memory.countLimit = 600;
        _memory.totalCostLimit = 32 * 1024 * 1024;
        _pending = [NSMutableDictionary dictionary];
        _queue = dispatch_queue_create("com.lcappupdater.icons", DISPATCH_QUEUE_SERIAL);
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.timeoutIntervalForRequest = 15;
        config.timeoutIntervalForResource = 30;
        _session = [NSURLSession sessionWithConfiguration:config];
        NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        NSString *directory = [[caches URLByAppendingPathComponent:@"LC-SanHeYi" isDirectory:YES] URLByAppendingPathComponent:@"icons" isDirectory:YES].path;
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
        _diskDirectory = directory;
    }
    return self;
}

/// Icons render at ~48-64pt; decoding a 1024px original for every row
/// (and re-decoding after cache eviction) is what made fast scrolling
/// hitch. Thumbnail at 192px once, cache that, store that on disk.
- (UIImage *)thumbnailFromData:(NSData *)data {
    if (!data.length) {
        return nil;
    }
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) {
        return [UIImage imageWithData:data];
    }
    NSDictionary *options = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
                              (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @192,
                              (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES};
    CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumb) {
        return [UIImage imageWithData:data];
    }
    UIImage *image = [UIImage imageWithCGImage:thumb];
    CGImageRelease(thumb);
    return image;
}

- (void)cacheImage:(UIImage *)image key:(NSString *)key writeDisk:(BOOL)writeDisk {
    NSUInteger cost = (NSUInteger)(image.size.width * image.scale * image.size.height * image.scale * 4);
    [_memory setObject:image forKey:key cost:cost];
    if (writeDisk) {
        NSData *png = UIImagePNGRepresentation(image);
        if (png.length) {
            [png writeToFile:[self diskPathForKey:key] atomically:YES];
        }
    }
}

- (NSString *)diskPathForKey:(NSString *)key {
    return [_diskDirectory stringByAppendingPathComponent:[LCSHA256Hex(key) stringByAppendingString:@".img"]];
}

- (void)deliverImage:(UIImage *)image toBlocks:(NSArray *)blocks {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (void (^block)(UIImage *) in blocks) {
            block(image);
        }
    });
}

- (void)resolveURL:(NSURL *)url key:(NSString *)key data:(NSData *)data error:(NSError *)error {
    UIImage *image = nil;
    if (!error && data.length > 0 && data.length <= 5 * 1024 * 1024) {
        image = [self thumbnailFromData:data];
        if (image) {
            [self cacheImage:image key:key writeDisk:YES];
        }
    }
    dispatch_async(_queue, ^{
        NSArray *blocks = [self->_pending[key] copy];
        [self->_pending removeObjectForKey:key];
        [self deliverImage:image toBlocks:blocks ?: @[]];
    });
}

- (UIImage *)cachedIconForURL:(NSURL *)url {
    if (![url isKindOfClass:[NSURL class]] || !url.absoluteString.length) {
        return nil;
    }
    return [_memory objectForKey:url.absoluteString];
}

- (void)loadIconURL:(NSURL *)url completion:(void (^)(UIImage *))completion {
    if (![url isKindOfClass:[NSURL class]] || url.absoluteString.length == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil);
            });
        }
        return;
    }
    NSString *key = url.absoluteString;
    dispatch_async(_queue, ^{
        UIImage *cached = [self->_memory objectForKey:key];
        if (cached) {
            [self deliverImage:cached toBlocks:completion ? @[completion] : @[]];
            return;
        }
        NSData *diskData = [NSData dataWithContentsOfFile:[self diskPathForKey:key]];
        if (diskData.length) {
            UIImage *diskImage = [self thumbnailFromData:diskData];
            if (diskImage) {
                // Rewrites legacy full-size disk entries as thumbnails.
                [self cacheImage:diskImage key:key writeDisk:diskData.length > 64 * 1024];
                [self deliverImage:diskImage toBlocks:completion ? @[completion] : @[]];
                return;
            }
        }
        NSMutableArray *waiters = self->_pending[key];
        if (waiters) {
            if (completion) {
                [waiters addObject:[completion copy]];
            }
            return;
        }
        waiters = [NSMutableArray array];
        if (completion) {
            [waiters addObject:[completion copy]];
        }
        self->_pending[key] = waiters;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
        request.timeoutInterval = 15;
        [request setValue:@"LCAppUpdater/1.0 (LiveContainer; iOS)" forHTTPHeaderField:@"User-Agent"];
        NSURLSessionDataTask *task = [self->_session dataTaskWithRequest:request completionHandler:^(NSData *data, __unused NSURLResponse *response, NSError *error) {
            [self resolveURL:url key:key data:data error:error];
        }];
        [task resume];
    });
}

@end

// Every manager install (source browse, updates, reinstall, update-all
// chain) is a source install: carry identity and let the service send
// autoReplace=YES so LC overwrites directly with no same-bundle prompt.
// Passing only the URL lost bundleID whenever URL matching missed.
static void LCDismissAndInstallApp(UIViewController *from, NSURL *url,
                                   NSString *bundleID, NSString *name,
                                   NSURL *iconURL, NSString *version) {
    if (!url) {
        return;
    }
    UIViewController *modal = from;
    while (modal.presentingViewController) {
        UIViewController *presenter = modal.presentingViewController;
        if (!presenter.presentingViewController) {
            break;
        }
        modal = presenter;
    }
    UIViewController *toDismiss = modal.presentingViewController ? modal : from;
    [toDismiss dismissViewControllerAnimated:YES completion:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[LCUpdaterService sharedService] triggerSourceInstallOfURL:url
                                                               bundleID:bundleID
                                                                   name:name
                                                                iconURL:iconURL
                                                                version:version];
        });
    }];
}

// 1.5.7: a LCATGlassAlertController message is one plain string — the handoff
// note ("this closes the plugin…") used to render at the same size as
// the version/size/notes, so it read like part of the release notes.
// attributedMessage (KVC) lets the note sit in smaller grey text below
// the main lines. The alert is still created with the plain message
// (main lines + blank line + note), so if the key ever disappears the
// plain text stays and nothing is lost — the @try is belt and braces.
static void LCUpdaterSetAlertFootnote(LCATGlassAlertController *alert, NSArray<NSString *> *mainLines, NSString *footnote) {
    if (!alert || !footnote.length) { return; }
    NSMutableAttributedString *message = [[NSMutableAttributedString alloc] initWithString:[mainLines componentsJoinedByString:@"\n"]
                                                                                 attributes:@{NSFontAttributeName: LCScaledFont(13, UIFontWeightRegular),
                                                                                              NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.85]}];
    NSAttributedString *note = [[NSAttributedString alloc] initWithString:[@"\n\n" stringByAppendingString:footnote]
                                                                 attributes:@{NSFontAttributeName: LCScaledFont(12, UIFontWeightRegular),
                                                                              NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.55]}];
    [message appendAttributedString:note];
    @try {
        [alert setValue:message forKey:@"attributedMessage"];
    } @catch (__unused NSException *exception) {
        // Plain message stays as created.
    }
}

// Pre-install confirmation: name, old -> new, size, date, notes excerpt.
// Nothing installs without this tap. The handoff itself is unchanged:
// after confirmation the plugin still dismisses and LiveContainer installs.
static void LCUpdaterConfirmInstall(UIViewController *host,
                                    NSString *appName,
                                    NSString *fromVersion,
                                    NSString *toVersion,
                                    LCSourceVersion *version,
                                    NSString *confirmTitle,
                                    void (^onConfirm)(void)) {
    // 1.5.13: version, size and date share one line ("2.3.1 · 40.6 MB ·
    // Oct 1, 2026") instead of three — the alert was mostly blank lines
    // and labels for three short values.
    NSMutableArray<NSString *> *infoParts = [NSMutableArray array];
    NSString *from = fromVersion.length ? fromVersion : @"";
    NSString *to = toVersion.length ? toVersion : @"?";
    if (from.length) {
        [infoParts addObject:[NSString stringWithFormat:@"%@  →  %@", from, to]];
    } else {
        // 1.5.6: fresh install — no current version to show, so the bare
        // "?" looked broken. Just name the version being installed.
        [infoParts addObject:to];
    }
    if (version) {
        NSString *size = LCFormatSize(version.size);
        if (size.length) { [infoParts addObject:size]; }
        NSString *date = LCFormatDate(version.releaseDate);
        if (date.length) { [infoParts addObject:date]; }
    }
    NSMutableArray<NSString *> *mainLines = [NSMutableArray arrayWithObject:[infoParts componentsJoinedByString:@" · "]];
    if (version) {
        // 1.5.6: the alert message is plain text — render the Markdown
        // first and take the plain words, so a heading like
        // "## What's Changed in v1.3.2" never shows its raw markers
        // here. The full-notes page keeps the styled rendering.
        NSString *notes = version.localizedDescription;
        NSAttributedString *rendered = LCMarkdownAttributedString(notes, 0, nil);
        if (rendered.length) { notes = rendered.string; }
        notes = LCUpdaterFirstLineOfNotes(notes);
        // 1.5.13: a one-word first line ("New") says nothing — skip it
        // instead of spending an alert line on it.
        if (notes.length <= 3) { notes = nil; }
        if (notes.length) { [mainLines addObject:notes]; }
    }
    NSString *handoff = LCLocalized(@"将关闭本界面并交给 LiveContainer 安装；安装结果以 LiveContainer 为准。");
    // 1.5.6: blank line before the handoff note — it is a footnote about
    // what happens next, not part of the release notes above it.
    NSMutableArray<NSString *> *plainLines = [mainLines mutableCopy];
    [plainLines addObject:@""];
    [plainLines addObject:handoff];
    NSString *title = appName.length ? appName : LCLocalized(@"安装应用");
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:title
                                                                   message:[plainLines componentsJoinedByString:@"\n"]
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    // 1.5.7: the handoff note in smaller grey text (see helper above).
    LCUpdaterSetAlertFootnote(alert, mainLines, handoff);
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    LCATGlassAlertAction *confirm = [LCATGlassAlertAction actionWithTitle:confirmTitle.length ? confirmTitle : LCLocalized(@"更新")
                                                      style:LCATGlassAlertActionStyleDefault
                                                    handler:^(__unused LCATGlassAlertAction *action) {
        LCUpdaterLightHaptic();
        if (onConfirm) { onConfirm(); }
    }];
    [alert addAction:confirm];
    // 1.5.6: make Update/Install the preferred action so iOS bolds it —
    // before, both buttons looked identical.
    alert.preferredAction = confirm;
    [host presentViewController:alert animated:YES completion:nil];
}

// Full release notes in a scrollable view — never truncated to a footer.
// markdown=YES renders GitHub release bodies as Markdown (headings,
// bold, lists, links); NO keeps plain prose.
static void LCUpdaterPresentFullNotes(UIViewController *host, NSString *title, NSString *notes, BOOL markdown) {
    UIViewController *presenter = host ?: LCUpdaterHostTopViewController();
    if (!presenter) { return; }
    // Upstream 1.5.23: auto-translate full notes when configured.
    NSString *target = LCUpdaterUsesEnglish() ? @"en" : @"zh";
    if (notes.length && LCUpdaterTranslationAPIKeyRead().length &&
        LCUpdaterTextNeedsTranslation(notes, target)) {
        NSString *cached = LCUpdaterTranslationCached(notes, target);
        if (cached.length) {
            notes = cached;
        } else {
            __weak UIViewController *weakPresenter = presenter;
            LCUpdaterTranslateText(notes, target,
                ^(NSString *translated, NSString *errorMessage) {
                    (void)errorMessage;
                    LCUpdaterPresentFullNotes(weakPresenter, title,
                        translated.length ? translated : notes, markdown);
                });
            return;
        }
    }
    NSString *plain = notes.length ? notes : LCLocalized(@"该版本没有提供更新说明。");
    NSAttributedString *parsed = markdown ? LCMarkdownAttributedString(plain, 0, [UIColor colorWithWhite:1.0 alpha:0.88]) : nil;
    if (parsed.length) {
        // 查看完整说明正文全红 224/49/49：先在呈现层染红，弹窗模板
        // 含「本版更新：」早退到 NormalizedText 时也不会退回灰/黑；
        // 走模板时 bodyRed 同样全红。链接/加粗属性保留。
        NSMutableAttributedString *redNotes = [parsed mutableCopy];
        [redNotes addAttribute:NSForegroundColorAttributeName
                         value:[UIColor colorWithRed:224/255.0 green:49/255.0
                                                blue:49/255.0 alpha:1.0]
                         range:NSMakeRange(0, redNotes.length)];
        parsed = redNotes;
    }
    // 统一图三样式：居中深色玻璃卡片，正文可滚动，不再全屏白页。
    LCATGlassAlertController *page = [LCATGlassAlertController
        notesControllerWithTitle:title.length ? title : LCLocalized(@"更新说明")
                  attributedText:parsed
                       plainText:parsed ? nil : plain
                       doneTitle:LCLocalized(@"完成")];
    [presenter presentViewController:page animated:YES completion:nil];
}

static void LCSizeTableHeader(UITableView *tableView, UIView *header) {
    if (!header) {
        tableView.tableHeaderView = nil;
        return;
    }
    CGFloat width = tableView.bounds.size.width;
    if (width < 1.0) {
        width = [UIScreen mainScreen].bounds.size.width;
    }
    header.translatesAutoresizingMaskIntoConstraints = YES;
    header.frame = CGRectMake(0, 0, width, 1);
    CGSize size = [header systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                        withHorizontalFittingPriority:UILayoutPriorityRequired
                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    header.frame = CGRectMake(0, 0, width, ceil(size.height));
    tableView.tableHeaderView = header;
}

#pragma mark - Shared snapshot helpers

static NSUInteger LCUpdaterSourceWarningCount(LCUpdaterSnapshot *snapshot) {
    NSUInteger count = 0;
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        if (status.errorMessage.length || status.usedCache) {
            count++;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        if (status.errorMessage.length || status.usedCache) {
            count++;
        }
    }
    return count;
}

static void LCUpdaterRefreshAfterSourceChange(void) {
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSourcesDidChangeNotification object:nil];
    [[LCUpdaterService sharedService] refreshAllIfNeededWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
    }];
}

static LCAppUpdateMatch *LCUpdaterMatchForBundleIdentifier(LCUpdaterSnapshot *snapshot, NSString *bundleIdentifier) {
    if (bundleIdentifier.length == 0) {
        return nil;
    }
    NSArray *matches = [(snapshot.updates ?: @[]) arrayByAddingObjectsFromArray:snapshot.upToDate ?: @[]];
    for (LCAppUpdateMatch *match in matches) {
        if ([match.installed.bundleIdentifier caseInsensitiveCompare:bundleIdentifier] == NSOrderedSame) {
            return match;
        }
    }
    return nil;
}

static LCInstalledApp *LCUpdaterInstalledAppForBundleIdentifier(LCUpdaterSnapshot *snapshot, NSString *bundleIdentifier) {
    if (bundleIdentifier.length == 0) {
        return nil;
    }
    for (LCInstalledApp *app in snapshot.installedApps) {
        if ([app.bundleIdentifier caseInsensitiveCompare:bundleIdentifier] == NSOrderedSame) {
            return app;
        }
    }
    return nil;
}

static LCSourceStatus *LCUpdaterFirstWarningStatus(LCUpdaterSnapshot *snapshot) {
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
        if (status.errorMessage.length || status.usedCache) { return status; }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
        if (status.errorMessage.length || status.usedCache) { return status; }
    }
    return nil;
}

// "上次刷新：11月30日 · 2 个源用缓存" — shown on every main tab, not only in
// Source Management. Cache age matters: a "no updates" result from a stale
// cache is not the same as a fresh one.
static NSString *LCUpdaterStatusLine(LCUpdaterSnapshot *snapshot) {
    if (!snapshot || !snapshot.refreshedAt) { return LCLocalized(@"尚未刷新"); }
    NSUInteger cached = 0;
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) { if (status.usedCache) { cached++; } }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) { if (status.usedCache) { cached++; } }
    NSString *base = LCLocalizedFormat(@"上次刷新：%@", LCFormatRefreshText(snapshot.refreshedAt));
    if (cached > 0) {
        base = [base stringByAppendingFormat:@" · %@", LCLocalizedFormat(@"%lu 个源用缓存", (unsigned long)cached)];
    }
    return base;
}

static NSString * const kReopenHintShownKey = @"LCAppUpdaterReopenHintShown";

// Combined table header for the main tabs: always the refresh status line;
// a warning button naming the failing/cached source(s) when there is one
// (tapping it opens THAT source's detail page, not just the list); a resume
// banner while an Update-All queue is pending; and, the first time the
// plugin is ever opened, a one-line hint that long-pressing LC's bottom tab
// bar reopens it (shown once, then the flag is set).
static UIView *LCMakeTabHeader(CGFloat width,
                               LCUpdaterSnapshot *snapshot,
                               void (^warningHandler)(LCSourceStatus *status),
                               void (^pendingHandler)(void),
                               BOOL showReopenHint) {
    NSMutableArray<UIView *> *rows = [NSMutableArray array];
    if (snapshot) {
        UILabel *status = [[UILabel alloc] init];
        status.translatesAutoresizingMaskIntoConstraints = NO;
        status.font = LCScaledFont(12, UIFontWeightRegular);
        status.textColor = [UIColor secondaryLabelColor];
        status.numberOfLines = 0;
        status.textAlignment = NSTextAlignmentCenter;
        status.adjustsFontForContentSizeCategory = YES;
        status.text = LCUpdaterStatusLine(snapshot);
        [rows addObject:status];
    }
    NSUInteger warningCount = LCUpdaterSourceWarningCount(snapshot);
    if (warningCount > 0) {
        LCSourceStatus *first = LCUpdaterFirstWarningStatus(snapshot);
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        config.image = [UIImage systemImageNamed:@"exclamationmark.triangle.fill"];
        NSString *title = nil;
        if (warningCount == 1 && first.name.length) {
            title = LCLocalizedFormat(@"%@ 加载异常/使用缓存，结果可能不是最新", first.name);
        } else if (first.name.length) {
            title = LCLocalizedFormat(@"%lu 个软件源异常/缓存（%@ 等），结果可能不是最新",
                                      (unsigned long)warningCount, first.name);
        } else {
            title = LCLocalizedFormat(@"%lu 个软件源异常/缓存，结果可能不是最新", (unsigned long)warningCount);
        }
        config.title = title;
        config.imagePadding = 8;
        config.contentInsets = NSDirectionalEdgeInsetsMake(10, 12, 10, 12);
        config.baseForegroundColor = [UIColor labelColor];
        button.configuration = config;
        button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        button.titleLabel.font = LCScaledFont(13, UIFontWeightMedium);
        button.backgroundColor = [[UIColor systemOrangeColor] colorWithAlphaComponent:0.14];
        button.layer.cornerRadius = 10;
        button.layer.cornerCurve = kCACornerCurveContinuous;
        button.accessibilityLabel = title;
        button.accessibilityHint = LCLocalized(@"点按打开该来源的详情");
        [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            if (warningHandler) { warningHandler(LCUpdaterFirstWarningStatus(snapshot)); }
        }] forControlEvents:UIControlEventTouchUpInside];
        [rows addObject:button];
    }
    NSUInteger pendingCount = LCUpdaterPendingInstallQueue().count
        + (LCUpdaterActiveInstall() ? 1 : 0);
    if (pendingCount > 0) {
        UIButton *banner = [UIButton buttonWithType:UIButtonTypeSystem];
        banner.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *config = [UIButtonConfiguration plainButtonConfiguration];
        config.image = [UIImage systemImageNamed:@"arrow.down.circle.fill"];
        config.title = LCLocalizedFormat(@"还有 %lu 个安装待继续，点按自动逐个安装",
                                         (unsigned long)pendingCount);
        config.imagePadding = 8;
        config.contentInsets = NSDirectionalEdgeInsetsMake(10, 12, 10, 12);
        config.baseForegroundColor = [UIColor labelColor];
        banner.configuration = config;
        banner.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        banner.titleLabel.font = LCScaledFont(13, UIFontWeightMedium);
        banner.titleLabel.numberOfLines = 0;
        banner.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.14];
        banner.layer.cornerRadius = 10;
        banner.layer.cornerCurve = kCACornerCurveContinuous;
        [banner addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            if (pendingHandler) { pendingHandler(); }
        }] forControlEvents:UIControlEventTouchUpInside];
        [rows addObject:banner];
    }
    if (showReopenHint && ![[NSUserDefaults standardUserDefaults] boolForKey:kReopenHintShownKey]) {
        UILabel *hint = [[UILabel alloc] init];
        hint.translatesAutoresizingMaskIntoConstraints = NO;
        hint.font = LCScaledFont(12, UIFontWeightRegular);
        hint.textColor = [UIColor secondaryLabelColor];
        hint.numberOfLines = 0;
        hint.textAlignment = NSTextAlignmentCenter;
        hint.adjustsFontForContentSizeCategory = YES;
        hint.text = LCLocalized(@"提示：也可以长按 LiveContainer 底部标签栏打开本插件。");
        [rows addObject:hint];
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kReopenHintShownKey];
    }
    if (rows.count == 0) { return nil; }
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [stack.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    return wrap;
}

@interface LCUpdaterInstalledGroup : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSArray *items;
@end

@implementation LCUpdaterInstalledGroup
@end

@interface LCUpdaterSourceAppsSection : NSObject
@property (nonatomic, strong) LCSourceStatus *status;
@property (nonatomic, copy) NSArray<LCSourceApp *> *apps;
@end

@implementation LCUpdaterSourceAppsSection
@end

#pragma mark - App row cell

@interface LCUpdaterAppCell : UITableViewCell
@property (nonatomic, strong) LCATGlassView *glassView;
@property (nonatomic, strong) UIColor *cardTint;
@property (nonatomic, strong) UIColor *buttonTint;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *sourceLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) NSString *iconToken;
@property (nonatomic, strong) UILabel *metaLabel; // size · date · notes first line
// 来源详情页原样行（非卡片）：三页不设此项，保持彩色卡片。
@property (nonatomic, assign) BOOL plainStyle;
@property (nonatomic, assign) BOOL actionIsUnlock;
#if (LC_BATCH_MASK & 2)
@property (nonatomic, strong) LCDownloadRingView *ringView;
@property (nonatomic, copy) NSString *downloadBundleID;
@property (nonatomic, copy) NSString *metaText;
- (void)refreshDownloadState;
#endif
- (void)applyIcon:(UIImage *)icon;
- (void)applyIconURL:(NSURL *)iconURL;
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style;
- (void)setMetaText:(NSString *)text;
- (void)setActionAccessibilityLabel:(NSString *)label;
- (void)configureTitle:(NSString *)title
           versionFrom:(NSString *)from
             versionTo:(NSString *)to
         emphasizeNew:(BOOL)emphasizeNew
            secondary:(NSString *)secondary
               source:(NSString *)source
          actionTitle:(NSString *)actionTitle
          actionStyle:(LCPillStyle)style;
@end

@implementation LCUpdaterAppCell {
    NSLayoutConstraint *_glassHeightConstraint;
    NSLayoutConstraint *_iconWidthConstraint;
    NSLayoutConstraint *_iconHeightConstraint;
    NSArray<NSLayoutConstraint *> *_cardConstraints;
    NSArray<NSLayoutConstraint *> *_plainConstraints;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryNone;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        _glassView = [[LCATGlassView alloc] initWithCornerRadius:24];
        _glassView.interactiveGlass = NO;
        _glassView.enhancedRim = NO;
        _glassView.userInteractionEnabled = NO;
        _glassView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView = LCMakeAppIconView();
        _iconView.layer.cornerRadius = 14;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightBold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledMono(13, UIFontWeightMedium);
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _versionLabel.numberOfLines = 1;
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _subtitleLabel = [[UILabel alloc] init];
        _subtitleLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.numberOfLines = 2;
        _subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _subtitleLabel.adjustsFontForContentSizeCategory = YES;
        _subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _sourceLabel = [[UILabel alloc] init];
        _sourceLabel.font = LCScaledFont(10, UIFontWeightSemibold);
        _sourceLabel.layer.cornerRadius = 9;
        _sourceLabel.layer.masksToBounds = YES;
        _sourceLabel.textColor = [UIColor secondaryLabelColor];
        _sourceLabel.numberOfLines = 1;
        _sourceLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _sourceLabel.adjustsFontForContentSizeCategory = YES;
        _sourceLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"更新"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        // VoiceOver: the button is a separate element from the row itself.
        // Row tap opens version history; button tap installs/updates.
        _actionButton.accessibilityHint = LCLocalized(@"点按后会先确认，再交给 LiveContainer 安装");
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        _metaLabel.numberOfLines = 2;
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.adjustsFontForContentSizeCategory = YES;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _metaLabel.hidden = YES;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _sourceLabel, _versionLabel, _subtitleLabel, _metaLabel]];
        text.alignment = UIStackViewAlignmentLeading;
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 3.0; // 1.5.0: was 5.0
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
#if (LC_BATCH_MASK & 2)
        // Ring created lazily on first active download (see
        // ensureRingView); every-cell creation was shared by all
        // crashing variants, including A with the manager inert.
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(refreshDownloadState)
                name:LCDownloadProgressDidChangeNotification object:nil];
#endif
        [self.contentView addSubview:_glassView];
        [self.contentView addSubview:_iconView];
        [self.contentView addSubview:text];
        [self.contentView addSubview:_actionButton];
        _glassHeightConstraint = [_glassView.heightAnchor constraintGreaterThanOrEqualToConstant:86];
        _iconWidthConstraint = [_iconView.widthAnchor constraintEqualToConstant:56];
        _iconHeightConstraint = [_iconView.heightAnchor constraintEqualToConstant:56];
        _cardConstraints = @[
            [_iconView.leadingAnchor constraintEqualToAnchor:_glassView.leadingAnchor constant:12],
            [text.topAnchor constraintEqualToAnchor:_glassView.topAnchor constant:12],
            [text.bottomAnchor constraintEqualToAnchor:_glassView.bottomAnchor constant:-12],
            [_actionButton.trailingAnchor constraintEqualToAnchor:_glassView.trailingAnchor constant:-14]
        ];
        _plainConstraints = @[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kAppCellPaddingY],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin]
        ];
        [NSLayoutConstraint activateConstraints:@[
            [_glassView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_glassView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [_glassView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_glassView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            _glassHeightConstraint,
            [_iconView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            _iconWidthConstraint,
            _iconHeightConstraint,
            [_iconView.topAnchor constraintGreaterThanOrEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [_iconView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-kAppCellPaddingY],
            [text.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:kIconTextGap],
            [text.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-kTextButtonGap],
            [_actionButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_titleLabel.widthAnchor constraintLessThanOrEqualToAnchor:text.widthAnchor],
            [_sourceLabel.widthAnchor constraintLessThanOrEqualToAnchor:text.widthAnchor],
            [_versionLabel.widthAnchor constraintLessThanOrEqualToAnchor:text.widthAnchor],
            [_subtitleLabel.widthAnchor constraintLessThanOrEqualToAnchor:text.widthAnchor],
            [_metaLabel.widthAnchor constraintLessThanOrEqualToAnchor:text.widthAnchor]
        ]];
        [NSLayoutConstraint activateConstraints:_cardConstraints];
    }
    return self;
}
- (void)setPlainStyle:(BOOL)plainStyle {
    _plainStyle = plainStyle;
    _glassView.hidden = plainStyle;
    self.backgroundColor = plainStyle ? [UIColor secondarySystemGroupedBackgroundColor] : [UIColor clearColor];
    self.selectionStyle = plainStyle ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone;
    _titleLabel.font = LCScaledFont(16, plainStyle ? UIFontWeightSemibold : UIFontWeightBold);
    _iconView.layer.cornerRadius = plainStyle ? 11 : 14;
    _sourceLabel.font = plainStyle ? LCScaledFont(12, UIFontWeightRegular)
                                   : LCScaledFont(10, UIFontWeightSemibold);
    _sourceLabel.layer.cornerRadius = plainStyle ? 0 : 9;
    _glassHeightConstraint.constant = plainStyle ? 0 : 86;
    _iconWidthConstraint.constant = plainStyle ? kAppIconSize : 56;
    _iconHeightConstraint.constant = plainStyle ? kAppIconSize : 56;
    [NSLayoutConstraint deactivateConstraints:plainStyle ? _cardConstraints : _plainConstraints];
    [NSLayoutConstraint activateConstraints:plainStyle ? _plainConstraints : _cardConstraints];
    if (plainStyle) {
        _titleLabel.textColor = [UIColor labelColor];
        _sourceLabel.textColor = [UIColor secondaryLabelColor];
        _sourceLabel.backgroundColor = nil;
        _versionLabel.textColor = [UIColor secondaryLabelColor];
        _subtitleLabel.textColor = [UIColor secondaryLabelColor];
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        _iconView.tintColor = nil;
    } else {
        [self applyCardColors];
    }
}
- (void)applyCardColors {
    if (self.plainStyle) { return; }
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    if (self.cardTint) {
        [_glassView applyThemeWithTint:self.cardTint borderColor:nil opacity:0.5 isDark:dark
                          glassEnabled:YES preferNativeGlass:YES glassIntensity:0.75];
        _glassView.layer.borderWidth = 0;
        _glassView.layer.borderColor = nil;
    }
    UIColor *primary = dark ? [UIColor colorWithWhite:1 alpha:0.95]
                            : [UIColor colorWithWhite:0.08 alpha:0.95];
    UIColor *secondary = dark ? [UIColor colorWithWhite:1 alpha:0.72]
                              : [UIColor colorWithWhite:0.15 alpha:0.72];
    _titleLabel.textColor = primary;
    _sourceLabel.textColor = primary;
    _versionLabel.textColor = secondary;
    _subtitleLabel.textColor = secondary;
    _metaLabel.textColor = secondary;
    if (self.actionIsUnlock) {
        UIColor *red = [UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0];
        _actionButton.backgroundColor = [red colorWithAlphaComponent:dark ? 0.30 : 0.14];
        [_actionButton setTitleColor:red forState:UIControlStateNormal];
        [_actionButton setTitleColor:red forState:UIControlStateHighlighted];
    } else if (self.buttonTint) {
        _actionButton.backgroundColor = [self.buttonTint colorWithAlphaComponent:dark ? 0.30 : 0.18];
        [_actionButton setTitleColor:self.buttonTint forState:UIControlStateNormal];
        [_actionButton setTitleColor:self.buttonTint forState:UIControlStateHighlighted];
    }
    if (self.buttonTint) {
        _sourceLabel.backgroundColor = [self.buttonTint colorWithAlphaComponent:dark ? 0.28 : 0.15];
        _iconView.tintColor = self.buttonTint;
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [self applyCardColors];
    }
    LCApplyIconBorder(self.iconView);
}
#if (LC_BATCH_MASK & 2)
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self
        name:LCDownloadProgressDidChangeNotification object:nil];
}
#endif
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
#if (LC_BATCH_MASK & 2)
- (void)handleRingTap {
    LCDownloadProgressManager *mgr = [LCDownloadProgressManager sharedManager];
    if ([mgr phaseForBundleID:self.downloadBundleID] ==
            LCDownloadPhaseDownloading) {
        [mgr togglePause];
    }
}
- (LCDownloadRingView *)ensureRingView {
    if (!_ringView) {
        _ringView = [[LCDownloadRingView alloc] init];
        _ringView.translatesAutoresizingMaskIntoConstraints = NO;
        [_ringView addTarget:self action:@selector(handleRingTap)
            forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_ringView];
        [NSLayoutConstraint activateConstraints:@[
            [_ringView.centerXAnchor constraintEqualToAnchor:_actionButton.centerXAnchor],
            [_ringView.centerYAnchor constraintEqualToAnchor:_actionButton.centerYAnchor],
            [_ringView.widthAnchor constraintEqualToConstant:44],
            [_ringView.heightAnchor constraintEqualToConstant:44]
        ]];
    }
    return _ringView;
}
- (void)refreshDownloadState {
    LCDownloadProgressManager *mgr = [LCDownloadProgressManager sharedManager];
    LCDownloadPhase phase = [mgr phaseForBundleID:self.downloadBundleID];
    BOOL active = phase != LCDownloadPhaseNone;
    if (active) { [self ensureRingView]; }
    self.ringView.hidden = !active;
    if (active) self.actionButton.hidden = YES;
    else if (self.actionButton.alpha > 0) self.actionButton.hidden = NO;
    if (!active) {
        if (self.metaText) [self setMetaText:self.metaText];
        return;
    }
    self.ringView.phase = phase;
    self.ringView.progress = mgr.progress;
    self.ringView.paused = mgr.paused;
    [self setMetaText:phase == LCDownloadPhaseQueued
        ? @"等待下载" : mgr.statusText];
}
#endif // (LC_BATCH_MASK & 2)
- (void)setMetaText:(NSString *)text {
    self.metaLabel.text = text.length ? text : nil;
    self.metaLabel.hidden = text.length == 0;
#if (LC_BATCH_MASK & 2)
    // Remember the resting meta line so the download status
    // line can hand it back when the job finishes.
    LCDownloadProgressManager *mgr = [LCDownloadProgressManager sharedManager];
    if ([mgr phaseForBundleID:self.downloadBundleID] ==
            LCDownloadPhaseNone) {
        self.metaText = text;
    }
#endif
}
- (void)setActionAccessibilityLabel:(NSString *)label {
    // e.g. "更新 WeChat 到 3.8.0" — distinct from the row, which opens history.
    self.actionButton.accessibilityLabel = label.length ? label : nil;
}
- (void)applyIcon:(UIImage *)icon {
    self.iconToken = nil;
    LCApplyIcon(self.iconView, icon);
}
- (void)applyIconURL:(NSURL *)iconURL {
    NSString *token = iconURL.absoluteString;
    BOOL sameIcon = [token isEqualToString:self.iconToken];
    self.iconToken = token;
    UIImage *cached = [[LCUpdaterIconLoader sharedLoader]
        cachedIconForURL:iconURL];
    if (cached) {
        LCApplyIcon(self.iconView, cached);
        return;
    }
    // Same icon already on screen: keep it while the load runs
    // instead of resetting to the placeholder (the flash seen on
    // every refresh tick during an update download).
    if (!sameIcon || !self.iconView.image) {
        LCApplyIcon(self.iconView, nil);
    }
    if (token.length == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
        LCUpdaterAppCell *cell = weakSelf;
        if (!cell || ![cell.iconToken isEqualToString:token]) {
            return;
        }
        LCApplyIcon(cell.iconView, image);
    }];
}
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style {
    self.actionIsUnlock = style == LCPillStyleUnlock;
    LCStylePillButton(self.actionButton, title, style);
    self.actionButton.layer.cornerRadius = self.plainStyle ? kActionPillRadius : 16;
    [self applyCardColors];
}
- (void)configureTitle:(NSString *)title
           versionFrom:(NSString *)from
             versionTo:(NSString *)to
         emphasizeNew:(BOOL)emphasizeNew
            secondary:(NSString *)secondary
               source:(NSString *)source
          actionTitle:(NSString *)actionTitle
          actionStyle:(LCPillStyle)style {
    self.titleLabel.text = title;
    self.versionLabel.attributedText = LCVersionTransitionText(from, to, emphasizeNew);
    self.versionLabel.hidden = (from.length + to.length) == 0;
    self.subtitleLabel.text = secondary.length ? secondary : nil;
    self.subtitleLabel.hidden = secondary.length == 0;
    self.sourceLabel.text = source.length
        ? (self.plainStyle ? source : [NSString stringWithFormat:@"  %@  ", source]) : nil;
    self.sourceLabel.hidden = source.length == 0;
    BOOL hasAction = actionTitle.length > 0;
    if (hasAction) {
        [self setActionTitle:actionTitle style:style];
        self.actionButton.alpha = 1.0;
        self.actionButton.enabled = YES;
    } else {
        self.actionButton.alpha = 0.0;
        self.actionButton.enabled = NO;
    }
    self.actionButton.hidden = !hasAction;
    [self setMetaText:nil];
    self.actionButton.accessibilityLabel = nil;
    if (!self.plainStyle) {
        UIColor *bg = nil, *btn = nil;
        LCSGCardPalette(title, nil, &bg, &btn);
        self.cardTint = bg;
        self.buttonTint = btn;
        [self applyCardColors];
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.actionIsUnlock = NO;
#if (LC_BATCH_MASK & 2)
    self.downloadBundleID = nil;
    self.metaText = nil;
    self.ringView.hidden = YES;
#endif
    self.iconToken = nil;
    self.iconView.image = nil;
    self.iconView.tintColor = nil;
    self.actionButton.hidden = NO;
    self.actionButton.alpha = 1.0;
    self.actionButton.enabled = YES;
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.accessibilityLabel = nil;
    [self setMetaText:nil];
    self.accessoryType = UITableViewCellAccessoryNone;
}
@end

#pragma mark - Version history cell

@interface LCUpdaterVersionCell : UITableViewCell
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *notesLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@end

@implementation LCUpdaterVersionCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _versionLabel.textColor = [UIColor labelColor];
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel = [[UILabel alloc] init];
        LCStyleCurrentBadge(_badgeLabel);
        _badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        LCActivateFixedSize(_badgeLabel, kCurrentBadgeWidth, kCurrentBadgeHeight);
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _metaLabel.textColor = [UIColor secondaryLabelColor];
        _metaLabel.numberOfLines = 2;
        _metaLabel.adjustsFontForContentSizeCategory = YES;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _notesLabel = [[UILabel alloc] init];
        _notesLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _notesLabel.textColor = [UIColor secondaryLabelColor];
        _notesLabel.numberOfLines = 8;
        _notesLabel.adjustsFontForContentSizeCategory = YES;
        _notesLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"安装"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[_versionLabel, _badgeLabel]];
        header.axis = UILayoutConstraintAxisHorizontal;
        header.alignment = UIStackViewAlignmentCenter;
        header.spacing = 8;
        header.translatesAutoresizingMaskIntoConstraints = NO;
        [_versionLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_versionLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:header];
        [self.contentView addSubview:_metaLabel];
        [self.contentView addSubview:_notesLabel];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [header.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [header.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [header.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-kTextButtonGap],
            [header.heightAnchor constraintGreaterThanOrEqualToConstant:kActionPillHeight],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_actionButton.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
            [_metaLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_metaLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_metaLabel.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:6],
            [_notesLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_notesLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_notesLabel.topAnchor constraintEqualToAnchor:_metaLabel.bottomAnchor constant:6],
            [_notesLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.alpha = 1.0;
    self.actionButton.accessibilityLabel = nil;
}
@end

#pragma mark - Source row cell

typedef NS_ENUM(NSInteger, LCUpdaterSourceHealth) {
    LCUpdaterSourceHealthHealthy = 0,
    LCUpdaterSourceHealthCached,
    LCUpdaterSourceHealthFailed
};

@interface LCUpdaterSourceCell : UITableViewCell
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *detailLabel;
- (void)setGitHubBadge:(BOOL)github;
- (void)setHealth:(LCUpdaterSourceHealth)health;
@end

@implementation LCUpdaterSourceCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _statusDot = [[UIView alloc] init];
        _statusDot.translatesAutoresizingMaskIntoConstraints = NO;
        _statusDot.layer.cornerRadius = 4.0;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel = [[UILabel alloc] init];
        LCStyleTypeBadge(_badgeLabel, NO);
        LCActivateFixedSize(_badgeLabel, kTypeBadgeWidth, kTypeBadgeHeight);
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 2; // 1.5.0: was 3 (URL line dropped)
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_titleLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_titleLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:_statusDot];
        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_badgeLabel];
        [self.contentView addSubview:_detailLabel];
        [NSLayoutConstraint activateConstraints:@[
            [_statusDot.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_statusDot.centerYAnchor constraintEqualToAnchor:_titleLabel.centerYAnchor],
            [_statusDot.widthAnchor constraintEqualToConstant:8],
            [_statusDot.heightAnchor constraintEqualToConstant:8],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:_statusDot.trailingAnchor constant:10],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kAppCellPaddingY],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:_badgeLabel.leadingAnchor constant:-8],
            [_badgeLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-4],
            [_badgeLabel.centerYAnchor constraintEqualToAnchor:_titleLabel.centerYAnchor],
            [_detailLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_detailLabel.trailingAnchor constraintEqualToAnchor:_badgeLabel.trailingAnchor],
            [_detailLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:5],
            [_detailLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kAppCellPaddingY]
        ]];
    }
    return self;
}
- (void)setGitHubBadge:(BOOL)github {
    LCStyleTypeBadge(self.badgeLabel, github);
}
- (void)setHealth:(LCUpdaterSourceHealth)health {
    UIColor *color = [UIColor systemGreenColor];
    if (health == LCUpdaterSourceHealthCached) {
        color = [UIColor systemOrangeColor];
    } else if (health == LCUpdaterSourceHealthFailed) {
        color = [UIColor systemRedColor];
    }
    self.statusDot.backgroundColor = color;
}
@end

#pragma mark - Empty state cell

@interface LCUpdaterEmptyCell : UITableViewCell
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, copy) void (^actionHandler)(void);
@end

@implementation LCUpdaterEmptyCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _iconView = [[UIImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.tintColor = [UIColor tertiaryLabelColor];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.textAlignment = NSTextAlignmentCenter;
        _titleLabel.numberOfLines = 0;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.textAlignment = NSTextAlignmentCenter;
        _detailLabel.numberOfLines = 0;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakeCTAButton(LCLocalized(@"添加软件源"));
        _actionButton.hidden = YES;
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _titleLabel, _detailLabel, _actionButton]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.alignment = UIStackViewAlignmentCenter;
        stack.spacing = 10;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.widthAnchor constraintEqualToConstant:40],
            [_iconView.heightAnchor constraintEqualToConstant:40],
            [stack.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:24],
            [stack.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-24],
            [stack.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:28],
            [stack.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-28]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        self.actionHandler();
    }
}
- (void)configureSymbol:(NSString *)symbol title:(NSString *)title detail:(NSString *)detail actionTitle:(NSString *)actionTitle {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:40 weight:UIImageSymbolWeightRegular];
    self.iconView.image = symbol.length ? [UIImage systemImageNamed:symbol withConfiguration:config] : nil;
    self.iconView.tintColor = [UIColor tertiaryLabelColor];
    self.titleLabel.text = title;
    self.detailLabel.text = detail;
    self.actionButton.hidden = actionTitle.length == 0;
    if (actionTitle.length) {
        LCStylePillButton(self.actionButton, actionTitle, LCPillStylePrimary);
        self.actionButton.layer.cornerRadius = 18.0;
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.alpha = 1.0;
}
@end


#pragma mark - Forward declarations


@interface LCUpdaterVersionsViewController : UITableViewController
- (instancetype)initWithTitle:(NSString *)title
                    installed:(LCInstalledApp * _Nullable)installed
                     versions:(NSArray<LCSourceVersion *> *)versions
                        match:(LCAppUpdateMatch * _Nullable)match
           bundleIdentifier:(NSString * _Nullable)bundleIdentifier
                      iconURL:(NSURL * _Nullable)iconURL;
- (void)refreshAfterUnlock;
@end

@interface LCUpdaterAddSourceViewController : UITableViewController
@end

@interface LCUpdaterSettingsViewController : UITableViewController
@end

@interface LCUpdaterBindViewController : UITableViewController
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed;
@end


static UIView *LCMakeAppSummaryHeader(CGFloat width,
                                      NSString *name,
                                      LCInstalledApp *installed,
                                      LCAppUpdateMatch *match,
                                      NSString *bundleIdentifier,
                                      NSURL *iconURL,
                                      NSArray<LCSourceVersion *> *versions) {
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = LCMakeAppIconView();
    LCApplyIcon(icon, installed.icon);
    if (!installed.icon && iconURL.absoluteString.length) {
        __weak UIImageView *weakIcon = icon;
        [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
            if (image) {
                LCApplyIcon(weakIcon, image);
            }
        }];
    }
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = name.length ? name : (installed.displayName ?: LCLocalized(@"应用"));
    UILabel *bundle = [[UILabel alloc] init];
    bundle.translatesAutoresizingMaskIntoConstraints = NO;
    bundle.font = LCScaledFont(12, UIFontWeightRegular);
    bundle.textColor = [UIColor secondaryLabelColor];
    bundle.numberOfLines = 2;
    bundle.adjustsFontForContentSizeCategory = YES;
    bundle.lineBreakMode = NSLineBreakByTruncatingMiddle;
    if (installed) {
        bundle.text = installed.secondaryLabel.length ? installed.secondaryLabel : LCLocalized(@"应用信息不可用");
    } else if (bundleIdentifier.length) {
        bundle.text = LCLocalizedFormat(@"%@ · 尚未安装", bundleIdentifier);
    } else {
        bundle.text = LCLocalized(@"尚未安装");
    }
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.textColor = [UIColor secondaryLabelColor];
    version.adjustsFontForContentSizeCategory = YES;
    version.text = installed.version.length ? LCLocalizedFormat(@"已安装 %@", installed.version) : LCLocalized(@"当前未安装此应用");
    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(13, UIFontWeightSemibold);
    status.adjustsFontForContentSizeCategory = YES;
    status.numberOfLines = 2;
    if (installed && match.hasUpdate && match.sourceApp.latestVersion.displayVersion.length) {
        status.text = LCLocalizedFormat(@"可更新到 %@", match.sourceApp.latestVersion.displayVersion);
        status.textColor = [UIColor systemBlueColor];
    } else if (installed && versions.count > 0) {
        status.text = LCLocalized(@"已是最新版本");
        status.textColor = [UIColor systemGreenColor];
    } else if (installed) {
        status.text = LCLocalized(@"未匹配软件源");
        status.textColor = [UIColor systemOrangeColor];
    } else {
        status.text = LCLocalized(@"可从下方列表选择版本安装");
        status.textColor = [UIColor secondaryLabelColor];
    }
    NSMutableOrderedSet<NSString *> *sourceNames = [NSMutableOrderedSet orderedSet];
    for (LCSourceVersion *item in versions) {
        if (item.sourceName.length) {
            [sourceNames addObject:item.sourceName];
        }
    }
    if (sourceNames.count == 0 && match.sourceApp.sourceName.length) {
        [sourceNames addObject:match.sourceApp.sourceName];
    }
    UILabel *sources = [[UILabel alloc] init];
    sources.translatesAutoresizingMaskIntoConstraints = NO;
    sources.font = LCScaledFont(12, UIFontWeightRegular);
    sources.textColor = [UIColor secondaryLabelColor];
    sources.adjustsFontForContentSizeCategory = YES;
    sources.numberOfLines = 2;
    sources.lineBreakMode = NSLineBreakByTruncatingTail;
    sources.text = sourceNames.count ? LCLocalizedFormat(@"来源：%@", [sourceNames.array componentsJoinedByString:LCLocalized(@"、")]) : nil;
    sources.hidden = sources.text.length == 0;
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, bundle, version, status, sources]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:kAppIconSize],
        [icon.heightAnchor constraintEqualToConstant:kAppIconSize],
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    return wrap;
}

#pragma mark - Versions

@implementation LCUpdaterVersionsViewController {
    NSString *_pageTitle;
    LCInstalledApp *_installed;
    NSArray<LCSourceVersion *> *_versions;
    LCAppUpdateMatch *_match;
    NSString *_bundleIdentifier;
    NSURL *_iconURL;
}
- (instancetype)initWithTitle:(NSString *)title
                    installed:(LCInstalledApp *)installed
                     versions:(NSArray<LCSourceVersion *> *)versions
                        match:(LCAppUpdateMatch *)match
           bundleIdentifier:(NSString *)bundleIdentifier
                      iconURL:(NSURL *)iconURL {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _pageTitle = [title copy];
        _installed = installed;
        _versions = [versions copy] ?: @[];
        _match = match;
        _bundleIdentifier = [bundleIdentifier copy];
        _iconURL = iconURL;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _pageTitle.length ? _pageTitle : LCLocalized(@"历史版本");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 128;
    [self.tableView registerClass:[LCUpdaterVersionCell class] forCellReuseIdentifier:@"ver"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    [self reloadAppHeader];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self reloadAppHeader];
    }
}
- (void)reloadAppHeader {
    LCSizeTableHeader(self.tableView,
                      LCMakeAppSummaryHeader(self.tableView.bounds.size.width,
                                             _pageTitle,
                                             _installed,
                                             _match,
                                             _bundleIdentifier,
                                             _iconURL,
                                             _versions));
}
- (void)refreshAfterUnlock {
    // 解锁成功后 refreshAll 已换新 snapshot；本页 _versions/_match 还是
    // 解锁前的旧对象，只 reloadData 会继续显示红字「解锁」。按包名 +
    // 原来源从新 library 换回同一应用，再刷新表头与列表。
    LCUpdaterSnapshot *snapshot = [LCUpdaterService sharedService].latestSnapshot;
    LCSourceApp *fresh = nil;
    NSURL *sourceURL = _match.sourceApp.sourceURL;
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        if ([app.bundleIdentifier caseInsensitiveCompare:_bundleIdentifier ?: @""] != NSOrderedSame) continue;
        if (!fresh) fresh = app;
        if (sourceURL && [app.sourceURL isEqual:sourceURL]) { fresh = app; break; }
    }
    if (fresh) {
        _versions = [fresh.versions copy] ?: @[];
        if (!_match) _match = [[LCAppUpdateMatch alloc] init];
        _match.installed = _installed;
        _match.sourceApp = fresh;
        _match.allVersions = _versions;
        [self reloadAppHeader];
    }
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // 1.5.1: section 1 is the copy-bundle-ID row (moved out of the
    // Manage sheet to keep it compact). Only when we know the bundle ID.
    (void)tableView;
    return _bundleIdentifier.length ? 2 : 1;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 1) {
        return 1;
    }
    return _versions.count > 0 ? (NSInteger)_versions.count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 1) {
        return LCLocalized(@"包名");
    }
    return LCLocalizedFormat(@"历史版本 · %lu", (unsigned long)_versions.count);
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"copy"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"copy"];
        }
        cell.textLabel.text = LCLocalized(@"复制包名");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.detailTextLabel.text = _bundleIdentifier;
        cell.detailTextLabel.numberOfLines = 1;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (_versions.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (_installed) {
            [empty configureSymbol:@"questionmark.circle" title:LCLocalized(@"未匹配软件源") detail:LCLocalized(@"没有找到这个包名对应的 JSON 源或已绑定 GitHub 仓库。") actionTitle:nil];
        } else {
            [empty configureSymbol:@"clock" title:LCLocalized(@"没有可安装的版本") detail:LCLocalized(@"这个应用在当前软件源里还没有可下载的 IPA。") actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterVersionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ver" forIndexPath:indexPath];
    LCSourceVersion *version = _versions[indexPath.row];
    BOOL current = _installed && [version matchesInstalled:_installed];
    cell.versionLabel.text = [version displayVersion];
    cell.badgeLabel.hidden = !current;
    NSMutableArray *meta = [NSMutableArray array];
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) {
        [meta addObject:date];
    }
    NSString *size = LCFormatSize(version.size);
    if (size.length) {
        [meta addObject:size];
    }
    if (version.sourceName.length) {
        [meta addObject:version.sourceName];
    }
    if (version.assetName.length) {
        [meta addObject:version.assetName];
    }
    cell.metaLabel.text = [meta componentsJoinedByString:@" · "];
    cell.metaLabel.hidden = meta.count == 0;
    NSAttributedString *notes = LCNotesAttributedString(version.localizedDescription);
    cell.notesLabel.attributedText = notes;
    cell.notesLabel.hidden = notes.length == 0;
    if (version.localizedDescription.length) {
        __weak LCUpdaterVersionCell *weakCell = cell;
        NSString *originalNotes = version.localizedDescription;
        LCUpdaterMaybeTranslateText(originalNotes, ^(NSString *translated) {
            LCUpdaterVersionCell *strongCell = weakCell;
            if (!strongCell) return;
            NSAttributedString *rendered = LCNotesAttributedString(translated);
            strongCell.notesLabel.attributedText = rendered;
            strongCell.notesLabel.hidden = rendered.length == 0;
        });
    }
    BOOL lockedNoDownload = version.downloadURL == nil && _match.sourceApp.locked;
    cell.actionButton.hidden = version.downloadURL == nil && !lockedNoDownload;
    LCStylePillButton(cell.actionButton,
        lockedNoDownload ? LCLocalized(@"解锁")
            : (current ? LCLocalized(@"重装") : LCLocalized(@"安装")),
        lockedNoDownload ? LCPillStyleUnlock
            : (current ? LCPillStyleSecondary : LCPillStylePrimary));
    cell.actionButton.accessibilityLabel = LCLocalizedFormat(@"%@ %@",
        lockedNoDownload ? LCLocalized(@"解锁")
            : (current ? LCLocalized(@"重装") : LCLocalized(@"安装")),
        version.displayVersion);
    cell.actionButton.accessibilityHint = lockedNoDownload
        ? LCLocalized(@"输入 UDID 和解锁码兑换，成功后刷新源并可直接安装。UDID 只会通过 HTTPS 发给这个源。")
        : LCLocalized(@"点按后会先确认，再交给 LiveContainer 安装");
    __weak typeof(self) weakSelf = self;
    LCSourceVersion *picked = version;
    // Capture value copies only: reading _installed/_pageTitle/
    // _bundleIdentifier inside the block captures self strongly,
    // and table -> reused cell -> handler -> controller -> table
    // kept this page alive forever.
    NSString *appName = _installed.displayName.length ? _installed.displayName : _pageTitle;
    NSString *installedVersion = _installed.version;
    NSString *bundleIdentifier = _bundleIdentifier;
    LCSourceApp *lockedApp = _match.sourceApp;
    cell.actionHandler = ^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (!picked.downloadURL) {
            if (lockedApp.locked) {
                LCUpdaterPresentUnlock(controller, appName,
                    lockedApp.unlockURL, lockedApp.payURL,
                    lockedApp.sourceURL, ^(BOOL success) {
                        if (success) [controller refreshAfterUnlock];
                    });
            }
            return;
        }
        LCUpdaterConfirmInstall(controller,
                                appName,
                                installedVersion,
                                picked.displayVersion,
                                picked,
                                current ? LCLocalized(@"重装") : LCLocalized(@"安装"),
                                ^{
            LCDismissAndInstallApp(controller, picked.downloadURL,
                                   bundleIdentifier,
                                   appName,
                                   nil, picked.displayVersion);
        });
    };
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1 || !_bundleIdentifier.length) {
        return;
    }
    [UIPasteboard generalPasteboard].string = _bundleIdentifier;
    LCATGlassAlertController *done = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"已复制")
                                                                  message:nil
                                                           preferredStyle:LCATGlassAlertStyleAlert];
    [done addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
    [self presentViewController:done animated:YES completion:nil];
}
@end

#pragma mark - Updates tab

@interface LCUpdaterUpdatesViewController : UITableViewController <UISearchResultsUpdating>
@end

@implementation LCUpdaterUpdatesViewController {
    LCUpdaterSnapshot *_snapshot;
    UIRefreshControl *_refresh;
    UISearchController *_search;
    UIBarButtonItem *_updateAllItem;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"更新");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    _updateAllItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"全部更新")
                                                      style:UIBarButtonItemStylePlain
                                                     target:self
                                                     action:@selector(updateAllTapped)];
    self.navigationItem.rightBarButtonItems = @[
        LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"刷新"), self, @selector(manualRefresh)),
        _updateAllItem
    ];
    _search = LCInstallSearch(self, LCLocalized(@"搜索应用、包名或来源"));
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 106;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    if (!_snapshot) {
        [self manualRefresh];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    // 角标同步：插件/自更新计数变化时（无新快照）更新页角标也跟总角标走。
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(syncBadgeValue) name:LCUpdaterBadgeDidChangeNotification object:nil];
}
- (void)syncBadgeValue {
    NSUInteger total = [LCUpdaterUI sharedUI].badgeCount;
    self.tabBarItem.badgeValue = total ? (total > 99 ? @"99+" : [NSString stringWithFormat:@"%lu", (unsigned long)total]) : nil;
    self.navigationController.tabBarItem.badgeValue = self.tabBarItem.badgeValue;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 原生源页装完回来也要刷新已安装状态，不只插件链式安装。
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
    }];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
#if (LC_BATCH_MASK & 64)
    CGFloat tableWidth = self.tableView.bounds.size.width;
    if (header && tableWidth > 1.0 &&
        fabs(header.frame.size.width - tableWidth) > 0.5) {
#else
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
#endif
        [self refreshWarningHeader];
    }
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    // Always reconcile (even mid-chain): banner count must match the
    // update list, stale/duplicate entries must not survive a refresh.
    LCUpdaterReconcileInstallQueueWithSnapshot(snapshot);
    [_refresh endRefreshing];
    [self refreshWarningHeader];
    [self.tableView reloadData];
    NSUInteger count = snapshot.updateCount;
    // 角标同步：更新页角标显示总角标（应用+插件+自更新），与源页按钮、
    // 宿主首个标签一致，不再只写应用更新数把总角标覆盖掉。
    if (snapshot) [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
    [self syncBadgeValue];
    _updateAllItem.enabled = count > 0;
}
- (void)refreshWarningHeader {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
#if (LC_BATCH_MASK & 64)
    if (width <= 1.0) {
        return;
    }
#endif
    __weak typeof(self) weakSelf = self;
    UIView *header = LCMakeTabHeader(width, _snapshot,
        ^(LCSourceStatus *status) { LCUpdaterOpenSourceDetail(weakSelf.tabBarController, status); },
        ^{ [weakSelf resumePendingInstalls]; },
        YES);
    LCSizeTableHeader(self.tableView, header);
}
- (void)openSourceManagement {
    LCUpdaterOpenSourceManagement(self.tabBarController);
}
- (NSArray<LCAppUpdateMatch *> *)filteredUpdates {
    NSString *query = [_search.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if (query.length == 0) { return _snapshot.updates ?: @[]; }
    NSMutableArray *out = [NSMutableArray array];
    for (LCAppUpdateMatch *match in _snapshot.updates ?: @[]) {
        if (LCUpdaterMatchMatchesQuery(match, query)) { [out addObject:match]; }
    }
    return out;
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    _updateAllItem.enabled = [self filteredUpdates].count > 0;
    [self.tableView reloadData];
}
// Update All: one confirmation listing every update in the current
// search scope, then that batch
// installs automatically one by one (see the chain watcher above).
- (void)updateAllTapped {
    // Scoped to the current search/filter: what you see is what updates.
    NSArray<LCAppUpdateMatch *> *items = [self filteredUpdates];
    if (items.count == 0) { return; }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (LCAppUpdateMatch *match in items) {
        [lines addObject:[NSString stringWithFormat:@"%@  %@ → %@",
                          match.installed.displayName,
                          match.installed.version ?: @"?",
                          match.sourceApp.latestVersion.displayVersion ?: @"?"]];
    }
    if (lines.count > 8) {
        lines = [[lines subarrayWithRange:NSMakeRange(0, 8)] mutableCopy];
        [lines addObject:LCLocalizedFormat(@"等 %lu 个应用…", (unsigned long)items.count)];
    }
    NSString *handoff = _search.searchBar.text.length
        ? LCLocalized(@"仅更新当前搜索范围内的应用。将逐个自动交给 LiveContainer 安装，装完一个自动继续下一个，直到全部完成。")
        : LCLocalized(@"将逐个自动交给 LiveContainer 安装，装完一个自动继续下一个，直到全部完成。");
    // 1.5.6: blank line before the handoff note — same fix as the
    // single-install alert: it is a footnote, not another app line.
    NSMutableArray<NSString *> *plainLines = [lines mutableCopy];
    [plainLines addObject:@""];
    [plainLines addObject:handoff];
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalizedFormat(@"全部更新（%lu）", (unsigned long)items.count)
                                                                   message:[plainLines componentsJoinedByString:@"\n"]
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    // 1.5.7: the handoff note in smaller grey text, like the single-install alert.
    LCUpdaterSetAlertFootnote(alert, lines, handoff);
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    LCATGlassAlertAction *updateAll = [LCATGlassAlertAction actionWithTitle:LCLocalized(@"全部更新") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        LCUpdaterUpdatesViewController *controller = weakSelf;
        if (!controller) { return; }
        NSMutableArray *queue = [NSMutableArray array];
        for (LCAppUpdateMatch *match in items) {
            NSDictionary *entry = LCUpdaterPendingInstallDict(match.installed.displayName,
                                                              match.installed.bundleIdentifier,
                                                              match.installed.version,
                                                              match.sourceApp.latestVersion.displayVersion,
                                                              match.sourceApp.latestVersion.downloadURL);
            if (entry) { [queue addObject:entry]; }
        }
        // Explicit new batch supersedes any wedged active item: the
        // user is in the manager confirming, so nothing is mid-install
        // on screen; keeping the old active excluded it from the queue
        // and StartNext then no-oped on it (tap did nothing).
        if (LCUpdaterActiveInstall()) {
            LCUpdaterChainLog(@"updateAll clears previous active %@",
                              LCSafeString(LCUpdaterActiveInstall()[@"name"]) ?: @"?");
            LCUpdaterSaveActiveInstall(nil);
            LCUpdaterChainStopWatcher();
        }
        LCUpdaterEnqueuePendingInstalls(queue);
        LCUpdaterLightHaptic();
        LCUpdaterSetAutoInstallChainActive(YES);
        LCUpdaterChainCompletedCount = 0;
        [controller refreshWarningHeader];
        LCUpdaterChainStartNext(controller);
    }];
    [alert addAction:updateAll];
    // 1.5.6: preferred action, so iOS bolds it like the single-install alert.
    alert.preferredAction = updateAll;
    [self presentViewController:alert animated:YES completion:nil];
}
// Resume from the banner: the batch was already confirmed once, so
// just restart the automatic chain — no per-item confirmation.
- (void)resumePendingInstalls {
    // Reconcile first so the banner can never act on phantom entries.
    LCUpdaterReconcileInstallQueueWithSnapshot(_snapshot);
    if (LCUpdaterPendingInstallQueue().count == 0 && !LCUpdaterActiveInstall()) {
        LCUpdaterChainLog(@"banner tap: queue empty after reconcile");
        [self refreshWarningHeader];
        return;
    }
    LCUpdaterChainLog(@"banner tap: queue %lu active %@",
                      (unsigned long)LCUpdaterPendingInstallQueue().count,
                      LCSafeString(LCUpdaterActiveInstall()[@"name"]) ?: @"-");
    LCUpdaterSetAutoInstallChainActive(YES);
    LCUpdaterChainReleaseStaleActive(60);
    NSDictionary *active = LCUpdaterActiveInstall();
    if (active && LCUpdaterHostInstallUIBusy()) {
        // LC is mid-install: dismiss so the user sees it, watcher
        // continues the chain when it lands.
        LCUpdaterChainEnsureWatcher();
        [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    if (active) {
        // Active on paper but nothing is installing (handoff was
        // swallowed): re-hand this exact item now — a banner tap must
        // visibly do something, never just start a watcher.
        NSMutableDictionary *retry = [active mutableCopy];
        retry[@"attempts"] = @([active[@"attempts"] integerValue] + 1);
        retry[@"startedAt"] = @([[NSDate date] timeIntervalSince1970]);
        LCUpdaterSaveActiveInstall(retry);
        NSURL *url = [NSURL URLWithString:LCSafeString(retry[@"url"]) ?: @""];
        LCUpdaterChainLog(@"banner re-hand active %@ (%@)",
                          LCSafeString(retry[@"name"]) ?: @"?", url.absoluteString ?: @"invalid");
        if (url) {
            LCDismissAndInstallApp(self, url, LCSafeString(retry[@"bundle"]),
                                   LCSafeString(retry[@"name"]), nil,
                                   LCSafeString(retry[@"to"]));
            LCUpdaterChainEnsureWatcher();
        } else {
            LCUpdaterChainFailActive(retry, LCLocalized(@"下载链接无效"));
            [self refreshWarningHeader];
        }
        return;
    }
    [self refreshWarningHeader];
    LCUpdaterChainStartNext(self);
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterUpdatesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    NSUInteger count = [self filteredUpdates].count;
    return count > 0 ? (NSInteger)count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return LCLocalizedFormat(@"可更新 · %lu", (unsigned long)([self filteredUpdates].count));
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSArray<LCAppUpdateMatch *> *items = [self filteredUpdates];
    if (items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        __weak typeof(self) weakSelf = self;
        if (!_snapshot) {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"正在检查更新") detail:LCLocalized(@"正在读取已安装应用和软件源…") actionTitle:nil];
        } else if (_snapshot.jsonStatuses.count == 0 && _snapshot.gitHubStatuses.count == 0) {
            [empty configureSymbol:@"tray.and.arrow.down" title:LCLocalized(@"还没有软件源") detail:LCLocalized(@"添加 JSON 源或 GitHub 仓库后即可检查更新。") actionTitle:LCLocalized(@"添加软件源")];
            empty.actionHandler = ^{
                LCUpdaterPresentAddSource(weakSelf);
            };
        } else if (_search.searchBar.text.length > 0) {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"没有匹配的应用") detail:LCLocalized(@"清空搜索或换一个关键词。") actionTitle:nil];
        } else if (LCUpdaterSourceWarningCount(_snapshot) > 0) {
            [empty configureSymbol:@"exclamationmark.triangle" title:LCLocalized(@"软件源状态有异常") detail:LCLocalized(@"部分源无法读取或已回退缓存，更新结果可能不是最新。") actionTitle:LCLocalized(@"查看源管理")];
            empty.actionHandler = ^{
                [weakSelf openSourceManagement];
            };
        } else {
            [empty configureSymbol:@"checkmark.circle" title:LCLocalized(@"暂无可用更新") detail:LCLocalized(@"没有应用需要更新，或还没有匹配到软件源。") actionTitle:LCLocalized(@"刷新检查")];
            empty.actionHandler = ^{
                [weakSelf manualRefresh];
            };
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
#if (LC_BATCH_MASK & (8|16|32))
    if (indexPath.row < 0 || (NSUInteger)indexPath.row >= items.count) {
        return cell;
    }
#endif
    LCAppUpdateMatch *match = items[indexPath.row];
    if (match.installed.icon) {
        [cell applyIcon:match.installed.icon];
    } else {
        [cell applyIconURL:match.sourceApp.iconURL];
    }
    // 1.5.0: compact rows — bundle ID and source name already show on the
    // Versions detail page, so rows keep only name + version + pill.
    [cell configureTitle:match.installed.displayName
             versionFrom:match.installed.version ?: @"?"
               versionTo:(match.sourceApp.latestVersion.displayVersion ?: @"?")
           emphasizeNew:match.hasUpdate
              secondary:nil
                 source:match.sourceApp.sourceName
            actionTitle:match.hasUpdate ? LCLocalized(@"更新") : LCLocalized(@"重装")
            actionStyle:match.hasUpdate ? LCPillStylePrimary : LCPillStyleNeutral];
    // Row meta: size · date only (notes first line moved to the Versions
    // detail page, 1.5.0).
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(match.sourceApp.latestVersion.size);
    if (size.length) { [meta addObject:size]; }
    NSString *date = LCFormatDate(match.sourceApp.latestVersion.releaseDate);
    if (date.length) { [meta addObject:date]; }
#if (LC_BATCH_MASK & 2)
    cell.downloadBundleID = match.installed.bundleIdentifier;
#endif
    [cell setMetaText:[meta componentsJoinedByString:@" · "]];
#if (LC_BATCH_MASK & 2)
    [cell refreshDownloadState];
#endif
    [cell setActionAccessibilityLabel:LCLocalizedFormat(@"%@ %@ 到 %@",
        match.hasUpdate ? LCLocalized(@"更新") : LCLocalized(@"重装"),
        match.installed.displayName,
        match.sourceApp.latestVersion.displayVersion ?: @"?")];
    __weak typeof(self) weakSelf = self;
    LCSourceVersion *latest = match.sourceApp.latestVersion;
    cell.actionHandler = ^{
        LCUpdaterUpdatesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterConfirmInstall(controller,
                                match.installed.displayName,
                                match.installed.version,
                                latest.displayVersion,
                                latest,
                                match.hasUpdate ? LCLocalized(@"更新") : LCLocalized(@"重装"),
                                ^{
            LCDismissAndInstallApp(controller, latest.downloadURL,
                                   match.installed.bundleIdentifier.length ? match.installed.bundleIdentifier : match.sourceApp.bundleIdentifier,
                                   match.installed.displayName,
                                   match.sourceApp.iconURL, latest.displayVersion);
        });
    };
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSArray<LCAppUpdateMatch *> *items = [self filteredUpdates];
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCAppUpdateMatch *match = items[indexPath.row];
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:LCLocalized(@"历史版本")
                                                                                        installed:match.installed
                                                                                         versions:match.allVersions
                                                                                            match:match
                                                                                 bundleIdentifier:match.installed.bundleIdentifier
                                                                                          iconURL:match.sourceApp.iconURL];
    [self.navigationController pushViewController:page animated:YES];
}
@end

#pragma mark - Installed tab

static BOOL LCUpdaterStringContainsQuery(NSString *value, NSString *query) {
    return query.length == 0 || [value.lowercaseString containsString:query];
}

static BOOL LCUpdaterMatchMatchesQuery(LCAppUpdateMatch *match, NSString *query) {
    return LCUpdaterStringContainsQuery(match.installed.displayName, query) ||
           LCUpdaterStringContainsQuery(match.installed.bundleIdentifier, query) ||
           LCUpdaterStringContainsQuery(match.sourceApp.sourceName, query);
}

@interface LCUpdaterInstalledViewController : UITableViewController <UISearchResultsUpdating>
@end

@interface LCUpdaterInstalledManageViewController : UITableViewController
- (instancetype)initWithApp:(LCInstalledApp *)app match:(LCAppUpdateMatch * _Nullable)match;
@end

@implementation LCUpdaterInstalledViewController {
    LCUpdaterSnapshot *_snapshot;
    UIRefreshControl *_refresh;
    UISearchController *_search;
    NSArray<LCUpdaterInstalledGroup *> *_groups;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"已安装");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    self.navigationItem.rightBarButtonItem = LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"刷新"), self, @selector(manualRefresh));
    _search = LCInstallSearch(self, LCLocalized(@"搜索应用、包名或来源"));
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 106;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    if (!_snapshot) {
        [self manualRefresh];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
#if (LC_BATCH_MASK & 64)
    CGFloat tableWidth = self.tableView.bounds.size.width;
    if (header && tableWidth > 1.0 &&
        fabs(header.frame.size.width - tableWidth) > 0.5) {
#else
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
#endif
        [self refreshWarningHeader];
    }
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
#if (LC_BATCH_MASK & 64)
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self applySnapshot:snapshot];
        });
        return;
    }
#endif
    _snapshot = snapshot;
    // Always reconcile (even mid-chain): banner count must match the
    // update list, stale/duplicate entries must not survive a refresh.
    LCUpdaterReconcileInstallQueueWithSnapshot(snapshot);
    [_refresh endRefreshing];
    [self rebuildGroups];
    [self refreshWarningHeader];
    [self.tableView reloadData];
}
- (void)rebuildGroups {
    NSString *query = [_search.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    NSMutableArray<LCUpdaterInstalledGroup *> *groups = [NSMutableArray array];
    NSMutableArray *updates = [NSMutableArray array];
    NSMutableArray *latest = [NSMutableArray array];
    NSMutableArray *unmatched = [NSMutableArray array];
    for (LCAppUpdateMatch *match in _snapshot.updates) {
        if (LCUpdaterMatchMatchesQuery(match, query)) {
            [updates addObject:match];
        }
    }
    for (LCAppUpdateMatch *match in _snapshot.upToDate) {
        if (LCUpdaterMatchMatchesQuery(match, query)) {
            [latest addObject:match];
        }
    }
    for (LCInstalledApp *app in _snapshot.unmatchedApps) {
        BOOL matches = LCUpdaterStringContainsQuery(app.displayName, query) ||
                       LCUpdaterStringContainsQuery(app.bundleIdentifier, query) ||
                       LCUpdaterStringContainsQuery(app.remark, query);
        if (matches) {
            [unmatched addObject:app];
        }
    }
    if (updates.count) {
        LCUpdaterInstalledGroup *group = [[LCUpdaterInstalledGroup alloc] init];
        group.title = LCLocalizedFormat(@"可更新 · %lu", (unsigned long)updates.count);
        #if (LC_BATCH_MASK & 64)
        group.items = [updates copy];
#else
        group.items = updates;
#endif
        [groups addObject:group];
    }
    if (latest.count) {
        LCUpdaterInstalledGroup *group = [[LCUpdaterInstalledGroup alloc] init];
        group.title = LCLocalizedFormat(@"已是最新 · %lu", (unsigned long)latest.count);
        #if (LC_BATCH_MASK & 64)
        group.items = [latest copy];
#else
        group.items = latest;
#endif
        [groups addObject:group];
    }
    if (unmatched.count) {
        LCUpdaterInstalledGroup *group = [[LCUpdaterInstalledGroup alloc] init];
        group.title = LCLocalizedFormat(@"未匹配软件源 · %lu", (unsigned long)unmatched.count);
        #if (LC_BATCH_MASK & 64)
        group.items = [unmatched copy];
#else
        group.items = unmatched;
#endif
        [groups addObject:group];
    }
    _groups = groups;
}
- (void)refreshWarningHeader {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
#if (LC_BATCH_MASK & 64)
    if (width <= 1.0) {
        return;
    }
#endif
    __weak typeof(self) weakSelf = self;
    UIView *header = LCMakeTabHeader(width, _snapshot,
        ^(LCSourceStatus *status) { LCUpdaterOpenSourceDetail(weakSelf.tabBarController, status); },
        nil, NO);
    LCSizeTableHeader(self.tableView, header);
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self rebuildGroups];
    [self.tableView reloadData];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterInstalledViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (!_snapshot || _snapshot.installedApps.count == 0 || _groups.count == 0) {
        return 1;
    }
#if (LC_BATCH_MASK & 64)
    if (section < 0 || section >= (NSInteger)_groups.count) {
        return 0;
    }
#endif
    return (NSInteger)_groups[section].items.count;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (_snapshot.installedApps.count > 0 && _groups.count > 0) ? (NSInteger)_groups.count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
#if (LC_BATCH_MASK & 64)
    if (section < 0 || section >= (NSInteger)_groups.count) {
        return nil;
    }
#else
    if (_groups.count == 0) {
        return nil;
    }
#endif
    return _groups[section].title;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (!_snapshot || _snapshot.installedApps.count == 0 || _groups.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (!_snapshot) {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"正在读取应用") detail:LCLocalized(@"正在扫描 LiveContainer 中已安装的应用…") actionTitle:nil];
        } else if (_snapshot.installedApps.count == 0) {
            [empty configureSymbol:@"apps.iphone" title:LCLocalized(@"没有已安装的应用") detail:LCLocalized(@"安装应用后会显示在这里。") actionTitle:nil];
        } else {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"没有匹配的应用") detail:LCLocalized(@"清空搜索或换一个关键词。") actionTitle:nil];
        }
        return empty;
    }
#if (LC_BATCH_MASK & 64)
    if (indexPath.section < 0 || indexPath.section >= (NSInteger)_groups.count ||
        indexPath.row < 0 ||
        indexPath.row >= (NSInteger)_groups[indexPath.section].items.count) {
        return [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
    }
#endif
    id item = _groups[indexPath.section].items[indexPath.row];
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    cell.accessoryType = UITableViewCellAccessoryNone;
    // 1.5.0: compact rows — bundle ID moves to the Manage page / Versions
    // page; every row gets a 管理 pill.
    if ([item isKindOfClass:[LCAppUpdateMatch class]]) {
        LCAppUpdateMatch *match = (LCAppUpdateMatch *)item;
        if (match.installed.icon) {
            [cell applyIcon:match.installed.icon];
        } else {
            [cell applyIconURL:match.sourceApp.iconURL];
        }
        NSString *versionTo = match.hasUpdate ? match.sourceApp.latestVersion.displayVersion : match.installed.version;
        [cell configureTitle:match.installed.displayName
                 versionFrom:match.hasUpdate ? (match.installed.version ?: @"?") : nil
                   versionTo:versionTo ?: @"?"
               emphasizeNew:match.hasUpdate
                  secondary:nil
                     source:match.sourceApp.sourceName
                actionTitle:LCLocalized(@"管理")
                actionStyle:LCPillStyleNeutral];
        [cell setActionAccessibilityLabel:LCLocalizedFormat(@"管理 %@", match.installed.displayName)];
        __weak typeof(self) weakSelf = self;
        cell.actionHandler = ^{
            LCUpdaterInstalledViewController *controller = weakSelf;
            if (controller) {
                [controller showManagePageForApp:match.installed match:match];
            }
        };
    } else {
        LCInstalledApp *app = (LCInstalledApp *)item;
        [cell applyIcon:app.icon];
        [cell configureTitle:app.displayName
                 versionFrom:nil
                   versionTo:app.version ?: @"?"
               emphasizeNew:NO
                  secondary:nil
                     source:nil
                actionTitle:LCLocalized(@"管理")
                actionStyle:LCPillStyleNeutral];
        [cell setActionAccessibilityLabel:LCLocalizedFormat(@"管理 %@", app.displayName)];
        __weak typeof(self) weakSelf = self;
        cell.actionHandler = ^{
            LCUpdaterInstalledViewController *controller = weakSelf;
            if (controller) {
                [controller showManagePageForApp:app match:nil];
            }
        };
    }
    return cell;
}
/// 1.5.12: Manage now opens a page instead of a system action sheet, so app
/// details, update state, binding state and destructive actions have room to
/// breathe. Tapping the row itself still opens version history.
- (void)showManagePageForApp:(LCInstalledApp *)app match:(LCAppUpdateMatch *)match {
    LCUpdaterInstalledManageViewController *page =
        [[LCUpdaterInstalledManageViewController alloc] initWithApp:app match:match];
    [self.navigationController pushViewController:page animated:YES];
}

/// Normalized name for bind-candidate matching: lowercase, alphanumeric
/// only — "My App!" and "myapp" compare equal.
static NSString *LCBindNormalizedName(NSString *name) {
    NSString *text = LCSafeString(name).lowercaseString;
    if (text.length == 0) {
        return @"";
    }
    NSCharacterSet *keep = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_groups.count == 0 || indexPath.section >= (NSInteger)_groups.count ||
        indexPath.row >= (NSInteger)_groups[indexPath.section].items.count) {
        return;
    }
    id item = _groups[indexPath.section].items[indexPath.row];
    LCInstalledApp *installed = nil;
    LCAppUpdateMatch *match = nil;
    NSArray<LCSourceVersion *> *versions = @[];
    if ([item isKindOfClass:[LCAppUpdateMatch class]]) {
        match = (LCAppUpdateMatch *)item;
        installed = match.installed;
        versions = match.allVersions;
    } else {
        installed = (LCInstalledApp *)item;
    }
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:installed.displayName
                                                                                        installed:installed
                                                                                         versions:versions
                                                                                            match:match
                                                                                 bundleIdentifier:installed.bundleIdentifier
                                                                                          iconURL:match ? match.sourceApp.iconURL : nil];
    [self.navigationController pushViewController:page animated:YES];
}
@end

typedef NS_ENUM(NSInteger, LCUpdaterManageSectionKind) {
    LCUpdaterManageSectionActions = 0,
    LCUpdaterManageSectionSource,
    LCUpdaterManageSectionInfo,
    LCUpdaterManageSectionDanger,
};

typedef NS_ENUM(NSInteger, LCUpdaterManageActionRow) {
    LCUpdaterManageActionUpdate = 0,
    LCUpdaterManageActionReinstall,
};

typedef NS_ENUM(NSInteger, LCUpdaterManageSourceRow) {
    LCUpdaterManageSourceStatus = 0,
    LCUpdaterManageSourceBind,
    LCUpdaterManageSourceChange,
    LCUpdaterManageSourceUnbind,
};

static BOOL LCUpdaterSameInstalledApp(LCInstalledApp *a, LCInstalledApp *b) {
    if (!a || !b) {
        return NO;
    }
    if (a == b) {
        return YES;
    }
    if (a.bundlePath.length && b.bundlePath.length) {
        return [a.bundlePath isEqualToString:b.bundlePath];
    }
    NSString *aFolder = a.folderName ?: @"";
    NSString *bFolder = b.folderName ?: @"";
    return a.bundleIdentifier.length && b.bundleIdentifier.length &&
        [a.bundleIdentifier caseInsensitiveCompare:b.bundleIdentifier] == NSOrderedSame &&
        [aFolder isEqualToString:bFolder];
}

static NSString *LCUpdaterBindingDisplayName(NSDictionary *binding) {
    NSString *name = LCSafeString(binding[@"sourceName"]);
    if (name.length) {
        return name;
    }
    name = LCSafeString(binding[@"repo"]);
    if (name.length) {
        return name;
    }
    return LCSafeString(binding[@"url"]) ?: @"";
}

static void LCUpdaterStyleManageCell(UITableViewCell *cell,
                                     NSString *symbol,
                                     UIColor *tint,
                                     UIColor *titleColor) {
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.textColor = titleColor ?: [UIColor labelColor];
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.imageView.contentMode = UIViewContentModeScaleAspectFit;
    if (symbol.length) {
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightRegular];
        cell.imageView.image = [UIImage systemImageNamed:symbol withConfiguration:config];
        cell.imageView.tintColor = tint ?: [UIColor systemBlueColor];
    } else {
        cell.imageView.image = nil;
        cell.imageView.tintColor = nil;
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
}

@implementation LCUpdaterInstalledManageViewController {
    LCInstalledApp *_app;
    LCAppUpdateMatch *_match;
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, id> *_binding;
    NSMutableArray<NSNumber *> *_sections;
}

- (instancetype)initWithApp:(LCInstalledApp *)app match:(LCAppUpdateMatch *)match {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _app = app;
        _match = match;
        _snapshot = [LCUpdaterService sharedService].latestSnapshot;
        _binding = [[LCUpdaterService sharedService] appBindingForBundleIdentifier:app.bundleIdentifier];
        _sections = [NSMutableArray array];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"管理");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(snapshotArrived:)
                                                 name:LCUpdaterSnapshotDidRefreshNotification
                                               object:nil];
    [self applySnapshot:_snapshot];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshHeader];
    }
}


- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    if (snapshot) {
        _snapshot = snapshot;
        for (LCInstalledApp *app in snapshot.installedApps) {
            if (LCUpdaterSameInstalledApp(app, _app)) {
                _app = app;
                break;
            }
        }
        _match = nil;
        NSMutableArray<LCAppUpdateMatch *> *matches = [NSMutableArray array];
        [matches addObjectsFromArray:snapshot.updates ?: @[]];
        [matches addObjectsFromArray:snapshot.upToDate ?: @[]];
        for (LCAppUpdateMatch *match in matches) {
            if (LCUpdaterSameInstalledApp(match.installed, _app)) {
                _match = match;
                _app = match.installed;
                break;
            }
        }
    }
    _binding = [[LCUpdaterService sharedService] appBindingForBundleIdentifier:_app.bundleIdentifier];
    [self rebuildSections];
    [self refreshHeader];
    [self.tableView reloadData];
}

- (void)rebuildSections {
    [_sections removeAllObjects];
    if ([self actionRows].count) {
        [_sections addObject:@(LCUpdaterManageSectionActions)];
    }
    [_sections addObject:@(LCUpdaterManageSectionSource)];
    if (_app.bundleIdentifier.length) {
        [_sections addObject:@(LCUpdaterManageSectionInfo)];
    }
    if (!_app.isShared) {
        [_sections addObject:@(LCUpdaterManageSectionDanger)];
    }
}

- (LCUpdaterManageSectionKind)sectionKind:(NSInteger)section {
    return (LCUpdaterManageSectionKind)_sections[section].integerValue;
}

- (LCSourceVersion *)updateVersion {
    if (!_match.hasUpdate) {
        return nil;
    }
    LCSourceVersion *latest = _match.sourceApp.latestVersion;
    return latest.downloadURL ? latest : nil;
}

- (LCSourceVersion *)reinstallVersion {
    if (!_match) {
        return nil;
    }
    LCSourceVersion *selected = nil;
    for (LCSourceVersion *version in _match.allVersions) {
        if ([version matchesInstalled:_app]) {
            selected = version;
            break;
        }
    }
    if (!selected) {
        selected = _match.sourceApp.latestVersion;
    }
    return selected.downloadURL ? selected : nil;
}

- (NSArray<NSNumber *> *)actionRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if ([self updateVersion]) {
        [rows addObject:@(LCUpdaterManageActionUpdate)];
    }
    if ([self reinstallVersion]) {
        [rows addObject:@(LCUpdaterManageActionReinstall)];
    }
    return rows;
}

- (NSArray<NSNumber *> *)sourceRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(LCUpdaterManageSourceStatus)];
    // A saved manual binding is always shown (change / clear), even when
    // the app also auto-matches by bundle ID; without one, binding is
    // offered even for auto-matched apps (it then takes precedence).
    if (_binding) {
        [rows addObject:@(LCUpdaterManageSourceChange)];
        [rows addObject:@(LCUpdaterManageSourceUnbind)];
    } else if (_app.bundleIdentifier.length) {
        [rows addObject:@(LCUpdaterManageSourceBind)];
    }
    return rows;
}

- (void)refreshHeader {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = LCMakeAppSummaryHeader(width,
                                            _app.displayName,
                                            _app,
                                            _match,
                                            _app.bundleIdentifier,
                                            _match.sourceApp.iconURL,
                                            _match.allVersions ?: @[]);
    LCSizeTableHeader(self.tableView, header);
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)_sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionActions:
            return (NSInteger)[self actionRows].count;
        case LCUpdaterManageSectionSource:
            return (NSInteger)[self sourceRows].count;
        case LCUpdaterManageSectionInfo:
        case LCUpdaterManageSectionDanger:
            return 1;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionActions:
            return LCLocalized(@"更新与安装");
        case LCUpdaterManageSectionSource:
            return LCLocalized(@"更新源");
        case LCUpdaterManageSectionInfo:
            return LCLocalized(@"应用信息");
        case LCUpdaterManageSectionDanger:
            return LCLocalized(@"危险操作");
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterManageSectionSource: {
            if (_match.bound) {
                return LCLocalized(@"已手动绑定这个更新源，优先于包名自动匹配。");
            }
            if (_binding) {
                return LCLocalized(@"已保存的绑定源当前不可用，暂时按包名自动匹配；请更换或解除绑定。");
            }
            if (_match) {
                return LCLocalized(@"按包名自动匹配更新源；手动绑定后将优先使用绑定源。");
            }
            return LCLocalized(@"未匹配更新源。");
        }
        case LCUpdaterManageSectionInfo:
            return _app.isShared
                ? LCLocalized(@"共享应用不提供卸载。")
                : LCLocalized(@"点按包名可复制。");
        default:
            return nil;
    }
}

- (NSString *)sourceStatusTitle {
    if (_match.bound) {
        return LCLocalized(@"已绑定");
    }
    if (_binding) {
        return LCLocalized(@"绑定失效");
    }
    if (_match) {
        return LCLocalized(@"自动匹配");
    }
    return LCLocalized(@"未绑定");
}

- (NSString *)sourceStatusDetail {
    if (_match.bound) {
        return LCUpdaterBindingDisplayName(_binding).length
            ? LCUpdaterBindingDisplayName(_binding)
            : (_match.sourceApp.sourceName ?: @"");
    }
    if (_binding) {
        NSString *bound = LCUpdaterBindingDisplayName(_binding);
        return _match.sourceApp.sourceName.length
            ? [NSString stringWithFormat:@"%@（当前自动匹配：%@）", bound, _match.sourceApp.sourceName]
            : bound;
    }
    if (_match) {
        return _match.sourceApp.sourceName ?: @"";
    }
    return LCLocalized(@"未绑定");
}

- (UITableViewCell *)actionCellForTableView:(UITableView *)tableView
                                        row:(LCUpdaterManageActionRow)row {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-action"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"manage-action"];
    }
    LCSourceVersion *version = row == LCUpdaterManageActionUpdate
        ? [self updateVersion]
        : [self reinstallVersion];
    NSString *title = row == LCUpdaterManageActionUpdate
        ? LCLocalizedFormat(@"更新到 %@", version.displayVersion ?: @"?")
        : LCLocalized(@"重装");
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    if (version.displayVersion.length) {
        [meta addObject:version.displayVersion];
    }
    NSString *size = LCFormatSize(version.size);
    if (size.length) {
        [meta addObject:size];
    }
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) {
        [meta addObject:date];
    }
    LCUpdaterStyleManageCell(cell,
                             row == LCUpdaterManageActionUpdate ? @"arrow.down.circle" : @"arrow.clockwise",
                             [UIColor systemBlueColor],
                             [UIColor systemBlueColor]);
    cell.textLabel.text = title;
    cell.detailTextLabel.text = [meta componentsJoinedByString:@" · "];
    return cell;
}

- (UITableViewCell *)sourceCellForTableView:(UITableView *)tableView
                                        row:(LCUpdaterManageSourceRow)row {
    if (row == LCUpdaterManageSourceStatus) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-source-status"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                          reuseIdentifier:@"manage-source-status"];
        }
        LCUpdaterStyleManageCell(cell, @"link", [UIColor secondaryLabelColor], [UIColor labelColor]);
        cell.textLabel.text = LCLocalized(@"当前更新源");
        NSString *statusTitle = [self sourceStatusTitle];
        NSString *statusDetail = [self sourceStatusDetail];
        cell.detailTextLabel.text = statusDetail.length
            ? [NSString stringWithFormat:@"%@ · %@", statusTitle, statusDetail]
            : statusTitle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-source-action"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"manage-source-action"];
    }
    BOOL destructive = row == LCUpdaterManageSourceUnbind;
    NSString *symbol = row == LCUpdaterManageSourceBind ? @"plus.circle"
        : (row == LCUpdaterManageSourceChange ? @"arrow.triangle.2.circlepath" : @"minus.circle");
    NSString *title = row == LCUpdaterManageSourceBind ? LCLocalized(@"绑定更新源")
        : (row == LCUpdaterManageSourceChange ? LCLocalized(@"更换绑定") : LCLocalized(@"解除绑定"));
    LCUpdaterStyleManageCell(cell,
                             symbol,
                             destructive ? [UIColor systemRedColor] : [UIColor systemBlueColor],
                             destructive ? [UIColor systemRedColor] : [UIColor systemBlueColor]);
    cell.textLabel.text = title;
    cell.detailTextLabel.text = row == LCUpdaterManageSourceBind
        ? LCLocalized(@"从软件源选择，或手动输入仓库/地址。")
        : LCUpdaterBindingDisplayName(_binding);
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterManageSectionActions: {
            NSArray<NSNumber *> *rows = [self actionRows];
            return [self actionCellForTableView:tableView
                                            row:(LCUpdaterManageActionRow)rows[indexPath.row].integerValue];
        }
        case LCUpdaterManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            return [self sourceCellForTableView:tableView
                                            row:(LCUpdaterManageSourceRow)rows[indexPath.row].integerValue];
        }
        case LCUpdaterManageSectionInfo: {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-copy"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                              reuseIdentifier:@"manage-copy"];
            }
            LCUpdaterStyleManageCell(cell, @"doc.on.doc", [UIColor systemBlueColor], [UIColor systemBlueColor]);
            cell.textLabel.text = LCLocalized(@"复制包名");
            cell.detailTextLabel.text = _app.bundleIdentifier;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        case LCUpdaterManageSectionDanger: {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage-danger"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                              reuseIdentifier:@"manage-danger"];
            }
            LCUpdaterStyleManageCell(cell, @"trash", [UIColor systemRedColor], [UIColor systemRedColor]);
            cell.textLabel.text = LCLocalized(@"卸载");
            return cell;
        }
    }
    return [[UITableViewCell alloc] init];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCUpdaterLightHaptic();
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterManageSectionActions: {
            NSArray<NSNumber *> *rows = [self actionRows];
            LCUpdaterManageActionRow row =
                (LCUpdaterManageActionRow)rows[indexPath.row].integerValue;
            LCSourceVersion *version = row == LCUpdaterManageActionUpdate
                ? [self updateVersion]
                : [self reinstallVersion];
            if (!version.downloadURL) {
                return;
            }
            NSString *action = row == LCUpdaterManageActionUpdate
                ? LCLocalized(@"更新")
                : LCLocalized(@"重装");
            __weak typeof(self) weakSelf = self;
            LCUpdaterConfirmInstall(self, _app.displayName, _app.version,
                                    version.displayVersion, version, action, ^{
                LCUpdaterInstalledManageViewController *controller = weakSelf;
                if (controller) {
                    LCDismissAndInstallApp(controller, version.downloadURL,
                                           _app.bundleIdentifier, _app.displayName,
                                           nil, version.displayVersion);
                }
            });
            return;
        }
        case LCUpdaterManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            LCUpdaterManageSourceRow row =
                (LCUpdaterManageSourceRow)rows[indexPath.row].integerValue;
            if (row == LCUpdaterManageSourceStatus) {
                return;
            }
            if (row == LCUpdaterManageSourceBind || row == LCUpdaterManageSourceChange) {
                [self showBindPickerForApp:_app indexPath:indexPath];
            } else if (row == LCUpdaterManageSourceUnbind) {
                [self unbindApp:_app];
            }
            return;
        }
        case LCUpdaterManageSectionInfo:
            [UIPasteboard generalPasteboard].string = _app.bundleIdentifier;
            [self showManageAlertWithTitle:LCLocalized(@"已复制")
                                   message:nil
                                      popOnOK:NO];
            return;
        case LCUpdaterManageSectionDanger:
            [self confirmUninstallApp:_app];
            return;
    }
}

- (void)showManageAlertWithTitle:(NSString *)title
                         message:(NSString *)message
                        popOnOK:(BOOL)popOnOK {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好")
                                             style:LCATGlassAlertActionStyleDefault
                                           handler:^(__unused LCATGlassAlertAction *action) {
        if (!popOnOK) {
            return;
        }
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)refreshAfterSourceChange {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllIfNeededWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification
                                                            object:snapshot];
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller applySnapshot:snapshot];
        }
    }];
}

/// Candidate source apps that plausibly ARE this app: same bundle ID, same
/// normalized name, or no bundle ID at all. One candidate → confirm; several
/// → pick; none → manual entry of a GitHub repo or JSON source URL.
- (void)showBindPickerForApp:(LCInstalledApp *)app indexPath:(NSIndexPath *)indexPath {
    NSArray<LCSourceApp *> *library = _snapshot.library ?: @[];
    NSString *wantedName = LCBindNormalizedName(app.displayName);
    NSMutableArray<LCSourceApp *> *candidates = [NSMutableArray array];
    for (LCSourceApp *sourceApp in library) {
        BOOL sameID = sourceApp.bundleIdentifier.length &&
            [sourceApp.bundleIdentifier caseInsensitiveCompare:app.bundleIdentifier] == NSOrderedSame;
        BOOL sameName = wantedName.length && [LCBindNormalizedName(sourceApp.name) isEqualToString:wantedName];
        BOOL noID = sourceApp.bundleIdentifier.length == 0;
        if (sameID || sameName || noID) {
            [candidates addObject:sourceApp];
        }
    }
    BOOL hasBinding = _binding != nil;
    if (candidates.count == 0) {
        if (!hasBinding) {
            [self showManualBindEntryForApp:app];
            return;
        }
    } else if (candidates.count == 1 && !hasBinding) {
        [self confirmBindApp:app toSourceApp:candidates.firstObject];
        return;
    }
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"绑定更新源")
                                                                   message:app.displayName
                                                            preferredStyle:LCATGlassAlertStyleActionSheet];
    if (indexPath) {
        sheet.popoverPresentationController.sourceView = self.tableView;
        sheet.popoverPresentationController.sourceRect = [self.tableView rectForRowAtIndexPath:indexPath];
    }
    __weak typeof(self) weakSelf = self;
    for (LCSourceApp *candidate in candidates) {
        NSString *title = candidate.sourceName.length
            ? [NSString stringWithFormat:@"%@ · %@", candidate.name, candidate.sourceName]
            : candidate.name;
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:title
                                                  style:LCATGlassAlertActionStyleDefault
                                                handler:^(__unused LCATGlassAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller confirmBindApp:app toSourceApp:candidate];
            }
        }]];
    }
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"手动输入…")
                                              style:LCATGlassAlertActionStyleDefault
                                            handler:^(__unused LCATGlassAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller showManualBindEntryForApp:app];
        }
    }]];
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消")
                                              style:LCATGlassAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)confirmBindApp:(LCInstalledApp *)app toSourceApp:(LCSourceApp *)sourceApp {
    NSString *detail = sourceApp.sourceName.length
        ? [NSString stringWithFormat:@"%@ · %@", sourceApp.name, sourceApp.sourceName]
        : sourceApp.name;
    LCATGlassAlertController *confirm = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"绑定更新源？")
                                                                     message:[NSString stringWithFormat:@"%@\n\n%@", app.displayName, detail]
                                                              preferredStyle:LCATGlassAlertStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    [confirm addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"绑定") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (controller) {
            [controller bindApp:app toSourceApp:sourceApp];
        }
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)bindApp:(LCInstalledApp *)app toSourceApp:(LCSourceApp *)sourceApp {
    NSMutableDictionary *binding = [NSMutableDictionary dictionary];
    if (sourceApp.isGitHub) {
        binding[@"kind"] = @"github";
        binding[@"repo"] = sourceApp.gitHubFullName ?: @"";
        binding[@"sourceName"] = sourceApp.sourceName ?: @"";
    } else {
        binding[@"kind"] = @"json";
        binding[@"url"] = sourceApp.sourceURL.absoluteString ?: @"";
        binding[@"sourceName"] = sourceApp.sourceName ?: @"";
    }
    binding[@"appName"] = sourceApp.name ?: @"";
    binding[@"installedName"] = app.displayName ?: @"";
    [[LCUpdaterService sharedService] saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
    [self refreshAfterSourceChange];
}

- (void)showManualBindEntryForApp:(LCInstalledApp *)app {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"绑定更新源")
                                                                   message:LCLocalized(@"输入 GitHub 仓库（owner/repo）或 JSON 源地址。会先添加为软件源，再绑定到这个应用。")
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = LCLocalized(@"owner/repo 或 https://example.com/apps.json");
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.keyboardType = UIKeyboardTypeURL;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"绑定") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        NSString *input = alert.textFields.firstObject.text;
        if (!controller || !input.length) {
            return;
        }
        LCUpdaterService *service = [LCUpdaterService sharedService];
        NSMutableDictionary *binding = [NSMutableDictionary dictionary];
        if ([LCUpdaterService inputLooksLikeGitHubRepo:input]) {
            NSString *owner = nil;
            NSString *repoName = nil;
            if (![LCGitHubRepo parseInput:input owner:&owner repo:&repoName]) {
                [controller showBindError:LCLocalized(@"无法识别为 GitHub 仓库链接，请使用 https://github.com/owner/repo 或 owner/repo。")];
                return;
            }
            NSError *addError = [service addGitHubRepoFromInput:input];
            if (addError && addError.code != 5) {
                [controller showBindError:addError.localizedDescription];
                return;
            }
            binding[@"kind"] = @"github";
            binding[@"repo"] = [NSString stringWithFormat:@"%@/%@", owner, repoName];
            binding[@"sourceName"] = [NSString stringWithFormat:@"GitHub · %@/%@", owner, repoName];
        } else {
            NSError *addError = [service addJSONSourceURLString:input];
            if (addError && addError.code != 3) {
                [controller showBindError:addError.localizedDescription];
                return;
            }
            NSURL *url = LCSafeURL([input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]], nil);
            binding[@"kind"] = @"json";
            binding[@"url"] = url.absoluteString ?: input;
            binding[@"sourceName"] = url.absoluteString ?: input;
        }
        // Manual entry: the source-internal app name is unknown here, so
        // do not store the installed name as appName (matching requires
        // the source-internal name there). installedName is matched
        // against the source contents instead (see LCUpdaterService).
        binding[@"appName"] = @"";
        binding[@"installedName"] = app.displayName ?: @"";
        [service saveAppBinding:binding forBundleIdentifier:app.bundleIdentifier];
        [controller refreshAfterSourceChange];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)unbindApp:(LCInstalledApp *)app {
    [[LCUpdaterService sharedService] removeAppBindingForBundleIdentifier:app.bundleIdentifier];
    [self refreshAfterSourceChange];
}

- (void)showBindError:(NSString *)message {
    [self showManageAlertWithTitle:LCLocalized(@"绑定失败") message:message popOnOK:NO];
}

- (void)confirmUninstallApp:(LCInstalledApp *)app {
    NSArray<NSString *> *containers = [[LCUpdaterService sharedService] dataContainerPathsForApp:app];
    LCATGlassAlertController *confirm = [LCATGlassAlertController alertControllerWithTitle:LCLocalizedFormat(@"卸载 %@？", app.displayName)
                                                                     message:LCLocalized(@"这会删除应用本身。LiveContainer 的应用列表在下次打开时刷新。")
                                                              preferredStyle:LCATGlassAlertStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    [confirm addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"卸载") style:LCATGlassAlertActionStyleDestructive handler:^(__unused LCATGlassAlertAction *action) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (containers.count == 0) {
            [controller runUninstallApp:app deleteData:NO];
            return;
        }
        LCATGlassAlertController *data = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"同时删除应用数据？")
                                                                      message:LCLocalizedFormat(@"找到 %lu 个数据目录（存档、设置等）。删除后无法恢复，并会清理对应容器的钥匙串项。", (unsigned long)containers.count)
                                                               preferredStyle:LCATGlassAlertStyleAlert];
        [data addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"保留数据") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller runUninstallApp:app deleteData:NO];
            }
        }]];
        [data addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"删除数据") style:LCATGlassAlertActionStyleDestructive handler:^(__unused LCATGlassAlertAction *action) {
            LCUpdaterInstalledManageViewController *controller = weakSelf;
            if (controller) {
                [controller runUninstallApp:app deleteData:YES];
            }
        }]];
        [controller presentViewController:data animated:YES completion:nil];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (void)runUninstallApp:(LCInstalledApp *)app deleteData:(BOOL)deleteData {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] uninstallInstalledApp:app deleteData:deleteData completion:^(BOOL success, NSString *message) {
        LCUpdaterInstalledManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (success) {
            [controller refreshAfterSourceChange];
        }
        [controller showManageAlertWithTitle:success ? LCLocalized(@"已卸载") : LCLocalized(@"卸载失败")
                                    message:message
                                   popOnOK:success];
    }];
}

@end

#pragma mark - Source card cell (软件源页，外面源页同款卡片)

@interface LCUpdaterSourceCardCell : UITableViewCell
@property (nonatomic, strong) LCATGlassView *glassView;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *sourcePillLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *descLabel;
@property (nonatomic, strong) UIButton *linkCopyButton;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) NSString *iconToken;
@property (nonatomic, copy) NSString *linkCopyText;
@property (nonatomic, strong) UIColor *cardTint;
@property (nonatomic, strong) UIColor *buttonTint;
@property (nonatomic, assign) BOOL actionIsUnlock;
- (void)applyIcon:(UIImage *)icon;
- (void)applyIconURL:(NSURL *)iconURL;
- (void)configureApp:(LCSourceApp *)app
          sourceName:(NSString *)sourceName
         actionTitle:(NSString *)actionTitle;
@end

@implementation LCUpdaterSourceCardCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        _glassView = [[LCATGlassView alloc] initWithCornerRadius:24];
        _glassView.interactiveGlass = NO;
        _glassView.enhancedRim = NO;
        _glassView.userInteractionEnabled = NO;
        _glassView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView = LCMakeAppIconView();
        _iconView.layer.cornerRadius = 14;
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightBold);
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _sourcePillLabel = [[UILabel alloc] init];
        _sourcePillLabel.font = LCScaledFont(10, UIFontWeightSemibold);
        _sourcePillLabel.layer.cornerRadius = 9;
        _sourcePillLabel.layer.masksToBounds = YES;
        _sourcePillLabel.numberOfLines = 1;
        _sourcePillLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _metaLabel.numberOfLines = 1;
        _descLabel = [[UILabel alloc] init];
        _descLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _descLabel.numberOfLines = 1;
        _descLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        for (UILabel *label in @[_titleLabel, _sourcePillLabel, _metaLabel, _descLabel]) {
            label.translatesAutoresizingMaskIntoConstraints = NO;
            label.adjustsFontForContentSizeCategory = YES;
        }
        _linkCopyButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [_linkCopyButton setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
        _linkCopyButton.accessibilityLabel = LCLocalized(@"复制 IPA 直链");
        _linkCopyButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_linkCopyButton addTarget:self action:@selector(handleCopy) forControlEvents:UIControlEventTouchUpInside];
        _actionButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _actionButton.titleLabel.font = LCScaledFont(14, UIFontWeightBold);
        _actionButton.layer.cornerRadius = 16;
        _actionButton.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton.accessibilityHint = LCLocalized(@"点按后会先确认，再交给 LiveContainer 安装");
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledFont(11, UIFontWeightRegular);
        _versionLabel.textAlignment = NSTextAlignmentCenter;
        _versionLabel.numberOfLines = 1;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        for (UIView *v in @[_glassView, _iconView, _titleLabel, _sourcePillLabel,
                            _metaLabel, _descLabel, _linkCopyButton, _actionButton, _versionLabel]) {
            [self.contentView addSubview:v];
        }
        [NSLayoutConstraint activateConstraints:@[
            [_glassView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:16],
            [_glassView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-16],
            [_glassView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_glassView.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [_iconView.leadingAnchor constraintEqualToAnchor:_glassView.leadingAnchor constant:12],
            [_iconView.centerYAnchor constraintEqualToAnchor:_glassView.centerYAnchor],
            [_iconView.widthAnchor constraintEqualToConstant:56],
            [_iconView.heightAnchor constraintEqualToConstant:56],
            [_actionButton.trailingAnchor constraintEqualToAnchor:_glassView.trailingAnchor constant:-14],
            [_actionButton.topAnchor constraintEqualToAnchor:_glassView.topAnchor constant:20],
            [_actionButton.widthAnchor constraintEqualToConstant:68],
            [_actionButton.heightAnchor constraintEqualToConstant:32],
            [_versionLabel.topAnchor constraintEqualToAnchor:_actionButton.bottomAnchor constant:3],
            [_versionLabel.leadingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor],
            [_versionLabel.trailingAnchor constraintEqualToAnchor:_actionButton.trailingAnchor],
            [_linkCopyButton.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-10],
            [_linkCopyButton.centerYAnchor constraintEqualToAnchor:_actionButton.centerYAnchor],
            [_linkCopyButton.widthAnchor constraintEqualToConstant:26],
            [_linkCopyButton.heightAnchor constraintEqualToConstant:26],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:_iconView.trailingAnchor constant:12],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:_linkCopyButton.leadingAnchor constant:-8],
            [_titleLabel.topAnchor constraintEqualToAnchor:_glassView.topAnchor constant:10],
            [_sourcePillLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_sourcePillLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_linkCopyButton.leadingAnchor constant:-8],
            [_sourcePillLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:4],
            [_sourcePillLabel.heightAnchor constraintEqualToConstant:16],
            [_metaLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_metaLabel.trailingAnchor constraintEqualToAnchor:_linkCopyButton.leadingAnchor constant:-8],
            [_metaLabel.topAnchor constraintEqualToAnchor:_sourcePillLabel.bottomAnchor constant:5],
            [_descLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_descLabel.trailingAnchor constraintEqualToAnchor:_linkCopyButton.leadingAnchor constant:-8],
            [_descLabel.topAnchor constraintEqualToAnchor:_metaLabel.bottomAnchor constant:3],
            [_descLabel.bottomAnchor constraintLessThanOrEqualToAnchor:_glassView.bottomAnchor constant:-10],
            [_glassView.heightAnchor constraintGreaterThanOrEqualToConstant:96]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)handleCopy {
    if (!self.linkCopyText.length) { return; }
    [UIPasteboard generalPasteboard].string = self.linkCopyText;
    LCUpdaterLightHaptic();
    [_linkCopyButton setImage:[UIImage systemImageNamed:@"checkmark"] forState:UIControlStateNormal];
    NSString *copied = self.linkCopyText;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if ([weakSelf.linkCopyText isEqualToString:copied]) {
            [weakSelf.linkCopyButton setImage:[UIImage systemImageNamed:@"doc.on.doc"]
                                 forState:UIControlStateNormal];
        }
    });
}
- (void)applyIcon:(UIImage *)icon {
    self.iconToken = nil;
    LCApplyIcon(self.iconView, icon);
}
- (void)applyIconURL:(NSURL *)iconURL {
    NSString *token = iconURL.absoluteString;
    BOOL sameIcon = [token isEqualToString:self.iconToken];
    self.iconToken = token;
    UIImage *cached = [[LCUpdaterIconLoader sharedLoader]
        cachedIconForURL:iconURL];
    if (cached) {
        LCApplyIcon(self.iconView, cached);
        return;
    }
    if (!sameIcon || !self.iconView.image) {
        LCApplyIcon(self.iconView, nil);
    }
    if (!token.length) { return; }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
        LCUpdaterSourceCardCell *cell = weakSelf;
        if (cell && [cell.iconToken isEqualToString:token]) {
            LCApplyIcon(cell.iconView, image);
        }
    }];
}
- (void)applyCardColors {
    BOOL dark = self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    if (self.cardTint) {
        [_glassView applyThemeWithTint:self.cardTint borderColor:nil opacity:0.5 isDark:dark
                          glassEnabled:YES preferNativeGlass:YES glassIntensity:0.75];
        _glassView.layer.borderWidth = 0;
        _glassView.layer.borderColor = nil;
    }
    UIColor *primary = dark ? [UIColor colorWithWhite:1 alpha:0.95]
                            : [UIColor colorWithWhite:0.08 alpha:0.95];
    UIColor *secondary = dark ? [UIColor colorWithWhite:1 alpha:0.72]
                              : [UIColor colorWithWhite:0.15 alpha:0.72];
    _titleLabel.textColor = primary;
    _sourcePillLabel.textColor = primary;
    _metaLabel.textColor = secondary;
    _descLabel.textColor = secondary;
    _versionLabel.textColor = secondary;
    if (self.actionIsUnlock) {
        UIColor *red = [UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0];
        _actionButton.backgroundColor = [red colorWithAlphaComponent:dark ? 0.30 : 0.14];
        [_actionButton setTitleColor:red forState:UIControlStateNormal];
        [_actionButton setTitleColor:red forState:UIControlStateHighlighted];
    } else if (self.buttonTint) {
        _actionButton.backgroundColor = [self.buttonTint colorWithAlphaComponent:dark ? 0.30 : 0.18];
        [_actionButton setTitleColor:self.buttonTint forState:UIControlStateNormal];
        [_actionButton setTitleColor:self.buttonTint forState:UIControlStateHighlighted];
    }
    if (self.buttonTint) {
        _sourcePillLabel.backgroundColor = [self.buttonTint colorWithAlphaComponent:dark ? 0.28 : 0.15];
        _linkCopyButton.tintColor = [self.buttonTint colorWithAlphaComponent:0.85];
        _iconView.tintColor = self.buttonTint;
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [self applyCardColors];
    }
    LCApplyIconBorder(self.iconView);
}
- (void)configureApp:(LCSourceApp *)app
          sourceName:(NSString *)sourceName
         actionTitle:(NSString *)actionTitle {
    LCSourceVersion *latest = app.latestVersion;
    _titleLabel.text = app.name;
    NSString *source = sourceName.length ? sourceName : app.sourceName;
    _sourcePillLabel.text = source.length ? [NSString stringWithFormat:@"  %@  ", source] : nil;
    _sourcePillLabel.hidden = source.length == 0;
    NSMutableArray *parts = [NSMutableArray array];
    if (latest.releaseDate) {
        static NSDateFormatter *fmt;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            fmt = [[NSDateFormatter alloc] init];
            fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            fmt.dateFormat = @"yyyy-MM-dd";
        });
        [parts addObject:[fmt stringFromDate:latest.releaseDate]];
    }
    NSString *size = LCFormatSize(latest.size);
    if (size.length) { [parts addObject:size]; }
    _metaLabel.text = [parts componentsJoinedByString:@" · "];
    _metaLabel.hidden = parts.count == 0;
    NSString *desc = app.subtitle.length ? app.subtitle
        : (latest.localizedDescription.length ? latest.localizedDescription
        : (app.developerName.length ? app.developerName : app.bundleIdentifier));
    // First line only, like the outside card.
    desc = [[desc componentsSeparatedByCharactersInSet:
             [NSCharacterSet newlineCharacterSet]] firstObject];
    _descLabel.text = desc.length ? desc : nil;
    _descLabel.hidden = desc.length == 0;
    _versionLabel.text = latest.displayVersion ?: LCLocalized(@"无可用版本");
    self.linkCopyText = latest.downloadURL.absoluteString;
    [_linkCopyButton setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
    _linkCopyButton.hidden = self.linkCopyText.length == 0;
    BOOL hasAction = actionTitle.length > 0;
    self.actionIsUnlock = hasAction && app.locked && !latest.downloadURL;
    [_actionButton setTitle:actionTitle forState:UIControlStateNormal];
    [_actionButton setTitle:actionTitle forState:UIControlStateHighlighted];
    _actionButton.hidden = !hasAction;
    _actionButton.enabled = hasAction;
    _versionLabel.hidden = !hasAction;
    _actionButton.accessibilityLabel = hasAction
        ? LCLocalizedFormat(@"%@ %@ 到 %@", actionTitle, app.name,
                            latest.displayVersion ?: @"?") : nil;
    UIColor *bg = nil, *btn = nil;
    LCSGCardPalette(app.bundleIdentifier ?: app.name, app.tintColorHex, &bg, &btn);
    self.cardTint = bg;
    self.buttonTint = btn;
    [self applyCardColors];
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.actionIsUnlock = NO;
    self.iconToken = nil;
    self.linkCopyText = nil;
    self.iconView.image = nil;
    self.iconView.tintColor = nil;
    [_linkCopyButton setImage:[UIImage systemImageNamed:@"doc.on.doc"] forState:UIControlStateNormal];
}
@end

#pragma mark - Browse tab

static void LCUpdaterConfigureSourceAppCell(LCUpdaterSourceCardCell *cell,
                                            LCSourceApp *app,
                                            NSString *sourceName,
                                            LCUpdaterSnapshot *snapshot,
                                            UIViewController *controller) {
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForBundleIdentifier(snapshot, app.bundleIdentifier);
    if (installed.icon) {
        [cell applyIcon:installed.icon];
    } else {
        [cell applyIconURL:app.iconURL];
    }
    BOOL canInstall = app.latestVersion.downloadURL != nil;
    NSString *actionTitle = nil;
    if (!canInstall && app.locked) {
        actionTitle = LCLocalized(@"解锁");
    } else if (canInstall) {
        if (match.hasUpdate) {
            actionTitle = LCLocalized(@"更新");
        } else if (installed) {
            actionTitle = LCLocalized(@"重装");
        } else {
            actionTitle = LCLocalized(@"安装");
        }
    }
    // Outside source-page card style: source pill, date · size,
    // one-line description, copy icon, pill + version below.
    [cell configureApp:app sourceName:sourceName actionTitle:actionTitle];
    __weak UIViewController *weakController = controller;
    LCSourceVersion *latest = app.latestVersion;
    cell.actionHandler = ^{
        UIViewController *host = weakController;
        if (!host) { return; }
        if (!latest.downloadURL) {
            if (app.locked) {
                LCUpdaterPresentUnlock(host, app.name, app.unlockURL,
                    app.payURL, app.sourceURL, nil);
            }
            return;
        }
        LCUpdaterConfirmInstall(host, app.name, installed.version, latest.displayVersion, latest, actionTitle, ^{
            LCDismissAndInstallApp(host, latest.downloadURL,
                                   app.bundleIdentifier, app.name,
                                   app.iconURL, latest.displayVersion);
        });
    };
}


// 来源详情页应用行：恢复原样（非卡片），逻辑与卡片化前一致。
static void LCUpdaterConfigureLegacySourceAppCell(LCUpdaterAppCell *cell,
                                                  LCSourceApp *app,
                                                  LCUpdaterSnapshot *snapshot,
                                                  UIViewController *controller) {
    cell.plainStyle = YES;
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForBundleIdentifier(snapshot, app.bundleIdentifier);
    if (installed.icon) {
        [cell applyIcon:installed.icon];
    } else {
        [cell applyIconURL:app.iconURL];
    }
    NSString *secondary = app.bundleIdentifier.length ? app.bundleIdentifier : (app.isGitHub ? LCLocalized(@"未绑定包名（仍可浏览并安装 Release）") : nil);
    BOOL canInstall = app.latestVersion.downloadURL != nil;
    NSString *actionTitle = nil;
    LCPillStyle style = LCPillStylePrimary;
    if (!canInstall && app.locked) {
        actionTitle = LCLocalized(@"解锁");
        style = LCPillStyleUnlock;
    } else if (canInstall) {
        if (match.hasUpdate) {
            actionTitle = LCLocalized(@"更新");
        } else if (installed) {
            actionTitle = LCLocalized(@"重装");
            style = LCPillStyleNeutral;
        } else {
            actionTitle = LCLocalized(@"安装");
        }
    }
    [cell configureTitle:app.name
             versionFrom:nil
               versionTo:app.latestVersion.displayVersion ?: LCLocalized(@"无可用版本")
           emphasizeNew:match.hasUpdate
              secondary:secondary
                 source:nil
            actionTitle:actionTitle
            actionStyle:style];
    [cell setActionAccessibilityLabel:actionTitle.length ? LCLocalizedFormat(@"%@ %@ 到 %@",
        actionTitle, app.name, app.latestVersion.displayVersion ?: @"?") : nil];
    __weak UIViewController *weakController = controller;
    LCSourceVersion *latest = app.latestVersion;
    cell.actionHandler = ^{
        UIViewController *host = weakController;
        if (!host) { return; }
        if (!latest.downloadURL) {
            if (app.locked) {
                LCUpdaterPresentUnlock(host, app.name, app.unlockURL,
                    app.payURL, app.sourceURL, nil);
            }
            return;
        }
        LCUpdaterConfirmInstall(host, app.name, installed.version, latest.displayVersion, latest, actionTitle, ^{
            LCDismissAndInstallApp(host, latest.downloadURL,
                                   app.bundleIdentifier, app.name,
                                   app.iconURL, latest.displayVersion);
        });
    };
}

static NSString *LCUpdaterSourceKeyForStatus(LCSourceStatus *status) {
    if (status.isGitHub) {
        return [@"gh:" stringByAppendingString:status.gitHubFullName ?: @""];
    }
    return status.url.absoluteString ?: status.name ?: @"";
}

@interface LCUpdaterSourceHeaderView : UITableViewHeaderFooterView
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIImageView *chevronView;
@property (nonatomic, strong) UIButton *tapButton;
- (void)configureTitle:(NSString *)title
             collapsed:(BOOL)collapsed
                target:(id)target
                action:(SEL)action;
@end

@implementation LCUpdaterSourceHeaderView
- (instancetype)initWithReuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithReuseIdentifier:reuseIdentifier];
    if (self) {
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _titleLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.textColor = [UIColor secondaryLabelColor];
        _titleLabel.numberOfLines = 2;
        _titleLabel.isAccessibilityElement = NO;

        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
        _chevronView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.down" withConfiguration:config]];
        _chevronView.translatesAutoresizingMaskIntoConstraints = NO;
        _chevronView.tintColor = [UIColor tertiaryLabelColor];
        _chevronView.contentMode = UIViewContentModeCenter;

        _tapButton = [UIButton buttonWithType:UIButtonTypeSystem];
        _tapButton.translatesAutoresizingMaskIntoConstraints = NO;
        _tapButton.backgroundColor = [UIColor clearColor];

        [self.contentView addSubview:_titleLabel];
        [self.contentView addSubview:_chevronView];
        [self.contentView addSubview:_tapButton];
        [NSLayoutConstraint activateConstraints:@[
            [_titleLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:20],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:_chevronView.leadingAnchor constant:-8],
            [_titleLabel.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:8],
            [_titleLabel.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-8],
            [_chevronView.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-20],
            [_chevronView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_chevronView.widthAnchor constraintEqualToConstant:14],
            [_chevronView.heightAnchor constraintEqualToConstant:14],
            [_tapButton.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [_tapButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [_tapButton.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [_tapButton.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor]
        ]];
    }
    return self;
}
- (void)configureTitle:(NSString *)title
             collapsed:(BOOL)collapsed
                target:(id)target
                action:(SEL)action {
    self.titleLabel.text = title;
    self.chevronView.image = [UIImage systemImageNamed:collapsed ? @"chevron.right" : @"chevron.down"
                                     withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold]];
    [self.tapButton removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];
    if (target && action) {
        [self.tapButton addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    }
    self.tapButton.accessibilityLabel = title;
    self.tapButton.accessibilityHint = collapsed ? LCLocalized(@"展开") : LCLocalized(@"折叠");
}
@end

@interface LCUpdaterBrowseViewController : UITableViewController <UISearchResultsUpdating>
@end

@implementation LCUpdaterBrowseViewController {
    LCUpdaterSnapshot *_snapshot;
    NSArray<LCUpdaterSourceAppsSection *> *_sections;
    UISearchController *_search;
    UIRefreshControl *_refresh;
    NSMutableSet<NSString *> *_collapsedSourceKeys;
    NSUInteger _filterGeneration;
    NSTimer *_searchDebounceTimer;
    NSString *_appliedQuery;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    _collapsedSourceKeys = [NSMutableSet set];
    self.title = LCLocalized(@"软件源");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    // 1.5.1: "+" shortcut for adding a source (same flow as 源管理);
    // the refresh after adding reaches this tab via the snapshot
    // notification, so no extra wiring is needed.
    self.navigationItem.rightBarButtonItems = @[
        LCSymbolBarItem(@"arrow.clockwise", LCLocalized(@"刷新"), self, @selector(manualRefresh)),
        LCSymbolBarItem(@"plus", LCLocalized(@"添加"), self, @selector(addSource))
    ];
    _search = LCInstallSearch(self, LCLocalized(@"搜索应用、包名或源名称"));
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self.tableView registerClass:[LCUpdaterSourceCardCell class] forCellReuseIdentifier:@"sourceCard"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 106;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.estimatedSectionHeaderHeight = 32;
    self.tableView.sectionHeaderHeight = UITableViewAutomaticDimension;
    [self.tableView registerClass:[LCUpdaterSourceHeaderView class] forHeaderFooterViewReuseIdentifier:@"sourceHeader"];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    if (!_snapshot) {
        // Local first: paint the on-disk cache immediately, then let the
        // TTL refresh swap in stale sources one by one (notification).
        __weak typeof(self) weakSelf = self;
        [[LCUpdaterService sharedService] loadCachedSnapshotWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            LCUpdaterBrowseViewController *controller = weakSelf;
            if (snapshot && controller && !controller->_snapshot) {
                [controller applySnapshot:snapshot];
            }
        }];
        [[LCUpdaterService sharedService] refreshAllIfNeededWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        }];
    }
}
- (void)close {
    // Inside the manager this dismisses the whole sheet; presented on its own
    // (from the grid's plugin-sources button) it dismisses just this page.
    UIViewController *presenter = self.tabBarController ?: self.presentingViewController;
    [presenter dismissViewControllerAnimated:YES completion:nil];
}
/// 1.5.1: same Add Source flow as 源管理 (LCUpdaterPresentAddSource).
- (void)addSource {
    LCUpdaterPresentAddSource(self);
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
#if (LC_BATCH_MASK & 64)
    CGFloat tableWidth = self.tableView.bounds.size.width;
    if (header && tableWidth > 1.0 &&
        fabs(header.frame.size.width - tableWidth) > 0.5) {
#else
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
#endif
        [self refreshWarningHeader];
    }
}
- (void)refreshWarningHeader {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
#if (LC_BATCH_MASK & 64)
    if (width <= 1.0) {
        return;
    }
#endif
    __weak typeof(self) weakSelf = self;
    UIView *header = LCMakeTabHeader(width, _snapshot,
        ^(LCSourceStatus *status) { LCUpdaterOpenSourceDetail(weakSelf.tabBarController, status); },
        nil, NO);
    LCSizeTableHeader(self.tableView, header);
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
#if (LC_BATCH_MASK & 64)
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self applySnapshot:snapshot];
        });
        return;
    }
#endif
    _snapshot = snapshot;
    // Always reconcile (even mid-chain): banner count must match the
    // update list, stale/duplicate entries must not survive a refresh.
    LCUpdaterReconcileInstallQueueWithSnapshot(snapshot);
    [_refresh endRefreshing];
    [self refreshWarningHeader];
    [self applyFilter];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterBrowseViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (void)applyFilter {
    // Filtering/sorting used to run here on the main thread: every page
    // entry and every search keystroke re-sorted every source's apps
    // (localizedStandardCompare over tens of thousands of rows) and
    // reloaded the whole table — that was the entry hitch. Apps now
    // arrive pre-sorted with a lowercase search index (built in the
    // background with the snapshot); the remaining scan also runs off
    // the main thread, and only the changed sections reload.
    NSString *query = [_search.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    LCUpdaterSnapshot *snapshot = _snapshot;
    NSUInteger generation = ++_filterGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<LCSourceStatus *> *sources = snapshot.browseStatuses;
        if (!sources) {
            sources = [(snapshot.jsonStatuses ?: @[]) arrayByAddingObjectsFromArray:snapshot.gitHubStatuses ?: @[]];
            sources = [sources sortedArrayUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
                return [a.name localizedStandardCompare:b.name];
            }];
        }
        NSMutableArray<LCUpdaterSourceAppsSection *> *sections = [NSMutableArray array];
        for (LCSourceStatus *status in sources) {
            NSArray<LCSourceApp *> *apps = status.sortedApps;
            if (!apps) {
                apps = [(status.apps ?: @[]) sortedArrayUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
                    return [a.name localizedStandardCompare:b.name];
                }];
            }
            if (query.length) {
                NSMutableArray<LCSourceApp *> *filtered = [NSMutableArray array];
                for (LCSourceApp *app in apps) {
                    BOOL hit = app.searchIndexText
                        ? [app.searchIndexText containsString:query]
                        : (LCUpdaterStringContainsQuery(app.name, query) ||
                           LCUpdaterStringContainsQuery(app.bundleIdentifier, query) ||
                           LCUpdaterStringContainsQuery(app.sourceName, query) ||
                           LCUpdaterStringContainsQuery(app.gitHubFullName, query));
                    if (hit) {
                        [filtered addObject:app];
                    }
                }
                if (filtered.count == 0) {
                    continue;
                }
                apps = filtered;
            }
            LCUpdaterSourceAppsSection *section = [[LCUpdaterSourceAppsSection alloc] init];
            section.status = status;
            #if (LC_BATCH_MASK & 64)
            section.apps = [apps copy];
#else
            section.apps = apps;
#endif
            [sections addObject:section];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterBrowseViewController *controller = weakSelf;
            if (!controller || generation != controller->_filterGeneration) {
                return; // a newer filter/snapshot superseded this one
            }
            NSArray<LCUpdaterSourceAppsSection *> *old = controller->_sections;
            BOOL sameShape = old.count == sections.count && sections.count > 0 &&
                [query isEqualToString:controller->_appliedQuery ?: @""];
            NSMutableIndexSet *changed = [NSMutableIndexSet indexSet];
            if (sameShape) {
                for (NSUInteger i = 0; i < sections.count; i++) {
                    LCUpdaterSourceAppsSection *before = old[i];
                    LCUpdaterSourceAppsSection *after = sections[i];
                    if (![LCUpdaterSourceKeyForStatus(before.status)
                            isEqualToString:LCUpdaterSourceKeyForStatus(after.status)]) {
                        sameShape = NO;
                        break;
                    }
                    if (before.status != after.status || before.apps != after.apps) {
                        [changed addIndex:i];
                    }
                }
            }
            controller->_sections = sections;
            controller->_appliedQuery = query;
            if (sameShape) {
                // Incremental: only the source(s) that just refreshed
                // reload; scroll position and other sections untouched.
                if (changed.count) {
                    [controller.tableView reloadSections:changed
                                        withRowAnimation:UITableViewRowAnimationNone];
                }
            } else {
                [controller.tableView reloadData];
            }
        });
    });
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    // Debounce: one background scan per pause in typing, not per key.
    [_searchDebounceTimer invalidate];
    __weak typeof(self) weakSelf = self;
    _searchDebounceTimer = [NSTimer scheduledTimerWithTimeInterval:0.18 repeats:NO
        block:^(__unused NSTimer *timer) {
            [weakSelf applyFilter];
        }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return _sections.count > 0 ? (NSInteger)_sections.count : 1;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (_sections.count == 0) {
        return 1;
    }
#if (LC_BATCH_MASK & 64)
    if (section < 0 || section >= (NSInteger)_sections.count) {
        return 0;
    }
#endif
    LCUpdaterSourceAppsSection *sourceSection = _sections[section];
    if (sourceSection.apps.count == 0) {
        return 1;
    }
    BOOL searching = _search.searchBar.text.length > 0;
    NSString *key = LCUpdaterSourceKeyForStatus(sourceSection.status);
    if (!searching && [_collapsedSourceKeys containsObject:key]) {
        return 0;
    }
    return (NSInteger)sourceSection.apps.count;
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
#if (LC_BATCH_MASK & 64)
    if (section < 0 || section >= (NSInteger)_sections.count) {
        return nil;
    }
#else
    if (_sections.count == 0) {
        return nil;
    }
#endif
    LCUpdaterSourceAppsSection *sourceSection = _sections[section];
    LCSourceStatus *status = sourceSection.status;
    NSString *type = status.isGitHub ? @"GitHub" : @"JSON";
    NSString *state = @"";
    if (status.errorMessage.length) {
        state = status.usedCache ? LCLocalized(@" · 缓存") : LCLocalized(@" · 异常");
    }
    NSString *title = LCLocalizedFormat(@"%@ · %@ · %lu 个应用%@",
                                        status.name, type, (unsigned long)sourceSection.apps.count, state);
    BOOL collapsible = sourceSection.apps.count > 0 && _search.searchBar.text.length == 0;
    BOOL collapsed = collapsible && [_collapsedSourceKeys containsObject:LCUpdaterSourceKeyForStatus(status)];
    LCUpdaterSourceHeaderView *header = [tableView dequeueReusableHeaderFooterViewWithIdentifier:@"sourceHeader"];
    header.tag = section;
    header.tapButton.tag = section;
    [header configureTitle:title
                 collapsed:collapsed
                    target:collapsible ? self : nil
                    action:collapsible ? @selector(toggleSourceSection:) : NULL];
    header.tapButton.userInteractionEnabled = collapsible;
    header.tapButton.isAccessibilityElement = collapsible;
    header.titleLabel.isAccessibilityElement = !collapsible;
    header.chevronView.hidden = !collapsible;
    return header;
}
- (void)toggleSourceSection:(UIButton *)sender {
    NSInteger section = sender.tag;
    if (section < 0 || section >= (NSInteger)_sections.count || _search.searchBar.text.length > 0) {
        return;
    }
    LCUpdaterSourceAppsSection *sourceSection = _sections[section];
    if (sourceSection.apps.count == 0) {
        return;
    }
    NSString *key = LCUpdaterSourceKeyForStatus(sourceSection.status);
    if ([_collapsedSourceKeys containsObject:key]) {
        [_collapsedSourceKeys removeObject:key];
    } else {
        [_collapsedSourceKeys addObject:key];
    }
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:(NSUInteger)section]
                  withRowAnimation:UITableViewRowAnimationFade];
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
#if (LC_BATCH_MASK & 64)
    if (section < 0 || section >= (NSInteger)_sections.count) {
        return nil;
    }
#else
    if (_sections.count == 0) {
        return nil;
    }
#endif
    LCSourceStatus *status = _sections[section].status;
    return status.errorMessage.length ? status.errorMessage : nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_sections.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        BOOL searching = _search.searchBar.text.length > 0;
        __weak typeof(self) weakSelf = self;
        if (!_snapshot) {
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"正在加载软件源") detail:LCLocalized(@"正在读取所有 JSON 源和 GitHub Releases…") actionTitle:nil];
        } else if (searching) {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"没有匹配的应用") detail:LCLocalized(@"试试其他关键词，或清空搜索。") actionTitle:nil];
        } else if (_snapshot.jsonStatuses.count == 0 && _snapshot.gitHubStatuses.count == 0) {
            [empty configureSymbol:@"tray.full" title:LCLocalized(@"软件源还是空的") detail:LCLocalized(@"添加 JSON 源或 GitHub 仓库后，应用会按来源显示在这里。") actionTitle:LCLocalized(@"添加软件源")];
            empty.actionHandler = ^{
                LCUpdaterPresentAddSource(weakSelf);
            };
        } else {
            [empty configureSymbol:@"tray.full" title:LCLocalized(@"没有可浏览的应用") detail:LCLocalized(@"软件源没有返回应用，请检查源状态。") actionTitle:nil];
        }
        return empty;
    }
#if (LC_BATCH_MASK & 64)
    if (indexPath.section < 0 || indexPath.section >= (NSInteger)_sections.count) {
        return [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
    }
#endif
    LCUpdaterSourceAppsSection *section = _sections[indexPath.section];
    if (section.apps.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        LCSourceStatus *status = section.status;
        if (status.errorMessage.length) {
            [empty configureSymbol:@"exclamationmark.triangle" title:LCLocalized(@"此源加载失败") detail:status.errorMessage actionTitle:LCLocalized(@"重试")];
            __weak typeof(self) weakSelf = self;
            LCSourceStatus *retryStatus = status;
            empty.actionHandler = ^{
                LCUpdaterBrowseViewController *controller = weakSelf;
                if (!controller) { return; }
                LCUpdaterLightHaptic();
                [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:retryStatus completion:^(LCUpdaterSnapshot *snapshot) {
                    [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
                    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
                    [controller applySnapshot:snapshot];
                }];
            };
        } else {
            [empty configureSymbol:@"tray" title:LCLocalized(@"此源没有应用") detail:LCLocalized(@"源返回的内容中没有可安装的 IPA。") actionTitle:nil];
        }
        return empty;
    }
#if (LC_BATCH_MASK & 64)
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)section.apps.count) {
        return [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
    }
#endif
    LCUpdaterSourceCardCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sourceCard" forIndexPath:indexPath];
    LCSourceApp *app = section.apps[indexPath.row];
    LCUpdaterConfigureSourceAppCell(cell, app, section.status.name, _snapshot, self);
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_sections.count == 0 || indexPath.section >= (NSInteger)_sections.count ||
        indexPath.row >= (NSInteger)_sections[indexPath.section].apps.count) {
        return;
    }
    LCSourceApp *app = _sections[indexPath.section].apps[indexPath.row];
    LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForBundleIdentifier(_snapshot, app.bundleIdentifier);
    LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                        installed:installed
                                                                                         versions:app.versions
                                                                                            match:match
                                                                                 bundleIdentifier:app.bundleIdentifier
                                                                                          iconURL:app.iconURL];
    [self.navigationController pushViewController:page animated:YES];
}
@end

#pragma mark - Bind GitHub repo

@implementation LCUpdaterBindViewController {
    LCGitHubRepo *_repo;
    NSArray<LCInstalledApp *> *_installed;
}
- (instancetype)initWithRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _repo = repo;
        _installed = [installed copy] ?: @[];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"绑定应用");
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : (NSInteger)_installed.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 0 ? LCLocalized(@"当前绑定") : LCLocalized(@"已安装的应用");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section == 0 ? LCLocalized(@"绑定后，这个仓库的 Releases 会按该包名参与更新检查。") : nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"b"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"b"];
        cell.detailTextLabel.numberOfLines = 2;
    }
    if (indexPath.section == 0) {
        cell.textLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : LCLocalized(@"未绑定");
        cell.detailTextLabel.text = LCLocalized(@"点击清除绑定");
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.textLabel.textColor = _repo.bundleIdentifier.length ? [UIColor labelColor] : [UIColor secondaryLabelColor];
        return cell;
    }
    LCInstalledApp *app = _installed[indexPath.row];
    cell.textLabel.text = app.displayName;
    cell.detailTextLabel.text = app.secondaryLabel;
    cell.textLabel.textColor = [UIColor labelColor];
    BOOL selected = _repo.bundleIdentifier.length && [app.bundleIdentifier caseInsensitiveCompare:_repo.bundleIdentifier] == NSOrderedSame;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        _repo.bundleIdentifier = nil;
        _repo.displayName = nil;
    } else {
        _repo.bundleIdentifier = _installed[indexPath.row].bundleIdentifier;
        _repo.displayName = _installed[indexPath.row].displayName;
    }
    [[LCUpdaterService sharedService] saveGitHubRepo:_repo];
    [tableView reloadData];
}
@end

#pragma mark - Add source

@implementation LCUpdaterAddSourceViewController {
    UITextField *_field;
    UILabel *_hint;
    BOOL _previewing;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"添加源");
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"添加") style:UIBarButtonItemStyleDone target:self action:@selector(confirm)];
    [self.tableView registerClass:[UITableViewCell class] forCellReuseIdentifier:@"c"];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [_field becomeFirstResponder];
}
- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return LCLocalized(@"JSON 源或 GitHub 仓库");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return LCLocalized(@"支持 AltStore / SideStore / 全能签（LCSign）风格的 JSON 源地址，以及 GitHub 仓库链接（https://github.com/owner/repo 或 owner/repo）。系统会自动识别类型。");
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"c" forIndexPath:indexPath];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (!_field) {
        _field = [[UITextField alloc] initWithFrame:CGRectZero];
        _field.translatesAutoresizingMaskIntoConstraints = NO;
        _field.placeholder = LCLocalized(@"https://example.com/apps.json 或 owner/repo");
        _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        _field.autocorrectionType = UITextAutocorrectionTypeNo;
        _field.keyboardType = UIKeyboardTypeURL;
        _field.clearButtonMode = UITextFieldViewModeWhileEditing;
        _field.returnKeyType = UIReturnKeyDone;
        [_field addTarget:self action:@selector(textChanged) forControlEvents:UIControlEventEditingChanged];
        [_field addTarget:self action:@selector(confirm) forControlEvents:UIControlEventEditingDidEndOnExit];
        _hint = [[UILabel alloc] init];
        _hint.translatesAutoresizingMaskIntoConstraints = NO;
        _hint.font = LCScaledFont(12, UIFontWeightRegular);
        _hint.textColor = [UIColor secondaryLabelColor];
        _hint.numberOfLines = 0;
        _hint.text = LCLocalized(@"输入后将自动判断源类型。");
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_field, _hint]];
        stack.axis = UILayoutConstraintAxisVertical;
        stack.spacing = 8;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
            [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
            [_field.heightAnchor constraintGreaterThanOrEqualToConstant:28]
        ]];
        objc_setAssociatedObject(self, "lc_add_cell", cell, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (_field.superview.superview != cell.contentView && _field.superview) {
        // Keep the existing input view if the table reloads this single row.
    }
    return cell;
}
- (void)textChanged {
    if (_previewing) { return; }
    NSString *text = _field.text;
    if ([text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) {
        _hint.text = LCLocalized(@"输入后将自动判断源类型。");
        _hint.textColor = [UIColor secondaryLabelColor];
        return;
    }
    if ([LCUpdaterService inputLooksLikeGitHubRepo:text]) {
        _hint.text = LCLocalized(@"将添加为 GitHub 仓库源。");
        _hint.textColor = [UIColor systemPurpleColor];
    } else {
        _hint.text = LCLocalized(@"将添加为 JSON 软件源。");
        _hint.textColor = [UIColor systemBlueColor];
    }
}
- (void)showInlineError:(NSString *)message {
    _hint.text = message.length ? message : LCLocalized(@"无法添加");
    _hint.textColor = [UIColor systemRedColor];
    LCUpdaterNotifyHaptic(NO);
}
// Preview first, add second: the user sees the source name and app/version
// count before committing, and a failed fetch shows inline in red instead of
// an alert — and never triggers a full refresh of every other source.
- (void)confirm {
    if (_previewing) { return; }
    NSString *text = _field.text;
    _previewing = YES;
    _hint.text = LCLocalized(@"正在预览来源…");
    _hint.textColor = [UIColor secondaryLabelColor];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] previewSourceFromInput:text completion:^(NSString *title, NSString *detail, NSError *error) {
        LCUpdaterAddSourceViewController *controller = weakSelf;
        if (!controller) { return; }
        controller->_previewing = NO;
        if (error || !title.length) {
            [controller showInlineError:error.localizedDescription];
            return;
        }
        NSString *message = detail.length ? [NSString stringWithFormat:@"%@\n\n%@", title, detail]
                                          : title;
        LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"添加这个源？")
                                                                       message:message
                                                                preferredStyle:LCATGlassAlertStyleAlert];
        [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
        [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"添加") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
            LCUpdaterAddSourceViewController *inner = weakSelf;
            if (!inner) { return; }
            NSError *addError = [[LCUpdaterService sharedService] addSourceFromInput:text];
            if (addError) {
                [inner showInlineError:addError.localizedDescription];
                return;
            }
            LCUpdaterNotifyHaptic(YES);
            [inner dismissViewControllerAnimated:YES completion:^{
                LCUpdaterRefreshAfterSourceChange();
            }];
        }]];
        [controller presentViewController:alert animated:YES completion:nil];
    }];
}
@end

static void LCUpdaterPresentAddSource(UIViewController *host) {
    if (!host) {
        return;
    }
    LCUpdaterAddSourceViewController *page = [[LCUpdaterAddSourceViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [host presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Settings


#pragma mark - Plugin self-update helpers

/// Joins two complete localized sentences. English needs the separating
/// space after the first full stop; Chinese does not want one.
static NSString *LCUpdaterJoinSentences(NSString *first, NSString *second) {
    if (!first.length) {
        return second ?: @"";
    }
    if (!second.length) {
        return first;
    }
    return [first stringByAppendingFormat:@"%@%@", LCUpdaterUsesEnglish() ? @" " : @"", second];
}

// Prefer a host that is actually on screen (e.g. the floating-bead
// settings in their own high-level window) over the host app's
// normal-level top controller, which would present behind it.
static UIViewController *LCUpdaterPreferredPresenter(UIViewController *host) {
    if (host && host.view.window) { return host; }
    return LCUpdaterHostTopViewController() ?: host;
}

/// 恢复上一版/手动签名结果红字（呈现层 attributedMessage，不靠弹窗
/// 模板猜）：「请打开…」到「签名完成前，新版本不会被加载。」整段红
/// 224/49/49 在前，备份段常色在后；红段前的说明句常色保留。无红段
/// 标记（自动签名成功/失败文案）返回 nil，调用方保持纯文本。
static NSAttributedString *LCUpdaterManualSignAttributedMessage(NSString *message) {
    NSRange redStart = [message rangeOfString:@"请打开"];
    if (redStart.location == NSNotFound) return nil;
    NSString *endMark = @"签名完成前，新版本不会被加载。";
    NSRange end = [message rangeOfString:endMark];
    if (end.location == NSNotFound || NSMaxRange(end) <= redStart.location) {
        return nil;
    }
    NSUInteger redEnd = NSMaxRange(end);
    NSString *intro = [[message substringToIndex:redStart.location]
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *red = [message substringWithRange:
        NSMakeRange(redStart.location, redEnd - redStart.location)];
    NSString *backup = [[message substringFromIndex:redEnd]
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSDictionary *normalAttrs = @{
        NSFontAttributeName: LCScaledFont(15.0, UIFontWeightRegular),
        NSForegroundColorAttributeName: [UIColor colorWithWhite:0.08 alpha:1.0],
    };
    NSDictionary *redAttrs = @{
        NSFontAttributeName: LCScaledFont(15.0, UIFontWeightRegular),
        NSForegroundColorAttributeName:
            [UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0],
    };
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc] init];
    if (intro.length) {
        [result appendAttributedString:[[NSAttributedString alloc]
            initWithString:[intro stringByAppendingString:@"\n\n"]
                attributes:normalAttrs]];
    }
    [result appendAttributedString:[[NSAttributedString alloc]
        initWithString:red attributes:redAttrs]];
    if (backup.length) {
        [result appendAttributedString:[[NSAttributedString alloc]
            initWithString:[@"\n\n" stringByAppendingString:backup]
                attributes:normalAttrs]];
    }
    return result;
}
static void LCUpdaterApplyManualSignRed(LCATGlassAlertController *alert,
                                        NSString *message) {
    NSAttributedString *attributed = LCUpdaterManualSignAttributedMessage(message);
    if (attributed.length) {
        alert.attributedMessage = attributed;
    }
}

/// Returns YES only when the prompt was actually presented, so callers can
/// avoid marking a one-per-session prompt as consumed when the host is busy.
static BOOL LCUpdaterShowRestartPromptWithTitle(UIViewController *host,
                                                NSString *title,
                                                NSString *message) {
    UIViewController *presenter = LCUpdaterPreferredPresenter(host);
    if (!presenter || presenter.presentedViewController) {
        return NO;
    }
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:title.length ? title : LCLocalized(@"需要重启")
                                                                   message:message
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    // 与结果弹窗同一红字规则：红段在前、备份段常色在后；
    // 自动签名成功文案无红段标记时保持纯文本。
    LCUpdaterApplyManualSignRed(alert, message);
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"稍后") style:LCATGlassAlertActionStyleCancel handler:nil]];
    LCATGlassAlertAction *restartAction = [LCATGlassAlertAction actionWithTitle:LCLocalized(@"立即重启") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        NSError *error = nil;
        if (![[LCUpdaterSelfUpdate sharedUpdater] restartLiveContainer:&error]) {
            UIViewController *top = LCUpdaterPreferredPresenter(presenter);
            LCATGlassAlertController *fail = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"未能自动重启")
                                                                         message:error.localizedDescription ?: LCLocalized(@"请从多任务中划掉 LiveContainer 后再打开。")
                                                                  preferredStyle:LCATGlassAlertStyleAlert];
            [fail addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
            [top presentViewController:fail animated:YES completion:nil];
        }
    }];
    [alert addAction:restartAction];
    // 默认选中项：蓝底白字实心胶囊排第一（在线更新/恢复共用此弹窗）。
    alert.preferredAction = restartAction;
    [presenter presentViewController:alert animated:YES completion:nil];
    return YES;
}

static BOOL LCUpdaterShowRestartPrompt(UIViewController *host, NSString *message) {
    return LCUpdaterShowRestartPromptWithTitle(host, nil, message);
}

static void LCUpdaterStartPluginInstall(UIViewController *host) {
    UIViewController *presenter = LCUpdaterPreferredPresenter(host);
    if (!presenter) {
        return;
    }
    LCATGlassAlertController *wait = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"正在更新 LC三合一")
                                                                  message:LCLocalized(@"正在下载、校验并重新签名 LC-SanHeYi 插件…")
                                                           preferredStyle:LCATGlassAlertStyleAlert];
    wait.showsActivityIndicator = YES;
    __weak LCATGlassAlertController *weakWait = wait;
    [presenter presentViewController:wait animated:YES completion:^{
        // 1.5.7: the progress block used to be nil, so this alert sat on
        // one static line while the download ran. Now it shows the live
        // download percent, then the verify/sign stage (the download
        // reports real progress since 1.5.7 switched it to a download
        // task; the 100% call marks the end of the download, after which
        // validation and ZSign run with no finer progress to report).
        [[LCUpdaterSelfUpdate sharedUpdater] installLatestWithProgress:^(int64_t received, int64_t expected) {
            LCATGlassAlertController *alert = weakWait;
            if (!alert) { return; }
            if (expected > 0 && received < expected) {
                double pct = (double)received / (double)expected * 100.0;
                alert.message = LCLocalizedFormat(@"正在下载 LC-SanHeYi 插件… %.0f%%", pct);
            } else if (expected > 0) {
                alert.message = LCLocalized(@"正在校验并签名…");
            } else {
                // Size unknown (no Content-Length): show bytes, no percent.
                alert.message = LCLocalizedFormat(@"正在下载 LC-SanHeYi 插件… %@", LCFormatSize(@(received)));
            }
        } completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [wait dismissViewControllerAnimated:YES completion:^{
                UIViewController *top = LCUpdaterPreferredPresenter(presenter);
                if (success && needsRestart) {
                    LCUpdaterShowRestartPromptWithTitle(top, LCLocalized(@"更新成功"), message);
                    return;
                }
                LCATGlassAlertController *result = [LCATGlassAlertController alertControllerWithTitle:success ? LCLocalized(@"更新成功") : LCLocalized(@"更新失败")
                                                                                message:message
                                                                         preferredStyle:LCATGlassAlertStyleAlert];
                LCUpdaterApplyManualSignRed(result, message);
                [result addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
                [top presentViewController:result animated:YES completion:nil];
            }];
        }];
    }];
}

static void LCUpdaterPresentPluginUpdate(UIViewController *host) {
    UIViewController *presenter = LCUpdaterPreferredPresenter(host);
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!presenter || !info.isNewer) {
        return;
    }
    NSString *notes = info.notes.length ? info.notes : LCLocalized(@"该版本没有提供更新说明。");
    // 1.5.2: the alert is plain text, so strip the Markdown markers
    // (same parser as the full notes page; falls back to raw on failure).
    NSAttributedString *parsedNotes = LCMarkdownAttributedString(notes, 0, nil);
    if (parsedNotes.length) {
        notes = parsedNotes.string;
    }
    // 1.5.13: the alert used to dump up to 1500 chars of notes at body
    // size — most of the screen for a prompt whose job is just "update?".
    // Now it shows one version line plus a 3-line excerpt in small red
    // text; the full notes are still one tap away ("查看完整说明").
    NSString *versionLine = [NSString stringWithFormat:@"%@  →  %@", LCUpdaterVersion, info.version ?: @"?"];
    NSString *excerpt = LCUpdaterFirstLinesOfNotes(notes, 3);
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"发现插件更新")
                                                                   message:versionLine
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    // 版本行富文本：旧版本号黑、箭头黑、新版本号红 #E03131 加粗，
    // 版本行不变；说明摘录全红 224/49/49（小字号保留）。红色为彩色，
    // LCATGlassNormalizedText 的旧白字换黑逻辑（仅近白灰阶）不会覆盖它，
    // 含「本版更新：」走模板早退时摘录也不会退回小灰。
    {
        UIColor *black = [UIColor colorWithWhite:0.08 alpha:1.0];
        UIColor *red = [UIColor colorWithRed:0xE0 / 255.0 green:0x31 / 255.0
                                        blue:0x31 / 255.0 alpha:1.0];
        NSMutableAttributedString *message = [[NSMutableAttributedString alloc] init];
        [message appendAttributedString:[[NSAttributedString alloc]
            initWithString:[NSString stringWithFormat:@"%@  →  ", LCUpdaterVersion]
                attributes:@{NSFontAttributeName: LCScaledFont(15.0, UIFontWeightRegular),
                             NSForegroundColorAttributeName: black}]];
        [message appendAttributedString:[[NSAttributedString alloc]
            initWithString:info.version ?: @"?"
                attributes:@{NSFontAttributeName: LCScaledFont(15.0, UIFontWeightBold),
                             NSForegroundColorAttributeName: red}]];
        if (excerpt.length) {
            [message appendAttributedString:[[NSAttributedString alloc]
                initWithString:[@"\n\n" stringByAppendingString:excerpt]
                    attributes:@{NSFontAttributeName: LCScaledFont(12, UIFontWeightRegular),
                                 NSForegroundColorAttributeName: red}]];
        }
        alert.attributedMessage = message;
    }
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"稍后") style:LCATGlassAlertActionStyleCancel handler:nil]];
    NSString *skipVersion = info.version;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"跳过此版本") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        if (skipVersion.length) {
            [[NSUserDefaults standardUserDefaults] setObject:skipVersion forKey:@"LC-SanHeYi.skippedUpdateVersion"];
            [[NSNotificationCenter defaultCenter]
                postNotificationName:LCUpdaterSelfUpdateDidChangeNotification object:nil];
        }
    }]];
    // The alert body is an excerpt; the full notes open scrollable, untruncated.
    if (info.notes.length) {
        NSString *fullNotes = info.notes;
        NSString *notesTitle = LCLocalizedFormat(@"更新说明 · %@", info.version ?: @"");
        [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"查看完整说明") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
            LCUpdaterPresentFullNotes(presenter, notesTitle, fullNotes, YES);
        }]];
    }
    LCATGlassAlertAction *updateAction = [LCATGlassAlertAction actionWithTitle:LCLocalized(@"立即更新") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        LCUpdaterStartPluginInstall(presenter);
    }];
    [alert addAction:updateAction];
    // Preferred action: blue filled, white text, first; rest glass.
    alert.preferredAction = updateAction;
    [presenter presentViewController:alert animated:YES completion:nil];
}

BOOL LCUpdaterPresentPluginUpdateAlert(UIViewController *host) {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!info.isNewer) return NO;
    UIViewController *presenter = LCUpdaterPreferredPresenter(host);
    if (!presenter || presenter.presentedViewController) return NO;
    LCUpdaterPresentPluginUpdate(presenter);
    return YES;
}

NSString *LCUpdaterRestorePreviousTitle(void) {
    NSString *version = [LCUpdaterSelfUpdate sharedUpdater].previousInfo.version;
    return version.length
        ? LCLocalizedFormat(@"恢复上一版本(v%@)", version)
        : LCLocalized(@"恢复上一版本");
}

void LCUpdaterRefreshPreviousVersion(void (^completion)(void)) {
    if ([LCUpdaterSelfUpdate sharedUpdater].previousInfo) {
        if (completion) completion();
        return;
    }
    [[LCUpdaterSelfUpdate sharedUpdater] fetchPreviousReleaseCompletion:^(__unused LCUpdaterSelfUpdateInfo *info, __unused NSError *error) {
        if (completion) completion();
    }];
}

static void LCUpdaterStartPluginRestore(UIViewController *host, LCUpdaterSelfUpdateInfo *info) {
    UIViewController *presenter = LCUpdaterPreferredPresenter(host);
    if (!presenter) return;
    LCATGlassAlertController *wait = [LCATGlassAlertController alertControllerWithTitle:LCLocalizedFormat(@"正在恢复上一版本(v%@)", info.version ?: @"")
                                                                  message:LCLocalized(@"正在下载、校验并重新签名 LC-SanHeYi 插件…")
                                                           preferredStyle:LCATGlassAlertStyleAlert];
    wait.showsActivityIndicator = YES;
    __weak LCATGlassAlertController *weakWait = wait;
    [presenter presentViewController:wait animated:YES completion:^{
        [[LCUpdaterSelfUpdate sharedUpdater] restorePreviousVersion:info progress:^(int64_t received, int64_t expected) {
            LCATGlassAlertController *alert = weakWait;
            if (!alert) return;
            if (expected > 0 && received < expected) {
                alert.message = LCLocalizedFormat(@"正在下载 LC-SanHeYi 插件… %.0f%%", (double)received / (double)expected * 100.0);
            } else if (expected > 0) {
                alert.message = LCLocalized(@"正在校验并签名…");
            } else {
                alert.message = LCLocalizedFormat(@"正在下载 LC-SanHeYi 插件… %@", LCFormatSize(@(received)));
            }
        } completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            if (success) {
                // 降级兼容：新布局值 2 是本版新增，旧版配置校验只认
                // 0/1；不先改回 0，重启进旧版会整份配置被判不允许，
                // 首次弹窗后叠弹「配置未保存」。其余设置不动。
                id presentation = [[LCOrbitStorage preferences]
                    objectForKey:@"LCFloatingMenu.taskSwitcherPresentation"];
                if ([presentation isKindOfClass:NSNumber.class] &&
                    [presentation integerValue] == 2) {
                    [[LCOrbitStorage preferences] setInteger:0
                        forKey:@"LCFloatingMenu.taskSwitcherPresentation"];
                }
            }
            [wait dismissViewControllerAnimated:YES completion:^{
                UIViewController *top = LCUpdaterPreferredPresenter(presenter);
                if (success && needsRestart) {
                    LCUpdaterShowRestartPromptWithTitle(top, LCLocalized(@"恢复成功"), message);
                    return;
                }
                LCATGlassAlertController *result = [LCATGlassAlertController alertControllerWithTitle:success ? LCLocalized(@"恢复成功") : LCLocalized(@"恢复失败")
                                                                                message:message
                                                                         preferredStyle:LCATGlassAlertStyleAlert];
                LCUpdaterApplyManualSignRed(result, message);
                [result addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
                [top presentViewController:result animated:YES completion:nil];
            }];
        }];
    }];
}

void LCUpdaterPresentRestorePreviousVersion(UIViewController *host) {
    UIViewController *presenter = LCUpdaterPreferredPresenter(host);
    if (!presenter || presenter.presentedViewController) return;
    [[LCUpdaterSelfUpdate sharedUpdater] fetchPreviousReleaseCompletion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
        UIViewController *top = LCUpdaterPreferredPresenter(presenter);
        if (!top || top.presentedViewController) return;
        if (!info) {
            LCATGlassAlertController *fail = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"恢复失败")
                                                                          message:error.localizedDescription ?: LCLocalized(@"没有可恢复的上一版本。")
                                                                   preferredStyle:LCATGlassAlertStyleAlert];
            [fail addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
            [top presentViewController:fail animated:YES completion:nil];
            return;
        }
        NSString *message = LCLocalizedFormat(@"当前版本 v%@ 将恢复为 v%@。当前版本会自动备份到 Documents，恢复后需重启 LiveContainer 生效。",
                                              LCUpdaterVersion, info.version ?: @"");
        LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalizedFormat(@"恢复上一版本(v%@)", info.version ?: @"")
                                                                       message:message
                                                                preferredStyle:LCATGlassAlertStyleAlert];
        [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
        LCATGlassAlertAction *restore = [LCATGlassAlertAction actionWithTitle:LCLocalizedFormat(@"恢复上一版本(v%@)", info.version ?: @"")
                                                          style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
            LCUpdaterStartPluginRestore(top, info);
        }];
        [alert addAction:restore];
        alert.preferredAction = restore;
        [top presentViewController:alert animated:YES completion:nil];
    }];
}

static UIView *LCUpdaterMakeSelfUpdateBanner(UIViewController *host, CGFloat width) {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!info.isNewer || !LCUpdaterAutoCheckEnabled()) {
        return nil;
    }
    // A skipped version never reappears as a banner; manual check can
    // still surface it (with an un-skip option) in Settings.
    if ([LCUpdaterSkippedVersion() isEqualToString:info.version]) {
        return nil;
    }
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
    icon.image = [UIImage systemImageNamed:@"arrow.down.app" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.down.circle"];
    icon.tintColor = [UIColor systemBlueColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.adjustsFontForContentSizeCategory = YES;
    title.text = LCLocalized(@"发现插件更新");
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.adjustsFontForContentSizeCategory = YES;
    version.attributedText = LCVersionTransitionText(LCUpdaterVersion, info.version, YES);
    UIButton *update = LCMakePillButton(LCLocalized(@"更新"), LCPillStylePrimary);
    [update addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        LCUpdaterPresentPluginUpdate(host);
    }] forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:icon];
    [card addSubview:title];
    [card addSubview:version];
    [card addSubview:update];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:kAppIconSize],
        [icon.heightAnchor constraintEqualToConstant:kAppIconSize],
        [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [title.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [title.trailingAnchor constraintEqualToAnchor:update.leadingAnchor constant:-kTextButtonGap],
        [version.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [version.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [version.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:5],
        [version.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [update.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [update.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-8]
    ]];
    return wrap;
}

/// Upstream 1.5.23 translation settings (own API key, Keychain).
@interface LCUpdaterTranslationSettingsViewController : UITableViewController
@end
@implementation LCUpdaterTranslationSettingsViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"翻译");
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 1; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 5; }
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return LCLocalized(@"更新说明与应用简介自动翻译（自备 API Key）");
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tr"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"tr"];
    }
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.textLabel.textColor = [UIColor labelColor];
    switch (indexPath.row) {
        case 0: {
            cell.textLabel.text = LCLocalized(@"服务商");
            NSString *provider = LCUpdaterTranslationProvider();
            cell.detailTextLabel.text = [provider isEqualToString:@"custom"]
                ? LCLocalized(@"自定义") : provider;
            break;
        }
        case 1:
            cell.textLabel.text = LCLocalized(@"模型");
            cell.detailTextLabel.text = LCUpdaterTranslationModel() ?: LCLocalized(@"未设置");
            break;
        case 2:
            cell.textLabel.text = LCLocalized(@"接口地址");
            cell.detailTextLabel.text = LCUpdaterTranslationBaseURL() ?: LCLocalized(@"未设置");
            break;
        case 3:
            cell.textLabel.text = @"API Key";
            cell.detailTextLabel.text = LCUpdaterTranslationAPIKeyRead().length
                ? @"••••••••" : LCLocalized(@"未设置");
            break;
        default:
            cell.textLabel.text = LCLocalized(@"清除翻译缓存");
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.detailTextLabel.text = nil;
            cell.accessoryType = UITableViewCellAccessoryNone;
            break;
    }
    return cell;
}
- (void)promptTitle:(NSString *)title value:(NSString *)value
             secure:(BOOL)secure handler:(void (^)(NSString *))handler {
    LCATGlassAlertController *alert = [LCATGlassAlertController
        alertControllerWithTitle:title message:nil
        preferredStyle:LCATGlassAlertStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = value;
        field.secureTextEntry = secure;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消")
        style:LCATGlassAlertActionStyleCancel handler:nil]];
    LCATGlassAlertAction *save = [LCATGlassAlertAction
        actionWithTitle:LCLocalized(@"保存")
        style:LCATGlassAlertActionStyleDefault
        handler:^(__unused LCATGlassAlertAction *action) {
            handler(alert.textFields.firstObject.text ?: @"");
            [self.tableView reloadData];
        }];
    [alert addAction:save];
    alert.preferredAction = save;
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    __weak typeof(self) weakSelf = self;
    switch (indexPath.row) {
        case 0: {
            LCATGlassAlertController *sheet = [LCATGlassAlertController
                alertControllerWithTitle:LCLocalized(@"服务商") message:nil
                preferredStyle:LCATGlassAlertStyleActionSheet];
            for (NSString *provider in @[@"openai", @"deepseek", @"qwen", @"custom"]) {
                NSString *title = [provider isEqualToString:@"custom"]
                    ? LCLocalized(@"自定义") : provider;
                [sheet addAction:[LCATGlassAlertAction actionWithTitle:title
                    style:LCATGlassAlertActionStyleDefault
                    handler:^(__unused LCATGlassAlertAction *action) {
                        LCUpdaterTranslationSetProvider(provider);
                        [weakSelf.tableView reloadData];
                    }]];
            }
            [sheet addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消")
                style:LCATGlassAlertActionStyleCancel handler:nil]];
            [self presentViewController:sheet animated:YES completion:nil];
            break;
        }
        case 1: {
            // Fetch model list when a key exists; manual entry otherwise.
            if (LCUpdaterTranslationAPIKeyRead().length) {
                LCUpdaterTranslationFetchModels(
                    ^(NSArray<NSString *> *models, NSString *errorMessage) {
                    if (!models.count) {
                        [weakSelf promptTitle:LCLocalized(@"模型")
                            value:LCUpdaterTranslationModel() secure:NO
                            handler:^(NSString *value) {
                                LCUpdaterTranslationSetModel(value);
                            }];
                        return;
                    }
                    LCATGlassAlertController *sheet = [LCATGlassAlertController
                        alertControllerWithTitle:LCLocalized(@"选择模型") message:nil
                        preferredStyle:LCATGlassAlertStyleActionSheet];
                    for (NSString *model in models) {
                        [sheet addAction:[LCATGlassAlertAction actionWithTitle:model
                            style:LCATGlassAlertActionStyleDefault
                            handler:^(__unused LCATGlassAlertAction *action) {
                                LCUpdaterTranslationSetModel(model);
                                [weakSelf.tableView reloadData];
                            }]];
                    }
                    [sheet addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消")
                        style:LCATGlassAlertActionStyleCancel handler:nil]];
                    [weakSelf presentViewController:sheet animated:YES completion:nil];
                });
            } else {
                [self promptTitle:LCLocalized(@"模型")
                    value:LCUpdaterTranslationModel() secure:NO
                    handler:^(NSString *value) {
                        LCUpdaterTranslationSetModel(value);
                    }];
            }
            break;
        }
        case 2:
            [self promptTitle:LCLocalized(@"接口地址")
                value:LCUpdaterTranslationBaseURL() secure:NO
                handler:^(NSString *value) {
                    LCUpdaterTranslationSetBaseURL(value);
                }];
            break;
        case 3:
            [self promptTitle:@"API Key" value:nil secure:YES
                handler:^(NSString *value) {
                    LCUpdaterTranslationAPIKeyWrite(value);
                }];
            break;
        default:
            LCUpdaterTranslationClearCache();
            [self.tableView reloadData];
            break;
    }
}
@end

typedef NS_ENUM(NSInteger, LCUpdaterSettingsUpdateRow) {
    LCUpdaterSettingsRowCheck = 0,
    LCUpdaterSettingsRowAutoCheck,
    LCUpdaterSettingsRowUnskip,
    LCUpdaterSettingsRowRestore,
    LCUpdaterSettingsRowRepo,
    LCUpdaterSettingsRowCopyright,
    LCUpdaterSettingsRowNotes,
    LCUpdaterSettingsRowNotify,
    LCUpdaterSettingsRowTranslation,
};

@implementation LCUpdaterSettingsViewController {
    NSString *_statusMessage;
    BOOL _checkingUpdate;
    BOOL _checkingStrengthen;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"设置");
    self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    // 1.3.0: no Save button. Settings save instantly, so closing with X
    // can never silently lose an edit.
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSourcesDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshHeaderCard];
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    LCUpdaterRefreshPreviousVersion(^{
        [weakSelf.tableView reloadData];
    });
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshHeaderCard];
    }
}
- (void)selfUpdateChanged {
    _checkingStrengthen = NO;
    [self refreshHeaderCard];
    [self.tableView reloadData];
}

/// Header card (1.5.0): icon tile + name + version + update state in one
/// glance, with the Update pill laid out inside the card by Auto Layout.
/// The old design put the pill in a table cell's accessoryView — an
/// Auto Layout button there is laid out at the cell's left edge and
/// overlaps the title. Never use an Auto Layout view as accessoryView.
- (void)refreshHeaderCard {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = [self makeHeaderCardWithWidth:width];
    LCSizeTableHeader(self.tableView, header);
}

- (UIView *)makeHeaderCardWithWidth:(CGFloat)width {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 16;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightSemibold];
    icon.image = [UIImage systemImageNamed:@"arrow.down.app" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.down.circle"];
    icon.tintColor = [UIColor systemBlueColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
    icon.layer.cornerRadius = 12;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    UILabel *name = [[UILabel alloc] init];
    name.translatesAutoresizingMaskIntoConstraints = NO;
    name.font = LCScaledFont(17, UIFontWeightSemibold);
    name.textColor = [UIColor labelColor];
    name.adjustsFontForContentSizeCategory = YES;
    name.text = @"LC-SanHeYi";
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.textColor = [UIColor secondaryLabelColor];
    version.adjustsFontForContentSizeCategory = YES;
    version.text = LCLocalizedFormat(@"版本 %@", LCStrengthenCurrentVersion() ?: @"?");
    UILabel *state = [[UILabel alloc] init];
    state.translatesAutoresizingMaskIntoConstraints = NO;
    state.font = LCScaledFont(13, UIFontWeightRegular);
    state.adjustsFontForContentSizeCategory = YES;
    state.numberOfLines = 1;
    state.text = LCLocalized(@"更新由 LC-SanHeYi 统一检查");
    state.textColor = [UIColor secondaryLabelColor];
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, version, state]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 2.0;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:48],
        [icon.heightAnchor constraintEqualToConstant:48],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-8]
    ]];
    if (info.isNewer && !_checkingUpdate) {
        UIButton *update = LCMakePillButton(LCLocalized(@"更新"), LCPillStylePrimary);
        [update addTarget:self action:@selector(installPluginUpdate) forControlEvents:UIControlEventTouchUpInside];
        update.accessibilityLabel = LCLocalizedFormat(@"更新到 %@", info.version ?: @"");
        [card addSubview:update];
        [constraints addObjectsFromArray:@[
            [update.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
            [update.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
            [text.trailingAnchor constraintEqualToAnchor:update.leadingAnchor constant:-kTextButtonGap]
        ]];
    } else {
        [constraints addObject:[text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return wrap;
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // Two sections — Sources, Plugin update. The version and About
    // rows moved into the header card above.
    return 2;
}
- (NSArray<NSNumber *> *)settingsUpdateRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObjects:
        @(LCUpdaterSettingsRowCheck), @(LCUpdaterSettingsRowAutoCheck),
        @(LCUpdaterSettingsRowNotify), @(LCUpdaterSettingsRowTranslation), nil];
    if (LCUpdaterSkippedVersion()) {
        [rows addObject:@(LCUpdaterSettingsRowUnskip)];
    }
    [rows addObjectsFromArray:@[@(LCUpdaterSettingsRowRestore),
                                @(LCUpdaterSettingsRowRepo),
                                @(LCUpdaterSettingsRowCopyright)]];
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (info.isNewer && info.notes.length) {
        [rows addObject:@(LCUpdaterSettingsRowNotes)];
    }
    return rows;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 2; // source management + source-page grid switch
    }
    if (section == 1) {
        return (NSInteger)[self settingsUpdateRows].count;
    }
    return 0;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"软件源");
    }
    return LCLocalized(@"LC三合一 更新");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return nil;
    }
    if (section == 1) {
        if (_statusMessage.length) {
            return _statusMessage;
        }
        return LCLocalized(@"自身插件强制走 LC-SanHeYi 正式版通道：只查正式版（不含预发布/测试版），仓库固定不可改。安装后需重启 LiveContainer 生效。");
    }
    return nil;
}
- (void)styleSettingsCell:(UITableViewCell *)cell {
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.imageView.image = nil; // callers that want an icon set it below
}
/// Leading SF Symbol for a Settings row (1.5.0), same 16pt pattern as
/// the tab cells. Call after styleSettingsCell:.
- (void)setSettingsRowIcon:(UITableViewCell *)cell symbol:(NSString *)symbol tint:(UIColor *)tint {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightRegular];
    cell.imageView.image = [UIImage systemImageNamed:symbol withConfiguration:config];
    cell.imageView.tintColor = tint ?: [UIColor systemBlueColor];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 && indexPath.row == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sourcegrid"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"sourcegrid"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"square.grid.2x2" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"源页网格");
        cell.textLabel.textColor = [UIColor labelColor];
        cell.detailTextLabel.text = LCLocalized(@"在 LiveContainer 源页用网格视图浏览全部 IPA，立即生效");
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = [[NSUserDefaults standardUserDefaults]
            boolForKey:@"LCStrengthen.sourceGrid.enabled"];
        [toggle addTarget:self action:@selector(toggleSourceGrid:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sources"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"sources"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"tray.full" tint:[UIColor systemBlueColor]];
        cell.textLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        cell.textLabel.text = LCLocalized(@"源管理");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        NSUInteger jsonCount = [[LCUpdaterService sharedService] jsonSourceURLs].count;
        NSUInteger repoCount = [[LCUpdaterService sharedService] gitHubRepos].count;
        cell.detailTextLabel.text = LCLocalizedFormat(@"JSON 源：%lu · GitHub 仓库：%lu",
                                                      (unsigned long)jsonCount,
                                                      (unsigned long)repoCount);
        return cell;
    }
    if (indexPath.section == 1) {
        LCUpdaterSettingsUpdateRow kind =
            (LCUpdaterSettingsUpdateRow)[self settingsUpdateRows][indexPath.row].integerValue;
        if (kind == LCUpdaterSettingsRowNotify) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"notify"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"notify"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"bell.badge" tint:[UIColor systemOrangeColor]];
            cell.textLabel.text = LCLocalized(@"更新通知");
            cell.textLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.text = LCLocalized(@"有应用、插件或 LC三合一 更新时发系统通知，同一组更新只通知一次");
            UISwitch *toggle = [[UISwitch alloc] init];
            toggle.on = LCUpdaterNotifyUpdatesEnabled();
            [toggle addTarget:self action:@selector(toggleNotifyUpdates:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (kind == LCUpdaterSettingsRowTranslation) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"translation"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"translation"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"character.bubble" tint:[UIColor systemBlueColor]];
            cell.accessoryView = nil;
            cell.textLabel.text = LCLocalized(@"翻译");
            cell.textLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.text = LCLocalized(@"更新说明与应用简介自动翻译（自备 API Key）");
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        if (kind == LCUpdaterSettingsRowAutoCheck) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"autocheck"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"autocheck"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.triangle.2.circlepath" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"自动检测更新");
            cell.textLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.text = LCLocalized(@"关闭后打开管理页不自动检查、不显示更新横幅；手动检查仍可用");
            UISwitch *toggle = [[UISwitch alloc] init];
            toggle.on = LCUpdaterAutoCheckEnabled();
            [toggle addTarget:self action:@selector(toggleAutoCheck:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (kind == LCUpdaterSettingsRowUnskip) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"unskip"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"unskip"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"bell" tint:[UIColor systemOrangeColor]];
            cell.accessoryView = nil;
            cell.textLabel.text = LCLocalizedFormat(@"取消跳过 v%@", LCUpdaterSkippedVersion() ?: @"");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.detailTextLabel.text = LCLocalized(@"取消后该版本会重新出现在更新横幅中");
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        if (kind == LCUpdaterSettingsRowCheck) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"chk"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"chk"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.clockwise" tint:[UIColor systemBlueColor]];
            if (_checkingStrengthen) {
                UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
                [spinner startAnimating];
                cell.accessoryView = spinner;
                cell.textLabel.text = LCLocalized(@"正在检查更新…");
                cell.textLabel.textColor = [UIColor secondaryLabelColor];
                cell.detailTextLabel.text = nil;
            } else {
                cell.accessoryView = nil;
                cell.textLabel.text = LCLocalized(@"检查 LC三合一 更新");
                cell.textLabel.textColor = [UIColor systemBlueColor];
                cell.detailTextLabel.text = LCLocalized(@"与悬浮按钮设置里的「检查更新」是同一个通道");
            }
            cell.selectionStyle = _checkingUpdate ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
            return cell;
        }
        if (kind == LCUpdaterSettingsRowRestore) {
            // 恢复上一版本(vX.X), directly below Check for Updates,
            // mirroring the FloatingMenu settings row.
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"restore"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"restore"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.uturn.backward.circle.fill" tint:[UIColor systemOrangeColor]];
            cell.textLabel.text = LCUpdaterRestorePreviousTitle();
            cell.textLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.text = LCLocalized(@"回退到上一个正式版，当前版本自动备份");
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        if (kind == LCUpdaterSettingsRowRepo) {
            // GitHub repository entry below Restore Previous Version,
            // matching the FloatingMenu settings row (title, subtitle,
            // link icon); tapping opens the project repository.
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"repo"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"repo"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"link.circle.fill" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"GitHub 仓库");
            cell.textLabel.textColor = [UIColor labelColor];
            cell.detailTextLabel.text = @"github.com/boshao1996/LC-SanHeYi";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        if (kind == LCUpdaterSettingsRowCopyright) {
            // Author copyright, mirroring the FloatingMenu settings row.
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"copyright"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"copyright"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"c.circle.fill" tint:[UIColor secondaryLabelColor]];
            NSMutableAttributedString *copyrightText = [[NSMutableAttributedString alloc] initWithString:@"反馈Bug联系VX:BoShao_Btc" attributes:@{NSForegroundColorAttributeName:[UIColor labelColor]}];
            [copyrightText addAttribute:NSForegroundColorAttributeName value:[UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0] range:NSMakeRange(@"反馈Bug联系VX:".length, @"BoShao_Btc".length)];
            cell.textLabel.attributedText = copyrightText;
            cell.textLabel.numberOfLines = 1;
            cell.textLabel.adjustsFontSizeToFitWidth = YES;
            cell.textLabel.minimumScaleFactor = 0.7;
            cell.detailTextLabel.text = nil;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            return cell;
        }
        // Notes row (only when a newer version has notes): full release notes.
        // The Current Version row and the Install row moved into the
        // header card (1.5.0); the install pill no longer sits in a cell.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"notes"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"notes"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"doc.text" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"查看完整更新说明");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"about"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"about"];
    }
    return cell; // unreachable; numberOfSections is 2
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            LCUpdaterOpenSourceManagement(self.tabBarController);
        }
        return;
    }
    LCUpdaterSettingsUpdateRow kind =
        (LCUpdaterSettingsUpdateRow)[self settingsUpdateRows][indexPath.row].integerValue;
    if (kind == LCUpdaterSettingsRowUnskip) {
        [[NSUserDefaults standardUserDefaults]
            removeObjectForKey:@"LC-SanHeYi.skippedUpdateVersion"];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterSelfUpdateDidChangeNotification object:nil];
        [self.tableView reloadData];
        return;
    }
    if (kind == LCUpdaterSettingsRowCheck && !_checkingUpdate) {
        if (_checkingStrengthen) return;
        _checkingStrengthen = YES;
        [self.tableView reloadData];
        // 兜底：网络异常时若通知没到，30 秒后自己收掉转圈，避免一直转。
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            LCUpdaterSettingsViewController *strongSelf = weakSelf;
            if (!strongSelf || !strongSelf->_checkingStrengthen) return;
            strongSelf->_checkingStrengthen = NO;
            [strongSelf.tableView reloadData];
        });
        [self checkPluginUpdate];
        return;
    }
    if (kind == LCUpdaterSettingsRowTranslation) {
        LCUpdaterTranslationSettingsViewController *page =
            [[LCUpdaterTranslationSettingsViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (kind == LCUpdaterSettingsRowRestore) {
        LCUpdaterPresentRestorePreviousVersion(self);
        return;
    }
    if (kind == LCUpdaterSettingsRowRepo) {
        NSURL *url = [NSURL URLWithString:@"https://github.com/boshao1996/LC-SanHeYi"];
        if (url) {
            [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
        }
        return;
    }
    if (kind == LCUpdaterSettingsRowCopyright) {
        [UIPasteboard generalPasteboard].string = @"BoShao_Btc";
        NSURL *url = [NSURL URLWithString:@"weixin://"];
        BOOL canOpen = url && [UIApplication.sharedApplication canOpenURL:url];
        LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"已复制")
                                                                       message:canOpen ? @"BoShao_Btc，正在打开微信，添加朋友粘贴搜索" : @"BoShao_Btc"
                                                                preferredStyle:LCATGlassAlertStyleAlert];
        [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        if (canOpen) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [alert dismissViewControllerAnimated:YES completion:^{
                    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
                }];
            });
        }
        return;
    }
    if (kind == LCUpdaterSettingsRowNotes) {
        LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        LCUpdaterPresentFullNotes(self, LCLocalizedFormat(@"更新说明 · %@", info.version ?: @""), info.notes, YES);
        return;
    }
}
- (void)installPluginUpdate {
    LCUpdaterPresentPluginUpdate(self);
}
- (void)toggleAutoCheck:(UISwitch *)toggle {
    [LCOrbitStorage setObject:@(toggle.on) forKey:@"autoCheckUpdate" module:@"LCFloatingMenu"];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LCUpdaterSelfUpdateDidChangeNotification object:nil];
}
- (void)toggleNotifyUpdates:(UISwitch *)toggle {
    if (!toggle.on) {
        LCUpdaterSetNotifyUpdatesEnabled(NO);
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterRequestUpdateNotificationPermission(^(BOOL granted) {
        LCUpdaterSetNotifyUpdatesEnabled(granted);
        [weakSelf.tableView reloadData];
        if (granted) {
            LCUpdaterEvaluateUpdateNotification();
        } else if (weakSelf) {
            LCATGlassAlertController *alert = [LCATGlassAlertController
                alertControllerWithTitle:LCLocalized(@"更新通知")
                message:LCLocalized(@"通知权限未开启，可在系统设置里打开")
                preferredStyle:LCATGlassAlertStyleAlert];
            [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好")
                style:LCATGlassAlertActionStyleDefault handler:nil]];
            [weakSelf presentViewController:alert animated:YES completion:nil];
        }
    });
}
- (void)toggleSourceGrid:(UISwitch *)toggle {
    [[NSUserDefaults standardUserDefaults] setBool:toggle.on
                                            forKey:@"LCStrengthen.sourceGrid.enabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
- (void)checkPluginUpdate {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:YES completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!weakSelf) return;
            if (info && info.isNewer &&
                [LCUpdaterSkippedVersion() isEqualToString:info.version]) {
                // Manual check surfaces a skipped version explicitly,
                // with un-skip / update-now choices (banner stays hidden).
                LCATGlassAlertController *skipped = [LCATGlassAlertController
                    alertControllerWithTitle:LCLocalized(@"该版本已跳过")
                                     message:LCLocalizedFormat(@"v%@ 已被跳过，不会出现在更新横幅中。", info.version ?: @"")
                              preferredStyle:LCATGlassAlertStyleAlert];
                [skipped addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"稍后")
                    style:LCATGlassAlertActionStyleCancel handler:nil]];
                [skipped addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消跳过")
                    style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
                        [[NSUserDefaults standardUserDefaults]
                            removeObjectForKey:@"LC-SanHeYi.skippedUpdateVersion"];
                        [[NSNotificationCenter defaultCenter]
                            postNotificationName:LCUpdaterSelfUpdateDidChangeNotification object:nil];
                        [weakSelf.tableView reloadData];
                    }]];
                [skipped addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"立即更新")
                    style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
                        [weakSelf installPluginUpdate];
                    }]];
                [weakSelf presentViewController:skipped animated:YES completion:nil];
                return;
            }
            if (info && info.isNewer) { [weakSelf installPluginUpdate]; return; }
            NSString *msg = error ? [NSString stringWithFormat:@"检查更新失败：\n%@", error.localizedDescription ?: @"网络错误"]
                                  : [NSString stringWithFormat:@"当前版本 %@\n仓库 boshao1996/LC-SanHeYi 没有更新的版本。", LCStrengthenCurrentVersion() ?: @"?"];
            LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:error ? @"检查更新失败" : @"已是最新版本"
                                                                           message:msg
                                                                    preferredStyle:LCATGlassAlertStyleAlert];
            [alert addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleDefault handler:nil]];
            [weakSelf presentViewController:alert animated:YES completion:nil];
        });
    }];
}
@end

#pragma mark - Sources tab

static LCUpdaterSourceHealth LCUpdaterSourceHealthForStatus(LCSourceStatus *status) {
    NSUInteger appCount = status.apps.count ?: status.appCount;
    if (status.errorMessage.length && appCount == 0) {
        return LCUpdaterSourceHealthFailed;
    }
    if (status.errorMessage.length || status.usedCache) {
        return LCUpdaterSourceHealthCached;
    }
    return LCUpdaterSourceHealthHealthy;
}

static LCGitHubRepo *LCUpdaterRepoForStatus(LCSourceStatus *status) {
    if (!status.isGitHub || status.gitHubFullName.length == 0) {
        return nil;
    }
    for (LCGitHubRepo *repo in [[LCUpdaterService sharedService] gitHubRepos]) {
        if ([repo.fullName caseInsensitiveCompare:status.gitHubFullName] == NSOrderedSame) {
            return repo;
        }
    }
    return nil;
}

static void LCUpdaterConfirmSourceDeletion(UIViewController *host,
                                           LCSourceStatus *status,
                                           LCGitHubRepo *repo,
                                           void (^completion)(void)) {
    NSString *title = status.isGitHub ? LCLocalized(@"删除 GitHub 仓库源？") : LCLocalized(@"删除 JSON 软件源？");
    NSString *message = status.isGitHub
        ? LCLocalized(@"只会从本插件删除这个仓库；删除后不再参与更新检查。")
        : LCLocalized(@"这个地址会同时从 LiveContainer 的源列表中移除。");
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"删除") style:LCATGlassAlertActionStyleDestructive handler:^(__unused LCATGlassAlertAction *action) {
        if (status.isGitHub) {
            LCGitHubRepo *target = repo ?: LCUpdaterRepoForStatus(status);
            if (target) {
                [[LCUpdaterService sharedService] removeGitHubRepo:target];
            }
        } else if (status.url) {
            [[LCUpdaterService sharedService] removeJSONSourceURL:status.url];
        }
        if (completion) {
            completion();
        }
    }]];
    [host presentViewController:alert animated:YES completion:nil];
}

@interface LCUpdaterSourceDetailViewController : UITableViewController
- (instancetype)initWithStatus:(LCSourceStatus *)status repo:(LCGitHubRepo * _Nullable)repo;
@end

@interface LCUpdaterSourcesViewController : UITableViewController <UITableViewDragDelegate, UITableViewDropDelegate>
- (void)removeSourceFromDisplay:(LCSourceStatus *)status;
@end

@implementation LCUpdaterSourcesViewController {
    LCUpdaterSnapshot *_snapshot;
    UIRefreshControl *_refresh;
    NSIndexPath *_dragSourceIndexPath;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"源管理");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = LCSymbolBarItem(@"plus", LCLocalized(@"添加"), self, @selector(addSource));
    [self.tableView registerClass:[LCUpdaterSourceCell class] forCellReuseIdentifier:@"src"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sourcesChanged) name:LCUpdaterSourcesDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    // Long-press drag to reorder sources within their section.
    self.tableView.dragInteractionEnabled = YES;
    self.tableView.dragDelegate = self;
    self.tableView.dropDelegate = self;
    [self refreshSelfUpdateBanner];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshSelfUpdateBanner];
    }
}
- (void)selfUpdateChanged {
    [self refreshSelfUpdateBanner];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Auto-check / skipped-version may have changed elsewhere.
    [self refreshSelfUpdateBanner];
}
- (void)refreshSelfUpdateBanner {
    UIView *banner = LCUpdaterMakeSelfUpdateBanner(self, self.tableView.bounds.size.width ?: self.view.bounds.size.width);
    LCSizeTableHeader(self.tableView, banner);
}
- (void)addSource {
    LCUpdaterPresentAddSource(self);
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (void)sourcesChanged {
    [_refresh beginRefreshing];
    [self.tableView reloadData];
}
- (void)removeSourceFromDisplay:(LCSourceStatus *)status {
    if (!_snapshot || !status) {
        return;
    }
    BOOL (^matches)(LCSourceStatus *) = ^BOOL(LCSourceStatus *item) {
        if (item.isGitHub || status.isGitHub) {
            return item.isGitHub == status.isGitHub &&
                [item.gitHubFullName caseInsensitiveCompare:status.gitHubFullName] == NSOrderedSame;
        }
        return [item.url.absoluteString isEqualToString:status.url.absoluteString];
    };
    NSMutableArray<LCSourceStatus *> *json = [_snapshot.jsonStatuses mutableCopy] ?: [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *github = [_snapshot.gitHubStatuses mutableCopy] ?: [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *keepJSON = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *keepGitHub = [NSMutableArray array];
    for (LCSourceStatus *item in json) {
        if (!matches(item)) {
            [keepJSON addObject:item];
        }
    }
    for (LCSourceStatus *item in github) {
        if (!matches(item)) {
            [keepGitHub addObject:item];
        }
    }
    LCUpdaterSnapshot *display = [[LCUpdaterSnapshot alloc] init];
    display.installedApps = _snapshot.installedApps;
    display.unmatchedApps = _snapshot.unmatchedApps;
    display.updates = _snapshot.updates;
    display.upToDate = _snapshot.upToDate;
    display.library = _snapshot.library;
    display.jsonStatuses = keepJSON;
    display.gitHubStatuses = keepGitHub;
    NSMutableArray<LCSourceStatus *> *keepBrowse = [NSMutableArray array];
    for (LCSourceStatus *item in _snapshot.browseStatuses ?: @[]) {
        if (!matches(item)) [keepBrowse addObject:item];
    }
    display.browseStatuses = keepBrowse;
    display.refreshedAt = _snapshot.refreshedAt;
    display.updateCount = _snapshot.updateCount;
    _snapshot = display;
    [self.tableView reloadData];
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    // Always reconcile (even mid-chain): banner count must match the
    // update list, stale/duplicate entries must not survive a refresh.
    LCUpdaterReconcileInstallQueueWithSnapshot(snapshot);
    [_refresh endRefreshing];
    [self.tableView reloadData];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 1;
    }
    if (section == 1) {
        NSUInteger count = _snapshot.jsonStatuses.count;
        return count > 0 ? (NSInteger)count : 1;
    }
    NSUInteger count = _snapshot.gitHubStatuses.count;
    return count > 0 ? (NSInteger)count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"状态");
    }
    if (section == 1) {
        return LCLocalizedFormat(@"JSON 软件源 · %lu", (unsigned long)_snapshot.jsonStatuses.count);
    }
    return LCLocalizedFormat(@"GitHub 仓库 · %lu", (unsigned long)_snapshot.gitHubStatuses.count);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return _snapshot.refreshedAt ? LCLocalizedFormat(@"上次刷新：%@", LCFormatRefreshText(_snapshot.refreshedAt)) : LCLocalized(@"尚未刷新");
    }
    if (section == 1 || section == 2) {
        return LCLocalized(@"绿点正常，橙点使用缓存，红点加载失败。点按来源进入详情，可查看应用、绑定仓库或删除来源。长按拖动可调整顺序。");
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"st"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"st"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        NSUInteger json = _snapshot.jsonStatuses.count;
        NSUInteger gh = _snapshot.gitHubStatuses.count;
        cell.textLabel.text = LCLocalizedFormat(@"%lu 个 JSON 源 · %lu 个 GitHub 仓库", (unsigned long)json, (unsigned long)gh);
        cell.detailTextLabel.text = LCLocalizedFormat(@"软件源 %lu 个应用 · %lu 个可更新",
                                                      (unsigned long)_snapshot.library.count, (unsigned long)_snapshot.updateCount);
        return cell;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        BOOL json = indexPath.section == 1;
        [empty configureSymbol:json ? @"doc.text" : @"chevron.left.forwardslash.chevron.right"
                         title:json ? LCLocalized(@"还没有 JSON 软件源") : LCLocalized(@"还没有 GitHub 仓库")
                        detail:LCLocalized(@"添加后即可浏览应用、检查更新。")
                   actionTitle:LCLocalized(@"添加软件源")];
        __weak typeof(self) weakSelf = self;
        empty.actionHandler = ^{
            [weakSelf addSource];
        };
        return empty;
    }
    LCUpdaterSourceCell *cell = [tableView dequeueReusableCellWithIdentifier:@"src" forIndexPath:indexPath];
    LCSourceStatus *status = items[indexPath.row];
    cell.titleLabel.text = status.name;
    BOOL github = indexPath.section == 2;
    [cell setGitHubBadge:github];
    [cell setHealth:LCUpdaterSourceHealthForStatus(status)];
    NSMutableArray *lines = [NSMutableArray array];
    // 1.5.0: the URL line is dropped — the full URL already shows on the
    // source detail page; rows keep count · cache · refresh · binding.
    NSMutableArray *meta = [NSMutableArray array];
    [meta addObject:LCLocalizedFormat(@"%lu 个应用", (unsigned long)status.appCount)];
    if (status.usedCache) {
        [meta addObject:LCLocalized(@"缓存")];
    }
    if (status.lastRefresh) {
        [meta addObject:LCLocalizedFormat(@"刷新于 %@", LCFormatRefreshText(status.lastRefresh))];
    }
    if (status.boundBundleIdentifier.length) {
        [meta addObject:LCLocalizedFormat(@"已绑定 %@", status.boundBundleIdentifier)];
    }
    if (meta.count) {
        [lines addObject:[meta componentsJoinedByString:@" · "]];
    }
    if (status.errorMessage.length) {
        [lines addObject:status.errorMessage];
    }
    cell.detailLabel.text = [lines componentsJoinedByString:@"\n"];
    cell.detailLabel.textColor = (status.errorMessage.length || status.usedCache) ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        return NO;
    }
    NSArray *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    return items.count > 0;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) { return nil; }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) { return nil; }
    LCSourceStatus *status = items[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *retry = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                        title:LCLocalized(@"重试")
                                                                      handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { completionHandler(NO); return; }
        LCUpdaterLightHaptic();
        [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:status completion:^(LCUpdaterSnapshot *snapshot) {
            LCUpdaterNotifyHaptic(YES);
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
            [controller applySnapshot:snapshot];
        }];
        completionHandler(YES);
    }];
    retry.backgroundColor = [UIColor systemBlueColor];
    LCGitHubRepo *repo = indexPath.section == 2 ? LCUpdaterRepoForStatus(status) : nil;
    UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                               title:LCLocalized(@"删除")
                                                                             handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { completionHandler(NO); return; }
        LCUpdaterConfirmSourceDeletion(controller, status, repo, ^{
            [controller removeSourceFromDisplay:status];
            LCUpdaterRefreshAfterSourceChange();
        });
        completionHandler(YES);
    }];
    return [UISwipeActionsConfiguration configurationWithActions:@[deleteAction, retry]];
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) {
        return;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCSourceStatus *status = items[indexPath.row];
    LCGitHubRepo *repo = indexPath.section == 2 ? LCUpdaterRepoForStatus(status) : nil;
    __weak typeof(self) weakSelf = self;
    LCUpdaterConfirmSourceDeletion(self, status, repo, ^{
        [weakSelf removeSourceFromDisplay:status];
        LCUpdaterRefreshAfterSourceChange();
    });
}
#pragma mark - Drag reorder

- (NSArray<UIDragItem *> *)tableView:(UITableView *)tableView
    itemsForBeginningDragSession:(id<UIDragSession>)session
                     atIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) return @[];
    NSArray<LCSourceStatus *> *items = indexPath.section == 1
        ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) return @[];
    _dragSourceIndexPath = indexPath;
    NSItemProvider *provider = [[NSItemProvider alloc]
        initWithObject:items[indexPath.row].name ?: @""];
    return @[[[UIDragItem alloc] initWithItemProvider:provider]];
}
- (UITableViewDropProposal *)tableView:(UITableView *)tableView
    dropSessionDidUpdate:(id<UIDropSession>)session
    withDestinationIndexPath:(NSIndexPath *)destinationIndexPath {
    NSIndexPath *source = _dragSourceIndexPath;
    BOOL ok = source && destinationIndexPath &&
        source.section == destinationIndexPath.section &&
        destinationIndexPath.section != 0;
    return [[UITableViewDropProposal alloc]
        initWithDropOperation:ok ? UIDropOperationMove : UIDropOperationForbidden
                       intent:UITableViewDropIntentInsertAtDestinationIndexPath];
}
- (void)tableView:(UITableView *)tableView
    performDropWithCoordinator:(id<UITableViewDropCoordinator>)coordinator {
    NSIndexPath *source = coordinator.items.firstObject.sourceIndexPath;
    NSIndexPath *destination = coordinator.destinationIndexPath;
    if (!source || !destination || source.section != destination.section ||
        source.section == 0 || source.row == destination.row) return;
    NSMutableArray<LCSourceStatus *> *items = [(source.section == 1
        ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses) mutableCopy];
    if (!items || source.row >= (NSInteger)items.count) return;
    LCSourceStatus *moved = items[source.row];
    [items removeObjectAtIndex:source.row];
    NSInteger target = MIN(destination.row, (NSInteger)items.count);
    [items insertObject:moved atIndex:target];
    if (source.section == 1) {
        _snapshot.jsonStatuses = items;
        NSMutableArray<NSURL *> *urls = [NSMutableArray array];
        for (LCSourceStatus *status in items)
            if (status.url) [urls addObject:status.url];
        [[LCUpdaterService sharedService] reorderJSONSourceURLs:urls];
    } else {
        _snapshot.gitHubStatuses = items;
        NSMutableArray<LCGitHubRepo *> *repos = [NSMutableArray array];
        for (LCSourceStatus *status in items) {
            LCGitHubRepo *repo = LCUpdaterRepoForStatus(status);
            if (repo) [repos addObject:repo];
        }
        [[LCUpdaterService sharedService] reorderGitHubRepos:repos];
    }
    _snapshot.browseStatuses = [(_snapshot.jsonStatuses ?: @[])
        arrayByAddingObjectsFromArray:_snapshot.gitHubStatuses ?: @[]];
    [tableView reloadData];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        return;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 1 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCSourceStatus *status = items[indexPath.row];
    LCGitHubRepo *repo = indexPath.section == 2 ? LCUpdaterRepoForStatus(status) : nil;
    LCUpdaterSourceDetailViewController *page = [[LCUpdaterSourceDetailViewController alloc] initWithStatus:status repo:repo];
    [self.navigationController pushViewController:page animated:YES];
}
@end

// Open one specific source's detail page (used by the warning banner, which
// names the failing source). Pushing the detail is deferred a tick so it does
// not race the Source Management push animation.
static void LCUpdaterOpenSourceDetail(UITabBarController *tabs, LCSourceStatus *status) {
    if (!tabs) { return; }
    if (!status) {
        LCUpdaterOpenSourceManagement(tabs);
        return;
    }
    LCUpdaterOpenSourceManagement(tabs);
    dispatch_async(dispatch_get_main_queue(), ^{
        UINavigationController *nav = [tabs.selectedViewController isKindOfClass:[UINavigationController class]]
            ? (UINavigationController *)tabs.selectedViewController : nil;
        if (!nav) { return; }
        LCGitHubRepo *repo = status.isGitHub ? LCUpdaterRepoForStatus(status) : nil;
        LCUpdaterSourceDetailViewController *page = [[LCUpdaterSourceDetailViewController alloc] initWithStatus:status repo:repo];
        [nav pushViewController:page animated:YES];
    });
}

static void LCUpdaterOpenSourceManagement(UITabBarController *tabs) {
    if (!tabs) {
        return;
    }
    tabs.selectedIndex = 4;
    UINavigationController *nav = [tabs.selectedViewController isKindOfClass:[UINavigationController class]]
        ? (UINavigationController *)tabs.selectedViewController
        : nil;
    if (!nav) {
        return;
    }
    for (UIViewController *controller in nav.viewControllers) {
        if ([controller isKindOfClass:[LCUpdaterSourcesViewController class]]) {
            [nav popToViewController:controller animated:YES];
            return;
        }
    }
    LCUpdaterSourcesViewController *page = [[LCUpdaterSourcesViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [nav pushViewController:page animated:YES];
}

#pragma mark - Source detail

@implementation LCUpdaterSourceDetailViewController {
    LCSourceStatus *_status;
    LCGitHubRepo *_repo;
    LCUpdaterSnapshot *_snapshot;
    UIRefreshControl *_refresh;
}
- (instancetype)initWithStatus:(LCSourceStatus *)status repo:(LCGitHubRepo *)repo {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _status = status;
        _repo = repo;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _status.name.length ? _status.name : LCLocalized(@"来源详情");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 76;
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    BOOL bindingChanged = _status.isGitHub && _repo &&
        ![_repo.bundleIdentifier ?: @"" isEqualToString:_status.boundBundleIdentifier ?: @""];
    [self refreshRepo];
    [self.tableView reloadData];
    if (bindingChanged) {
        [self manualRefresh];
    }
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (BOOL)statusMatches:(LCSourceStatus *)status {
    if (_status.isGitHub) {
        return [status.gitHubFullName caseInsensitiveCompare:_status.gitHubFullName] == NSOrderedSame;
    }
    return [status.url.absoluteString isEqualToString:_status.url.absoluteString];
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    _snapshot = snapshot;
    // Always reconcile (even mid-chain): banner count must match the
    // update list, stale/duplicate entries must not survive a refresh.
    LCUpdaterReconcileInstallQueueWithSnapshot(snapshot);
    [_refresh endRefreshing];
    NSArray<LCSourceStatus *> *items = _status.isGitHub ? snapshot.gitHubStatuses : snapshot.jsonStatuses;
    for (LCSourceStatus *status in items) {
        if ([self statusMatches:status]) {
            _status = status;
            break;
        }
    }
    self.title = _status.name.length ? _status.name : LCLocalized(@"来源详情");
    [self refreshRepo];
    [self.tableView reloadData];
}
- (void)refreshRepo {
    if (_status.isGitHub) {
        for (LCGitHubRepo *repo in [[LCUpdaterService sharedService] gitHubRepos]) {
            if ([repo.fullName caseInsensitiveCompare:_status.gitHubFullName] == NSOrderedSame) {
                _repo = repo;
                return;
            }
        }
    } else {
        _repo = nil;
    }
}
- (NSArray<LCInstalledApp *> *)installedApps {
    NSArray *apps = _snapshot.installedApps;
    return apps ?: [[LCUpdaterService sharedService] scanInstalledApps];
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
// Per-source retry: reloads only this source and merges it into the snapshot,
// instead of re-fetching every source (the old behaviour of this page).
- (void)retrySingleSource {
    [_refresh beginRefreshing];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:_status completion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        [controller applySnapshot:snapshot];
    }];
}
- (BOOL)hasUnlockRow {
    // Source-level unlock entry: a locked source whose apps all
    // parse away (or are all locked) must still be redeemable.
    return !_status.isGitHub && LCUpdaterURLIsHTTPS(_status.unlockURL);
}
- (BOOL)hasClearUnlockRow {
    // 已解锁才显示清除入口；以授权存储为准（unlockedFetch 是历史标志）。
    return !_status.isGitHub && _status.url &&
        [[LCUpdaterService sharedService] isUnlockedJSONSource:_status.url];
}
- (void)confirmClearUnlock {
    __weak typeof(self) weakSelf = self;
    NSURL *url = _status.url;
    LCATGlassAlertController *alert = [LCATGlassAlertController
        alertControllerWithTitle:LCLocalized(@"清除解锁")
                         message:LCLocalized(@"只清除这个源的解锁授权与解锁/解析缓存，不删除源，也不影响 UDID 和其他源。清除后需重新兑换解锁码。")
                  preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消")
        style:LCATGlassAlertActionStyleCancel handler:nil]];
    LCATGlassAlertAction *clear = [LCATGlassAlertAction
        actionWithTitle:LCLocalized(@"清除解锁")
                  style:LCATGlassAlertActionStyleDestructive
                handler:^(__unused LCATGlassAlertAction *action) {
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller || !url) return;
        [[LCUpdaterService sharedService] clearUnlockAuthorizationForSourceURL:url];
        controller->_status.unlockedFetch = NO;
        [controller.tableView reloadData];
        // 重新拉取该源，页面回到锁定态（不刷新其它源）。
        [controller retrySingleSource];
    }];
    [alert addAction:clear];
    alert.preferredAction = clear;
    [self presentViewController:alert animated:YES completion:nil];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 2;
    }
    if (section == 1) {
        // GitHub: Bind + Retry + Delete.
        // JSON: [Unlock] + [ClearUnlock] + Retry + Delete.
        return _status.isGitHub ? 3
            : (2 + ([self hasUnlockRow] ? 1 : 0) +
                   ([self hasClearUnlockRow] ? 1 : 0));
    }
    return _status.apps.count > 0 ? (NSInteger)_status.apps.count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"来源信息");
    }
    if (section == 1) {
        return LCLocalized(@"管理");
    }
    return LCLocalizedFormat(@"应用 · %lu", (unsigned long)_status.apps.count);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return _status.errorMessage.length ? _status.errorMessage : nil;
    }
    if (section == 1 && _status.isGitHub) {
        return LCLocalized(@"绑定后，这个仓库会按应用的包名参与更新检查。");
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"info"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cell.textLabel.font = LCScaledFont(15, UIFontWeightMedium);
        cell.detailTextLabel.font = LCScaledFont(12, UIFontWeightRegular);
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.detailTextLabel.numberOfLines = 2;
        if (indexPath.row == 0) {
            cell.textLabel.text = _status.isGitHub ? LCLocalized(@"仓库") : LCLocalized(@"地址");
            cell.detailTextLabel.text = _status.isGitHub ? _status.gitHubFullName : _status.url.absoluteString;
        } else {
            cell.textLabel.text = LCLocalized(@"状态");
            NSString *state = LCLocalized(@"正常");
            if (_status.usedCache) {
                state = LCLocalized(@"已使用缓存");
            } else if (_status.errorMessage.length) {
                state = LCLocalized(@"加载失败");
            }
            cell.detailTextLabel.text = LCLocalizedFormat(@"%@ · %lu 个应用", state, (unsigned long)_status.apps.count);
        }
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"manage"];
            cell.textLabel.font = LCScaledFont(15, UIFontWeightRegular);
            cell.detailTextLabel.font = LCScaledFont(12, UIFontWeightRegular);
        }
        cell.textLabel.textColor = [UIColor labelColor];
        cell.detailTextLabel.text = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        BOOL isBindRow = _status.isGitHub && indexPath.row == 0;
        BOOL isUnlockRow = [self hasUnlockRow] && indexPath.row == 0;
        BOOL isClearUnlockRow = [self hasClearUnlockRow] &&
            indexPath.row == ([self hasUnlockRow] ? 1 : 0);
        BOOL isRetryRow = _status.isGitHub ? (indexPath.row == 1)
            : (indexPath.row == (([self hasUnlockRow] ? 1 : 0) +
                                 ([self hasClearUnlockRow] ? 1 : 0)));
        if (isClearUnlockRow) {
            cell.textLabel.text = LCLocalized(@"清除解锁");
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.detailTextLabel.text =
                LCLocalized(@"只清该源授权与缓存，不删源");
        } else if (isUnlockRow) {
            cell.textLabel.text = _status.unlockedFetch
                ? LCLocalized(@"重新解锁") : LCLocalized(@"解锁此源");
            cell.textLabel.textColor =
                [UIColor colorWithRed:224/255.0 green:49/255.0
                                 blue:49/255.0 alpha:1.0];
            cell.detailTextLabel.text =
                LCLocalized(@"锁定源 · 兑换后显示下载地址");
        } else if (isBindRow) {
            cell.textLabel.text = LCLocalized(@"绑定已安装应用");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.detailTextLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : LCLocalized(@"未绑定");
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (isRetryRow) {
            cell.textLabel.text = LCLocalized(@"重试此源");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.detailTextLabel.text = LCLocalized(@"只重新拉取这个源，不刷新其它源");
        } else {
            cell.textLabel.text = _status.isGitHub ? LCLocalized(@"删除仓库") : LCLocalized(@"删除此源");
            cell.textLabel.textColor = [UIColor systemRedColor];
        }
        return cell;
    }
    if (_status.apps.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        if (_status.errorMessage.length) {
            [empty configureSymbol:@"exclamationmark.triangle" title:LCLocalized(@"此源加载失败") detail:_status.errorMessage actionTitle:nil];
        } else {
            [empty configureSymbol:@"tray" title:LCLocalized(@"此源没有应用") detail:LCLocalized(@"来源中没有可安装的 IPA。") actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    LCSourceApp *app = _status.apps[indexPath.row];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    LCUpdaterConfigureLegacySourceAppCell(cell, app, _snapshot, self);
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        if ([self hasUnlockRow] && indexPath.row == 0) {
            LCUpdaterLightHaptic();
            LCUpdaterPresentUnlock(self, _status.name, _status.unlockURL,
                                   _status.payURL, _status.url, nil);
            return;
        }
        if ([self hasClearUnlockRow] &&
            indexPath.row == ([self hasUnlockRow] ? 1 : 0)) {
            LCUpdaterLightHaptic();
            [self confirmClearUnlock];
            return;
        }
        BOOL isRetryRow = _status.isGitHub ? (indexPath.row == 1)
            : (indexPath.row == (([self hasUnlockRow] ? 1 : 0) +
                                 ([self hasClearUnlockRow] ? 1 : 0)));
        if (isRetryRow) {
            LCUpdaterLightHaptic();
            [self retrySingleSource];
            return;
        }
        if (_status.isGitHub && indexPath.row == 0) {
            if (_repo) {
                LCUpdaterBindViewController *page = [[LCUpdaterBindViewController alloc] initWithRepo:_repo installed:[self installedApps]];
                [self.navigationController pushViewController:page animated:YES];
            } else {
                LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"仓库源不存在")
                                                                               message:LCLocalized(@"这个 GitHub 仓库已不在源列表中，请返回后刷新。")
                                                                        preferredStyle:LCATGlassAlertStyleAlert];
                [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
                [self presentViewController:alert animated:YES completion:nil];
            }
            return;
        }
        __weak typeof(self) weakSelf = self;
        LCSourceStatus *status = _status;
        LCUpdaterConfirmSourceDeletion(self, status, _repo, ^{
            for (UIViewController *controller in weakSelf.navigationController.viewControllers) {
                if ([controller isKindOfClass:[LCUpdaterSourcesViewController class]]) {
                    [(LCUpdaterSourcesViewController *)controller removeSourceFromDisplay:status];
                    break;
                }
            }
            LCUpdaterRefreshAfterSourceChange();
            [weakSelf.navigationController popViewControllerAnimated:YES];
        });
        return;
    }
    if (indexPath.section == 2 && _status.apps.count > 0) {
        LCSourceApp *app = _status.apps[indexPath.row];
        LCAppUpdateMatch *match = LCUpdaterMatchForBundleIdentifier(_snapshot, app.bundleIdentifier);
        LCInstalledApp *installed = match.installed ?: LCUpdaterInstalledAppForBundleIdentifier(_snapshot, app.bundleIdentifier);
        LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                            installed:installed
                                                                                             versions:app.versions
                                                                                                match:match
                                                                                     bundleIdentifier:app.bundleIdentifier
                                                                                              iconURL:app.iconURL];
        [self.navigationController pushViewController:page animated:YES];
    }
}
@end

#pragma mark - Manager

NSNotificationName const LCUpdaterBadgeDidChangeNotification = @"LCUpdaterBadgeDidChangeNotification";
@interface LCUpdaterUI ()
@property (nonatomic, assign) NSUInteger badgeCount;
@property (nonatomic, assign) NSUInteger appBadgeCount;
- (void)decrementBadgeCount;
- (void)recountBadge;
@end

@implementation LCUpdaterUI

+ (instancetype)sharedUI {
    static LCUpdaterUI *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterUI alloc] init];
        // Upstream 1.5.21/1.5.22: badge recounts when plugin/tweak
        // update results change, and refreshes on becoming active
        // (returning from an install) instead of waiting for a manual
        // refresh. Singleton never deallocates; no removal needed.
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        [center addObserver:instance selector:@selector(recountBadge)
                       name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
        [center addObserver:instance selector:@selector(recountBadge)
                       name:LCUpdaterTweakUpdatesDidChangeNotification object:nil];
        [center addObserver:instance selector:@selector(badgeApplicationDidBecomeActive)
                       name:UIApplicationDidBecomeActiveNotification object:nil];
    });
    return instance;
}

- (void)badgeApplicationDidBecomeActive {
    if (!LCUpdaterIsHostUI()) return;
    [[LCUpdaterService sharedService] refreshAllIfNeededWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
    }];
    [self recountBadge];
}

/// Total badge = app updates + tweak updates + plugin self-update
/// (upstream 1.5.21). Applied to the tab item and broadcast for the
/// source-page badge.
- (void)recountBadge {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self recountBadge]; });
        return;
    }
    NSUInteger total = _appBadgeCount
        + [LCUpdaterTweakManager sharedManager].availableTweakUpdateCount
        + ([LCUpdaterSelfUpdate sharedUpdater].latestInfo.isNewer ? 1 : 0);
    _badgeCount = total;
    LCUpdaterEvaluateUpdateNotification();
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterBadgeDidChangeNotification object:nil];
    NSString *badge = total ? (total > 99 ? @"99+" : [NSString stringWithFormat:@"%lu", (unsigned long)total]) : nil;
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        NSMutableArray *stack = [NSMutableArray arrayWithObject:window.rootViewController ?: [NSNull null]];
        while (stack.count) {
            id vc = stack.lastObject; [stack removeLastObject];
            if (![vc isKindOfClass:[UIViewController class]]) continue;
            if ([vc isKindOfClass:[UITabBarController class]]) {
                UITabBarItem *item = [(UITabBarController *)vc tabBar].items.firstObject;
                if (item) item.badgeValue = badge;
            }
            [stack addObjectsFromArray:[(UIViewController *)vc childViewControllers]];
            if ([(UIViewController *)vc presentedViewController]) [stack addObject:[(UIViewController *)vc presentedViewController]];
        }
    }
}

- (void)installOverlay {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installOverlay];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    // LCStrengthen 合并：入口改为网格页「管理与更新」按钮，不再挂长按手势。
}



- (void)updateBadgeWithSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateBadgeWithSnapshot:snapshot];
        });
        return;
    }
    _appBadgeCount = snapshot.updateCount;
    [self recountBadge];
}

- (void)decrementBadgeCount {
    if (![NSThread isMainThread]) { dispatch_async(dispatch_get_main_queue(), ^{ [self decrementBadgeCount]; }); return; }
    if (_appBadgeCount > 0) _appBadgeCount -= 1;
    [self recountBadge];
}
- (void)presentManager {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self presentManager];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    UIViewController *host = LCUpdaterHostTopViewController();
#if (LC_BATCH_MASK & 1)
    if (!host || host.isBeingPresented || host.isBeingDismissed ||
        [host isKindOfClass:[UIAlertController class]] ||
        [NSStringFromClass([host class]) hasPrefix:@"LCATGlassAlert"]) {
        return;
    }
#else
    if (!host) {
        return;
    }
#endif
    if ([host.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [host.tabBarController.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        return;
    }
    UITabBarController *tabs = [self makeTabBar];
    // 1.5.2: the sheet's grabber sits on the same row as the navigation
    // bar's buttons and overlaps the Update All button (reported on
    // device 2026-12-01): the nav bar is laid out flush with the sheet's
    // top edge, with no room reserved for the grabber. Push the whole
    // tab bar controller's content down so the nav bar clears the
    // grabber; the grabber itself stays visible. 16pt clears the ~5pt
    // grabber plus its top margin with a small gap. Applied to the tab
    // bar controller so all five tabs move together.
    tabs.additionalSafeAreaInsets = UIEdgeInsetsMake(16.0, 0, 0, 0);
    tabs.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        if (tabs.sheetPresentationController) {
            tabs.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
            tabs.sheetPresentationController.prefersGrabberVisible = YES;
        }
    }
    [host presentViewController:tabs animated:YES completion:nil];
    if (![LCUpdaterService sharedService].latestSnapshot) {
        [[LCUpdaterService sharedService] refreshAllIfNeededWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSnapshotDidRefreshNotification object:snapshot];
        }];
    }
    // 1.5.1: auto-check for a plugin update on first presentation per
    // launch (not on every tap / tab switch). checkForUpdateForced:NO
    // already throttles to one network check per 30 minutes.
    static BOOL autoCheckedPluginUpdate = NO;
    if (!autoCheckedPluginUpdate && LCUpdaterAutoCheckEnabled()) {
        autoCheckedPluginUpdate = YES;
        [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO completion:nil];
    }
}

- (void)presentSourcesPage {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self presentSourcesPage];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    UIViewController *host = LCUpdaterHostTopViewController();
    if (!host) {
        return;
    }
    if ([host.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [host.tabBarController.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        return;
    }
    LCUpdaterBrowseViewController *browse =
        [[LCUpdaterBrowseViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:browse];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        if (nav.sheetPresentationController) {
            nav.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
            nav.sheetPresentationController.prefersGrabberVisible = YES;
        }
    }
    [host presentViewController:nav animated:YES completion:nil];
}

- (UITabBarController *)makeTabBar {
    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.restorationIdentifier = @"LCUpdaterRoot";
    LCUpdaterUpdatesViewController *updates = [[LCUpdaterUpdatesViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    LCUpdaterInstalledViewController *installed = [[LCUpdaterInstalledViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    LCUpdaterBrowseViewController *browse = [[LCUpdaterBrowseViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    LCUpdaterTweaksViewController *tweaks = [[LCUpdaterTweaksViewController alloc] initWithFolder:nil];
    LCUpdaterSettingsViewController *settings = [[LCUpdaterSettingsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UIImage *img0 = [UIImage systemImageNamed:@"arrow.down.circle"];
    UIImage *img1 = [UIImage systemImageNamed:@"apps.iphone"];
    UIImage *img2 = [UIImage systemImageNamed:@"tray.full"];
    UIImage *img3 = [UIImage systemImageNamed:@"puzzlepiece"];
    UIImage *img4 = [UIImage systemImageNamed:@"gearshape"];
    updates.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"更新") image:img0 tag:0];
    installed.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"已安装") image:img1 tag:1];
    browse.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"软件源") image:img2 tag:2];
    tweaks.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"插件") image:img3 tag:3];
    settings.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"设置") image:img4 tag:4];
    UINavigationController *n1 = [[UINavigationController alloc] initWithRootViewController:updates];
    UINavigationController *n2 = [[UINavigationController alloc] initWithRootViewController:installed];
    UINavigationController *n3 = [[UINavigationController alloc] initWithRootViewController:browse];
    UINavigationController *n4 = [[UINavigationController alloc] initWithRootViewController:tweaks];
    UINavigationController *n5 = [[UINavigationController alloc] initWithRootViewController:settings];
    n1.navigationBar.prefersLargeTitles = YES;
    n2.navigationBar.prefersLargeTitles = YES;
    n3.navigationBar.prefersLargeTitles = YES;
    n4.navigationBar.prefersLargeTitles = YES;
    n5.navigationBar.prefersLargeTitles = YES;
    tabs.viewControllers = @[n1, n2, n3, n4, n5];
    // 1.5.1: the shared UI singleton owns the tab bar for as long as it
    // exists, so it is the delegate (see didSelectViewController: below).
    tabs.delegate = self;
    if (_badgeCount > 0) {
        updates.tabBarItem.badgeValue = _badgeCount > 99 ? @"99+"
            : [NSString stringWithFormat:@"%lu", (unsigned long)_badgeCount];
    }
    return tabs;
}

/// 1.5.1: every tab is an entry point. Selecting a tab returns it to its
/// root page (Updates / Installed / Sources / Tweaks / Settings). Animated
/// NO: this is a tab switch, not a navigation. The pop runs synchronously
/// at selection time, so programmatic flows that select a tab and then push
/// (LCUpdaterOpenSourceManagement / Detail) are unaffected.
- (void)tabBarController:(UITabBarController *)tabBarController
 didSelectViewController:(UIViewController *)viewController {
    if ([viewController isKindOfClass:[UINavigationController class]]) {
        [(UINavigationController *)viewController popToRootViewControllerAnimated:NO];
    }
}

@end


#pragma mark - Tweaks

@interface LCUpdaterTweakCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) void (^switchHandler)(BOOL enabled);
@end

@implementation LCUpdaterTweakCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleDefault;
        self.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = [UIColor labelColor];
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _detailLabel.textColor = [UIColor secondaryLabelColor];
        _detailLabel.numberOfLines = 2;
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCMakePillButton(LCLocalized(@"更新"), LCPillStylePrimary);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _actionButton.accessibilityHint = LCLocalized(@"点按后会先确认，再更新这个插件");
        _enableSwitch = [[UISwitch alloc] init];
        [_enableSwitch addTarget:self action:@selector(handleSwitch) forControlEvents:UIControlEventValueChanged];
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _detailLabel]];
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 5.0;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[_actionButton, _enableSwitch]];
        right.axis = UILayoutConstraintAxisHorizontal;
        right.spacing = 10.0;
        right.alignment = UIStackViewAlignmentCenter;
        right.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:text];
        [self.contentView addSubview:right];
        [NSLayoutConstraint activateConstraints:@[
            [text.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY],
            [text.trailingAnchor constraintEqualToAnchor:right.leadingAnchor constant:-kTextButtonGap],
            [right.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [right.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)handleSwitch {
    if (self.switchHandler) {
        self.switchHandler(self.enableSwitch.isOn);
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.switchHandler = nil;
    self.actionButton.hidden = NO;
    self.enableSwitch.hidden = NO;
}
@end

@implementation LCUpdaterTweaksViewController {
    NSString *_folder; // nil = Tweaks root
    NSArray<LCUpdaterTweakItem *> *_tweaks;
    NSArray<LCUpdaterTweakItem *> *_folders;
    NSDictionary<NSString *, NSNumber *> *_folderCounts;
    NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *_updateResults;
    BOOL _checkingAll;
    BOOL _didShowRestartPrompt; // 1.5.15/1.5.16: one restart prompt per page session, even for multi-file picks
    BOOL _didShowNextLaunchNote; // 1.5.16: folder-tweak note, tracked separately from the restart prompt
    UIBarButtonItem *_checkAllItem;
    UIRefreshControl *_refresh;
}
- (instancetype)initWithFolder:(NSString *)relativeFolderPath {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _folder = [relativeFolderPath copy];
        // All Tweaks controllers (root + folder drill-downs) share one
        // results cache, so a bulk check from the root is visible inside
        // a folder and vice versa.
        _updateResults = [LCUpdaterTweakManager sharedManager].sharedUpdateResults;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _folder.length ? [_folder lastPathComponent] : LCLocalized(@"插件");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    if (!_folder.length) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"关闭"), self, @selector(close));
    }
    // 1.5.1: text button -> arrow.clockwise icon (same action, same
    // enabled/disabled toggling); accessibility label keeps the name.
    _checkAllItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                     style:UIBarButtonItemStylePlain
                                                    target:self
                                                    action:@selector(checkAllTapped)];
    _checkAllItem.accessibilityLabel = LCLocalized(@"检查更新");
    __weak typeof(self) weakSelf = self;
    // 1.5.1: "新建文件夹" is root-only — LC has top-level per-app
    // folders only, and nested folders are not a thing there either.
    UIAction *createFolderAction = nil;
    if (!_folder.length) {
        createFolderAction = [UIAction actionWithTitle:LCLocalized(@"新建文件夹")
                                                 image:[UIImage systemImageNamed:@"folder"]
                                            identifier:nil
                                               handler:^(__kindof UIAction *action) { [weakSelf createFolderTapped]; }];
    }
    NSMutableArray<UIMenuElement *> *menuChildren = [NSMutableArray arrayWithArray:@[
        [UIAction actionWithTitle:LCLocalized(@"从文件导入")
                            image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf importFromFileTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"从链接导入")
                            image:[UIImage systemImageNamed:@"link"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf importFromURLTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"从 GitHub 仓库导入")
                            image:[UIImage systemImageNamed:@"arrow.down.app"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf importFromGitHubTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"为当前文件夹签名")
                            image:[UIImage systemImageNamed:@"signature"]
                       identifier:nil
                          handler:^(__kindof UIAction *action) { [weakSelf signAllTapped]; }]
    ]];
    if (createFolderAction) {
        [menuChildren insertObject:createFolderAction atIndex:0];
    }
    UIMenu *menu = [UIMenu menuWithTitle:@"" children:menuChildren];
    UIBarButtonItem *menuItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"] menu:menu];
    self.navigationItem.rightBarButtonItems = @[_checkAllItem, menuItem];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    // Long-press a folder row for its management page (tap still drills down).
    UILongPressGestureRecognizer *folderLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleFolderLongPress:)];
    [self.tableView addGestureRecognizer:folderLongPress];
    [self.tableView registerClass:[LCUpdaterTweakCell class] forCellReuseIdentifier:@"tweak"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72;
    [self reload];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // The results cache is shared with the other Tweaks controllers; a
    // bulk check that finished elsewhere shows up on appear.
    [self reload];
}
- (void)close {
    [self.tabBarController dismissViewControllerAnimated:YES completion:nil];
}
- (void)reload {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    if (_folder.length) {
        _tweaks = [manager scanFolderItems:_folder];
        _folders = @[];
        _folderCounts = @{};
    } else {
        NSArray<LCUpdaterTweakItem *> *all = [manager scanRootItems];
        NSMutableArray<LCUpdaterTweakItem *> *tweaks = [NSMutableArray array];
        NSMutableArray<LCUpdaterTweakItem *> *folders = [NSMutableArray array];
        for (LCUpdaterTweakItem *item in all) {
            if (item.isFolder) {
                [folders addObject:item];
            } else {
                [tweaks addObject:item];
            }
        }
        _tweaks = tweaks;
        _folders = folders;
        NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
        for (LCUpdaterTweakItem *folder in folders) {
            counts[folder.relativePath] = @([[manager scanFolderItems:folder.relativePath] count]);
        }
        _folderCounts = counts;
    }
    [_refresh endRefreshing];
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    if (_folder.length) {
        return 1;
    }
    return _folders.count > 0 ? 2 : 1;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (!_folder.length && section == 1) {
        return (NSInteger)_folders.count;
    }
    if (_tweaks.count == 0) {
        return 1; // Empty state.
    }
    return (NSInteger)_tweaks.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (!_folder.length && section == 1) {
        return LCLocalized(@"按 App 分组");
    }
    if (_folder.length || _tweaks.count > 0) {
        return _folder.length ? nil : LCLocalized(@"全局 Tweaks");
    }
    return nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (!_folder.length && section == 1) {
        return LCLocalized(@"每个文件夹对应一个 App 的插件组，在 App 设置里选择使用哪个文件夹。点击进入文件夹，长按打开管理页。");
    }
    if (_folder.length) {
        return LCLocalized(@"这个文件夹里的插件只会在使用它的 App 启动时加载。");
    }
    return LCLocalized(@"全局插件会加载到所有 App。停用只是改名（加 .disabled 后缀），不会删除文件。");
}
- (NSString *)detailTextForItem:(LCUpdaterTweakItem *)item source:(LCUpdaterTweakSource *)source {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (!item.isEnabled) {
        [parts addObject:LCLocalized(@"已停用")];
    }
    if (item.isFramework) {
        [parts addObject:LCLocalized(@"Framework")];
    }
    if (item.size) {
        [parts addObject:LCFormatSize(item.size)];
    }
    if (item.modificationDate) {
        [parts addObject:LCFormatDate(item.modificationDate)];
    }
    if (item.isTweakLoader) {
        [parts addObject:LCLocalized(@"LiveContainer 自带")];
    } else if (!item.isFramework) {
        NSString *version = source.installedVersion.length ? source.installedVersion : LCLocalized(@"未知版本");
        [parts addObject:LCLocalizedFormat(@"版本：%@", version)];
    }
    LCUpdaterTweakUpdateInfo *info = _updateResults[item.relativePath];
    if (info && info.available) {
        if (info.version.length) {
            [parts addObject:LCLocalizedFormat(@"可更新到 %@", info.version)];
        } else {
            [parts addObject:LCLocalized(@"有更新")];
        }
    } else if (!item.isFramework && !item.isTweakLoader && !source) {
        [parts addObject:LCLocalized(@"未设置更新源")];
    }
    return [parts componentsJoinedByString:@" · "];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (!_folder.length && indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"folder"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"folder"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        LCUpdaterTweakItem *folder = _folders[indexPath.row];
        cell.textLabel.text = folder.displayName;
        cell.detailTextLabel.text = LCLocalizedFormat(@"%lu 个插件", (unsigned long)[_folderCounts[folder.relativePath] unsignedIntegerValue]);
        cell.imageView.image = [UIImage systemImageNamed:@"folder.fill"];
        cell.imageView.tintColor = [UIColor systemBlueColor];
        return cell;
    }
    if (_tweaks.count == 0) {
        LCUpdaterEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        cell.iconView.image = [UIImage systemImageNamed:@"puzzlepiece"];
        cell.titleLabel.text = LCLocalized(@"还没有插件");
        cell.detailLabel.text = LCLocalized(@"点右上角 + 号，从文件或链接导入 .dylib、.deb 或 .framework。");
        cell.actionButton.hidden = YES;
        return cell;
    }
    LCUpdaterTweakCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak" forIndexPath:indexPath];
    LCUpdaterTweakItem *item = _tweaks[indexPath.row];
    LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
    cell.titleLabel.text = item.displayName;
    cell.detailLabel.text = [self detailTextForItem:item source:source];
    cell.enableSwitch.hidden = item.isTweakLoader;
    cell.enableSwitch.on = item.isEnabled;
    LCUpdaterTweakUpdateInfo *info = _updateResults[item.relativePath];
    cell.actionButton.hidden = !(info && info.available);
    __weak typeof(self) weakSelf = self;
    cell.actionHandler = ^{
        [weakSelf confirmUpdateForItem:item info:info];
    };
    cell.switchHandler = ^(BOOL enabled) {
        [weakSelf toggleItem:item enabled:enabled];
    };
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!_folder.length && indexPath.section == 1) {
        LCUpdaterTweakItem *folder = _folders[indexPath.row];
        LCUpdaterTweaksViewController *page = [[LCUpdaterTweaksViewController alloc] initWithFolder:folder.relativePath];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (_tweaks.count == 0) {
        return;
    }
    LCUpdaterTweakItem *item = _tweaks[indexPath.row];
    __weak typeof(self) weakSelf = self;
    LCUpdaterTweakManageViewController *page =
        [[LCUpdaterTweakManageViewController alloc] initWithItem:item onChange:^{
            [weakSelf reload];
        }];
    [self.navigationController pushViewController:page animated:YES];
}
- (void)handleFolderLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan || _folder.length) {
        return;
    }
    NSIndexPath *indexPath = [self.tableView indexPathForRowAtPoint:[gesture locationInView:self.tableView]];
    if (!indexPath || indexPath.section != 1 || indexPath.row >= _folders.count) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterTweakManageViewController *page =
        [[LCUpdaterTweakManageViewController alloc] initWithItem:_folders[indexPath.row] onChange:^{
            [weakSelf reload];
        }];
    [self.navigationController pushViewController:page animated:YES];
}
- (void)showErrorMessage:(NSString *)message completion:(nullable void (^)(void))completion {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"操作失败")
                                                                   message:message
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        if (!completion) {
            return;
        }
        // The handler runs while the alert is still on screen; present the
        // follow-up on the next runloop turn so UIKit has finished
        // dismissing it.
        dispatch_async(dispatch_get_main_queue(), ^{
            completion();
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)showErrorMessage:(NSString *)message {
    [self showErrorMessage:message completion:nil];
}
- (void)showError:(NSError *)error completion:(nullable void (^)(void))completion {
    [self showErrorMessage:error.localizedDescription ?: LCLocalized(@"未知错误") completion:completion];
}
- (void)showError:(NSError *)error {
    [self showError:error completion:nil];
}
- (void)toggleItem:(LCUpdaterTweakItem *)item enabled:(BOOL)enabled {
    NSError *error = nil;
    if (![[LCUpdaterTweakManager sharedManager] setItem:item enabled:enabled error:&error]) {
        [self showError:error];
        [self reload];
        return;
    }
    LCUpdaterNotifyHaptic(YES);
    [self reload];
    // 1.5.15: enabling/disabling only takes effect after a restart
    // (global) or the app's next launch (folder) — same prompt as imports,
    // and the same once-per-session flag, so toggling several tweaks in a
    // row does not nag.
    NSString *title = enabled ? LCLocalized(@"已启用") : LCLocalized(@"已停用");
    NSString *line = enabled
        ? LCLocalizedFormat(@"已启用 %@。", item.displayName)
        : LCLocalizedFormat(@"已停用 %@。", item.displayName);
    [self showRestartPromptForItems:@[item] title:title line:line];
}
/// 1.5.1: create a top-level folder (root only). The manager validates the
/// name and reports the error.
- (void)createFolderTapped {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"新建文件夹")
                                                                   message:LCLocalized(@"文件夹名称不能包含 /，也不能以 . 开头。")
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = LCLocalized(@"文件夹名称");
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"创建") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        NSString *name = alert.textFields.firstObject.text;
        NSError *error = nil;
        LCUpdaterTweakItem *created = [[LCUpdaterTweakManager sharedManager] createFolderWithName:name error:&error];
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (!created) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller reload];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
/// Drops a cached check result, deleting the temp dir of a .deb
/// extraction it owns. Safe to call when the dir was already removed
/// (e.g. by a completed install). Callers must use this instead of
/// removing the entry directly, or extraction dirs leak. Delegates to
/// the manager so pinned results (#7) and folder prefixes (#6) are
/// handled in one place.
- (void)discardUpdateResultForRelativePath:(NSString *)relativePath {
    [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:relativePath];
}
- (void)discardUpdateResultForItem:(LCUpdaterTweakItem *)item {
    [self discardUpdateResultForRelativePath:item.relativePath];
}
/// Reloads this controller and, if the user has drilled into a folder
/// since a check started, the folder controller that is actually visible
/// (#9). The shared cache already has the new results; both controllers
/// read from it.
- (void)reloadVisibleTweaksController {
    [self reload];
    UIViewController *visible = self.navigationController.topViewController;
    if ([visible isKindOfClass:[LCUpdaterTweaksViewController class]] && visible != self) {
        [(LCUpdaterTweaksViewController *)visible reload];
    } else if ([visible isKindOfClass:[LCUpdaterTweakManageViewController class]]) {
        [(LCUpdaterTweakManageViewController *)visible refreshFromDisk];
    }
}
- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkUpdateForItem:item completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        // #8: store the result even if this controller is gone (the user
        // may have popped back from the folder mid-check); the controller
        // is only needed for the UI updates below.
        if (info && !error) {
            [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:item.relativePath];
        }
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (error || !info) {
            [controller showError:error];
            [controller reloadVisibleTweaksController];
            return;
        }
        LCUpdaterNotifyHaptic(info.available);
        [controller reloadVisibleTweaksController];
    }];
}
- (void)checkAllTapped {
    if (_checkingAll) {
        return;
    }
    _checkingAll = YES;
    _checkAllItem.enabled = NO;
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    [all addObjectsFromArray:_tweaks];
    if (!_folder.length) {
        for (LCUpdaterTweakItem *folder in _folders) {
            [all addObjectsFromArray:[[LCUpdaterTweakManager sharedManager] scanFolderItems:folder.relativePath]];
        }
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkAllUpdatesForItems:all completion:^(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results) {
        // #8: store results even if this controller is gone; #9: the
        // visible folder controller (if any) needs the reload, not just
        // the controller that started the check.
        for (NSString *key in results) {
            LCUpdaterTweakUpdateInfo *info = results[key];
            if (info) {
                [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:key];
            }
        }
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_checkingAll = NO;
        controller->_checkAllItem.enabled = YES;
        NSUInteger available = 0;
        for (LCUpdaterTweakUpdateInfo *info in results.allValues) {
            if (info.available) {
                available++;
            }
        }
        LCUpdaterNotifyHaptic(available > 0);
        [controller reloadVisibleTweaksController];
    }];
}
- (void)confirmUpdateForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
    // Refuse a cached result from a source that has since changed: the
    // bytes it carries belong to the old source.
    NSString *currentFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
    if (info.sourceFingerprint.length && ![info.sourceFingerprint isEqualToString:currentFingerprint]) {
        [self discardUpdateResultForItem:item];
        [self showErrorMessage:LCLocalized(@"这个插件的更新源已更改，请重新检查更新。")];
        [self checkUpdateForItem:item];
        return;
    }
    NSString *oldLabel = source.installedVersion.length ? source.installedVersion : LCLocalized(@"未知版本");
    NSString *newLabel = info.version.length ? info.version : LCLocalized(@"新版本");
    if (info.sha256.length && !info.version.length) {
        newLabel = [NSString stringWithFormat:@"%@…", [info.sha256 substringToIndex:MIN(8, info.sha256.length)]];
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:LCLocalizedFormat(@"%@：%@ → %@", item.displayName, oldLabel, newLabel)];
    if (info.size) {
        [lines addObject:LCLocalizedFormat(@"大小：%@", LCFormatSize(info.size))];
    }
    if (info.unknownInstalled) {
        [lines addObject:LCLocalized(@"当前版本未知，将直接安装最新版。")];
    }
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"更新插件")
                                                                   message:[lines componentsJoinedByString:@"\n"]
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    // #7: pin the result while the confirm dialog is up. A bulk recheck
    // finishing in the meantime may replace the cache entry, but it must
    // not delete this result's .deb extraction dir before the user decides.
    [[LCUpdaterTweakManager sharedManager] pinUpdateResult:info];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:^(__unused LCATGlassAlertAction *action) {
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
    }]];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"更新") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        [weakSelf startInstallForItem:item info:info];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)startInstallForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    LCATGlassAlertController *wait = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"正在更新 LC三合一")
                                                                  message:LCLocalized(@"正在下载、校验并重新签名…")
                                                           preferredStyle:LCATGlassAlertStyleAlert];
    wait.showsActivityIndicator = YES;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterTweakManager sharedManager] installUpdateForItem:item updateInfo:info completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            // Release the pin regardless of controller lifetime (#7): the
            // install is done, so the extraction dir may be reclaimed now.
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            [wait dismissViewControllerAnimated:YES completion:^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller reload];
                if (success && needsRestart) {
                    LCUpdaterShowRestartPrompt(controller, message);
                    return;
                }
                LCATGlassAlertController *result = [LCATGlassAlertController alertControllerWithTitle:success ? LCLocalized(@"更新完成") : LCLocalized(@"更新失败")
                                                                                message:message
                                                                         preferredStyle:LCATGlassAlertStyleAlert];
                LCUpdaterApplyManualSignRed(result, message);
                [result addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
                [controller presentViewController:result animated:YES completion:nil];
            }];
        }];
    }];
}
- (void)importFromFileTapped {
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    for (NSString *extension in @[@"dylib", @"deb", @"framework"]) {
        UTType *type = [UTType typeWithFilenameExtension:extension];
        if (type) {
            [types addObject:type];
        }
    }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *url in urls) {
        [self importLocalFile:url];
    }
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
}
// 1.5.15: imports used to finish silently — a freshly imported global
// tweak just sat there until the user happened to restart, with nothing
// saying so. Mirror the update-install result: global tweaks get the
// restart prompt (with a real 立即重启), folder tweaks get a plain note.
- (void)showImportFinishedForItems:(NSArray<LCUpdaterTweakItem *> *)items {
    NSString *line = nil;
    if (items.count == 1) {
        line = LCLocalizedFormat(@"已导入 %@ 并完成签名。", items.firstObject.displayName);
    } else {
        line = LCLocalizedFormat(@"已导入 %lu 个插件并完成签名。", (unsigned long)items.count);
    }
    [self showRestartPromptForItems:items title:LCLocalized(@"已导入") line:line];
}
// 1.5.15: shared by imports and toggles — one prompt per page session.
// A restart pending from the first change covers later ones, and a
// second prompt would stack on the first.
// 1.5.16: "restart needed" and "takes effect next launch" are tracked
// separately. A folder-tweak import used to consume the single restart
// flag even though it needs no restart, so the next global import got no
// prompt at all. Each flag is also only set once its alert was really
// presented.
- (void)showRestartPromptForItems:(NSArray<LCUpdaterTweakItem *> *)items title:(NSString *)title line:(NSString *)line {
    if (items.count == 0) {
        return;
    }
    BOOL needsRestart = NO;
    for (LCUpdaterTweakItem *item in items) {
        if (item.isGlobal) {
            needsRestart = YES;
            break;
        }
    }
    if (needsRestart) {
        if (_didShowRestartPrompt) {
            return;
        }
        if (LCUpdaterShowRestartPrompt(self, LCUpdaterJoinSentences(line, LCLocalized(@"请重启 LiveContainer 后生效。")))) {
            _didShowRestartPrompt = YES;
        }
        return;
    }
    if (_didShowNextLaunchNote || _didShowRestartPrompt || self.presentedViewController) {
        return;
    }
    _didShowNextLaunchNote = YES;
    LCATGlassAlertController *result = [LCATGlassAlertController alertControllerWithTitle:title
                                                                    message:LCUpdaterJoinSentences(line, LCLocalized(@"下次启动对应 App 时生效。"))
                                                             preferredStyle:LCATGlassAlertStyleAlert];
    [result addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
    [self presentViewController:result animated:YES completion:nil];
}
- (void)importLocalFile:(NSURL *)url {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] importLocalFileAtURL:url intoFolder:_folder completion:^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [controller reload];
        if (items.count == 0) {
            [controller showError:error];
            return;
        }
        if (error) {
            // Imported, but signing failed: surface the warning.
            [controller showError:error];
        } else {
            LCUpdaterNotifyHaptic(YES);
            [controller showImportFinishedForItems:items];
        }
    }];
}
- (void)importFromURLTapped {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"从链接导入")
                                                                   message:LCLocalized(@"粘贴 .dylib 或 .deb 的下载链接。")
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"https://…/Tweak.dylib";
        textField.keyboardType = UIKeyboardTypeURL;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"导入") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = LCSafeURL(text, nil);
        // 1.5.14: a GitHub repo link is not a file link — a direct
        // .dylib/.deb URL still imports as before; anything else that
        // parses as owner/repo goes to the repo import instead of
        // failing with "只支持 .dylib 和 .deb 链接。".
        if (url && ([url.path.lowercaseString hasSuffix:@".dylib"] || [url.path.lowercaseString hasSuffix:@".deb"])) {
            [weakSelf importFromURL:url];
            return;
        }
        NSString *owner = nil, *repo = nil;
        if ([LCGitHubRepo parseInput:text owner:&owner repo:&repo]) {
            [weakSelf importFromGitHubRepo:[NSString stringWithFormat:@"%@/%@", owner, repo]];
            return;
        }
        if (!url) {
            [weakSelf showErrorMessage:LCLocalized(@"不是有效的 URL。")];
            return;
        }
        [weakSelf importFromURL:url];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)importFromGitHubTapped {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"从 GitHub 仓库导入")
                                                                   message:LCLocalized(@"输入仓库名（owner/repo）或 GitHub 仓库链接。")
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"owner/repo";
        textField.keyboardType = UIKeyboardTypeDefault;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"下一步") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *owner = nil, *repo = nil;
        if (![LCGitHubRepo parseInput:text owner:&owner repo:&repo]) {
            [weakSelf showErrorMessage:LCLocalized(@"仓库名无效，请填 owner/repo 或 GitHub 仓库链接。")];
            return;
        }
        [weakSelf importFromGitHubRepo:[NSString stringWithFormat:@"%@/%@", owner, repo]];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)importFromGitHubRepo:(NSString *)repo {
    LCATGlassAlertController *wait = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"正在导入")
                                                                  message:LCLocalized(@"正在获取 Release…")
                                                           preferredStyle:LCATGlassAlertStyleAlert];
    wait.showsActivityIndicator = YES;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterSelfUpdate sharedUpdater] fetchDylibAssetNamesForRepo:repo completion:^(NSArray<NSString *> *names, NSError *error) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            [wait dismissViewControllerAnimated:YES completion:^{
                if (error || !names) {
                    [controller showError:error];
                    return;
                }
                if (names.count == 0) {
                    [controller showErrorMessage:LCLocalized(@"这个仓库的 Release 历史里没有 .dylib 产物。")];
                    return;
                }
                if (names.count == 1) {
                    [controller importGitHubAsset:names.firstObject repo:repo];
                    return;
                }
                [controller pickGitHubAsset:names repo:repo];
            }];
        }];
    }];
}
- (void)pickGitHubAsset:(NSArray<NSString *> *)names repo:(NSString *)repo {
    LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"选择资源")
                                                                   message:LCLocalized(@"这个仓库的 Release 历史里有多个插件，请选择要导入的 .dylib。")
                                                            preferredStyle:LCATGlassAlertStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    for (NSString *name in names) {
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:name style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
            [weakSelf importGitHubAsset:name repo:repo];
        }]];
    }
    [sheet addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.tableView;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.tableView.bounds), CGRectGetMidY(self.tableView.bounds), 1, 1);
    [self presentViewController:sheet animated:YES completion:nil];
}
- (void)importGitHubAsset:(NSString *)assetName repo:(NSString *)repo {
    LCATGlassAlertController *wait = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"正在导入")
                                                                  message:LCLocalized(@"正在下载…")
                                                           preferredStyle:LCATGlassAlertStyleAlert];
    wait.showsActivityIndicator = YES;
    // Same as importFromURL: capture the folder before the block; do not
    // read _folder through weakSelf inside it.
    NSString *folder = _folder;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterSelfUpdate sharedUpdater] fetchLatestReleaseForRepo:repo
                                                             assetName:assetName
                                                    preferredAssetName:nil
                                                      installedVersion:nil
                                                            completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            if (error || !info) {
                [wait dismissViewControllerAnimated:YES completion:^{
                    [controller showError:error];
                }];
                return;
            }
            NSURL *assetURL = info.browserDownloadURL ?: info.apiAssetURL; // direct link: no API quota
            if (!assetURL) {
                [wait dismissViewControllerAnimated:YES completion:^{
                    [controller showErrorMessage:LCLocalized(@"没有找到可用的 .dylib Release。")];
                }];
                return;
            }
            // Same URL/Accept choice as the tweak-update install
            // (Tweaks.m): the api.github.com asset URL needs
            // application/octet-stream, the browser download URL does not.
            NSString *accept = [assetURL.host.lowercaseString isEqualToString:@"api.github.com"] ? @"application/octet-stream" : @"*/*";
            [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:assetURL accept:accept completion:^(NSData *data, NSInteger status, NSError *downloadError) {
                // downloadDataFromURL calls back on a background queue.
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterTweaksViewController *controller = weakSelf;
                    if (!controller) {
                        return;
                    }
                    if (downloadError) {
                        [wait dismissViewControllerAnimated:YES completion:^{
                            [controller showError:downloadError];
                        }];
                        return;
                    }
                    if (status >= 400 || !data.length) {
                        [wait dismissViewControllerAnimated:YES completion:^{
                            [controller showErrorMessage:LCLocalizedFormat(@"下载失败（HTTP %ld）。", (long)status)];
                        }];
                        return;
                    }
                    [[LCUpdaterTweakManager sharedManager] importDylibData:data fileName:assetName intoFolder:folder completion:^(LCUpdaterTweakItem *item, NSError *importError) {
                        [wait dismissViewControllerAnimated:YES completion:^{
                            LCUpdaterTweaksViewController *controller = weakSelf;
                            if (!controller) {
                                return;
                            }
                            [controller reload];
                            if (!item) {
                                [controller showError:importError];
                                return;
                            }
                            // 1.5.15: the restart prompt runs after the
                            // save-source flow, so binding the source is
                            // never lost to an immediate restart.
                            // 1.5.16: a signing failure still offers the
                            // source, but only after the error alert is
                            // dismissed — presenting both in the same
                            // runloop used to drop the offer silently,
                            // since UIKit allows one presented VC at a
                            // time.
                            if (importError) {
                                __weak LCUpdaterTweaksViewController *weakController = controller;
                                [controller showError:importError completion:^{
                                    [weakController offerSaveGitHubSourceForItem:item repo:repo version:info.version completion:nil];
                                }];
                                return;
                            }
                            LCUpdaterNotifyHaptic(YES);
                            __weak LCUpdaterTweaksViewController *weakController = controller;
                            [controller offerSaveGitHubSourceForItem:item repo:repo version:info.version completion:^{
                                [weakController showImportFinishedForItems:@[item]];
                            }];
                        }];
                    }];
                });
            }];
        }];
    }];
}
- (void)offerSaveGitHubSourceForItem:(LCUpdaterTweakItem *)item repo:(NSString *)repo version:(NSString *)version completion:(nullable void (^)(void))completion {
    if ([[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath]) {
        if (completion) {
            completion();
        }
        return;
    }
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"保存更新源？")
                                                                   message:LCLocalizedFormat(@"是否为 %@ 保存更新源？以后可以直接检查更新。", item.displayName)
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"不用") style:LCATGlassAlertActionStyleCancel handler:^(__unused LCATGlassAlertAction *action) {
        if (completion) {
            completion();
        }
    }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"保存") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        [weakSelf openSourceEditorForItem:item presetKind:@"github" presetURL:nil presetRepo:repo presetVersion:version afterEditorDismissed:completion];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)importFromURL:(NSURL *)url {
    LCATGlassAlertController *wait = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"正在导入")
                                                                  message:LCLocalized(@"正在下载…")
                                                           preferredStyle:LCATGlassAlertStyleAlert];
    wait.showsActivityIndicator = YES;
    // Capture the folder now: _folder must not be read through weakSelf
    // inside the completion block (the compiler forbids dereferencing a
    // __weak pointer's ivar).
    NSString *folder = _folder;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterTweakManager sharedManager] importFromURL:url intoFolder:folder completion:^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
            [wait dismissViewControllerAnimated:YES completion:^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller reload];
                if (items.count == 0) {
                    [controller showError:error];
                    return;
                }
                // 1.5.15: same as the GitHub import — the restart prompt
                // runs after the save-source flow.
                // 1.5.16: on a signing failure, show the error first and
                // offer the source from its dismissal; two presentations
                // in one runloop lose the second one.
                __weak LCUpdaterTweaksViewController *weakController = controller;
                if (error) {
                    [controller showError:error completion:^{
                        if (items.count == 1 && kind.length) {
                            [weakController offerSaveSourceForItem:items.firstObject kind:kind urlString:url.absoluteString completion:nil];
                        }
                    }];
                    return;
                }
                LCUpdaterNotifyHaptic(YES);
                void (^afterOffer)(void) = ^{
                    [weakController showImportFinishedForItems:items];
                };
                if (items.count == 1 && kind.length) {
                    [controller offerSaveSourceForItem:items.firstObject kind:kind urlString:url.absoluteString completion:afterOffer];
                } else {
                    afterOffer();
                }
            }];
        }];
    }];
}
- (void)offerSaveSourceForItem:(LCUpdaterTweakItem *)item kind:(NSString *)kind urlString:(NSString *)urlString completion:(nullable void (^)(void))completion {
    if ([[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath]) {
        if (completion) {
            completion();
        }
        return;
    }
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"保存更新源？")
                                                                   message:LCLocalizedFormat(@"是否为 %@ 保存更新源？以后可以直接检查更新。", item.displayName)
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"不用") style:LCATGlassAlertActionStyleCancel handler:^(__unused LCATGlassAlertAction *action) {
        if (completion) {
            completion();
        }
    }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"保存") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        [weakSelf openSourceEditorForItem:item presetKind:kind presetURL:urlString presetRepo:nil presetVersion:nil afterEditorDismissed:completion];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)openSourceEditorForItem:(LCUpdaterTweakItem *)item presetKind:(NSString *)kind presetURL:(NSString *)url presetRepo:(NSString *)repo presetVersion:(NSString *)version afterEditorDismissed:(nullable void (^)(void))afterDismissed {
    LCUpdaterTweakSourceViewController *page = [[LCUpdaterTweakSourceViewController alloc] initWithItem:item presetKind:kind presetURL:url presetRepo:repo];
    page.presetInstalledVersion = version;
    page.onDismissed = afterDismissed;
    __weak typeof(self) weakSelf = self;
    page.onSaved = ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        // The cached result belongs to the old source; drop it now (the
        // re-check below replaces it) so the action sheet can never
        // offer the old source's bytes.
        [controller discardUpdateResultForItem:item];
        [controller reload];
        [controller checkUpdateForItem:item];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)signAllTapped {
    LCATGlassAlertController *wait = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"正在签名")
                                                                  message:LCLocalized(@"正在为当前文件夹的插件签名…")
                                                           preferredStyle:LCATGlassAlertStyleAlert];
    wait.showsActivityIndicator = YES;
    // Same as importFromURL: capture the folder before the block; do not
    // read _folder through weakSelf inside it.
    NSString *folder = _folder;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterTweakManager sharedManager] signAllInFolder:folder completion:^(BOOL success, NSString *message) {
            [wait dismissViewControllerAnimated:YES completion:^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                LCATGlassAlertController *result = [LCATGlassAlertController alertControllerWithTitle:success ? LCLocalized(@"签名完成") : LCLocalized(@"签名失败")
                                                                                message:message
                                                                         preferredStyle:LCATGlassAlertStyleAlert];
                [result addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
                [controller presentViewController:result animated:YES completion:nil];
            }];
        }];
    }];
}
@end

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageSectionKind) {
    LCUpdaterTweakManageSectionUpdates = 0,
    LCUpdaterTweakManageSectionSource,
    LCUpdaterTweakManageSectionInfo,
    LCUpdaterTweakManageSectionActions,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageUpdateRow) {
    LCUpdaterTweakManageUpdateStatus = 0,
    LCUpdaterTweakManageUpdateAction,
    LCUpdaterTweakManageUpdateCheck,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageSourceRow) {
    LCUpdaterTweakManageSourceStatus = 0,
    LCUpdaterTweakManageSourceAction,
    LCUpdaterTweakManageSourceDelete,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageInfoRow) {
    LCUpdaterTweakManageInfoVersion = 0,
    LCUpdaterTweakManageInfoFileName,
    LCUpdaterTweakManageInfoPath,
    LCUpdaterTweakManageInfoSize,
    LCUpdaterTweakManageInfoModified,
    LCUpdaterTweakManageInfoState,
    LCUpdaterTweakManageInfoType,
    LCUpdaterTweakManageInfoFolderCount,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageActionRow) {
    LCUpdaterTweakManageActionRename = 0,
    LCUpdaterTweakManageActionDelete,
};

static NSString *LCUpdaterTweakSourceKindName(LCUpdaterTweakSource *source) {
    if (!source) {
        return nil;
    }
    if ([source.kind isEqualToString:@"github"]) {
        return @"GitHub";
    }
    if ([source.kind isEqualToString:@"direct"]) {
        return LCLocalized(@"直链");
    }
    if ([source.kind isEqualToString:@"deb"]) {
        return @".deb";
    }
    return LCLocalized(@"未知的更新源类型。");
}

static NSString *LCUpdaterTweakSourceDescription(LCUpdaterTweakSource *source) {
    if (!source) {
        return LCLocalized(@"未设置更新源");
    }
    NSString *kind = LCUpdaterTweakSourceKindName(source);
    if ([source.kind isEqualToString:@"github"]) {
        NSString *repo = source.repo.length ? source.repo : LCLocalized(@"未知");
        return source.assetName.length
            ? [NSString stringWithFormat:@"%@ · %@ · %@", kind, repo, source.assetName]
            : [NSString stringWithFormat:@"%@ · %@", kind, repo];
    }
    NSString *url = source.urlString.length ? source.urlString : LCLocalized(@"未知");
    return [NSString stringWithFormat:@"%@ · %@", kind, url];
}

static UIImage *LCUpdaterTweakSymbol(LCUpdaterTweakItem *item) {
    NSString *name = @"puzzlepiece";
    if (item.isFolder) {
        name = @"folder.fill";
    } else if (item.isTweakLoader) {
        name = @"gearshape.2.fill";
    } else if (item.isFramework) {
        name = @"shippingbox.fill";
    }
    UIImage *image = [UIImage systemImageNamed:name];
    return image ?: [UIImage systemImageNamed:@"puzzlepiece"];
}

static UIView *LCMakeTweakSummaryHeader(CGFloat width,
                                        LCUpdaterTweakItem *item,
                                        LCUpdaterTweakSource *source,
                                        LCUpdaterTweakUpdateInfo *updateInfo,
                                        NSUInteger folderCount) {
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;

    UIImageView *icon = [[UIImageView alloc] initWithImage:LCUpdaterTweakSymbol(item)];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.tintColor = [UIColor systemBlueColor];
    icon.backgroundColor = [UIColor tertiarySystemFillColor];
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;

    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = item.displayName;

    UILabel *path = [[UILabel alloc] init];
    path.translatesAutoresizingMaskIntoConstraints = NO;
    path.font = LCScaledMono(12, UIFontWeightRegular);
    path.textColor = [UIColor secondaryLabelColor];
    path.numberOfLines = 2;
    path.lineBreakMode = NSLineBreakByTruncatingMiddle;
    path.adjustsFontForContentSizeCategory = YES;
    path.text = item.relativePath;

    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(13, UIFontWeightSemibold);
    status.adjustsFontForContentSizeCategory = YES;
    status.numberOfLines = 2;
    if (item.isFolder) {
        status.text = LCLocalizedFormat(@"%lu 个插件", (unsigned long)folderCount);
        status.textColor = [UIColor secondaryLabelColor];
    } else if (item.isTweakLoader) {
        status.text = LCLocalized(@"LiveContainer 自带");
        status.textColor = [UIColor secondaryLabelColor];
    } else if (!item.isEnabled) {
        status.text = LCLocalized(@"已停用");
        status.textColor = [UIColor systemOrangeColor];
    } else if (updateInfo.available) {
        NSString *version = updateInfo.version.length ? updateInfo.version : LCLocalized(@"新版本");
        status.text = LCLocalizedFormat(@"可更新到 %@", version);
        status.textColor = [UIColor systemBlueColor];
    } else if (updateInfo) {
        status.text = LCLocalized(@"已是最新版本");
        status.textColor = [UIColor systemGreenColor];
    } else if (source) {
        status.text = LCLocalized(@"已启用");
        status.textColor = [UIColor secondaryLabelColor];
    } else if (item.isFramework) {
        status.text = LCLocalized(@"Framework");
        status.textColor = [UIColor secondaryLabelColor];
    } else {
        status.text = LCLocalized(@"未设置更新源");
        status.textColor = [UIColor systemOrangeColor];
    }

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, path, status]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;

    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:42],
        [icon.heightAnchor constraintEqualToConstant:42],
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    return wrap;
}

@implementation LCUpdaterTweakManageViewController {
    LCUpdaterTweakItem *_item;
    LCUpdaterTweakSource *_source;
    LCUpdaterTweakUpdateInfo *_updateInfo;
    NSUInteger _folderCount;
    BOOL _checking;
    BOOL _recheckAfterCurrentCheck;
    void (^_onChange)(void);
}

- (instancetype)initWithItem:(LCUpdaterTweakItem *)item onChange:(void (^)(void))onChange {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _item = item;
        _onChange = [onChange copy];
        _source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
        _updateInfo = [LCUpdaterTweakManager sharedManager].sharedUpdateResults[item.relativePath];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"管理");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 58;
    [self refreshFromDisk];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshFromDisk];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshHeader];
    }
}

- (void)refreshFromDisk {
    if (!_item) {
        return;
    }
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    NSArray<LCUpdaterTweakItem *> *items = nil;
    if (_item.isFolder) {
        items = [manager scanRootItems];
    } else {
        NSString *parent = [_item.relativePath stringByDeletingLastPathComponent];
        items = parent.length ? [manager scanFolderItems:parent] : [manager scanRootItems];
    }
    LCUpdaterTweakItem *current = nil;
    for (LCUpdaterTweakItem *candidate in items) {
        if ([candidate.relativePath isEqualToString:_item.relativePath]) {
            current = candidate;
            break;
        }
    }
    if (!current) {
        if (self.navigationController.topViewController == self) {
            [self.navigationController popViewControllerAnimated:YES];
        }
        return;
    }
    _item = current;
    _source = [manager sourceForRelativePath:_item.relativePath];
    _updateInfo = manager.sharedUpdateResults[_item.relativePath];
    _folderCount = _item.isFolder
        ? [[manager scanFolderItems:_item.relativePath] count]
        : 0;
    [self refreshHeader];
    [self.tableView reloadData];
}

- (void)refreshHeader {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = LCMakeTweakSummaryHeader(width, _item, _source, _updateInfo, _folderCount);
    LCSizeTableHeader(self.tableView, header);
}

- (BOOL)supportsUpdate {
    return _item && !_item.isFolder && !_item.isFramework && !_item.isTweakLoader;
}

/// Own plugin: updates are forced through the LC-SanHeYi stable channel
/// (see LCUpdaterTweakManager), whatever source is registered here.
- (BOOL)isSelfPlugin {
    return [_item.displayName hasPrefix:@"LC-SanHeYi"] ||
        [_source.repo caseInsensitiveCompare:LCUpdaterSelfUpdateDefaultRepo] == NSOrderedSame;
}

- (NSArray<NSNumber *> *)sourceRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObjects:
        @(LCUpdaterTweakManageSourceStatus), @(LCUpdaterTweakManageSourceAction), nil];
    if (_source) {
        [rows addObject:@(LCUpdaterTweakManageSourceDelete)];
    }
    return rows;
}

- (NSArray<NSNumber *> *)sections {
    NSMutableArray<NSNumber *> *sections = [NSMutableArray array];
    if ([self supportsUpdate]) {
        [sections addObject:@(LCUpdaterTweakManageSectionUpdates)];
        [sections addObject:@(LCUpdaterTweakManageSectionSource)];
    }
    [sections addObject:@(LCUpdaterTweakManageSectionInfo)];
    if (_item && !_item.isTweakLoader) {
        [sections addObject:@(LCUpdaterTweakManageSectionActions)];
    }
    return sections;
}

- (LCUpdaterTweakManageSectionKind)sectionKind:(NSInteger)section {
    NSArray<NSNumber *> *sections = [self sections];
    if (section < 0 || section >= (NSInteger)sections.count) {
        return LCUpdaterTweakManageSectionInfo;
    }
    return (LCUpdaterTweakManageSectionKind)sections[section].integerValue;
}

- (NSArray<NSNumber *> *)updateRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:@(LCUpdaterTweakManageUpdateStatus)];
    if (_updateInfo.available) {
        [rows addObject:@(LCUpdaterTweakManageUpdateAction)];
    }
    if (_source || [self isSelfPlugin]) {
        [rows addObject:@(LCUpdaterTweakManageUpdateCheck)];
    }
    return rows;
}

- (NSArray<NSNumber *> *)infoRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if (_item.isFolder) {
        [rows addObject:@(LCUpdaterTweakManageInfoPath)];
        [rows addObject:@(LCUpdaterTweakManageInfoFolderCount)];
        [rows addObject:@(LCUpdaterTweakManageInfoType)];
        return rows;
    }
    if (!_item.isTweakLoader && !_item.isFramework) {
        [rows addObject:@(LCUpdaterTweakManageInfoVersion)];
    }
    [rows addObject:@(LCUpdaterTweakManageInfoFileName)];
    [rows addObject:@(LCUpdaterTweakManageInfoPath)];
    if (_item.size) {
        [rows addObject:@(LCUpdaterTweakManageInfoSize)];
    }
    if (_item.modificationDate) {
        [rows addObject:@(LCUpdaterTweakManageInfoModified)];
    }
    if (!_item.isTweakLoader) {
        [rows addObject:@(LCUpdaterTweakManageInfoState)];
    }
    [rows addObject:@(LCUpdaterTweakManageInfoType)];
    return rows;
}

- (NSString *)updateStatusText {
    if (!_source && ![self isSelfPlugin]) {
        return LCLocalized(@"未设置更新源");
    }
    if (!_updateInfo) {
        return LCLocalized(@"尚未检查");
    }
    if (_updateInfo.available) {
        NSString *version = _updateInfo.version.length ? _updateInfo.version : LCLocalized(@"新版本");
        return LCLocalizedFormat(@"可更新到 %@", version);
    }
    return LCLocalized(@"已是最新版本");
}

- (NSString *)typeText {
    if (_item.isFolder) {
        return LCLocalized(@"文件夹");
    }
    if (_item.isTweakLoader) {
        return @"TweakLoader";
    }
    if (_item.isFramework) {
        return LCLocalized(@"Framework");
    }
    return _item.isGlobal ? LCLocalized(@"全局插件") : LCLocalized(@"文件夹插件");
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)[self sections].count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return (NSInteger)[self updateRows].count;
        case LCUpdaterTweakManageSectionSource:
            return (NSInteger)[self sourceRows].count;
        case LCUpdaterTweakManageSectionInfo:
            return (NSInteger)[self infoRows].count;
        case LCUpdaterTweakManageSectionActions:
            return 2;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return LCLocalized(@"更新");
        case LCUpdaterTweakManageSectionSource:
            return LCLocalized(@"更新源");
        case LCUpdaterTweakManageSectionInfo:
            return _item.isFolder ? LCLocalized(@"文件夹信息") : LCLocalized(@"插件信息");
        case LCUpdaterTweakManageSectionActions:
            return LCLocalized(@"危险操作");
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return LCLocalized(@"检查会使用当前更新源比较版本和文件哈希。");
        case LCUpdaterTweakManageSectionSource:
            if ([self isSelfPlugin]) {
                return LCLocalized(@"自身插件强制走 LC-SanHeYi 正式版通道（只查正式版，不含预发布/测试版），此处仓库/资产设置不生效；删除更新源也不会停用统一检查。");
            }
            return LCLocalized(@"设置更新源后可以检查并安装新版本。");
        case LCUpdaterTweakManageSectionInfo:
            if (_item.isTweakLoader) {
                return LCLocalized(@"TweakLoader.dylib 是 LiveContainer 自带的加载器，不能停用、删除或更新。");
            }
            if (_item.isFolder) {
                return LCLocalized(@"这个文件夹里的插件只会在使用它的 App 启动时加载。");
            }
            if (_item.isGlobal) {
                return LCLocalized(@"全局插件会加载到所有 App。停用只是改名（加 .disabled 后缀），不会删除文件。");
            }
            return LCLocalized(@"文件夹插件只会在使用这个文件夹的 App 启动时加载。");
        case LCUpdaterTweakManageSectionActions:
            return nil;
    }
    return nil;
}

- (UITableViewCell *)updateCellForRow:(LCUpdaterTweakManageUpdateRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-update"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-update"];
    }
    if (row == LCUpdaterTweakManageUpdateStatus) {
        LCUpdaterStyleManageCell(cell, @"arrow.triangle.2.circlepath", [UIColor secondaryLabelColor], [UIColor labelColor]);
        cell.textLabel.text = LCLocalized(@"更新状态");
        cell.detailTextLabel.text = [self updateStatusText];
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (row == LCUpdaterTweakManageUpdateCheck) {
        LCUpdaterStyleManageCell(cell, @"magnifyingglass", [UIColor systemBlueColor], [UIColor systemBlueColor]);
        cell.textLabel.text = LCLocalized(@"检查更新");
        if (_checking) {
            UIActivityIndicatorView *spinner =
                [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
            cell.detailTextLabel.text = LCLocalized(@"正在检查更新");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.accessoryView = nil;
            cell.detailTextLabel.text = LCLocalized(@"使用当前更新源检查新版本");
        }
        return cell;
    }
    LCUpdaterStyleManageCell(cell, @"arrow.down.circle", [UIColor systemBlueColor], [UIColor systemBlueColor]);
    cell.accessoryView = nil;
    NSString *version = _updateInfo.version.length ? _updateInfo.version : LCLocalized(@"新版本");
    cell.textLabel.text = LCLocalizedFormat(@"更新到 %@", version);
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(_updateInfo.size);
    if (size.length) {
        [meta addObject:size];
    }
    if (_updateInfo.unknownInstalled) {
        [meta addObject:LCLocalized(@"当前版本未知")];
    }
    cell.detailTextLabel.text = [meta componentsJoinedByString:@" · "];
    return cell;
}

- (UITableViewCell *)sourceCellForRow:(LCUpdaterTweakManageSourceRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-source"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-source"];
    }
    if (row == LCUpdaterTweakManageSourceStatus) {
        LCUpdaterStyleManageCell(cell, @"link", [UIColor secondaryLabelColor], [UIColor labelColor]);
        cell.textLabel.text = LCLocalized(@"当前更新源");
        cell.detailTextLabel.text = [self isSelfPlugin]
            ? LCLocalized(@"LC-SanHeYi 正式版通道（强制）")
            : LCUpdaterTweakSourceDescription(_source);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (row == LCUpdaterTweakManageSourceDelete) {
        LCUpdaterStyleManageCell(cell, @"minus.circle",
                                 [UIColor systemRedColor], [UIColor systemRedColor]);
        cell.textLabel.text = LCLocalized(@"删除更新源");
        cell.detailTextLabel.text = LCLocalized(@"只删除更新源记录，不删除插件文件");
        return cell;
    }
    LCUpdaterStyleManageCell(cell, _source ? @"pencil" : @"plus.circle",
                             [UIColor systemBlueColor], [UIColor systemBlueColor]);
    cell.textLabel.text = _source ? LCLocalized(@"编辑更新源") : LCLocalized(@"设置更新源");
    cell.detailTextLabel.text = LCUpdaterTweakSourceKindName(_source) ?: LCLocalized(@"GitHub / 直链 / .deb");
    return cell;
}

- (UITableViewCell *)infoCellForRow:(LCUpdaterTweakManageInfoRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-info"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-info"];
    }
    NSString *symbol = @"info.circle";
    NSString *title = nil;
    NSString *detail = nil;
    switch (row) {
        case LCUpdaterTweakManageInfoVersion:
            symbol = @"tag";
            title = LCLocalized(@"当前版本");
            detail = _source.installedVersion.length ? _source.installedVersion : LCLocalized(@"未知版本");
            break;
        case LCUpdaterTweakManageInfoFileName:
            symbol = @"doc";
            title = LCLocalized(@"文件名称");
            detail = _item.fileName;
            break;
        case LCUpdaterTweakManageInfoPath:
            symbol = @"folder";
            title = _item.isFolder ? LCLocalized(@"路径") : LCLocalized(@"文件路径");
            detail = _item.relativePath;
            break;
        case LCUpdaterTweakManageInfoSize:
            symbol = @"internaldrive";
            title = LCLocalized(@"文件大小");
            detail = LCFormatSize(_item.size) ?: @"—";
            break;
        case LCUpdaterTweakManageInfoModified:
            symbol = @"clock";
            title = LCLocalized(@"修改时间");
            detail = LCFormatDate(_item.modificationDate) ?: @"—";
            break;
        case LCUpdaterTweakManageInfoState:
            symbol = @"power";
            title = LCLocalized(@"启用状态");
            detail = _item.isEnabled ? LCLocalized(@"已启用") : LCLocalized(@"已停用");
            break;
        case LCUpdaterTweakManageInfoType:
            symbol = @"square.stack.3d.up";
            title = LCLocalized(@"类型");
            detail = [self typeText];
            break;
        case LCUpdaterTweakManageInfoFolderCount:
            symbol = @"square.grid.2x2";
            title = LCLocalized(@"包含插件");
            detail = LCLocalizedFormat(@"%lu 个插件", (unsigned long)_folderCount);
            break;
    }
    LCUpdaterStyleManageCell(cell, symbol, [UIColor secondaryLabelColor], [UIColor labelColor]);
    cell.textLabel.text = title;
    cell.detailTextLabel.text = detail;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (UITableViewCell *)actionCellForRow:(LCUpdaterTweakManageActionRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-action"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-action"];
    }
    BOOL deleteRow = row == LCUpdaterTweakManageActionDelete;
    LCUpdaterStyleManageCell(cell,
                             deleteRow ? @"trash" : @"pencil",
                             deleteRow ? [UIColor systemRedColor] : [UIColor systemBlueColor],
                             deleteRow ? [UIColor systemRedColor] : [UIColor systemBlueColor]);
    cell.textLabel.text = deleteRow ? LCLocalized(@"删除") : LCLocalized(@"重命名");
    if (deleteRow) {
        cell.detailTextLabel.text = _item.isFolder
            ? LCLocalized(@"会删除整个文件夹及里面的插件。")
            : LCLocalized(@"会从 Tweaks 文件夹删除这个插件。");
    } else {
        cell.detailTextLabel.text = _item.isFolder
            ? LCLocalized(@"重命名文件夹后，使用它的 App 需要重新选择文件夹。")
            : nil;
    }
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterTweakManageSectionUpdates: {
            NSArray<NSNumber *> *rows = [self updateRows];
            return [self updateCellForRow:(LCUpdaterTweakManageUpdateRow)rows[indexPath.row].integerValue
                               tableView:tableView];
        }
        case LCUpdaterTweakManageSectionSource:
            return [self sourceCellForRow:(LCUpdaterTweakManageSourceRow)[self sourceRows][indexPath.row].integerValue tableView:tableView];
        case LCUpdaterTweakManageSectionInfo: {
            NSArray<NSNumber *> *rows = [self infoRows];
            return [self infoCellForRow:(LCUpdaterTweakManageInfoRow)rows[indexPath.row].integerValue
                             tableView:tableView];
        }
        case LCUpdaterTweakManageSectionActions:
            return [self actionCellForRow:(LCUpdaterTweakManageActionRow)indexPath.row tableView:tableView];
    }
    return [[UITableViewCell alloc] init];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    LCUpdaterLightHaptic();
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterTweakManageSectionUpdates: {
            NSArray<NSNumber *> *rows = [self updateRows];
            LCUpdaterTweakManageUpdateRow row =
                (LCUpdaterTweakManageUpdateRow)rows[indexPath.row].integerValue;
            if (row == LCUpdaterTweakManageUpdateAction) {
                [self confirmUpdate];
            } else if (row == LCUpdaterTweakManageUpdateCheck) {
                [self checkForUpdates];
            }
            return;
        }
        case LCUpdaterTweakManageSectionSource: {
            LCUpdaterTweakManageSourceRow row =
                (LCUpdaterTweakManageSourceRow)[self sourceRows][indexPath.row].integerValue;
            if (row == LCUpdaterTweakManageSourceAction) {
                [self openSourceEditor];
            } else if (row == LCUpdaterTweakManageSourceDelete) {
                [self confirmDeleteSource];
            }
            return;
        }
        case LCUpdaterTweakManageSectionInfo:
            return;
        case LCUpdaterTweakManageSectionActions:
            if (indexPath.row == LCUpdaterTweakManageActionRename) {
                [self renameCurrentItem];
            } else {
                [self deleteCurrentItem];
            }
            return;
    }
}

- (void)notifyChange {
    if (_onChange) {
        _onChange();
    }
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    LCUpdaterApplyManualSignRed(alert, message);
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好")
                                             style:LCATGlassAlertActionStyleDefault
                                           handler:nil]];
    UIViewController *host = self.presentedViewController ?: self;
    [host presentViewController:alert animated:YES completion:nil];
}

- (void)showError:(NSError *)error {
    [self showAlertWithTitle:LCLocalized(@"操作失败")
                     message:error.localizedDescription ?: LCLocalized(@"未知错误")];
}

- (void)confirmDeleteSource {
    LCATGlassAlertController *alert = [LCATGlassAlertController
        alertControllerWithTitle:LCLocalized(@"删除更新源？")
                         message:[self isSelfPlugin]
            ? LCLocalized(@"只删除此处记录的更新源，不删除插件文件。自身插件仍强制走 LC-SanHeYi 正式版通道统一检查。")
            : LCLocalized(@"只删除更新源记录，不删除插件文件。删除后不再检查这个插件的更新。")
                  preferredStyle:LCATGlassAlertStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消")
        style:LCATGlassAlertActionStyleCancel handler:nil]];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"删除更新源")
        style:LCATGlassAlertActionStyleDestructive
      handler:^(__unused LCATGlassAlertAction *action) {
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterTweakManager sharedManager]
            removeSourceForRelativePath:controller->_item.relativePath];
        [controller notifyChange];
        [controller refreshFromDisk];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)checkForUpdates {
    if (!_source && ![self isSelfPlugin]) {
        [self showAlertWithTitle:LCLocalized(@"未设置更新源")
                         message:LCLocalized(@"请先设置更新源。")];
        return;
    }
    if (_checking) {
        _recheckAfterCurrentCheck = YES;
        return;
    }
    _checking = YES;
    [self.tableView reloadData];
    LCUpdaterTweakItem *item = _item;
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkUpdateForItem:item completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        if (info && !error) {
            [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:item.relativePath];
        }
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            if (onChange) {
                onChange();
            }
            return;
        }
        controller->_checking = NO;
        [controller refreshFromDisk];
        BOOL recheck = controller->_recheckAfterCurrentCheck;
        controller->_recheckAfterCurrentCheck = NO;
        if (recheck) {
            [controller checkForUpdates];
            return;
        }
        if (error || !info) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(info.available);
        [controller notifyChange];
    }];
}

- (void)confirmUpdate {
    LCUpdaterTweakUpdateInfo *info = _updateInfo;
    if (!info || !info.available) {
        return;
    }
    LCUpdaterTweakItem *item = _item;
    LCUpdaterTweakSource *source = _source;
    if (!source && [self isSelfPlugin]) {
        source = [[LCUpdaterTweakSource alloc] init];
        source.kind = @"github";
        source.repo = LCUpdaterSelfUpdateDefaultRepo;
        source.installedVersion = @"";
        source.installedSHA256 = @"";
    }
    NSString *currentFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
    if (info.sourceFingerprint.length && ![info.sourceFingerprint isEqualToString:currentFingerprint]) {
        [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
        LCATGlassAlertController *changed = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"操作失败")
                                                                        message:LCLocalized(@"这个插件的更新源已更改，请重新检查更新。")
                                                                 preferredStyle:LCATGlassAlertStyleAlert];
        __weak typeof(self) weakSelf = self;
        [changed addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好")
                                                   style:LCATGlassAlertActionStyleDefault
                                                 handler:^(__unused LCATGlassAlertAction *action) {
            [weakSelf checkForUpdates];
        }]];
        [self presentViewController:changed animated:YES completion:nil];
        return;
    }
    NSString *oldLabel = source.installedVersion.length ? source.installedVersion : LCLocalized(@"未知版本");
    NSString *newLabel = info.version.length ? info.version : LCLocalized(@"新版本");
    if (info.sha256.length && !info.version.length) {
        newLabel = [NSString stringWithFormat:@"%@…", [info.sha256 substringToIndex:MIN(8, info.sha256.length)]];
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:LCLocalizedFormat(@"%@：%@ → %@", item.displayName, oldLabel, newLabel)];
    if (info.size) {
        [lines addObject:LCLocalizedFormat(@"大小：%@", LCFormatSize(info.size))];
    }
    if (info.unknownInstalled) {
        [lines addObject:LCLocalized(@"当前版本未知，将直接安装最新版。")];
    }
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"更新插件")
                                                                   message:[lines componentsJoinedByString:@"\n"]
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [[LCUpdaterTweakManager sharedManager] pinUpdateResult:info];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消")
                                             style:LCATGlassAlertActionStyleCancel
                                           handler:^(__unused LCATGlassAlertAction *action) {
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
    }]];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"更新")
                                             style:LCATGlassAlertActionStyleDefault
                                           handler:^(__unused LCATGlassAlertAction *action) {
        [weakSelf startInstallForItem:item info:info];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)startInstallForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    LCATGlassAlertController *wait = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"正在更新 LC三合一")
                                                                  message:LCLocalized(@"正在下载、校验并重新签名…")
                                                           preferredStyle:LCATGlassAlertStyleAlert];
    wait.showsActivityIndicator = YES;
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    [self presentViewController:wait animated:YES completion:^{
        [[LCUpdaterTweakManager sharedManager] installUpdateForItem:item updateInfo:info completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            [wait dismissViewControllerAnimated:YES completion:^{
                LCUpdaterTweakManageViewController *controller = weakSelf;
                if (!controller) {
                    if (onChange) {
                        onChange();
                    }
                    return;
                }
                [controller notifyChange];
                [controller refreshFromDisk];
                if (success && needsRestart) {
                    LCUpdaterShowRestartPrompt(controller, message);
                    return;
                }
                [controller showAlertWithTitle:success ? LCLocalized(@"更新完成") : LCLocalized(@"更新失败")
                                      message:message];
            }];
        }];
    }];
}

- (void)openSourceEditor {
    LCUpdaterTweakSourceViewController *page =
        [[LCUpdaterTweakSourceViewController alloc] initWithItem:_item
                                                     presetKind:nil
                                                      presetURL:nil
                                                     presetRepo:nil];
    __weak typeof(self) weakSelf = self;
    page.onSaved = ^{
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:controller->_item.relativePath];
        [controller notifyChange];
        [controller refreshFromDisk];
        [controller checkForUpdates];
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)renameCurrentItem {
    LCUpdaterTweakItem *item = _item;
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"重命名")
                                                                   message:item.isFolder ? LCLocalized(@"重命名文件夹后，使用它的 App 需要重新选择文件夹。") : nil
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.text = item.displayName;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"重命名") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
        NSError *error = nil;
        LCUpdaterTweakItem *renamed = [[LCUpdaterTweakManager sharedManager] renameItem:item
                                                                               toName:alert.textFields.firstObject.text
                                                                                error:&error];
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (!renamed) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller notifyChange];
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)deleteCurrentItem {
    LCUpdaterTweakItem *item = _item;
    NSString *message = item.isFolder
        ? LCLocalized(@"会删除整个文件夹及里面的插件。")
        : LCLocalized(@"会从 Tweaks 文件夹删除这个插件。");
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalizedFormat(@"删除 %@？", item.displayName)
                                                                   message:message
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"删除") style:LCATGlassAlertActionStyleDestructive handler:^(__unused LCATGlassAlertAction *action) {
        NSError *error = nil;
        if (![[LCUpdaterTweakManager sharedManager] deleteItem:item error:&error]) {
            [weakSelf showError:error];
            return;
        }
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller notifyChange];
        [controller.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

@implementation LCUpdaterTweakSourceViewController {
    LCUpdaterTweakItem *_item;
    LCUpdaterTweakSource *_existing;
    NSString *_presetURL;
    NSString *_presetRepo;
    NSInteger _kindIndex; // 0 github, 1 direct, 2 deb
    UITextField *_repoField;
    UITextField *_urlField;
    UITextField *_assetField;
    UILabel *_previewLabel;
    BOOL _previewing;
    BOOL _matchingSHA; // 1.5.11: direct/.deb save is matching the SHA
    // 1.5.16: the editor can go away while an async save step is running —
    // via Cancel or by swiping the sheet down. Both set _cancelled, and
    // every completion checks it before saving/presenting, so a dismissed
    // editor can never write a source or re-present an alert.
    BOOL _cancelled;
    // onDismissed must run exactly once per editor (the import flow chains
    // its restart prompt behind it).
    BOOL _didNotifyDismissed;
}
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item
                  presetKind:(NSString *)kind
                   presetURL:(NSString *)url
                  presetRepo:(NSString *)repo {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _item = item;
        _existing = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
        _kindIndex = 0;
        if ([kind isEqualToString:@"direct"]) {
            _kindIndex = 1;
        } else if ([kind isEqualToString:@"deb"]) {
            _kindIndex = 2;
        } else if (_existing) {
            _kindIndex = [_existing.kind isEqualToString:@"direct"] ? 1 : ([_existing.kind isEqualToString:@"deb"] ? 2 : 0);
        }
        _presetURL = url;
        _presetRepo = repo;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _item.displayName;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"取消")
                                                                             style:UIBarButtonItemStylePlain
                                                                            target:self
                                                                            action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"保存")
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self
                                                                             action:@selector(saveTapped)];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // 1.5.16: catch the interactive (swipe-down) dismissal. A pageSheet
    // dismissed by the user never calls any of our code, which used to
    // lose the 1.5.15 restart prompt for an import done right before.
    // The delegate is weak, so the page can point it at itself.
    self.navigationController.presentationController.delegate = self;
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;
    _cancelled = YES;
    [self notifyDismissedOnce];
}
/// Runs the editor's onDismissed at most once, whatever closed the page.
- (void)notifyDismissedOnce {
    if (_didNotifyDismissed) {
        return;
    }
    _didNotifyDismissed = YES;
    if (self.onDismissed) {
        self.onDismissed();
    }
}
/// Dismisses the whole editor from its presenter. Dismissing from inside
/// the navigation controller would dismiss an alert the page happens to be
/// showing instead of the editor (UIKit dismisses the receiver's presented
/// controller), which used to leave the sheet on screen.
- (void)dismissEditorWithCompletion:(nullable void (^)(void))completion {
    UIViewController *presenter = self.presentingViewController;
    if (!presenter) {
        // Safety net: never leave the editor on screen when UIKit cannot
        // tell us who presented it.
        UIViewController *fallback = self.navigationController ?: self;
        [fallback dismissViewControllerAnimated:YES completion:completion];
        return;
    }
    [presenter dismissViewControllerAnimated:YES completion:completion];
}
- (void)cancel {
    _cancelled = YES;
    // Deliberately retain self in the completion: the callback must still
    // run if UIKit has already released the presented controller by the
    // time the dismissal animation finishes.
    [self dismissEditorWithCompletion:^{
        [self notifyDismissedOnce];
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 1;
    }
    if (section == 1) {
        return _kindIndex == 0 ? 2 : 1;
    }
    return 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"来源类型");
    }
    if (section == 1) {
        return _kindIndex == 0 ? LCLocalized(@"GitHub 仓库") : LCLocalized(@"下载链接");
    }
    return LCLocalized(@"预览");
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1 && _kindIndex == 0) {
        return LCLocalized(@"仓库名填 owner/repo 或完整链接。资源名可留空，会按插件文件名在 Release 历史中匹配。");
    }
    if (section == 1 && _kindIndex == 2) {
        return LCLocalized(@"只支持 data.tar.gz 或 data.tar 的 .deb；tar.xz / tar.zst 不支持。");
    }
    if (section == 2) {
        return LCLocalized(@"保存后会立即检查一次更新。");
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"kind"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:@[LCLocalized(@"GitHub"), LCLocalized(@"直链"), @".deb"]];
        control.selectedSegmentIndex = _kindIndex;
        [control addTarget:self action:@selector(kindChanged:) forControlEvents:UIControlEventValueChanged];
        control.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:control];
        [NSLayoutConstraint activateConstraints:@[
            [control.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [control.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [control.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [control.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]
        ]];
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"field"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UITextField *field = [[UITextField alloc] init];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:field];
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [field.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [field.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [field.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]
        ]];
        if (_kindIndex == 0) {
            if (indexPath.row == 0) {
                field.placeholder = @"owner/repo";
                field.keyboardType = UIKeyboardTypeDefault;
                field.text = _repoField ? _repoField.text : (_existing.repo.length ? _existing.repo : _presetRepo);
                _repoField = field;
            } else {
                field.placeholder = LCLocalized(@"资源名（可选，默认 .dylib）");
                field.text = _assetField ? _assetField.text : _existing.assetName;
                _assetField = field;
            }
        } else {
            field.placeholder = @"https://…";
            field.keyboardType = UIKeyboardTypeURL;
            field.text = _urlField ? _urlField.text : (_existing.urlString.length ? _existing.urlString : _presetURL);
            _urlField = field;
        }
        return cell;
    }
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"preview"];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UILabel *label = [[UILabel alloc] init];
    label.font = LCScaledFont(14, UIFontWeightRegular);
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 0;
    label.adjustsFontForContentSizeCategory = YES;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    if (_matchingSHA) {
        label.text = LCLocalized(@"正在匹配 SHA…");
    } else if (_kindIndex == 0) {
        label.text = _previewing ? LCLocalized(@"正在读取 Release 历史…") : LCLocalized(@"点「保存」后会在 Release 历史中匹配资源。");
    } else if (_kindIndex == 1) {
        label.text = LCLocalized(@"保存后会下载链接并对比文件哈希来判断是否有更新。");
    } else {
        label.text = LCLocalized(@"保存后会下载 .deb 并对比其中 .dylib 的哈希来判断是否有更新。");
    }
    [cell.contentView addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
        [label.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]
    ]];
    _previewLabel = label;
    return cell;
}
- (void)kindChanged:(UISegmentedControl *)control {
    _kindIndex = control.selectedSegmentIndex;
    [self.tableView reloadData];
}
- (void)showErrorMessage:(NSString *)message {
    LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"保存失败")
                                                                   message:message
                                                            preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)saveTapped {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakSource alloc] init];
    source.installedVersion = _existing.installedVersion ?: @"";
    source.installedSHA256 = _existing.installedSHA256 ?: @"";
    if (_kindIndex == 0) {
        NSString *owner = nil;
        NSString *repo = nil;
        NSString *input = [_repoField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![LCGitHubRepo parseInput:input owner:&owner repo:&repo]) {
            [self showErrorMessage:LCLocalized(@"仓库名无效，请填 owner/repo 或 GitHub 仓库链接。")];
            return;
        }
        source.kind = @"github";
        source.repo = [NSString stringWithFormat:@"%@/%@", owner, repo];
        NSString *asset = [_assetField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        source.assetName = asset.length ? asset : nil;
    } else {
        NSString *text = [_urlField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = LCSafeURL(text, nil);
        if (!url) {
            [self showErrorMessage:LCLocalized(@"不是有效的 URL。")];
            return;
        }
        NSString *suffix = _kindIndex == 1 ? @"dylib" : @"deb";
        if (![[url.path.pathExtension lowercaseString] isEqualToString:suffix]) {
            [self showErrorMessage:LCLocalizedFormat(@"链接必须以 .%@ 结尾。", suffix)];
            return;
        }
        source.kind = _kindIndex == 1 ? @"direct" : @"deb";
        source.urlString = url.absoluteString;
    }
    if (_kindIndex == 0 && !source.assetName.length) {
        // 1.5.11: no asset name — fetch the Release's .dylib list so the
        // user picks the right one instead of silently taking the first
        // (one repo can hold several tweaks).
        [self resolveGitHubAssetAndSave:source];
        return;
    }
    if (_kindIndex != 0) {
        // 1.5.11: direct/.deb — match the SHA before dismissing, so the
        // list's re-check (onSaved) does not report a phantom update.
        [[LCUpdaterTweakManager sharedManager] saveSource:source forRelativePath:_item.relativePath];
        LCUpdaterNotifyHaptic(YES);
        [self matchSHAAndFinishSaving:source];
        return;
    }
    [self finishSavingSource:source];
}
- (void)finishSavingSource:(LCUpdaterTweakSource *)source {
    // 1.5.14: a GitHub import knows the Release version it came from.
    // Record it, otherwise the first check treats an unknown installed
    // version as newer and offers the same version as an update
    // (infoFromSelection) unless the release happens to carry a digest.
    if (self.presetInstalledVersion.length && !source.installedVersion.length) {
        source.installedVersion = self.presetInstalledVersion;
    }
    [[LCUpdaterTweakManager sharedManager] saveSource:source forRelativePath:_item.relativePath];
    LCUpdaterNotifyHaptic(YES);
    [self dismissAndNotifySaved];
}
- (void)dismissAndNotifySaved {
    // Same reasoning as -cancel: keep the callbacks alive across the
    // dismissal, they are the only signal that the save finished.
    [self dismissEditorWithCompletion:^{
        if (self.onSaved) {
            self.onSaved();
        }
        [self notifyDismissedOnce];
    }];
}
- (void)resolveGitHubAssetAndSave:(LCUpdaterTweakSource *)source {
    _previewing = YES;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    [self.tableView reloadData];
    NSString *preferredName = _item.displayName;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] fetchDylibAssetNamesForRepo:source.repo completion:^(NSArray<NSString *> *names, NSError *error) {
        LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // 1.5.16: the user may have cancelled (or swiped the sheet away)
        // while the Release history was loading. Do not save a source the
        // user no longer wants, and never present an alert on a page that
        // is already gone.
        if (strongSelf->_cancelled) {
            return;
        }
        strongSelf->_previewing = NO;
        strongSelf.navigationItem.rightBarButtonItem.enabled = YES;
        [strongSelf.tableView reloadData];
        if (error || !names) {
            // Listing failed — save as-is. The check resolves by tweak
            // file name, a single asset, or reports ambiguity; the save
            // itself must not be blocked by the listing.
            [strongSelf finishSavingSource:source];
            return;
        }
        NSString *matchingName = nil;
        for (NSString *name in names) {
            if ([name caseInsensitiveCompare:preferredName] == NSOrderedSame) {
                matchingName = name;
                break;
            }
        }
        if (matchingName.length) {
            source.assetName = matchingName;
            strongSelf->_assetField.text = matchingName;
            [strongSelf finishSavingSource:source];
            return;
        }
        if (names.count == 1) {
            source.assetName = names.firstObject;
            strongSelf->_assetField.text = names.firstObject;
            [strongSelf finishSavingSource:source];
            return;
        }
        if (names.count == 0) {
            [strongSelf showErrorMessage:LCLocalized(@"这个仓库的 Release 历史里没有 .dylib 产物。")];
            return;
        }
        LCATGlassAlertController *sheet = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"选择资源")
                                                                       message:LCLocalized(@"这个仓库的 Release 历史里有多个插件，请选择这一个要用的 .dylib。")
                                                                preferredStyle:LCATGlassAlertStyleActionSheet];
        for (NSString *name in names) {
            [sheet addAction:[LCATGlassAlertAction actionWithTitle:name style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
                LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                if (strongSelf->_cancelled) {
                    return;
                }
                source.assetName = name;
                strongSelf->_assetField.text = name;
                [strongSelf finishSavingSource:source];
            }]];
        }
        [sheet addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"取消") style:LCATGlassAlertActionStyleCancel handler:nil]];
        sheet.popoverPresentationController.sourceView = strongSelf.tableView;
        sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(strongSelf.tableView.bounds), CGRectGetMidY(strongSelf.tableView.bounds), 1, 1);
        [strongSelf presentViewController:sheet animated:YES completion:nil];
    }];
}
- (void)matchSHAAndFinishSaving:(LCUpdaterTweakSource *)source {
    (void)source;
    _matchingSHA = YES;
    self.navigationItem.rightBarButtonItem.enabled = NO;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] autoMatchSHAForItem:_item completion:^(BOOL success, NSString *message) {
        LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // 1.5.16: cancelled/dismissed while the SHA was being matched. The
        // source is already saved at this point, so there is nothing to
        // undo — just do not dismiss again or show an alert over the
        // caller's page.
        if (strongSelf->_cancelled) {
            return;
        }
        strongSelf->_matchingSHA = NO;
        strongSelf.navigationItem.rightBarButtonItem.enabled = YES;
        [strongSelf.tableView reloadData];
        if (!success) {
            // The source is saved; only the SHA match failed. Tell the
            // user, then dismiss — the re-check may still report an
            // update until the file is reinstalled once.
            LCATGlassAlertController *alert = [LCATGlassAlertController alertControllerWithTitle:LCLocalized(@"匹配 SHA 失败")
                                                                           message:message
                                                                    preferredStyle:LCATGlassAlertStyleAlert];
            [alert addAction:[LCATGlassAlertAction actionWithTitle:LCLocalized(@"好") style:LCATGlassAlertActionStyleDefault handler:^(__unused LCATGlassAlertAction *action) {
                [weakSelf dismissAndNotifySaved];
            }]];
            [strongSelf presentViewController:alert animated:YES completion:nil];
            return;
        }
        [strongSelf dismissAndNotifySaved];
    }];
}
@end
