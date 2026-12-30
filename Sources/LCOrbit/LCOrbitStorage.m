#import "LCOrbitStorage.h"
#import "LCOrbitHost.h"
#import <sys/file.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <math.h>

static NSError *StorageError;
static NSMutableDictionary<NSString *,NSDictionary *> *LastGood;
static const NSUInteger MaximumConfigSize=1048576;
static NSString *const ReadSnapshotsKey=@"LCOrbitStorage.readSnapshots";
@interface LCOrbitReadSnapshot : NSObject
@property(nonatomic,copy) NSString *root;
@property(nonatomic,copy) NSDictionary *values;
@end
@implementation LCOrbitReadSnapshot @end
static NSMutableArray<LCOrbitReadSnapshot *> *ReadSnapshots(void) {
    return NSThread.currentThread.threadDictionary[ReadSnapshotsKey];
}
static BOOL SameRoot(NSString *a,NSString *b) { return a==b || [a isEqualToString:b]; }
static void RefreshReadSnapshots(NSString *root,NSDictionary *values) {
    for(LCOrbitReadSnapshot *snapshot in ReadSnapshots())
        if(SameRoot(snapshot.root,root)) snapshot.values=values;
}
static BOOL PluginKey(id key) {
    return [key isKindOfClass:NSString.class] &&
        ![key isEqualToString:@"LCFloatingMenu.previousMultitaskMode"] &&
        ([key hasPrefix:@"LCFloatingMenu."] || [key hasPrefix:@"LCOrbit.module."]);
}
static BOOL JSONValue(id value) {
    if([value isKindOfClass:NSString.class]) return YES;
    if([value isKindOfClass:NSNumber.class]) return isfinite([value doubleValue]);
    if([value isKindOfClass:NSArray.class]) {
        for(id item in value) if(!JSONValue(item)) return NO;
        return YES;
    }
    if([value isKindOfClass:NSDictionary.class]) {
        for(id key in value) if(![key isKindOfClass:NSString.class] || !JSONValue(value[key])) return NO;
        return YES;
    }
    return NO;
}
static BOOL PreferenceValue(NSString *key,id value) {
    if(!JSONValue(value)) return NO;
    NSString *name=[key hasPrefix:@"LCFloatingMenu."]?[key substringFromIndex:15]:key;
    if([name isEqual:@"taskSwitcherPresentation"])
        return [value isKindOfClass:NSNumber.class] && [@[@0,@1,@2] containsObject:value];
    if([@[@"favoritePaths",@"menuOrder",@"autoPiPApps"] containsObject:name]) {
        if(![value isKindOfClass:NSArray.class]) return NO;
        for(id item in value) if(![item isKindOfClass:NSString.class]) return NO;
    } else if([key hasPrefix:@"LCOrbit.module."] ||
              [@[@"fullscreenMultitask",@"idleAlpha",@"fadeDelay",@"fadedOpacity",@"orbScale",@"fmOrbBlinkInterval",@"fmOrbColor",@"orbY",@"onLeft",@"haptic",@"fmReturnAppTab",@"fmShowDock"] containsObject:name] ||
              [name hasPrefix:@"appAlpha."] || [name hasPrefix:@"override."] ||
              [name hasPrefix:@"doubleTap."]) {
        return [value isKindOfClass:NSNumber.class];
    }
    return YES;
}
static NSError *Error(NSString *description) {
    return [NSError errorWithDomain:@"LCOrbitStorage" code:1 userInfo:@{NSLocalizedDescriptionKey:description}];
}
static NSDictionary *LegacyValues(void) {
    NSDictionary *legacy=[[LCOrbitHost hostDefaults] dictionaryRepresentation];
    NSMutableDictionary *values=[NSMutableDictionary dictionary];
    for(NSString *key in legacy) if(PluginKey(key) && PreferenceValue(key,legacy[key])) values[key]=legacy[key];
    return values;
}
static NSString *ConfigPath(NSString *root) { return [root stringByAppendingPathComponent:@"config.json"]; }
static NSString *BackupPath(NSString *root) { return [root stringByAppendingPathComponent:@"config.last-good.json"]; }
static NSDictionary *ReadDocument(NSString *file,NSError **error) {
    struct stat info;
    if(lstat(file.fileSystemRepresentation,&info)!=0 || !S_ISREG(info.st_mode) || info.st_size<0 || (unsigned long long)info.st_size>MaximumConfigSize) {
        if(error) *error=Error(@"配置文件不可读取、不是普通文件或超过 1 MiB。");
        return nil;
    }
    NSData *data=[NSData dataWithContentsOfFile:file options:NSDataReadingMappedIfSafe error:error];
    id document=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:error]:nil;
    if(![document isKindOfClass:NSDictionary.class] ||
       ![document[@"schemaVersion"] isKindOfClass:NSNumber.class] ||
       [document[@"schemaVersion"] doubleValue]!=1 ||
       ![document[@"preferences"] isKindOfClass:NSDictionary.class]) {
        if(error && !*error) *error=Error(@"配置 JSON 格式或版本不受支持。");
        return nil;
    }
    NSDictionary *values=document[@"preferences"];
    // 版本升降级会留下另一版本才认识的键/枚举值（例如新布局
    // taskSwitcherPresentation=2，旧版只认 0/1）。单个不兼容项不能
    // 让整份配置失效并连环弹「配置未保存」：只丢弃不兼容项，保留
    // 其余设置；下一次写入会把清理后的配置落盘。
    NSMutableDictionary *sanitized=[NSMutableDictionary dictionaryWithCapacity:values.count];
    for(id key in values)
        if(PluginKey(key) && PreferenceValue(key,values[key])) sanitized[key]=values[key];
    return sanitized;
}
static NSData *DocumentData(NSDictionary *values,NSError **error) {
    NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"schemaVersion":@1,@"preferences":values}
        options:NSJSONWritingPrettyPrinted|NSJSONWritingSortedKeys error:error];
    if(data.length>MaximumConfigSize) {
        if(error) *error=Error(@"配置超过 1 MiB，未写入。");
        return nil;
    }
    return data;
}
static BOOL WriteDocument(NSString *path,NSDictionary *values,NSError **error) {
    struct stat info;
    if(lstat(path.fileSystemRepresentation,&info)==0 && !S_ISREG(info.st_mode)) {
        if(error) *error=Error(@"配置目标不是普通文件，未写入。");
        return NO;
    }
    NSData *data=DocumentData(values,error);
    return data && [data writeToFile:path options:NSDataWritingAtomic error:error];
}
static int LockRoot(NSString *root,NSError **error) {
    if(!root.length || ![NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:error]) return -1;
    struct stat info;
    if(lstat(root.fileSystemRepresentation,&info)!=0 || !S_ISDIR(info.st_mode)) {
        if(error) *error=Error(@"LCOrbit 配置目录不安全。");
        return -1;
    }
    NSString *path=[root stringByAppendingPathComponent:@".config.lock"];
    int lock=open(path.fileSystemRepresentation,O_CREAT|O_RDWR|O_NOFOLLOW,0600);
    if(lock<0 || flock(lock,LOCK_EX)!=0) {
        if(lock>=0) close(lock);
        if(error) *error=Error(@"无法锁定 LCOrbit 配置文件。");
        return -1;
    }
    return lock;
}
static void Unlock(int lock) { flock(lock,LOCK_UN);close(lock); }
// Called with process and file locks. Invalid existing documents stay untouched.
static NSDictionary *Load(NSString *root,BOOL *valid,NSError **error) {
    if(!LastGood) LastGood=[NSMutableDictionary dictionary];
    NSString *path=ConfigPath(root);struct stat info;NSDictionary *values=nil;
    if(lstat(path.fileSystemRepresentation,&info)!=0) {
        values=ReadDocument(BackupPath(root),nil) ?: LastGood[root] ?: LegacyValues();
        *valid=WriteDocument(path,values,error);
    } else {
        values=ReadDocument(path,error);*valid=values!=nil;
    }
    if(*valid) {
        LastGood[root]=[values copy];
        NSDictionary *backup=ReadDocument(BackupPath(root),nil);
        if(![backup isEqual:values]) WriteDocument(BackupPath(root),values,nil);
        return values;
    }
    NSDictionary *recovered=ReadDocument(BackupPath(root),nil) ?: LastGood[root] ?: LegacyValues();
    LastGood[root]=[recovered copy];
    return recovered;
}
static NSDictionary *ReadValuesFromDisk(void) {
    @synchronized(LCOrbitStorage.class) {
        NSError *error=nil;NSString *root=[LCOrbitStorage rootPath];int lock=LockRoot(root,&error);
        if(lock<0) {
            StorageError=error?:Error(@"无法访问 LC 宿主配置目录。");
            return (root?LastGood[root]:nil) ?: LegacyValues();
        }
        BOOL valid=NO;NSDictionary *values=Load(root,&valid,&error);
        Unlock(lock);StorageError=error;return values;
    }
}
static NSDictionary *ReadValues(void) {
    NSString *root=[LCOrbitStorage rootPath];
    for(LCOrbitReadSnapshot *snapshot in ReadSnapshots().reverseObjectEnumerator)
        if(SameRoot(snapshot.root,root)) return snapshot.values;
    return ReadValuesFromDisk();
}
@implementation LCOrbitPreferences
- (id)objectForKey:(NSString *)key {
    if(!PluginKey(key)) return [[LCOrbitHost hostDefaults] objectForKey:key];
    return ReadValues()[key];
}
- (void)setObject:(id)value forKey:(NSString *)key {
    if(!PluginKey(key)) {
        if(value) [[LCOrbitHost hostDefaults] setObject:value forKey:key];
        else [[LCOrbitHost hostDefaults] removeObjectForKey:key];
        return;
    }
    @synchronized(LCOrbitStorage.class) {
        if(value && !PreferenceValue(key,value)) { StorageError=Error(@"配置值类型不正确，未保存。");return; }
        NSError *error=nil;NSString *root=[LCOrbitStorage rootPath];int lock=LockRoot(root,&error);
        if(lock<0) {
            // A warm JSON configuration must not split into a second, stale
            // preference backend when its directory temporarily disappears.
            if(!root || !LastGood[root]) {
                if(value) [[LCOrbitHost hostDefaults] setObject:value forKey:key];
                else [[LCOrbitHost hostDefaults] removeObjectForKey:key];
            }
            StorageError=error?:Error(@"无法访问 LC 宿主配置目录，JSON 配置未保存。");return;
        }
        BOOL valid=NO;NSDictionary *current=Load(root,&valid,&error);
        if(valid) {
            NSMutableDictionary *next=[current mutableCopy];
            if(value) next[key]=value;else [next removeObjectForKey:key];
            if(WriteDocument(ConfigPath(root),next,&error)) {
                LastGood[root]=[next copy];WriteDocument(BackupPath(root),next,nil);
                RefreshReadSnapshots(root,next);
            }
        }
        Unlock(lock);StorageError=error;
    }
}
- (void)setObjectsFromDictionary:(NSDictionary<NSString *,id> *)objects {
    // 宠物系统移植自上游补齐：逐键走现有 setObject（NSNull 表示删除），
    // 不改单键写入行为；上游是单次落盘，这里逐键落盘，最终状态一致。
    for(NSString *key in objects) {
        id value=objects[key];
        [self setObject:value==NSNull.null?nil:value forKey:key];
    }
}
- (void)removeObjectForKey:(NSString *)key { [self setObject:nil forKey:key]; }
- (BOOL)boolForKey:(NSString *)key { id value=[self objectForKey:key];return [value respondsToSelector:@selector(boolValue)]?[value boolValue]:NO; }
- (NSInteger)integerForKey:(NSString *)key { id value=[self objectForKey:key];return [value respondsToSelector:@selector(integerValue)]?[value integerValue]:0; }
- (double)doubleForKey:(NSString *)key { id value=[self objectForKey:key];return [value respondsToSelector:@selector(doubleValue)]?[value doubleValue]:0; }
- (NSString *)stringForKey:(NSString *)key { id value=[self objectForKey:key];return [value isKindOfClass:NSString.class]?value:nil; }
- (NSArray *)arrayForKey:(NSString *)key { id value=[self objectForKey:key];return [value isKindOfClass:NSArray.class]?value:nil; }
- (void)setBool:(BOOL)value forKey:(NSString *)key { [self setObject:@(value) forKey:key]; }
- (void)setInteger:(NSInteger)value forKey:(NSString *)key { [self setObject:@(value) forKey:key]; }
- (NSDictionary *)dictionaryRepresentation { return ReadValues(); }
- (BOOL)synchronize { return [LCOrbitStorage reloadWithError:nil]; }
@end

