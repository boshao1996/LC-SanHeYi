// LCStrengthen NoGrid compatibility shims.
//
// The upstream build links the icon-grid module (LCGridKit.m, LG*), which
// also provided three symbols the switcher/updater modules rely on:
//   - LCStrengthenConflictDetected  (old-plugin conflict gate)
//   - LCStrengthenCurrentVersion    (settings page version label)
//   - LCStrengthenCheckForUpdate    (settings page update button)
// This build removes the grid module entirely, so those symbols are
// provided here instead. Self-update is intentionally disabled: the
// upstream update channel would reinstall the grid build.

#import <Foundation/Foundation.h>
#import "LCATGlassAlert.h"
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

#ifndef LCSTRENGTHEN_VERSION
#define LCSTRENGTHEN_VERSION "2.5"
#endif

static NSString *LCNoGridSelfPath(void) {
    Dl_info info;
    if (dladdr((const void *)&LCNoGridSelfPath, &info) && info.dli_fname) {
        return [NSString stringWithUTF8String:info.dli_fname];
    }
    return nil;
}

// Detect a second copy of the switcher hooks: the standalone
// LCGridLayout / LCSwitcher dylibs, or the original (grid) LCStrengthen
// dylib installed alongside this NoGrid build. Same class names and hooks
// in two images recurse and crash LiveContainer on launch, so callers
// disable themselves when this returns YES.
BOOL LCStrengthenConflictDetected(void) {
    NSString *selfPath = LCNoGridSelfPath();
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        NSString *path = [NSString stringWithUTF8String:name];
        if (!path.length) continue;
        if (selfPath && [path isEqualToString:selfPath]) continue;
        NSString *lower = path.lastPathComponent.lowercaseString;
        if ([lower containsString:@"lcgridlayout"] ||
            [lower containsString:@"lcswitcher"] ||
            [lower containsString:@"lcstrengthen"]) {
            return YES;
        }
    }
    return NO;
}

NSString *LCStrengthenCurrentVersion(void) {
    return @LCSTRENGTHEN_VERSION;
}

void LCStrengthenCheckForUpdate(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:@"LCStrengthenUpdateCheckDidEnd" object:nil];

        UIWindow *window = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
                if (candidate.isKeyWindow) { window = candidate; break; }
            }
            if (window) break;
        }
        UIViewController *presenter = window.rootViewController;
        while (presenter.presentedViewController) {
            presenter = presenter.presentedViewController;
        }
        if (!presenter) return;

        LCATGlassAlertController *alert =
            [LCATGlassAlertController alertControllerWithTitle:@"无网格版"
                                                message:@"更新源：\nboshao1996/LC-SanHeYi\n\n有新版时在设置里点「检查 LC三合一 更新」即可下载。"
                                         preferredStyle:LCATGlassAlertStyleAlert];
        [alert addAction:[LCATGlassAlertAction actionWithTitle:@"好"
                                                  style:LCATGlassAlertActionStyleDefault
                                                handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
    });
}
