#import "LCATZipArchive.h"
#import "LCATCommon.h"
#import <zlib.h>

NSErrorDomain const LCATZipErrorDomain = @"com.lcanimetheme.zip";

static NSError *LCATZipMakeError(LCATZipErrorCode code, NSString *msg) {
    return [NSError errorWithDomain:LCATZipErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: msg ?: @"ZIP error"}];
}

static inline uint16_t LCATReadU16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}
static inline uint32_t LCATReadU32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static inline void LCATAppendU16(NSMutableData *d, uint16_t v) {
    uint8_t b[2] = { (uint8_t)(v & 0xFF), (uint8_t)((v >> 8) & 0xFF) };
    [d appendBytes:b length:2];
}
static inline void LCATAppendU32(NSMutableData *d, uint32_t v) {
    uint8_t b[4] = {
        (uint8_t)(v & 0xFF), (uint8_t)((v >> 8) & 0xFF),
        (uint8_t)((v >> 16) & 0xFF), (uint8_t)((v >> 24) & 0xFF)
    };
    [d appendBytes:b length:4];
}

static NSData *LCATDeflateRaw(NSData *input, BOOL *didCompressOut) {
    if (didCompressOut) *didCompressOut = NO;
    if (input.length == 0) return [NSData data];

    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    if (deflateInit2(&strm, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
        return nil;
    }

    NSMutableData *output = [NSMutableData dataWithLength:MAX((NSUInteger)64, input.length / 2)];
    strm.next_in = (Bytef *)input.bytes;
    strm.avail_in = (uInt)input.length;

    int status = Z_OK;
    while (status == Z_OK) {
        if (strm.total_out >= output.length) {
            [output increaseLengthBy:MAX((NSUInteger)16384, input.length / 4)];
        }
        strm.next_out = (Bytef *)output.mutableBytes + strm.total_out;
        strm.avail_out = (uInt)(output.length - strm.total_out);
        status = deflate(&strm, Z_FINISH);
    }
    deflateEnd(&strm);
    if (status != Z_STREAM_END) return nil;
    output.length = strm.total_out;
    if (didCompressOut) *didCompressOut = YES;
    return output;
}

static NSData *LCATInflateRaw(const uint8_t *src, size_t srcLen, uint64_t expectedMaxLen, NSError **error) {
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    if (inflateInit2(&strm, -MAX_WBITS) != Z_OK) {
        if (error) *error = LCATZipMakeError(LCATZipErrorDecompressionFailed, @"zlib inflateInit2 failed");
        return nil;
    }

    strm.next_in = (Bytef *)src;
    strm.avail_in = (uInt)srcLen;

    NSMutableData *output = [NSMutableData data];
    uint8_t chunk[32768];
    int ret = Z_OK;
    while (ret != Z_STREAM_END) {
        strm.next_out = chunk;
        strm.avail_out = sizeof(chunk);
        ret = inflate(&strm, Z_NO_FLUSH);
        if (ret != Z_OK && ret != Z_STREAM_END) {
            inflateEnd(&strm);
            if (error) *error = LCATZipMakeError(LCATZipErrorDecompressionFailed, @"Corrupt deflate stream in theme pack");
            return nil;
        }
        size_t produced = sizeof(chunk) - strm.avail_out;
        if (output.length + produced > expectedMaxLen) {
            inflateEnd(&strm);
            if (error) *error = LCATZipMakeError(LCATZipErrorSizeLimitExceeded, @"Theme pack entry exceeded safe size limit (possible ZIP bomb)");
            return nil;
        }
        if (produced > 0) [output appendBytes:chunk length:produced];
        if (ret == Z_OK && strm.avail_in == 0 && produced == 0) {
            inflateEnd(&strm);
            if (error) *error = LCATZipMakeError(LCATZipErrorDecompressionFailed, @"Truncated deflate stream");
            return nil;
        }
    }
    inflateEnd(&strm);
    return output;
}

@implementation LCATZipLimits
+ (instancetype)defaultThemePackLimits {
    LCATZipLimits *limits = [LCATZipLimits new];
    limits.maxEntries = 200;
    limits.maxSingleFileBytes = 50ULL * 1024ULL * 1024ULL;
    limits.maxTotalUncompressedBytes = 150ULL * 1024ULL * 1024ULL;
    limits.enforceThemePackExtensionAllowlist = YES;
    return limits;
}
@end

@implementation LCATZipArchive

+ (BOOL)createZipAtURL:(NSURL *)zipURL
          fromEntries:(NSDictionary<NSString *, NSData *> *)entries
                error:(NSError **)error {
    if (!zipURL || ![entries isKindOfClass:NSDictionary.class]) {
        if (error) *error = LCATZipMakeError(LCATZipErrorInvalidFormat, @"Invalid zip arguments");
        return NO;
    }
    NSMutableData *archive = [NSMutableData data];
    NSMutableData *centralDir = [NSMutableData data];
    NSArray<NSString *> *sortedNames = [entries.allKeys sortedArrayUsingSelector:@selector(compare:)];
    uint16_t entryCount = 0;

    for (NSString *name in sortedNames) {
        if (!LCATIsSafeRelativePath(name)) {
            if (error) *error = LCATZipMakeError(LCATZipErrorUnsafePath, [NSString stringWithFormat:@"Unsafe entry path: %@", name]);
            return NO;
        }
        NSData *raw = entries[name];
        if (![raw isKindOfClass:NSData.class]) continue;
        NSData *nameData = [name dataUsingEncoding:NSUTF8StringEncoding];
        if (!nameData || nameData.length > 0xFFFF) continue;

        uint32_t crc = (uint32_t)crc32(0L, Z_NULL, 0);
        if (raw.length > 0) {
            crc = (uint32_t)crc32(crc, (const Bytef *)raw.bytes, (uInt)raw.length);
        }

        // Skip deflate for already-compressed media formats to save CPU
        NSString *ext = name.pathExtension.lowercaseString;
        BOOL skipDeflate = [@[@"jpg", @"jpeg", @"png", @"heic", @"mp4", @"mov", @"mp3", @"aac", @"m4a"] containsObject:ext] || raw.length < 64;
        uint16_t method = 0;
        NSData *payload = raw;
        if (!skipDeflate) {
            BOOL ok = NO;
            NSData *deflated = LCATDeflateRaw(raw, &ok);
            if (ok && deflated && deflated.length < raw.length) {
                method = 8;
                payload = deflated;
            }
        }

        uint32_t localOffset = (uint32_t)archive.length;
        // Local File Header
        LCATAppendU32(archive, 0x04034B50);
        LCATAppendU16(archive, 20); // version needed
        LCATAppendU16(archive, 0x0800); // UTF-8 flag
        LCATAppendU16(archive, method);
        LCATAppendU16(archive, 0); // mod time
        LCATAppendU16(archive, 0); // mod date
        LCATAppendU32(archive, crc);
        LCATAppendU32(archive, (uint32_t)payload.length);
        LCATAppendU32(archive, (uint32_t)raw.length);
        LCATAppendU16(archive, (uint16_t)nameData.length);
        LCATAppendU16(archive, 0); // extra len
        [archive appendData:nameData];
        [archive appendData:payload];

        // Central Directory Header
        LCATAppendU32(centralDir, 0x02014B50);
        LCATAppendU16(centralDir, 20);
        LCATAppendU16(centralDir, 20);
        LCATAppendU16(centralDir, 0x0800);
        LCATAppendU16(centralDir, method);
        LCATAppendU16(centralDir, 0);
        LCATAppendU16(centralDir, 0);
        LCATAppendU32(centralDir, crc);
        LCATAppendU32(centralDir, (uint32_t)payload.length);
        LCATAppendU32(centralDir, (uint32_t)raw.length);
        LCATAppendU16(centralDir, (uint16_t)nameData.length);
        LCATAppendU16(centralDir, 0); // extra
        LCATAppendU16(centralDir, 0); // comment
        LCATAppendU16(centralDir, 0); // disk
        LCATAppendU16(centralDir, 0); // internal attrs
        LCATAppendU32(centralDir, 0); // external attrs
        LCATAppendU32(centralDir, localOffset);
        [centralDir appendData:nameData];

        entryCount++;
    }

    uint32_t cdOffset = (uint32_t)archive.length;
    uint32_t cdSize = (uint32_t)centralDir.length;
    [archive appendData:centralDir];

    // End of Central Directory Record
    LCATAppendU32(archive, 0x06054B50);
    LCATAppendU16(archive, 0);
    LCATAppendU16(archive, 0);
    LCATAppendU16(archive, entryCount);
    LCATAppendU16(archive, entryCount);
    LCATAppendU32(archive, cdSize);
    LCATAppendU32(archive, cdOffset);
    LCATAppendU16(archive, 0);

    NSError *writeErr = nil;
    if (![archive writeToURL:zipURL options:NSDataWritingAtomic error:&writeErr]) {
        if (error) *error = writeErr ?: LCATZipMakeError(LCATZipErrorIOFailed, @"Failed writing theme pack");
        return NO;
    }
    return YES;
}

+ (nullable NSDictionary<NSString *, NSData *> *)readEntriesFromZipAtURL:(NSURL *)zipURL
                                                                  limits:(LCATZipLimits *)limits
                                                                   error:(NSError **)error {
    if (!limits) limits = [LCATZipLimits defaultThemePackLimits];
    NSError *readErr = nil;
    NSData *data = [NSData dataWithContentsOfURL:zipURL options:NSDataReadingMappedIfSafe error:&readErr];
    if (!data || data.length < 22) {
        if (error) *error = readErr ?: LCATZipMakeError(LCATZipErrorInvalidFormat, @"主题包文件无效或为空");
        return nil;
    }
    if (data.length > limits.maxTotalUncompressedBytes) {
        if (error) *error = LCATZipMakeError(LCATZipErrorSizeLimitExceeded, @"主题包文件体积超出安全上限");
        return nil;
    }

    const uint8_t *bytes = (const uint8_t *)data.bytes;
    size_t len = data.length;

    // Locate End of Central Directory (scan backwards up to 65557 bytes)
    size_t maxBack = MIN(len, (size_t)65557);
    size_t eocdOffset = SIZE_MAX;
    for (size_t pos = len - 22; ; pos--) {
        if (LCATReadU32(bytes + pos) == 0x06054B50) {
            uint16_t commentLen = LCATReadU16(bytes + pos + 20);
            if (pos + 22 + commentLen == len) {
                eocdOffset = pos;
                break;
            }
        }
        if (pos == 0 || (len - pos) >= maxBack) break;
    }
    if (eocdOffset == SIZE_MAX) {
        if (error) *error = LCATZipMakeError(LCATZipErrorInvalidFormat, @"无效的 .lctheme 文件（未找到 ZIP 索引目录）");
        return nil;
    }

    uint16_t totalEntries = LCATReadU16(bytes + eocdOffset + 10);
    uint32_t cdSize = LCATReadU32(bytes + eocdOffset + 12);
    uint32_t cdOffset = LCATReadU32(bytes + eocdOffset + 16);

    if (totalEntries > limits.maxEntries) {
        if (error) *error = LCATZipMakeError(LCATZipErrorTooManyEntries, @"主题包包含过多文件，已拒绝导入");
        return nil;
    }
    if ((uint64_t)cdOffset + (uint64_t)cdSize > len) {
        if (error) *error = LCATZipMakeError(LCATZipErrorInvalidFormat, @"主题包索引损坏");
        return nil;
    }

    NSMutableDictionary<NSString *, NSData *> *result = [NSMutableDictionary dictionaryWithCapacity:totalEntries];
    uint64_t runningUncompressed = 0;
    size_t cursor = cdOffset;
    size_t cdEnd = cdOffset + cdSize;

    for (uint16_t i = 0; i < totalEntries; i++) {
        if (cursor + 46 > cdEnd || LCATReadU32(bytes + cursor) != 0x02014B50) {
            if (error) *error = LCATZipMakeError(LCATZipErrorInvalidFormat, @"主题包中央目录条目损坏");
            return nil;
        }
        uint16_t method = LCATReadU16(bytes + cursor + 10);
        uint32_t expectedCRC = LCATReadU32(bytes + cursor + 16);
        uint32_t compSize = LCATReadU32(bytes + cursor + 20);
        uint32_t uncompSize = LCATReadU32(bytes + cursor + 24);
        uint16_t nameLen = LCATReadU16(bytes + cursor + 28);
        uint16_t extraLen = LCATReadU16(bytes + cursor + 30);
        uint16_t commentLen = LCATReadU16(bytes + cursor + 32);
        uint32_t extAttrs = LCATReadU32(bytes + cursor + 38);
        uint32_t localHeaderOffset = LCATReadU32(bytes + cursor + 42);

        if (cursor + 46 + nameLen + extraLen + commentLen > cdEnd) {
            if (error) *error = LCATZipMakeError(LCATZipErrorInvalidFormat, @"主题包文件名越界");
            return nil;
        }
        NSString *entryName = [[NSString alloc] initWithBytes:bytes + cursor + 46 length:nameLen encoding:NSUTF8StringEncoding];
        cursor += 46 + nameLen + extraLen + commentLen;

        if (!entryName) {
            if (error) *error = LCATZipMakeError(LCATZipErrorUnsafePath, @"主题包包含非 UTF-8 路径");
            return nil;
        }
        // Ignore macOS metadata folders & explicit directory entries safely
        if ([entryName hasPrefix:@"__MACOSX/"] || [entryName.lastPathComponent isEqualToString:@".DS_Store"]) {
            continue;
        }
        if ([entryName hasSuffix:@"/"]) {
            continue;
        }
        // Reject UNIX symlinks (0120000 in upper 16 bits of external attributes)
        uint32_t unixMode = (extAttrs >> 16) & 0xF000;
        if (unixMode == 0xA000) {
            if (error) *error = LCATZipMakeError(LCATZipErrorUnsafePath, @"主题包不允许包含符号链接");
            return nil;
        }
        if (!LCATIsSafeRelativePath(entryName)) {
            if (error) *error = LCATZipMakeError(LCATZipErrorUnsafePath, [NSString stringWithFormat:@"检测到非法路径（防穿越保护）：%@", entryName]);
            return nil;
        }
        if (limits.enforceThemePackExtensionAllowlist && !LCATIsAllowedThemePackExtension(entryName.pathExtension)) {
            if (error) *error = LCATZipMakeError(LCATZipErrorDisallowedExtension, [NSString stringWithFormat:@"主题包包含不受支持或潜在可执行文件类型：%@", entryName]);
            return nil;
        }
        if (uncompSize > limits.maxSingleFileBytes || runningUncompressed + uncompSize > limits.maxTotalUncompressedBytes) {
            if (error) *error = LCATZipMakeError(LCATZipErrorSizeLimitExceeded, @"主题包解压后体积超过安全限制");
            return nil;
        }
        if ((uint64_t)localHeaderOffset + 30 > len || LCATReadU32(bytes + localHeaderOffset) != 0x04034B50) {
            if (error) *error = LCATZipMakeError(LCATZipErrorInvalidFormat, @"本地文件头损坏");
            return nil;
        }
        uint16_t localNameLen = LCATReadU16(bytes + localHeaderOffset + 26);
        uint16_t localExtraLen = LCATReadU16(bytes + localHeaderOffset + 28);
        uint64_t dataOffset = (uint64_t)localHeaderOffset + 30 + localNameLen + localExtraLen;
        if (dataOffset + compSize > len) {
            if (error) *error = LCATZipMakeError(LCATZipErrorInvalidFormat, @"压缩数据越界");
            return nil;
        }

        NSData *entryData = nil;
        if (method == 0) {
            if (compSize != uncompSize) {
                if (error) *error = LCATZipMakeError(LCATZipErrorInvalidFormat, @"未压缩条目长度不匹配");
                return nil;
            }
            entryData = [NSData dataWithBytes:bytes + dataOffset length:compSize];
        } else if (method == 8) {
            uint64_t remainingBudget = MIN(limits.maxSingleFileBytes, limits.maxTotalUncompressedBytes - runningUncompressed);
            entryData = LCATInflateRaw(bytes + dataOffset, compSize, remainingBudget, error);
            if (!entryData) return nil;
        } else {
            if (error) *error = LCATZipMakeError(LCATZipErrorDecompressionFailed, [NSString stringWithFormat:@"不支持的压缩算法 (%u)", method]);
            return nil;
        }

        uint32_t actualCRC = (uint32_t)crc32(0L, Z_NULL, 0);
        if (entryData.length > 0) {
            actualCRC = (uint32_t)crc32(actualCRC, (const Bytef *)entryData.bytes, (uInt)entryData.length);
        }
        if (actualCRC != expectedCRC) {
            if (error) *error = LCATZipMakeError(LCATZipErrorCRCMismatch, [NSString stringWithFormat:@"文件校验失败（CRC32 不匹配）：%@", entryName]);
            return nil;
        }

        runningUncompressed += entryData.length;
        if (runningUncompressed > limits.maxTotalUncompressedBytes) {
            if (error) *error = LCATZipMakeError(LCATZipErrorSizeLimitExceeded, @"主题包总解压大小超限");
            return nil;
        }
        result[entryName] = entryData;
    }

    return result;
}

+ (BOOL)extractZipAtURL:(NSURL *)zipURL
          toDirectoryURL:(NSURL *)destDir
                  limits:(LCATZipLimits *)limits
                   error:(NSError **)error {
    NSDictionary<NSString *, NSData *> *entries = [self readEntriesFromZipAtURL:zipURL limits:limits error:error];
    if (!entries) return NO;

    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *dirErr = nil;
    if (![fm createDirectoryAtURL:destDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        if (error) *error = dirErr ?: LCATZipMakeError(LCATZipErrorIOFailed, @"无法创建主题目录");
        return NO;
    }

    NSString *canonicalRoot = destDir.URLByStandardizingPath.path;
    for (NSString *relPath in entries) {
        NSURL *target = [destDir URLByAppendingPathComponent:relPath].URLByStandardizingPath;
        if (![target.path hasPrefix:[canonicalRoot stringByAppendingString:@"/"]]) {
            if (error) *error = LCATZipMakeError(LCATZipErrorUnsafePath, @"输出路径逃逸保护触发");
            return NO;
        }
        [fm createDirectoryAtURL:target.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        NSError *wErr = nil;
        if (![entries[relPath] writeToURL:target options:NSDataWritingAtomic error:&wErr]) {
            if (error) *error = wErr ?: LCATZipMakeError(LCATZipErrorIOFailed, @"写入主题资源失败");
            return NO;
        }
    }
    return YES;
}

@end
