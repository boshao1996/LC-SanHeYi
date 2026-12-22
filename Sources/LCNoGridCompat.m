// Compatibility shims:
//   - LCStrengthenConflictDetected  (old-plugin conflict gate)
//   - LCStrengthenCurrentVersion    (settings page version label)

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

#ifndef LCSTRENGTHEN_VERSION
#define LCSTRENGTHEN_VERSION "3.5"
#endif

static NSString *LCNoGridSelfPath(void) {
    Dl_info info;
    if (dladdr((const void *)&LCNoGridSelfPath, &info) && info.dli_fname) {
        return [NSString stringWithUTF8String:info.dli_fname];
    }
    return nil;
}

// Detect standalone copies of the three merged modules (and the older
// LCGridLayout / LCSwitcher / LCStrengthen dylibs) loaded alongside this
// build. Same class names and hooks in two images recurse and crash
// LiveContainer on launch, so every module entry gates on this.
static NSArray<NSString *> *LCConflictImagePaths(void) {
    static NSArray<NSString *> *cached;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        NSString *selfPath = LCNoGridSelfPath();
        NSArray<NSString *> *needles = @[@"lcappupdater", @"lcfloatingmenu",
            @"lcanimetheme", @"lcgridlayout", @"lcswitcher", @"lcstrengthen"];
        uint32_t count = _dyld_image_count();
        for (uint32_t i = 0; i < count; i++) {
            const char *name = _dyld_get_image_name(i);
            if (!name) continue;
            NSString *path = [NSString stringWithUTF8String:name];
            if (!path.length) continue;
            if (selfPath && [path isEqualToString:selfPath]) continue;
            NSString *lower = path.lastPathComponent.lowercaseString;
            // Our own image is LC-SanHeYi*.dylib; never match it even if
            // renamed copies of the merged modules sit next to it.
            if ([lower hasPrefix:@"lc-sanheyi"]) continue;
            for (NSString *needle in needles) {
                if ([lower containsString:needle]) { [paths addObject:path]; break; }
            }
        }
        cached = [paths copy];
    });
    return cached;
}

BOOL LCStrengthenConflictDetected(void) {
    return LCConflictImagePaths().count > 0;
}

static BOOL LCConflictIsHostUI(void) {
    Class defaults = NSUserDefaults.class;
    SEL liveSel = NSSelectorFromString(@"isLiveProcess");
    if (![defaults respondsToSelector:liveSel]) return NO;
    if (((BOOL (*)(id, SEL))objc_msgSend)(defaults, liveSel)) return NO;
    SEL guestSel = NSSelectorFromString(@"lcGuestAppId");
    if ([defaults respondsToSelector:guestSel] &&
        ((id (*)(id, SEL))objc_msgSend)(defaults, guestSel)) return NO;
    SEL sideSel = NSSelectorFromString(@"isSideStore");
    if ([defaults respondsToSelector:sideSel] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(defaults, sideSel)) return NO;
    return YES;
}

static void LCConflictPresentAlert(NSInteger attempt) {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) { window = w; break; }
        }
        if (window) break;
    }
    UIViewController *root = window.rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    if (!root) {
        if (attempt < 20) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ LCConflictPresentAlert(attempt + 1); });
        }
        return;
    }
    NSArray<NSString *> *paths = LCConflictImagePaths();
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *path in paths) [names addObject:path.lastPathComponent];
    NSString *message = [NSString stringWithFormat:
        @"检测到旧插件与 LC三合一 同时加载（%@），本版已停用全部功能防闪退。点「清理旧插件」删除旧 dylib 后，到 Tweaks 点签名并完全退出重开 LC。",
        [names componentsJoinedByString:@"、"]];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"旧插件冲突"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"清理旧插件"
        style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
            NSFileManager *fm = NSFileManager.defaultManager;
            NSMutableArray<NSString *> *failed = [NSMutableArray array];
            for (NSString *path in paths) {
                if (![fm removeItemAtPath:path error:nil]) [failed addObject:path.lastPathComponent];
            }
            NSString *result = failed.count
                ? [NSString stringWithFormat:@"%@ 删除失败，请到 Tweaks 手动删除后签名、完全退出重开 LC。",
                   [failed componentsJoinedByString:@"、"]]
                : @"旧插件已删除。请到 Tweaks 点签名，然后完全退出重开 LC。";
            UIAlertController *done = [UIAlertController alertControllerWithTitle:@"清理旧插件"
                message:result preferredStyle:UIAlertControllerStyleAlert];
            [done addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
            [root presentViewController:done animated:YES completion:nil];
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"稍后手动处理" style:UIAlertActionStyleCancel handler:nil]];
    [root presentViewController:alert animated:YES completion:nil];
}

__attribute__((constructor))
static void LCConflictGateInit(void) {
    if (!LCStrengthenConflictDetected()) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!LCConflictIsHostUI()) return;
        LCConflictPresentAlert(0);
    });
}

NSString *LCStrengthenCurrentVersion(void) {
    return @LCSTRENGTHEN_VERSION;
}