// 同名子目录（logs 等）递归合并：新目录先有同名子目录时只跳过会让
// 旧文件永久孤儿在旧目录。同名文件不覆盖。返回旧目录是否已搬空。
static BOOL MergeLegacyDirectory(NSString *from,NSString *to) {
    NSFileManager *fm=NSFileManager.defaultManager;
    struct stat st;
    if(lstat(from.fileSystemRepresentation,&st)!=0 || !S_ISDIR(st.st_mode))
        return NO;
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    BOOL complete=YES;
    for(NSString *name in [fm contentsOfDirectoryAtPath:from error:nil] ?: @[]) {
        NSString *src=[from stringByAppendingPathComponent:name];
        NSString *dst=[to stringByAppendingPathComponent:name];
        struct stat srcSt,dstSt;
        BOOL srcIsDir=lstat(src.fileSystemRepresentation,&srcSt)==0 && S_ISDIR(srcSt.st_mode);
        BOOL dstExists=lstat(dst.fileSystemRepresentation,&dstSt)==0;
        if(srcIsDir && dstExists && S_ISDIR(dstSt.st_mode)) {
            if(!MergeLegacyDirectory(src,dst)) complete=NO;
            else [fm removeItemAtPath:src error:nil];
            continue;
        }
        if(dstExists) { complete=NO; continue; }
        if(![fm moveItemAtPath:src toPath:dst error:nil]) complete=NO;
    }
    return complete && [fm contentsOfDirectoryAtPath:from error:nil].count==0;
}

