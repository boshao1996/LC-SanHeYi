// LCAppUpdater — floating-button preference and legacy cleanup.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterShowFloatingButtonDefaultsKey; // LCAppUpdaterShowFloatingButton

#ifdef __cplusplus
extern "C" {
#endif

/// Delete the old virtual Apps-list entry and its data container.
void LCUpdaterRemoveLegacyEntryApp(void);

/// If a previous launch left `selected` pointing at our entry, clear it.
void LCUpdaterClearStaleEntrySelection(void);

/// Deletes the stale pre-1.3.0 floating-button switch. The switch itself
/// was removed long ago; the key is still cleared so an old "off" cannot
/// confuse anything. The pill was removed entirely in 1.5.17.
void LCUpdaterClearLegacyFloatingButtonPreference(void);


#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
