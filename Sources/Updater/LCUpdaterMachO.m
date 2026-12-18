// LCAppUpdater — strict Mach-O dylib validation, Foundation only.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterMachO.h"
#import <string.h>

static const uint32_t kMHMagic64 = 0xfeedfacf;
static const uint32_t kMHCigam64 = 0xcffaedfe;
static const uint32_t kFatMagic = 0xcafebabe;
static const uint32_t kFatCigam = 0xbebafeca;
static const uint32_t kFatMagic64 = 0xcafebabf;
static const uint32_t kFatCigam64 = 0xbfbafeca;
static const uint32_t kMHDylib = 6;
static const uint32_t kCPUTypeARM64 = 0x0100000c;
static const uint32_t kLCCodeSignature = 0x1d;

static BOOL LCReadU32(const unsigned char *bytes, NSUInteger length, NSUInteger offset, BOOL swap, uint32_t *out) {
    if (!bytes || !out || offset > length || length - offset < 4) {
        return NO;
    }
    uint32_t value = 0;
    memcpy(&value, bytes + offset, sizeof(value));
    if (swap) {
        value = ((value & 0xff000000) >> 24) |
                ((value & 0x00ff0000) >> 8) |
                ((value & 0x0000ff00) << 8) |
                ((value & 0x000000ff) << 24);
    }
    *out = value;
    return YES;
}

static BOOL LCReadU64(const unsigned char *bytes, NSUInteger length, NSUInteger offset, BOOL swap, uint64_t *out) {
    uint32_t hi = 0;
    uint32_t lo = 0;
    if (!LCReadU32(bytes, length, offset, swap, &hi) ||
        !LCReadU32(bytes, length, offset + 4, swap, &lo)) {
        return NO;
    }
    *out = ((uint64_t)hi << 32) | lo;
    return YES;
}

