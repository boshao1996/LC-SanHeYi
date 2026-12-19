#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, LCUpdaterSourceDecodeResult) {
    LCUpdaterSourceDecodePlaintext = 0,
    LCUpdaterSourceDecodeDecrypted,
    LCUpdaterSourceDecodeYSignRefetch,
    LCUpdaterSourceDecodeError,
};
/// Built-in 128 KB keystream; the only keystream used for decoding.
NSData *LCUpdaterBundledKeystream(void);
/// YES when the response is the appstore_v2 rejection token some
/// encrypted-source servers return to unrecognized clients. Callers
/// may retry once with a compatible User-Agent; the token itself is
/// never decryptable.
BOOL LCUpdaterSourceDataIsAppstoreV2Rejection(NSData * _Nullable data);
/// Decode a source response with the given keystream (callers pass the
/// built-in keystream). On YSignRefetch, outRefetchURL has signature
/// params stripped. Errors are localized user-facing messages.
LCUpdaterSourceDecodeResult LCUpdaterDecodeSourceData(NSData *data, NSURL *url,
    NSData * _Nullable keystream, NSData * _Nullable * _Nullable outData,
    NSURL * _Nullable * _Nullable outRefetchURL, NSString * _Nullable * _Nullable outError);
NS_ASSUME_NONNULL_END
