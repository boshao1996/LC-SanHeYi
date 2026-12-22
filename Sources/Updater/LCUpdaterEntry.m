// LCAppUpdater — floating-button preference and legacy cleanup.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterEntry.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterModel.h"
#import <UIKit/UIKit.h>

NSString * const LCUpdaterShowFloatingButtonDefaultsKey = @"LCAppUpdaterShowFloatingButton";

static NSString * const LCUpdaterLegacyEntryBundleIdentifier = @"com.lcappupdater.entry";
static NSString * const LCUpdaterLegacyEntryFolderName = @"LCAppUpdater.app";
static NSString * const LCUpdaterLegacyEntryDataUUID = @"LCAppUpdaterData";

static BOOL LCUpdaterIsLegacyEntryIdentifier(id value) {
    NSString *text = LCSafeString(value);
    if (text.length == 0) {
        return NO;
    }
    if ([text caseInsensitiveCompare:LCUpdaterLegacyEntryBundleIdentifier] == NSOrderedSame) {
        return YES;
    }
    if ([text caseInsensitiveCompare:LCUpdaterLegacyEntryFolderName] == NSOrderedSame) {
        return YES;
    }
    NSString *last = text.lastPathComponent;
    return last.length && [last caseInsensitiveCompare:LCUpdaterLegacyEntryFolderName] == NSOrderedSame;
}

void LCUpdaterClearLegacyFloatingButtonPreference(void) {
    // Delete the stale key so no old NO can ever take effect again.
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:LCUpdaterShowFloatingButtonDefaultsKey];
}

void LCUpdaterRemoveLegacyEntryApp(void) {
    NSString *home = LCUpdaterHomePath();
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundlePath = [[home stringByAppendingPathComponent:@"Documents/Applications"]
        stringByAppendingPathComponent:LCUpdaterLegacyEntryFolderName];
    NSString *dataPath = [[home stringByAppendingPathComponent:@"Documents/Data/Application"]
        stringByAppendingPathComponent:LCUpdaterLegacyEntryDataUUID];
    [fm removeItemAtPath:bundlePath error:nil];
    [fm removeItemAtPath:dataPath error:nil];
}

void LCUpdaterClearStaleEntrySelection(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (LCUpdaterIsLegacyEntryIdentifier([defaults stringForKey:@"selected"])) {
        [defaults removeObjectForKey:@"selected"];
        [defaults removeObjectForKey:@"selectedContainer"];
        [defaults removeObjectForKey:@"launchAppUrlScheme"];
    }
}