static BOOL LCDataLooksLikeArm64DylibSlice(const unsigned char *bytes, NSUInteger length) {
    if (!bytes || length < 32) {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    BOOL swap = NO;
    if (magic == kMHMagic64) {
        swap = NO;
    } else if (magic == kMHCigam64) {
        swap = YES;
    } else {
        return NO;
    }
    uint32_t cputype = 0;
    uint32_t filetype = 0;
    if (!LCReadU32(bytes, length, 4, swap, &cputype) ||
        !LCReadU32(bytes, length, 12, swap, &filetype)) {
        return NO;
    }
    return cputype == kCPUTypeARM64 && filetype == kMHDylib;
}

static BOOL LCDataLooksLikeThinArm64Dylib(NSData *data) {
    return LCDataLooksLikeArm64DylibSlice((const unsigned char *)data.bytes, data.length);
}

static BOOL LCDataLooksLikeFatArm64Dylib(NSData *data, uint32_t magic) {
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSUInteger length = data.length;
    BOOL swap = (magic == kFatCigam || magic == kFatCigam64);
    BOOL isFat64 = (magic == kFatMagic64 || magic == kFatCigam64);
    uint32_t count = 0;
    if (!LCReadU32(bytes, length, 4, swap, &count) || count == 0 || count > 16) {
        return NO;
    }
    NSUInteger archSize = isFat64 ? 32 : 20;
    for (uint32_t i = 0; i < count; i++) {
        NSUInteger offset = 8 + (NSUInteger)i * archSize;
        uint32_t cputype = 0;
        uint64_t sliceOffset = 0;
        uint64_t sliceSize = 0;
        if (!LCReadU32(bytes, length, offset, swap, &cputype)) {
            return NO;
        }
        if (isFat64) {
            if (!LCReadU64(bytes, length, offset + 8, swap, &sliceOffset) ||
                !LCReadU64(bytes, length, offset + 16, swap, &sliceSize)) {
                return NO;
            }
        } else {
            uint32_t offset32 = 0;
            uint32_t size32 = 0;
            if (!LCReadU32(bytes, length, offset + 8, swap, &offset32) ||
                !LCReadU32(bytes, length, offset + 12, swap, &size32)) {
                return NO;
            }
            sliceOffset = offset32;
            sliceSize = size32;
        }
        if (cputype != kCPUTypeARM64 || sliceSize < 32 ||
            sliceOffset > length || sliceSize > (uint64_t)(length - (NSUInteger)sliceOffset)) {
            continue;
        }
        if (LCDataLooksLikeArm64DylibSlice(bytes + (NSUInteger)sliceOffset, (NSUInteger)sliceSize)) {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterDataIsMachODylib(NSData *data) {
    if (![data isKindOfClass:[NSData class]] || data.length < 32 || data.length > 32 * 1024 * 1024) {
        return NO;
    }
    const unsigned char *bytes = data.bytes;
    if (bytes[0] == '<' || bytes[0] == '{' || bytes[0] == '[') {
        return NO;
    }
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    if (magic == kFatMagic || magic == kFatCigam || magic == kFatMagic64 || magic == kFatCigam64) {
        return LCDataLooksLikeFatArm64Dylib(data, magic);
    }
    if (magic == kMHMagic64 || magic == kMHCigam64) {
        return LCDataLooksLikeThinArm64Dylib(data);
    }
    return NO;
}

static BOOL LCSliceHasCodeSignature(const unsigned char *bytes, NSUInteger length) {
    if (!bytes || length < 32) return NO;
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    BOOL swap = (magic == kMHCigam64);
    if (magic != kMHMagic64 && !swap) return NO;
    uint32_t cputype = 0, ncmds = 0, sizeofcmds = 0;
    if (!LCReadU32(bytes, length, 4, swap, &cputype) ||
        !LCReadU32(bytes, length, 16, swap, &ncmds) ||
        !LCReadU32(bytes, length, 20, swap, &sizeofcmds) ||
        cputype != kCPUTypeARM64 || ncmds == 0 || ncmds > 65536 ||
        sizeofcmds < 8 || sizeofcmds > 16 * 1024 * 1024 ||
        (uint64_t)sizeofcmds > (uint64_t)length - 32) {
        return NO;
    }
    BOOL found = NO;
    uint32_t offset = 32;
    uint32_t end = 32 + sizeofcmds;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (offset > end || end - offset < 8) return NO;
        uint32_t cmd = 0, cmdsize = 0;
        if (!LCReadU32(bytes, length, offset, swap, &cmd) ||
            !LCReadU32(bytes, length, offset + 4, swap, &cmdsize) ||
            cmdsize < 8 || (cmdsize & 3u) != 0 || cmdsize > end - offset) {
            return NO;
        }
        if (cmd == kLCCodeSignature) {
            if (found || cmdsize < 16) return NO;
            uint32_t dataOffset = 0, dataSize = 0;
            if (!LCReadU32(bytes, length, offset + 8, swap, &dataOffset) ||
                !LCReadU32(bytes, length, offset + 12, swap, &dataSize) ||
                dataOffset < 32 || dataSize == 0 ||
                (uint64_t)dataOffset + (uint64_t)dataSize > (uint64_t)length) {
                return NO;
            }
            found = YES;
        }
        offset += cmdsize;
    }
    return found && offset == end;
}

BOOL LCUpdaterDataHasCodeSignature(NSData *data) {
    if (!LCUpdaterDataIsMachODylib(data)) return NO;
    const unsigned char *bytes = data.bytes;
    NSUInteger length = data.length;
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    if (magic == kMHMagic64 || magic == kMHCigam64) {
        return LCSliceHasCodeSignature(bytes, length);
    }
    BOOL swap = (magic == kFatCigam || magic == kFatCigam64);
    BOOL isFat64 = (magic == kFatMagic64 || magic == kFatCigam64);
    uint32_t count = 0;
    if (!LCReadU32(bytes, length, 4, swap, &count) || count == 0 || count > 16) return NO;
    NSUInteger archSize = isFat64 ? 32 : 20;
    BOOL sawArm64 = NO;
    for (uint32_t i = 0; i < count; i++) {
        NSUInteger offset = 8 + (NSUInteger)i * archSize;
        uint32_t cputype = 0;
        uint64_t sliceOffset = 0, sliceSize = 0;
        if (!LCReadU32(bytes, length, offset, swap, &cputype)) return NO;
        if (isFat64) {
            if (!LCReadU64(bytes, length, offset + 8, swap, &sliceOffset) ||
                !LCReadU64(bytes, length, offset + 16, swap, &sliceSize)) return NO;
        } else {
            uint32_t o32 = 0, s32 = 0;
            if (!LCReadU32(bytes, length, offset + 8, swap, &o32) ||
                !LCReadU32(bytes, length, offset + 12, swap, &s32)) return NO;
            sliceOffset = o32; sliceSize = s32;
        }
        if (cputype != kCPUTypeARM64) continue;
        if (sliceSize < 32 || sliceOffset > length ||
            sliceSize > (uint64_t)(length - (NSUInteger)sliceOffset)) return NO;
        sawArm64 = YES;
        if (!LCSliceHasCodeSignature(bytes + (NSUInteger)sliceOffset, (NSUInteger)sliceSize)) return NO;
    }
    return sawArm64;
}
