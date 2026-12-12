#import "LCOrbitPluginUpdater.h"
#import "LCOrbitHost.h"
#import <CommonCrypto/CommonDigest.h>
#import <mach-o/loader.h>
#import <mach/machine.h>
#import <sys/stat.h>
#import <sys/fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <stdio.h>
#import <objc/message.h>
#import <dlfcn.h>

static BOOL URegular(NSString *p) {
    struct stat s;
    return p.length && lstat(p.fileSystemRepresentation,&s)==0 && S_ISREG(s.st_mode);
}
static NSError *UErr(NSInteger code,NSString *message) {
    return [NSError errorWithDomain:@"LCOrbit.PluginUpdate" code:code userInfo:@{NSLocalizedDescriptionKey:message}];
}
static BOOL UFail(NSError **error,NSInteger code,NSString *message) {
    if(error) *error=UErr(code,message);
    return NO;
}
static BOOL UBinaryIsPlugin(NSData *binary) {
    if(binary.length<sizeof(struct mach_header_64) || binary.length>16*1024*1024) return NO;
    const uint8_t *bytes=binary.bytes;
    const struct mach_header_64 *header=(const void *)bytes;
    if(header->magic!=MH_MAGIC_64 || header->cputype!=CPU_TYPE_ARM64 || header->filetype!=MH_DYLIB)
        return NO;
    NSUInteger offset=sizeof(*header);
    if(header->sizeofcmds>binary.length-offset || header->ncmds>10000) return NO;
    NSUInteger commandsEnd=offset+header->sizeofcmds;
    BOOL expectedInstallName=NO;
    for(uint32_t i=0;i<header->ncmds;i++) {
        if(offset+sizeof(struct load_command)>commandsEnd) return NO;
        const struct load_command *command=(const void *)(bytes+offset);
        if(command->cmdsize<sizeof(*command) || command->cmdsize>commandsEnd-offset) return NO;
        if(command->cmd==LC_ID_DYLIB) {
            if(command->cmdsize<sizeof(struct dylib_command)) return NO;
            const struct dylib_command *dylib=(const void *)command;
            NSUInteger pos=dylib->dylib.name.offset;
            if(pos>=command->cmdsize) return NO;
            const char *name=(const char *)command+pos;
            const char *end=memchr(name,0,command->cmdsize-pos);
            if(!end) return NO;
            expectedInstallName=strncmp(name,"@rpath/LC-SanHeYi",17)==0 &&
                strstr(name,".dylib")!=NULL;
        }
        offset+=command->cmdsize;
    }
    return expectedInstallName;
}
static BOOL UHasMatchingDigest(NSData *binary,NSString *digest) {
    if(![digest isKindOfClass:NSString.class] || digest.length!=71 ||
       ![digest hasPrefix:@"sha256:"]) return NO;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(binary.bytes,(CC_LONG)binary.length,hash);
    NSMutableString *hex=[NSMutableString stringWithCapacity:64];
    for(NSUInteger i=0;i<sizeof(hash);i++) [hex appendFormat:@"%02x",hash[i]];
    return [digest.lowercaseString isEqualToString:[@"sha256:" stringByAppendingString:hex]];
}
// Mirror LC's checkCodeSignature kernel verification when LC's executable
// does not export that symbol (release IPA binaries are frequently stripped).
// Only a single arm64 Mach-O dylib with a bounded code-signature load command
// is accepted. This does not bypass any trust check or grant new entitlements.
static BOOL UVerifyKernelSignature(NSString *path) {
    int fd=open(path.fileSystemRepresentation,O_RDONLY|O_CLOEXEC|O_NOFOLLOW);
    if(fd<0) return NO;
    BOOL valid=NO;
    NSMutableData *commands=nil;
    struct stat info;
    struct mach_header_64 header;
    if(fstat(fd,&info)!=0 || !S_ISREG(info.st_mode) || info.st_size<sizeof(header) ||
       pread(fd,&header,sizeof(header),0)!=sizeof(header) ||
       header.magic!=MH_MAGIC_64 || header.cputype!=CPU_TYPE_ARM64 ||
       header.filetype!=MH_DYLIB || header.ncmds>10000 ||
       header.sizeofcmds>(NSUInteger)info.st_size-sizeof(header)) goto finish;
    commands=[NSMutableData dataWithLength:header.sizeofcmds];
    if(pread(fd,commands.mutableBytes,header.sizeofcmds,sizeof(header))!=header.sizeofcmds) goto finish;
    const uint8_t *bytes=commands.bytes;
    NSUInteger offset=0;
    struct linkedit_data_command signature={0};
    for(uint32_t i=0;i<header.ncmds;i++) {
        if(offset+sizeof(struct load_command)>header.sizeofcmds) goto finish;
        const struct load_command *cmd=(const void *)(bytes+offset);
        if(cmd->cmdsize<sizeof(*cmd) || cmd->cmdsize>header.sizeofcmds-offset) goto finish;
        if(cmd->cmd==LC_CODE_SIGNATURE) {
            if(cmd->cmdsize<sizeof(signature)) goto finish;
            memcpy(&signature,cmd,sizeof(signature));
        }
        offset+=cmd->cmdsize;
    }
    if(!signature.datasize || signature.dataoff>(uint64_t)info.st_size ||
       signature.datasize>(uint64_t)info.st_size-signature.dataoff) goto finish;
    fsignatures_t siginfo={0};
    siginfo.fs_file_start=0;
    siginfo.fs_blob_start=(void *)(uintptr_t)signature.dataoff;
    siginfo.fs_blob_size=signature.datasize;
    if(fcntl(fd,F_ADDFILESIGS_RETURN,&siginfo)==-1) goto finish;
    char message[512]={0};
    fchecklv_t check={0};
    check.lv_error_message_size=sizeof(message);
    check.lv_error_message=message;
    check.lv_file_start=0;
    valid=fcntl(fd,F_CHECK_LV,&check)==0;
finish:
    close(fd);
    return valid;
}