@implementation LCOrbitStorage
+ (NSString *)key:(NSString *)key forModule:(NSString *)identifier { return [NSString stringWithFormat:@"%@.%@",identifier,key]; }
+ (id)objectForKey:(NSString *)key module:(NSString *)identifier { return [[self preferences] objectForKey:[self key:key forModule:identifier]]; }
+ (void)setObject:(id)object forKey:(NSString *)key module:(NSString *)identifier { [[self preferences] setObject:object forKey:[self key:key forModule:identifier]]; }
+ (NSString *)rootPath {
    const char *raw=getenv("LC_HOME_PATH");if(!raw || !raw[0]) return nil;
    NSString *home=[NSString stringWithUTF8String:raw];
    NSString *root=[home stringByAppendingPathComponent:@"Documents/LC-SanHeYi/LCOrbit"];
    // 插件数据统一收进 Documents/LC-SanHeYi/：旧 Documents/LCOrbit
    // 首次访问整体迁入（配置+日志），新目录已有同名不覆盖。
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSFileManager *fm=NSFileManager.defaultManager;
        NSString *legacy=[home stringByAppendingPathComponent:@"Documents/LCOrbit"];
        BOOL isDir=NO;
        if(![fm fileExistsAtPath:legacy isDirectory:&isDir] || !isDir) return;
        [fm createDirectoryAtPath:root.stringByDeletingLastPathComponent
            withIntermediateDirectories:YES attributes:nil error:nil];
        if(![fm fileExistsAtPath:root]) {
            if([fm moveItemAtPath:legacy toPath:root error:nil]) return;
        }
        BOOL complete=MergeLegacyDirectory(legacy,root);
        if(complete)
            [fm removeItemAtPath:legacy error:nil];
    });
    return root;
}
+ (LCOrbitPreferences *)preferences {
    static LCOrbitPreferences *preferences;static dispatch_once_t once;
    dispatch_once(&once,^{preferences=[LCOrbitPreferences new];});return preferences;
}
+ (void)beginReadSnapshot:(NSDictionary *)values {
    LCOrbitReadSnapshot *snapshot=[LCOrbitReadSnapshot new];
    snapshot.root=[self rootPath];
    snapshot.values=values?:ReadValuesFromDisk();
    NSMutableDictionary *thread=NSThread.currentThread.threadDictionary;
    NSMutableArray *snapshots=thread[ReadSnapshotsKey];
    if(!snapshots) thread[ReadSnapshotsKey]=snapshots=[NSMutableArray array];
    [snapshots addObject:snapshot];
}
+ (void)endReadSnapshot {
    NSMutableArray *snapshots=ReadSnapshots();
    [snapshots removeLastObject];
    if(!snapshots.count) [NSThread.currentThread.threadDictionary removeObjectForKey:ReadSnapshotsKey];
}
+ (BOOL)reloadWithError:(NSError **)error {
    @synchronized(self) {
        NSDictionary *values=ReadValuesFromDisk();
        if(!StorageError) RefreshReadSnapshots([self rootPath],values);
        if(error) *error=StorageError;
        return StorageError==nil;
    }
}
+ (NSError *)lastError { @synchronized(self) { return StorageError; } }
@end
