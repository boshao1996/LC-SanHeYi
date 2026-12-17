// Compatibility shims:
//   - LCStrengthenConflictDetected  (old-plugin conflict gate)
//   - LCStrengthenCurrentVersion    (settings page version label)

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

#ifndef LCSTRENGTHEN_VERSION
#define LCSTRENGTHEN_VERSION "3.2"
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