static NSString *UInstalledDestination(NSString *directory) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *exact=[directory stringByAppendingPathComponent:@"LC-SanHeYi.dylib"];
    if(URegular(exact)) return exact;
    NSString *best=nil; NSDate *bestDate=nil;
    for(NSString *name in [fm contentsOfDirectoryAtPath:directory error:nil]?:@[]) {
        if(![name hasPrefix:@"LC-SanHeYi"] || ![name.lowercaseString hasSuffix:@".dylib"]) continue;
        NSString *path=[directory stringByAppendingPathComponent:name];
        if(!URegular(path)) continue;
        NSDate *date=[fm attributesOfItemAtPath:path error:nil][NSFileModificationDate];
        if(!best || (date && (!bestDate || [date compare:bestDate]==NSOrderedDescending))) {
            best=path; bestDate=date;
        }
    }
    return best;
}

// Accessed only on the main queue; signing has one completion owner.
static BOOL UAutomaticSigningInProgress=NO;
@implementation LCOrbitPluginUpdater
+ (BOOL)replacePluginData:(NSData *)binary expectedSHA256:(NSString *)digest
             destination:(NSString *)destination
                   error:(NSError **)error {
    if(!UBinaryIsPlugin(binary)) return UFail(error,1,@"下载的文件不是有效的 arm64 LC-SanHeYi 插件。");
    if(!UHasMatchingDigest(binary,digest)) return UFail(error,2,@"SHA-256 校验失败，已拒绝安装。");
    if(![destination.lastPathComponent hasPrefix:@"LC-SanHeYi"] ||
       ![destination.lastPathComponent.lowercaseString hasSuffix:@".dylib"] ||
       !URegular(destination)) return UFail(error,3,@"原插件不是预期的普通文件，未进行替换。");
    struct stat old;
    if(lstat(destination.fileSystemRepresentation,&old)!=0) return UFail(error,4,@"无法读取原插件信息。");
    NSFileManager *fm=NSFileManager.defaultManager;
    // Verify a staged file, then atomically replace the destination. Until
    // rename succeeds, the old dylib remains intact; no .bak is created.
    NSString *temporary=[destination stringByAppendingFormat:@".%@.tmp",NSUUID.UUID.UUIDString];
    if(![binary writeToFile:temporary options:NSDataWritingAtomic error:error]) {
        [fm removeItemAtPath:temporary error:nil];
        return NO;
    }
    BOOL prepared=chmod(temporary.fileSystemRepresentation,old.st_mode&0777)==0 &&
        URegular(temporary) && [fm attributesOfItemAtPath:temporary error:nil]!=nil &&
        UHasMatchingDigest([NSData dataWithContentsOfFile:temporary],digest);
    if(!prepared || rename(temporary.fileSystemRepresentation,destination.fileSystemRepresentation)!=0) {
        [fm removeItemAtPath:temporary error:nil];
        return UFail(error,6,@"替换插件失败，旧插件未被覆盖；备份已保留。");
    }
    return YES;
}
+ (BOOL)installDownloadedPlugin:(NSData *)binary expectedSHA256:(NSString *)digest error:(NSError **)error {
    if(![LCOrbitHost isHostUI]) return UFail(error,7,@"请在 LC 主界面的微珠设置中心更新插件。");
    const char *root=getenv("LC_HOME_PATH");
    if(!root || !root[0]) return UFail(error,8,@"无法找到 LC 私有插件目录，未进行替换。");
    NSString *home=[NSString stringWithUTF8String:root];
    NSString *directory=[home stringByAppendingPathComponent:@"Documents/Tweaks"];
    NSString *destination=UInstalledDestination(directory);
    // Only replace a plugin actually loaded from LC's own private Tweaks root.
    // Never tamper with a bundle, an assigned guest folder, or shared LC root.
    if(!URegular(destination)) return UFail(error,9,@"未在 LC 私有插件目录找到微珠，请通过原生 Tweaks 页面安装一次。");
    return [self replacePluginData:binary expectedSHA256:digest
                      destination:destination error:error];
}
+ (void)installDownloadedPluginAndSign:(NSData *)binary
                      expectedSHA256:(NSString *)digest
                           completion:(void (^)(BOOL,NSError *))completion {
    // Aligned with the v1 (LCSwitcher) installer: stage + sign first and
    // only rename a signed copy over the installed plugin; when automatic
    // signing is unavailable or fails, never refuse the update -- back
    // the old plugin up to Documents, place the new dylib in Tweaks and
    // report code 30 so the UI prompts for manual signing in LC's
    // Tweaks page (the v1 end state, same as a manual import).
    dispatch_async(dispatch_get_main_queue(), ^{
        if(UAutomaticSigningInProgress) {
            if(completion) completion(NO,UErr(10,@"已有插件更新正在签名，请勿重复安装。"));
            return;
        }
        if(![LCOrbitHost isHostUI]) {
            if(completion) completion(NO,UErr(7,@"仅 LC 主界面允许自动签名。"));
            return;
        }
        const char *root=getenv("LC_HOME_PATH");
        if(!root || !root[0]) {
            if(completion) completion(NO,UErr(8,@"无法找到 LC 私有插件目录。"));
            return;
        }
        NSString *destination=UInstalledDestination([[NSString stringWithUTF8String:root]
            stringByAppendingPathComponent:@"Documents/Tweaks"]);
        if(!URegular(destination) || !UBinaryIsPlugin(binary) ||
           !UHasMatchingDigest(binary,digest)) {
            if(completion) completion(NO,UErr(13,@"插件路径、二进制或 SHA-256 校验无效，旧插件未被修改。"));
            return;
        }
        struct stat info;
        if(lstat(destination.fileSystemRepresentation,&info)!=0 || !S_ISREG(info.st_mode)) {
            if(completion) completion(NO,UErr(13,@"原插件不是普通文件，未进行替换。"));
            return;
        }
        NSFileManager *fm=NSFileManager.defaultManager;
        NSString *staging=[[destination stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:@".lcsanheyi-update"];
        if(![fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:nil]) {
            if(completion) completion(NO,UErr(14,@"无法创建临时更新目录。"));
            return;
        }
        NSString *temporary=[staging stringByAppendingPathComponent:@"LC-SanHeYi-update.dylib"];
        NSError *writeError=nil;
        if(![binary writeToFile:temporary options:NSDataWritingAtomic error:&writeError]) {
            [fm removeItemAtPath:staging error:nil];
            if(completion) completion(NO,writeError?:UErr(14,@"写入临时文件失败。"));
            return;
        }
        chmod(temporary.fileSystemRepresentation,MAX(info.st_mode&0777,0755));

        Class utils=NSClassFromString(@"LCUtils");
        Class shared=NSClassFromString(@"LCSharedUtils");
        SEL sign=NSSelectorFromString(@"signFilesWithZSignWithURLs:completionHandler:");
        SEL certificate=NSSelectorFromString(@"certificateData");
        SEL password=NSSelectorFromString(@"certificatePassword");
        BOOL signerReady=utils && [utils respondsToSelector:sign] &&
            [utils respondsToSelector:certificate] &&
            shared && [shared respondsToSelector:password];
        if(signerReady) {
            @try {
                id cert=((id(*)(id,SEL))objc_msgSend)(utils,certificate);
                id pass=((id(*)(id,SEL))objc_msgSend)(shared,password);
                signerReady=[cert isKindOfClass:NSData.class] && [cert length]>0 &&
                    [pass isKindOfClass:NSString.class] && [pass length]>0;
            } @catch(NSException *exception) { signerReady=NO; }
        }
        BOOL (*hostVerifier)(const char *)=(BOOL (*)(const char *))dlsym(RTLD_DEFAULT,"checkCodeSignature");

        UAutomaticSigningInProgress=YES;
        __block BOOL completed=NO;
        void (^finishInstall)(BOOL)=^(BOOL signedOK) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if(completed) return;
                completed=YES;
                UAutomaticSigningInProgress=NO;
                if(signedOK) {
                    BOOL renamed=rename(temporary.fileSystemRepresentation,
                                        destination.fileSystemRepresentation)==0;
                    [fm removeItemAtPath:staging error:nil];
                    if(completion) completion(renamed,renamed?nil:
                        UErr(15,@"替换插件文件失败，旧版本未被修改。"));
                    return;
                }
                // Manual-sign fallback (v1), pristine copy first.
                [binary writeToFile:temporary options:NSDataWritingAtomic error:nil];
                chmod(temporary.fileSystemRepresentation,MAX(info.st_mode&0777,0755));
                NSString *documents=[NSSearchPathForDirectoriesInDomains(
                    NSDocumentDirectory,NSUserDomainMask,YES) firstObject];
                NSString *backupPath=nil;
                if(documents.length) {
                    NSDateFormatter *formatter=[[NSDateFormatter alloc] init];
                    formatter.dateFormat=@"yyyyMMdd-HHmmss";
                    NSString *candidate=[documents stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"LC-SanHeYi_backup_%@.dylib",
                            [formatter stringFromDate:[NSDate date]]]];
                    if([fm copyItemAtPath:destination toPath:candidate error:nil])
                        backupPath=candidate;
                }
                NSError *replaceError=nil;
                BOOL replaced=NO;
                if([fm removeItemAtPath:destination error:&replaceError]) {
                    replaced=rename(temporary.fileSystemRepresentation,
                                    destination.fileSystemRepresentation)==0;
                    if(!replaced)
                        replaced=[binary writeToFile:destination
                            options:NSDataWritingAtomic error:&replaceError];
                }
                [fm removeItemAtPath:staging error:nil];
                if(!replaced) {
                    if(completion) completion(NO,UErr(16,[NSString stringWithFormat:
                        @"自动删除/替换旧插件失败：%@\n请到 LiveContainer → Tweaks 页面删除旧插件后手动导入新版并签名。",
                        replaceError.localizedDescription?:@"未知错误"]));
                    return;
                }
                NSString *backupText=backupPath.length?
                    [NSString stringWithFormat:@"旧版本已备份到：\n%@\n\n",backupPath]:@"";
                if(completion) completion(NO,UErr(30,[NSString stringWithFormat:
                    @"新版本已替换到 Tweaks，但当前环境没有自动签名。\n\n%@请打开 LiveContainer → Tweaks：\n1. 点击右上角签名按钮\n2. 选中 LC-SanHeYi 插件完成签名\n3. 完全退出并重新打开 LC\n\n签名完成前，新版本不会被加载。",
                    backupText]));
            });
        };
        if(!signerReady) { finishInstall(NO); return; }
        __block BOOL signCallbackDelivered=NO;
        void (^signCompletion)(BOOL,NSError *)=^(BOOL success,NSError *signError) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if(signCallbackDelivered) return;
                signCallbackDelivered=YES;
                BOOL verified=success && URegular(temporary) &&
                    UBinaryIsPlugin([NSData dataWithContentsOfFile:temporary]) &&
                    (hostVerifier?hostVerifier(temporary.fileSystemRepresentation):
                        UVerifyKernelSignature(temporary));
                finishInstall(verified);
            });
        };
        @try {
            ((id(*)(id,SEL,NSArray *,id))objc_msgSend)(utils,sign,
                @[[NSURL fileURLWithPath:temporary]],
                ^(BOOL success,NSError *error){ signCompletion(success,error); });
        } @catch(NSException *exception) {
            signCompletion(NO,nil);
        }
    });
}
// The original LC already uses this launcher to switch from a running Guest
// back to its signed host process. It re-opens LC via LaunchServices, then
// terminates the previous process *in its completion handler*. Invoking a
// bare process-exit primitive here would just drop the user on the Home Screen.
// Only call this after automatic installation and signature verification.
+ (BOOL)restartHostAfterSignedUpdate:(NSError **)error {
    if(![LCOrbitHost isHostUI]) {
        if(error) *error=UErr(20,@"仅 LC 主界面可以自动重启。");
        return NO;
    }
    Class shared=NSClassFromString(@"LCSharedUtils");
    SEL launcher=NSSelectorFromString(@"launchToGuestAppWithClassicMode:");
    if(!shared || ![shared respondsToSelector:launcher]) {
        if(error) *error=UErr(21,@"当前 LC 不提供自动重启接口，请手动关闭并重新打开 LC。");
        return NO;
    }
    NSUserDefaults *defaults=[LCOrbitHost hostDefaults];
    if(![defaults isKindOfClass:NSUserDefaults.class]) {
        if(error) *error=UErr(22,@"无法保存 LC 启动状态，请手动重启。");
        return NO;
    }
    // The LC bootstrap interprets selected=ui as a request for the host UI.
    // Without this guard, an old selected Guest or SideStore token could
    // relaunch the wrong process after updating the host's dylib.
    NSArray<NSString *> *keys=@[@"selected",@"selectedContainer",@"launchAppUrlScheme",@"LCOpenSideStore"];
    NSMutableDictionary<NSString *,id> *saved=[NSMutableDictionary dictionaryWithCapacity:keys.count];
    for(NSString *key in keys) saved[key]=[defaults objectForKey:key]?:NSNull.null;
    [defaults setObject:@"ui" forKey:@"selected"];
    [defaults removeObjectForKey:@"selectedContainer"];
    [defaults removeObjectForKey:@"launchAppUrlScheme"];
    [defaults setBool:NO forKey:@"LCOpenSideStore"];
    BOOL accepted=NO;
    NSError *failure=nil;
    @try {
        if([defaults synchronize])
            accepted=((BOOL(*)(id,SEL,NSUInteger))objc_msgSend)(shared,launcher,0);
    } @catch(NSException *exception) {
        failure=UErr(23,@"LC 自动重启接口异常，请手动重启。");
    }
    if(accepted) return YES;
    // The launcher declined without beginning a restart. Avoid leaving any
    // altered boot-target selection behind in that failure path.
    for(NSString *key in keys) {
        id value=saved[key];
        if(value==NSNull.null) [defaults removeObjectForKey:key];
        else [defaults setObject:value forKey:key];
    }
    [defaults synchronize];
    if(error) *error=failure?:UErr(24,@"未能发起 LC 自动重启，请手动关闭并重新打开 LC。");
    return NO;
}
@end
