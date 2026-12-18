// LCAppUpdater — strict Mach-O dylib validation, Foundation only.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// YES when `data` is a thin arm64 MH_DYLIB or a fat binary containing an
/// in-bounds arm64 MH_DYLIB slice. HTML/JSON and other Mach-O types return NO.
BOOL LCUpdaterDataIsMachODylib(NSData *data);

/// Upstream 1.5.19 signing verification (adapted): YES when every arm64
/// slice carries an in-bounds LC_CODE_SIGNATURE command with a non-empty
/// signature blob. A signer reporting success without leaving a signature
/// must not be mistaken for a signed dylib.
BOOL LCUpdaterDataHasCodeSignature(NSData *data);

NS_ASSUME_NONNULL_END
