// LCFloatingMenu 1.0 | LC+SS Guest overlay and opt-in LC host UI overlay
// UIKit UI is rendered in the current Guest or developer-enabled LC host UI.
// The host can opt into LC's existing LiveProcess multitasking backend.
#import <UIKit/UIKit.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import "LCATGlassAlert.h"
#import "../LCOrbit/LCOrbitCore.h"
#import "../LCOrbit/LCOrbitHost.h"
#import "../LCOrbit/LCOrbitGitHub.h"
#import "../LCOrbit/LCOrbitUpdateRelease.h"
#import "../LCOrbit/LCOrbitStorage.h"
#import "../LCOrbit/LCOrbitLog.h"
#import "../LCOrbit/LCOrbitCrashLog.h"
#import "../LCOrbit/LCOrbitOverlayManager.h"
#import "../LCOrbit/LCOrbitGuestService.h"
#import "../LCOrbit/LCOrbitMultitask.h"
#import "../LCOrbit/LCOrbitTaskSwitcher.h"
#import "../LCOrbit/LCOrbitHostSettings.h"
#import "../LCOrbit/LCOrbitTweakAudit.h"
#import "../LCOrbit/LCOrbitTweakSync.h"
#import "../LCOrbit/LCOrbitSharedTweaksViewController.h"
#import "../LCOrbit/LCOrbitGuestUIKitDiagnostics.h"
#import "../LCOrbit/LCOrbitSettingsPolicy.h"
#import "../LCOrbit/LCOrbitSettingsViews.h"
#import "../LCOrbit/LCOrbitPetSettingsVC.h"
#import "../LCOrbit/LCOrbitPetGalleryVC.h"
#import "../LCOrbit/LCOrbitPetBeadView.h"
#import "../LCOrbit/LCOrbitMigration.h"
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMotion/CoreMotion.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

// Unified plugin-update alert from the Updater module (same dylib):
// "发现插件更新" with 立即更新 (preferred/blue) / 稍后 / 跳过此版本 /
// 查看完整说明; 立即更新 runs the online install (backup + manual-sign
// fallback). Declared here to avoid importing the Updater headers.
BOOL LCUpdaterPresentPluginUpdateAlert(UIViewController *host);
// 恢复上一版本(vX.X): shared title/refresh/confirm+restore from Updater.
NSString *LCUpdaterRestorePreviousTitle(void);
void LCUpdaterRefreshPreviousVersion(void (^ _Nullable completion)(void));
void LCUpdaterPresentRestorePreviousVersion(UIViewController * _Nullable host);

// Semantic version is maintained here; the exact source commit is embedded
// automatically by LCOrbit/Build/build.sh for reliable update comparison.
#ifndef LCSTRENGTHEN_VERSION
#define LCSTRENGTHEN_VERSION "3.5"
#endif
#define FM_MENU_VERSION @LCSTRENGTHEN_VERSION
// Crash-isolation batch mask (see scripts/build.sh): bit 1 = first-use
// popup update notes, 2 = download progress, 4 = source capsule blink,
// 8 = source logic. Undefined defaults to 0 = no-crash baseline.
#ifndef FM_BUILD_COMMIT
#define FM_BUILD_COMMIT @"unknown"
#endif
static UIView *FMMakeGlowSeparator(CGRect frame){UIView *v=[[UIView alloc]initWithFrame:frame];v.backgroundColor=[UIColor colorWithWhite:0.5 alpha:0.25];return v;}
static NSString *const FMRepositoryURL=@"https://github.com/boshao1996/LC-SanHeYi";
static NSString *const FMUpdateAPI=@"https://api.github.com/repos/boshao1996/LC-SanHeYi/releases/latest";
static NSString *const FMUpdateCacheVersion=@"LCFloatingMenu.updateIndicator.latestVersion";
static NSString *const FMUpdateCacheTime=@"LCFloatingMenu.updateIndicator.lastAttempt";
static NSString *const FMUpdateCacheSuccess=@"LCFloatingMenu.updateIndicator.lastSuccess";
static NSString *const FMUpdateCacheRelease=@"LCFloatingMenu.updateIndicator.release";
static NSString *const FMUpdateReleaseAvailable=@"LCFloatingMenuUpdateReleaseAvailable";
// Both the indicator and Settings use the same validated release metadata.
// fm-latest may contain only workflow metadata; its matching version tag
// holds the user-facing notes. A notes fetch failure still preserves a valid
// downloadable release and explicitly says notes are unavailable.
static NSUInteger FMUpdateRequestSequence=0;
static NSUInteger FMUpdateAcceptedSequence=0;
static void FMFetchUpdateRelease(NSTimeInterval timeout,void (^completion)(NSDictionary *,NSError *,NSUInteger)) {
    NSUInteger sequence=++FMUpdateRequestSequence;
    NSError *requestError=nil;
    NSURLRequest *request=[LCOrbitGitHub requestForURL:[NSURL URLWithString:FMUpdateAPI] timeout:timeout error:&requestError];
    if(!request) {completion(nil,requestError,sequence);return;}
    [LCOrbitGitHub performRequest:request completion:^(NSData *data,NSHTTPURLResponse *response,NSError *error) {
        if(error || response.statusCode!=200) {
            // 403/429: reuse the unified checker's web fallback so the
            // red dot / auto prompt still work under API rate limits.
            if(response.statusCode==403 || response.statusCode==429) {
                Class cls=NSClassFromString(@"LCUpdaterSelfUpdate");
                id updater=cls?[cls performSelector:@selector(sharedUpdater)]:nil;
                if(updater) {
                    void (^done)(id,NSError *)=^(id info,NSError *err){
                        NSString *ver=[info valueForKey:@"version"];
                        NSURL *dl=[info valueForKey:@"browserDownloadURL"];
                        NSString *sha=[info valueForKey:@"assetSHA256"];
                        if(ver.length && dl && sha.length==64) {
                            completion(@{@"version":ver,@"commit":@"",
                              @"downloadURL":dl.absoluteString,
                              @"sha256":[@"sha256:" stringByAppendingString:sha],
                              @"notes":[info valueForKey:@"notes"]?:@"此版本未提供更新说明。"},nil,sequence);
                        } else completion(nil,err,sequence);
                    };
                    ((void (*)(id,SEL,BOOL,id))objc_msgSend)(updater,@selector(checkForUpdateForced:completion:),YES,done);
                    return;
                }
            }
            NSError *failure=error?:[NSError errorWithDomain:@"LCFloatingMenu.Update" code:response.statusCode
                userInfo:@{NSLocalizedDescriptionKey:[LCOrbitGitHub messageForStatusCode:response.statusCode]}];
            completion(nil,failure,sequence);return;
        }
        id json=data.length?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
        NSError *metadataError=nil;
        NSDictionary *release=[LCOrbitUpdateRelease releaseFromJSON:json error:&metadataError];
        if(!release) {completion(nil,metadataError,sequence);return;}
        if(![release[@"notes"] isEqualToString:@"此版本未提供更新说明。"])
            {completion(release,nil,sequence);return;}
        NSString *version=release[@"version"];
        NSURL *notesURL=[NSURL URLWithString:[@"https://api.github.com/repos/boshao1996/LC-SanHeYi/releases/tags/v"
            stringByAppendingString:version]];
        NSURLRequest *notesRequest=[LCOrbitGitHub requestForURL:notesURL timeout:timeout error:nil];
        if(!notesRequest) {completion(release,nil,sequence);return;}
        [LCOrbitGitHub performRequest:notesRequest completion:^(NSData *notesData,NSHTTPURLResponse *notesResponse,NSError *notesError) {
            id detail=(!notesError && notesResponse.statusCode==200 && notesData.length)?
                [NSJSONSerialization JSONObjectWithData:notesData options:0 error:nil]:nil;
            if([detail isKindOfClass:NSDictionary.class] && [detail[@"tag_name"] isKindOfClass:NSString.class] &&
               ([detail[@"tag_name"] isEqualToString:version] ||
                [detail[@"tag_name"] isEqualToString:[@"v" stringByAppendingString:version]])) {
                NSMutableDictionary *enriched=[release mutableCopy];
                enriched[@"notes"]=[LCOrbitUpdateRelease notesFromBody:detail[@"body"]];
                completion([enriched copy],nil,sequence);
            } else completion(release,nil,sequence);
        }];
    }];
}
// Cache updates run on the main queue. Version wins over request order;
// within a version, a newer request may accept a rebuilt artifact atomically.
// Matching artifacts can enrich missing notes without losing complete notes.
static NSDictionary *FMCacheUpdateRelease(NSDictionary *candidate,NSUInteger sequence) {
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSDictionary *incoming=[LCOrbitUpdateRelease validatedRelease:candidate error:nil];
    NSDictionary *current=[LCOrbitUpdateRelease validatedRelease:[defaults objectForKey:FMUpdateCacheRelease] error:nil];
    if(!incoming) return current;
    NSDictionary *accepted=incoming;
    if(!current || [LCOrbitUpdateRelease isNewerRelease:incoming thanVersion:current[@"version"]]) {
        FMUpdateAcceptedSequence=sequence;
    } else if([LCOrbitUpdateRelease isNewerRelease:current thanVersion:incoming[@"version"]]) {
        accepted=current;
    } else {
        BOOL sameArtifact=[incoming[@"version"] isEqual:current[@"version"]] &&
            [incoming[@"commit"] isEqual:current[@"commit"]] &&
            [incoming[@"sha256"] isEqual:current[@"sha256"]] &&
            [incoming[@"downloadURL"] isEqual:current[@"downloadURL"]];
        if(sameArtifact) {
            if(![current[@"notes"] isEqualToString:@"此版本未提供更新说明。"])
                accepted=current;
            FMUpdateAcceptedSequence=MAX(FMUpdateAcceptedSequence,sequence);
        } else if(sequence>=FMUpdateAcceptedSequence) FMUpdateAcceptedSequence=sequence;
        else accepted=current;
    }
    [defaults setObject:accepted forKey:FMUpdateCacheRelease];
    [defaults setObject:accepted[@"version"] forKey:FMUpdateCacheVersion];
    [defaults setDouble:NSDate.date.timeIntervalSince1970 forKey:FMUpdateCacheSuccess];
    if(![accepted isEqual:current])
        [NSNotificationCenter.defaultCenter postNotificationName:FMUpdateReleaseAvailable object:nil];
    return accepted;
}
// 30 min, matching the unified checker: the old 6 h refresh meant a
// release published after the last successful check stayed invisible
// to automatic detection for hours ("auto-check on but nothing").
static NSTimeInterval const FMUpdateRefreshInterval=30*60;
static NSTimeInterval const FMUpdateRetryInterval=5*60;
static NSString *FMCommitSummary(void) {
    NSString *hash=FM_BUILD_COMMIT;
    if(hash.length!=40) return @"LC-SanHeYi";
    return [hash substringToIndex:7];
}
static inline CGFloat Clamp(CGFloat x, CGFloat a, CGFloat b) { return fmax(a,fmin(b,x)); }
static UIColor *RGBA(CGFloat r,CGFloat g,CGFloat b,CGFloat a) {
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}
// Reading a setting locks the config file and parses it twice (see LCOrbitStorage), and
// building the drawer or settings preview reads a few hundred of them. Between Begin and
// End one synchronous draw/input event reads one copy. Writes still go to the store.
@interface FMPreferenceSnapshot : LCOrbitPreferences
@property(nonatomic,copy) NSDictionary *values;
@end
@implementation FMPreferenceSnapshot
- (void)setObject:(id)value forKey:(NSString *)key {
    [super setObject:value forKey:key];
    if([LCOrbitStorage lastError]) return;
    NSMutableDictionary *next=[self.values mutableCopy];
    if(value) next[key]=value;else [next removeObjectForKey:key];
    self.values=next;
}
- (id)objectForKey:(NSString *)key {
    if(![key hasPrefix:@"LCFloatingMenu."] || [key isEqualToString:@"LCFloatingMenu.previousMultitaskMode"])
        return [super objectForKey:key];
    return self.values[key];
}
@end
static FMPreferenceSnapshot *FMSnapshot;
static NSUInteger FMSnapshotDepth;
static LCOrbitPreferences *HostDefaults(void) {
    if(FMSnapshot) return FMSnapshot;
    return [LCOrbitStorage preferences];
}
static void FMBeginPreferenceSnapshotUsingValues(NSDictionary *values) {
    if(FMSnapshotDepth++) return;
    FMSnapshot=[FMPreferenceSnapshot new];
    FMSnapshot.values=values?:[[LCOrbitStorage preferences] dictionaryRepresentation];
    [LCOrbitStorage beginReadSnapshot:FMSnapshot.values];
}
static void FMBeginPreferenceSnapshot(void) {
    FMBeginPreferenceSnapshotUsingValues(nil);
}
static void FMEndPreferenceSnapshot(void) {
    if(FMSnapshotDepth && !--FMSnapshotDepth) {
        [LCOrbitStorage endReadSnapshot];
        FMSnapshot=nil;
    }
}
static NSDictionary *GuestInfo(void) { return [LCOrbitHost guestInfo]; }
static BOOL FMHostUI(void) { return [LCOrbitHost isHostUI]; }
static NSString *GuestID(void) { return [LCOrbitHost guestIdentifier]; }

// LC 宿主底部导航（源/App/模块/设置）：微珠只在 App 界面显示。
// guest 进程（单开应用内）不受此门控；宿主内多任务 guest 覆盖时也显示。
// 旧判定靠宿主 UITabBarController 的标题/下标，真机未生效：LC 是 SwiftUI
// TabView，tab 控制器未必能从 root 的 childViewControllers 找到、tabBarItem
// 标题也未必是界面上看到的文字，找不到时旧代码走「结构未知不误藏」放行，
// 于是源/模块/设置都显示。改按「当前可见页面」判定，宿主内默认不显示，
// 只有确认 App 界面可见才显示：
// - LCATLauncherViewController（主题桌面）只挂在 App 页宿主下且真实可见；
// - 或 LC 原生应用列表（单页导航 + HostingController + My Apps 标题）；
// - 我们自己的五标签管理页（LCUpdaterRoot）/源页网格可见时明确隐藏。
// 遍历时 tab 控制器只走选中页，避免在源页找到未选中 App 页里的桌面。
typedef struct {
    BOOL sawRoot;
    BOOL multitaskGuest;
    BOOL manager;       // LCUpdaterRoot 五标签管理页
    BOOL sourcesOverlay;// 源页网格
    BOOL launcher;      // LCATLauncherViewController 可见
    BOOL nativeMyApps;  // LC 原生应用列表可见
    BOOL tabAppTitle;   // tab 标题明确为 App（仅作兜底正信号）
    BOOL tabNonAppTitle;// tab 标题明确为源/模块/设置（强负信号）
} FMHostScan;

static BOOL FMViewEffectivelyVisible(UIView *view) {
    if(!view || !view.window) return NO;
    for(UIView *v=view; v; v=v.superview) {
        if(v.hidden || v.alpha<0.01) return NO;
        if(v==view.window) break;
    }
    CGRect frame=[view convertRect:view.bounds toView:view.window];
    CGRect overlap=CGRectIntersection(frame,view.window.bounds);
    return overlap.size.width>1 && overlap.size.height>1;
}

static void FMScanHostVC(UIViewController *vc, NSUInteger depth, FMHostScan *scan) {
    if(!vc || depth>12) return;
    if([vc.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        scan->manager=YES;
        return; // 管理页内部不再找 App 界面信号
    }
    NSString *cls=NSStringFromClass(vc.class);
    BOOL visible=vc.isViewLoaded && FMViewEffectivelyVisible(vc.view);
    if(visible) {
        if([cls isEqualToString:@"LCATLauncherViewController"]) scan->launcher=YES;
        else if([cls isEqualToString:@"LCSGOverlayViewController"]) scan->sourcesOverlay=YES;
        else if([cls containsString:@"DecoratedAppScene"]) scan->multitaskGuest=YES;
    }
    if([vc isKindOfClass:UITabBarController.class]) {
        UITabBarController *tabs=(UITabBarController *)vc;
        NSString *selected=(tabs.tabBar.selectedItem.title ?:
                            tabs.selectedViewController.tabBarItem.title ?: @"").lowercaseString;
        if([selected isEqualToString:@"app"] || [selected isEqualToString:@"apps"] ||
           [selected isEqualToString:@"我的应用"])
            scan->tabAppTitle=YES;
        else if([selected isEqualToString:@"源"] || [selected isEqualToString:@"软件源"] ||
                [selected isEqualToString:@"模块"] || [selected isEqualToString:@"插件"] ||
                [selected isEqualToString:@"设置"] || [selected isEqualToString:@"sources"] ||
                [selected isEqualToString:@"tweaks"] || [selected isEqualToString:@"settings"])
            scan->tabNonAppTitle=YES;
        FMScanHostVC(tabs.selectedViewController,depth+1,scan);
    } else if([vc isKindOfClass:UINavigationController.class]) {
        UINavigationController *nav=(UINavigationController *)vc;
        // LC 原生应用列表：与 LCATFindMyAppsHostController 同口径，
        // 但标题为空不算（源页同样是单页 HostingController，会误判）。
        if(visible && nav.viewControllers.count==1) {
            UIViewController *top=nav.topViewController;
            NSString *title=top.navigationItem.title ?: nav.navigationBar.topItem.title;
            NSString *localized=[NSBundle.mainBundle localizedStringForKey:@"lc.appList.myApps"
                                                                      value:@"My Apps" table:nil];
            // 新版 LCAppListViewController 精确类名即 App 列表，标题可空；
            // 旧 HostingController 仍须标题命中防源页误判。
            NSString *topLeaf=[NSStringFromClass(top.class) componentsSeparatedByString:@"."].lastObject;
            if([topLeaf isEqualToString:@"LCAppListViewController"] ||
               ([NSStringFromClass(top.class) containsString:@"HostingController"] &&
                title.length &&
                ([title isEqualToString:localized] || [title isEqualToString:@"App"] ||
                 [title isEqualToString:@"Apps"] || [title isEqualToString:@"My Apps"] ||
                 [title isEqualToString:@"我的应用"])))
                scan->nativeMyApps=YES;
        }
        // 整个导航栈都算当前标签内（App 页内推入详情仍是 App 界面）；
        // 未选中标签已在 tab 层剪掉，不会串到其他标签。
        for(UIViewController *child in nav.viewControllers)
            FMScanHostVC(child,depth+1,scan);
    } else {
        for(UIViewController *child in vc.childViewControllers)
            FMScanHostVC(child,depth+1,scan);
    }
    if(vc.presentedViewController)
        FMScanHostVC(vc.presentedViewController,depth+1,scan);
}

static BOOL FMHostTabAllowsBead(UIWindowScene *scene) {
    if(!FMHostUI()) return YES; // guest 应用内正常显示
    NSMutableArray<UIWindowScene *> *scenes=[NSMutableArray array];
    if(scene) [scenes addObject:scene];
    else for(UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if([s isKindOfClass:UIWindowScene.class] &&
           s.activationState==UISceneActivationStateForegroundActive)
            [scenes addObject:(UIWindowScene *)s];
    FMHostScan scan={0};
    for(UIWindowScene *ws in scenes) {
        for(UIWindow *window in ws.windows) {
            if(window.hidden || window.alpha<0.01 ||
               window.windowLevel>=UIWindowLevelAlert) continue;
            UIViewController *root=window.rootViewController;
            if(!root) continue;
            // 跳过我们自己的悬浮层/微珠设置窗（windowLevel 高于宿主）。
            NSString *rootCls=NSStringFromClass(root.class);
            if([rootCls isEqualToString:@"LCOrbitOverlayViewController"]) continue;
            if([root isKindOfClass:UINavigationController.class] &&
               [NSStringFromClass(((UINavigationController *)root).topViewController.class)
                   isEqualToString:@"FMSettingsRootController"]) continue;
            scan.sawRoot=YES;
            FMScanHostVC(root,0,&scan);
        }
    }
    if(scan.multitaskGuest) return YES;
    if(scan.manager || scan.sourcesOverlay || scan.tabNonAppTitle) return NO;
    if(scan.launcher || scan.nativeMyApps) return YES;
    if(scan.tabAppTitle) return YES;
    // 宿主内没确认到 App 界面就不显示；还没有任何窗口时（启动瞬间）
    // 先放行，0.25s 轮询会在界面出现后立刻纠正。
    return !scan.sawRoot;
}
static NSString *FMAppKey(NSDictionary *app) { return app[@"identity"] ?: app[@"path"] ?: @""; }
static NSString *FMAppStatus(NSDictionary *app,BOOL current) {
    NSString *state=current?@"当前":app[@"status"];
    if(!state.length && [app[@"shared"] boolValue]) state=@"共享";
    return state;
}
static NSString *FMAppCaption(NSDictionary *app) {
    NSString *title=app[@"title"] ?: @"";
    NSString *state=FMAppStatus(app,[LCOrbitGuestService isCurrentGuest:app]);
    return state.length?[NSString stringWithFormat:@"%@ · %@",title,state]:title;
}
// What a row shows. The current app already wears a green light, so its title does not
// have to say so as well; anything else (shared, unavailable) still belongs on the row.
static NSString *FMAppRowTitle(NSDictionary *app) {
    if([LCOrbitGuestService isCurrentGuest:app]) return app[@"title"] ?: @"";
    return FMAppCaption(app);
}
static NSString *Pref(NSString *key) { return [LCOrbitStorage key:key forModule:@"LCFloatingMenu"]; }
static BOOL BoolPref(NSString *key,BOOL def) {
    id v=[HostDefaults() objectForKey:Pref(key)];
    // 配置文件可被旧版本/手动改出数组字典等类型，直接 boolValue 会崩。
    return [v respondsToSelector:@selector(boolValue)]?[v boolValue]:def;
}
// 方向/常亮偏好在 supportedInterfaceOrientations、shouldAutorotate、
// UIWindow layoutSubviews 等高频 hook 里被反复读，每次读都走存储
// （flock+读 config+JSON 解析），切页签批量调用即迟钝约一秒。
// 静态缓存，SetPref 写这三键时同步刷新，hook 内零磁盘读。
static BOOL FMCachedUnlockOrientation=YES;
static BOOL FMCachedLockBanRightLandscape=NO;
static BOOL FMCachedKeepScreenAwake=NO;
static BOOL FMOrientationPrefsLoaded=NO;
static void FMRefreshOrientationPrefs(void) {
    FMCachedUnlockOrientation=BoolPref(@"unlockOrientation",YES);
    FMCachedLockBanRightLandscape=BoolPref(@"lockBanRightLandscape",NO);
    FMCachedKeepScreenAwake=BoolPref(@"keepScreenAwake",NO);
    FMOrientationPrefsLoaded=YES;
}
// 关悬浮球联动：模块关时方向解锁/禁右横屏/常亮一并失效（不改用户存值，
 // 重新打开模块自动恢复）。状态缓存，启停回调同步，避免高频 hook 读存储。
static int FMModuleOnState=-1;
static BOOL FMModuleEnabled(void) {
    if(FMModuleOnState<0)
        FMModuleOnState=[[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"]?1:0;
    return FMModuleOnState==1;
}
static void FMSetModuleOn(BOOL on) { FMModuleOnState=on?1:0; }
static BOOL FMUnlockOrientation(void) {
    if(!FMModuleEnabled()) return NO;
    if(!FMOrientationPrefsLoaded) FMRefreshOrientationPrefs();
    return FMCachedUnlockOrientation;
}
static BOOL FMLockBanRightLandscape(void) {
    if(!FMModuleEnabled()) return NO;
    if(!FMOrientationPrefsLoaded) FMRefreshOrientationPrefs();
    return FMCachedLockBanRightLandscape;
}
static BOOL FMKeepScreenAwake(void) {
    if(!FMModuleEnabled()) return NO;
    if(!FMOrientationPrefsLoaded) FMRefreshOrientationPrefs();
    return FMCachedKeepScreenAwake;
}
BOOL FMBoolPrefForShake(void){ return BoolPref(@"fmShakeToggle",YES); }
// 触觉震动化开关：默认开，强度写死 100%（1），关则 0。
static CGFloat HapticStrength(void) {
    return BoolPref(@"haptic",YES)?1:0;
}
static CGFloat FloatPref(NSString *key,CGFloat def);
// 长按时长点击选秒：0.3 及 0.5-5.0 秒每 0.5 一档，默认 1 秒；旧存值就近归档。
// 旧默认 3 秒与当时闲置淡化 3 秒撞车（淡化后长按变拖动、像没反应），
// 一次性迁移：存值恰为旧默认 3 秒且未迁移过则改 1 秒并记 revision，
// 之后手动选回 3 秒不再动。存值无法区分手动选与旧默认写入，统一迁一次。
static NSArray<NSNumber *> *FMLongPressOptions(void) {
    return @[@.3,@.5,@1,@1.5,@2,@2.5,@3,@3.5,@4,@4.5,@5];
}
static CGFloat FMLongPressDuration(void) {
    if(![HostDefaults() objectForKey:Pref(@"fmLongPressDefaultRevision")]) {
        id stored=[HostDefaults() objectForKey:Pref(@"fmLongPressDuration")];
        if([stored respondsToSelector:@selector(doubleValue)] && fabs([stored doubleValue]-3)<.001)
            [HostDefaults() setObject:@1 forKey:Pref(@"fmLongPressDuration")];
        [HostDefaults() setObject:@1 forKey:Pref(@"fmLongPressDefaultRevision")];
    }
    CGFloat value=FloatPref(@"fmLongPressDuration",1);
    if(!isfinite(value)) value=1;
    CGFloat best=1,bestDiff=CGFLOAT_MAX;
    for(NSNumber *option in FMLongPressOptions()) {
        CGFloat diff=fabs(value-option.doubleValue);
        if(diff<bestDiff) { bestDiff=diff;best=option.doubleValue; }
    }
    return best;
}
static NSString *FMLongPressSeconds(CGFloat value) {
    NSString *text=[NSString stringWithFormat:@"%.1f",Clamp(value,.3,5.0)];
    while([text hasSuffix:@"0"]) text=[text substringToIndex:text.length-1];
    if([text hasSuffix:@"."]) text=[text substringToIndex:text.length-1];
    return [text stringByAppendingString:@" 秒"];
}
// Every tap-confirmation goes through here; the switch decides whether it
// happens, at fixed 100% strength. iOS 13 gained an intensity argument; older
// systems keep their fixed weight, so callers pass a value that matches the
// style they picked.
static void FMHaptic(UIImpactFeedbackStyle style,CGFloat intensity) {
    CGFloat strength=HapticStrength();
    if(strength<=0) return;
    CGFloat scaled=Clamp(intensity*strength/.5,0,1);
    UIImpactFeedbackGenerator *generator=[[UIImpactFeedbackGenerator alloc] initWithStyle:style];
    [generator prepare];
    if(@available(iOS 13.0,*)) [generator impactOccurredWithIntensity:scaled];
    else [generator impactOccurred];
}
static CGFloat FloatPref(NSString *key,CGFloat def) {
    id v=[HostDefaults() objectForKey:Pref(key)];
    return [v respondsToSelector:@selector(doubleValue)]?[v doubleValue]:def;
}

static void FMLog(NSString *event, NSString *detail);
// ---- 后台保活（fm 前缀偏好）----
// 无声音频循环：进后台才播、回前台停播；MixWithOthers 不打断正在播放的音乐，
// 停播时 NotifyOthersOnDeactivation 让被压低的音乐恢复。
static BOOL FMShakeHidden=NO;
static CMMotionManager *FMShakeMotion=nil;
static BOOL FMShakeRunning=NO;
static void FMShakeSync(void) {
    // 省电：加速度计只在模块开+摇一摇开+前台时跑，任一不满足立刻停，
    // 不再常开只在回调里丢弃。状态变化由下方通知/开关调用本函数同步。
    static dispatch_once_t shakeObsOnce; dispatch_once(&shakeObsOnce, ^{
        for(NSString *name in @[UIApplicationDidBecomeActiveNotification,
                                UIApplicationWillResignActiveNotification,
                                UIApplicationDidEnterBackgroundNotification])
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil
                queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note){
                    // WillResign 时 applicationState 仍是 Active，延一拍再判定。
                    dispatch_async(dispatch_get_main_queue(), ^{ FMShakeSync(); });
                }];
    });
    BOOL shouldRun=FMModuleEnabled() && FMBoolPrefForShake() &&
        UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
    if(!shouldRun) {
        if(FMShakeRunning) { [FMShakeMotion stopAccelerometerUpdates]; FMShakeRunning=NO; }
        return;
    }
    if(FMShakeRunning) return;
    if(!FMShakeMotion) {
        FMShakeMotion=[[CMMotionManager alloc] init];
        FMShakeMotion.accelerometerUpdateInterval=0.05;
    }
    FMShakeRunning=YES;
    {
        // 真实大幅摇动才触发：先用低通估算重力并扣除，得到手部加速度；
        // 小动静（拿起、走动、轻碰）通常不足 0.6g，单次颠簸也只有一两次
        // 方向变化。要求 1.8 秒内出现 4 次 >=1.3g 且方向反转的摆动
        // （来回约一个半周期），才算一次摇一摇。
        __block double gx=0, gy=0, gz=0; __block BOOL gravityReady=NO;
        __block double dirX=0, dirY=0, dirZ=0;
        __block NSTimeInterval firstSwing=0, lastSwing=0, quietSince=0;
        __block int swings=0; __block BOOL disarmed=NO;
        [FMShakeMotion startAccelerometerUpdatesToQueue:[NSOperationQueue mainQueue] withHandler:^(CMAccelerometerData *data, NSError *err) {
            if(err || !data) return;
            double ax=data.acceleration.x, ay=data.acceleration.y, az=data.acceleration.z;
            if(!gravityReady) { gx=ax; gy=ay; gz=az; gravityReady=YES; }
            double ux=ax-gx, uy=ay-gy, uz=az-gz;
            // 持续更新重力估算；每次重启传感器状态清零、重力重新初始化，不误触发。
            gx+=0.08*ux; gy+=0.08*uy; gz+=0.08*uz;
            extern BOOL FMBoolPrefForShake(void);
            if(!FMBoolPrefForShake()) { swings=0; disarmed=NO; return; }
            double mag=sqrt(ux*ux+uy*uy+uz*uz);
            NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
            if(disarmed) {
                // 触发后须先安静下来才重新武装，持续摇不会来回反复切换。
                if(mag<0.45) {
                    if(quietSince==0) quietSince=now;
                    else if(now-quietSince>=0.35) { disarmed=NO; swings=0; quietSince=0; }
                } else quietSince=0;
                return;
            }
            if(swings>0 && now-lastSwing>0.9) swings=0;
            if(mag>=1.3 && now-lastSwing>=0.08) {
                double nx=ux/mag, ny=uy/mag, nz=uz/mag;
                BOOL reversal=(swings==0 || nx*dirX+ny*dirY+nz*dirZ<=-0.3);
                if(reversal) {
                    if(swings==0 || now-firstSwing>1.8) { swings=1; firstSwing=now; }
                    else swings++;
                    dirX=nx; dirY=ny; dirZ=nz; lastSwing=now;
                    if(swings>=4) {
                        swings=0; disarmed=YES; quietSince=0;
                        FMShakeHidden=!FMShakeHidden;
                        // 摇一摇震动同样走触觉震动化开关：关不震，开为 100%。
                        if(FMShakeHidden) {
                            FMHaptic(UIImpactFeedbackStyleHeavy,.5);
                        } else {
                            FMHaptic(UIImpactFeedbackStyleRigid,.5);
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.07*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                                FMHaptic(UIImpactFeedbackStyleMedium,.425);
                            });
                        }
                        [[NSNotificationCenter defaultCenter] postNotificationName:@"FMShakeToggleNotification" object:nil];
                    }
                }
            }
        }];
    }
}
static AVAudioPlayer *FMKeepAlivePlayer=nil;
static NSTimer *FMKeepAliveTimer=nil;
static NSDate *FMKeepAliveStartedAt=nil;
// 保活改类别前保存的原类别/选项，停播时恢复；只在保活真播过时才动会话，
// 避免没保活时 FMKeepAliveStop 把宿主/Guest 自己的音频会话停掉或改类别。
static NSString *FMKeepAliveSavedCategory=nil;
static AVAudioSessionCategoryOptions FMKeepAliveSavedOptions=0;
static BOOL FMKeepAliveSessionOwned=NO;
static NSData *FMKeepAliveSilentWAV(void) {
    const int rate=8000,seconds=1,bytes=rate*seconds*2;
    NSMutableData *data=[NSMutableData dataWithLength:44+bytes];
    unsigned char *b=data.mutableBytes;
    memcpy(b,"RIFF",4); uint32_t riff=36+bytes; memcpy(b+4,&riff,4);
    memcpy(b+8,"WAVEfmt ",8); uint32_t fmt=16; memcpy(b+16,&fmt,4);
    uint16_t audioFmt=1,channels=1,bits=16; memcpy(b+20,&audioFmt,2); memcpy(b+22,&channels,2);
    uint32_t r=rate,byteRate=rate*2; memcpy(b+24,&r,4); memcpy(b+28,&byteRate,4);
    uint16_t blockAlign=2; memcpy(b+32,&blockAlign,2); memcpy(b+34,&bits,2);
    memcpy(b+36,"data",4); uint32_t dataSize=bytes; memcpy(b+40,&dataSize,4);
    int16_t *samples=(int16_t *)(b+44);
    for(int i=0;i<rate*seconds;i++) samples[i]=(i%2)?1:-1; // 近乎无声，避免全零被系统判定无音频
    return data;
}
static void FMKeepAliveStop(void) {
    [FMKeepAliveTimer invalidate]; FMKeepAliveTimer=nil;
    FMKeepAliveStartedAt=nil;
    BOOL wasPlaying=FMKeepAlivePlayer.isPlaying;
    if(wasPlaying) [FMKeepAlivePlayer stop];
    FMKeepAlivePlayer=nil;
    // 只有保活真在播（且会话类别是我们改的）才停会话并恢复原类别；
    // 没播时调用 Stop 不得打断应用自己的音乐/视频音频。
    if(!wasPlaying || !FMKeepAliveSessionOwned) {
        FMKeepAliveSessionOwned=NO;
        FMKeepAliveSavedCategory=nil;
        return;
    }
    FMKeepAliveSessionOwned=NO;
    AVAudioSession *session=[AVAudioSession sharedInstance];
    [session setActive:NO
        withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
    if(FMKeepAliveSavedCategory.length)
        [session setCategory:FMKeepAliveSavedCategory
                 withOptions:FMKeepAliveSavedOptions error:nil];
    FMKeepAliveSavedCategory=nil;
}
// 最小化省电保护只在 LC 本体判定：本体里没有运行任务就不保活。
// 在 App（guest）进程里保活由该 App 自己播放，关掉该 App 即随进程停止，
// guest 里不按任务数停（它自己就是那个任务）。
static BOOL FMKeepAlivePowerSaveShouldStop(void) {
    return BoolPref(@"fmKeepAlivePowerSave",YES) && FMHostUI() &&
        [LCOrbitMultitask runningTasks].count==0;
}
static void FMKeepAliveStart(void) {
    if(!FMModuleEnabled()) return; // 关悬浮球联动停保活
    if(NSProcessInfo.processInfo.isLowPowerModeEnabled) return; // 低电量模式自动暂停保活
    if(!BoolPref(@"fmKeepAliveEnabled",YES)) return;
    if(UIApplication.sharedApplication.applicationState==UIApplicationStateActive) return;
    if(FMKeepAlivePowerSaveShouldStop()) return;
    if(FMKeepAlivePlayer.isPlaying) return;
    AVAudioSession *session=[AVAudioSession sharedInstance];
    if(!FMKeepAliveSessionOwned && !FMKeepAliveSavedCategory) {
        FMKeepAliveSavedCategory=[session.category copy];
        FMKeepAliveSavedOptions=session.categoryOptions;
    }
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
    [session setActive:YES error:nil];
    NSError *error=nil;
    FMKeepAlivePlayer=[[AVAudioPlayer alloc] initWithData:FMKeepAliveSilentWAV() error:&error];
    if(!FMKeepAlivePlayer) { FMLog(@"fm-keepalive-failed",error.localizedDescription?:@"unknown"); return; }
    // 与 LCOrbitGuestVideoAutoPause 的豁免键一致：不打标记会被当普通
    // 音频在回桌面/切任务时暂停或抑制，保活就失效。
    objc_setAssociatedObject(FMKeepAlivePlayer,
        @selector(lcSanHeYiKeepAlivePlayer),@YES,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    FMKeepAlivePlayer.numberOfLoops=-1;
    FMKeepAlivePlayer.volume=0.01;
    [FMKeepAlivePlayer prepareToPlay];
    if(![FMKeepAlivePlayer play]) { FMLog(@"fm-keepalive-failed",@"play"); FMKeepAlivePlayer=nil; return; }
    FMKeepAliveSessionOwned=YES;
    // 中断后重启不重置时长：保留首次开始时间，到期判定按总时长算。
    if(!FMKeepAliveStartedAt) FMKeepAliveStartedAt=[NSDate date];
    [FMKeepAliveTimer invalidate];
    FMKeepAliveTimer=[NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *timer) {
        if(!FMModuleEnabled() || NSProcessInfo.processInfo.isLowPowerModeEnabled) {
            FMLog(@"fm-keepalive-pause",@"module-off-or-low-power");
            FMKeepAliveStop();
            return;
        }
        // 任务在后台被关完（原生任务等不走配置通知的路径）时兜底停播。
        if(FMKeepAlivePowerSaveShouldStop()) {
            FMLog(@"fm-keepalive-powersave-stop",@"timer");
            FMKeepAliveStop();
            return;
        }
        CGFloat minutes=FloatPref(@"fmKeepAliveMinutes",60);
        if(minutes>0 && FMKeepAliveStartedAt &&
           [[NSDate date] timeIntervalSinceDate:FMKeepAliveStartedAt]>=minutes*60) {
            FMLog(@"fm-keepalive-expired",[NSString stringWithFormat:@"%.0fmin",minutes]);
            FMKeepAliveStop();
        } else if(!FMKeepAlivePlayer.isPlaying) {
            // 中断/被停后重启：StartedAt 保留首次值，不续满时长。
            FMKeepAlivePlayer=nil; FMKeepAliveStart();
        }
    }];
    FMLog(@"fm-keepalive-start",nil);
}
static void FMKeepAliveSync(void) {
    if(!FMModuleEnabled() || NSProcessInfo.processInfo.isLowPowerModeEnabled ||
       !BoolPref(@"fmKeepAliveEnabled",YES)) { FMKeepAliveStop(); return; }
    if(UIApplication.sharedApplication.applicationState==UIApplicationStateActive) FMKeepAliveStop();
    else FMKeepAliveStart();
}
static NSString *StringPref(NSString *key,NSString *def) {
    id v=[HostDefaults() objectForKey:Pref(key)];
    return [v isKindOfClass:NSString.class]?v:def;
}
static void SetPref(NSString *key,id value) {
    [HostDefaults() setObject:value forKey:Pref(key)];
    if([key isEqualToString:@"unlockOrientation"] ||
       [key isEqualToString:@"lockBanRightLandscape"] ||
       [key isEqualToString:@"keepScreenAwake"]) {
        if(!FMOrientationPrefsLoaded) FMRefreshOrientationPrefs();
        if([key isEqualToString:@"unlockOrientation"])
            FMCachedUnlockOrientation=[value boolValue];
        else if([key isEqualToString:@"lockBanRightLandscape"])
            FMCachedLockBanRightLandscape=[value boolValue];
        else FMCachedKeepScreenAwake=[value boolValue];
    }
    NSError *error=[LCOrbitStorage lastError];
    if(error) [NSNotificationCenter.defaultCenter postNotificationName:@"LCOrbitConfigurationWriteFailed"
        object:nil userInfo:@{@"error":error}];
}
// 无入口旧键清理：真死键（无读写）与旧存值生效但已无设置入口的样式键，
// 启动时迁移清掉，只在存值存在时写盘。orbWidth 先折算进 orbScale 再清。
// 有入口/内部状态键（收藏、排序、画中画、独立设置、安全区、诊断、
// 最近记录、跳过版本等）不在此列。
static void FMCleanupLegacyPreferenceKeys(void) {
    static dispatch_once_t once; dispatch_once(&once, ^{
        id defaults=HostDefaults();
        if(![defaults objectForKey:Pref(@"orbScale")]) {
            id legacyWidth=[defaults objectForKey:Pref(@"orbWidth")];
            if([legacyWidth isKindOfClass:NSNumber.class])
                SetPref(@"orbScale",@(Clamp([legacyWidth doubleValue]/12.,.70,1.90)));
        }
        NSArray<NSString *> *dead=@[@"autoFade",@"preferDarkIcons",@"compactMode",
            @"previewFollowsMode",@"autoSyncSharedTweaks",@"orbWidth",
            @"appearanceMode",@"accentLight",@"accentDark",@"theme",
            @"redBreathingLight",@"blueBreathingLight",@"glowLine",@"orbGlowColor",
            @"taskSwitcherMode",@"systemMultitaskMenu",@"adaptiveActivePreviewOnly",
            @"adaptiveDockBottomGap",@"adaptiveDockIconSize",@"closeAllApps",
            @"showCloseAll",@"updateRedDot",@"redDot",@"breathingLight",@"confirm",
            @"menuExtension",@"menuCornerRadius",@"menuCurveSoftness",
            @"menuCompactIconSize",@"menuListIconSize",@"menuTopPadding",
            @"orbSnapDuration",@"orbSnapDamping",@"glassTint",@"clearGlass",
            @"iconFrame",@"roundedTop",@"panelScale"];
        for(NSString *key in dead)
            if([defaults objectForKey:Pref(key)])
                [defaults removeObjectForKey:Pref(key)];
        for(NSString *key in [[defaults dictionaryRepresentation] allKeys])
            if([key hasPrefix:Pref(@"stealth.")])
                [defaults removeObjectForKey:key];
    });
}
// 坞房子按钮回 LC 的 APP 界面（不是停在源/模块/设置页）：
// 在宿主窗口里找标签栏，按标题/启动器定位 APP 页并选中；
// 经典单开从应用内点房子会切回 LC 进程，先记 fmReturnAppTab，
// 回宿主后由轮询/install 消费（见 consumeReturnAppTabIfNeeded）。
static BOOL FMVCContainsLauncher(UIViewController *vc, NSUInteger depth) {
    if(!vc || depth>12) return NO;
    if([NSStringFromClass(vc.class) isEqualToString:@"LCATLauncherViewController"]) return YES;
    if([vc isKindOfClass:UINavigationController.class]) {
        for(UIViewController *child in ((UINavigationController *)vc).viewControllers)
            if(FMVCContainsLauncher(child,depth+1)) return YES;
    }
    for(UIViewController *child in vc.childViewControllers)
        if(FMVCContainsLauncher(child,depth+1)) return YES;
    return NO;
}
static BOOL FMSelectAppTabInVC(UIViewController *vc, NSUInteger depth) {
    if(!vc || depth>12) return NO;
    // 我们自己的五标签管理页不是 LC 宿主标签栏，别选错。
    if([vc.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) return NO;
    if([vc isKindOfClass:UITabBarController.class]) {
        UITabBarController *tabs=(UITabBarController *)vc;
        for(NSUInteger i=0;i<tabs.viewControllers.count;i++) {
            UIViewController *child=tabs.viewControllers[i];
            NSString *title=(child.tabBarItem.title ?: @"").lowercaseString;
            if(!title.length && i<tabs.tabBar.items.count)
                title=(tabs.tabBar.items[i].title ?: @"").lowercaseString;
            BOOL isApp=[title isEqualToString:@"app"] || [title isEqualToString:@"apps"] ||
                       [title isEqualToString:@"我的应用"] ||
                       FMVCContainsLauncher(child,0);
            if(isApp) { tabs.selectedIndex=i; return YES; }
        }
        // LC 四标签顺序：0=源，1=App，2=模块，3=设置（与源页判定同口径）。
        // 旧兜底选 0 会落到源页，不是应用列表。
        if(tabs.viewControllers.count>=4) { tabs.selectedIndex=1; return YES; }
        return NO;
    }
    if([vc isKindOfClass:UINavigationController.class]) {
        for(UIViewController *child in ((UINavigationController *)vc).viewControllers)
            if(FMSelectAppTabInVC(child,depth+1)) return YES;
    }
    for(UIViewController *child in vc.childViewControllers)
        if(FMSelectAppTabInVC(child,depth+1)) return YES;
    if(vc.presentedViewController)
        return FMSelectAppTabInVC(vc.presentedViewController,depth+1);
    return NO;
}
static BOOL FMSelectAppTab(void) {
    if(!FMHostUI()) return NO;
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if(![scene isKindOfClass:UIWindowScene.class] ||
           scene.activationState!=UISceneActivationStateForegroundActive) continue;
        for(UIWindow *window in ((UIWindowScene *)scene).windows) {
            if(window.hidden || window.alpha<0.01 ||
               window.windowLevel>=UIWindowLevelAlert) continue;
            NSString *rootCls=NSStringFromClass(window.rootViewController.class);
            if([rootCls isEqualToString:@"LCOrbitOverlayViewController"]) continue;
            if(FMSelectAppTabInVC(window.rootViewController,0)) return YES;
        }
    }
    return NO;
}
// Cold-start auto-launch state, declared early: rememberCurrentApp must
// not overwrite the saved last app with "ui" before the one-shot
// auto-launch decision has run (that overwrite was why 启动上次的页面
// never launched anything: installIfPossible remembered home first).
static BOOL sHasAttemptedAutoLaunch=NO;
static BOOL sAutoLaunchScheduled=NO;
// Recency is independent of manual menu order and favorites. Store scoped
// identities so private/shared apps with identical filenames stay distinct.
static void FMRememberOpenedApp(NSDictionary *app) {
    if(![app isKindOfClass:NSDictionary.class] || [app[@"builtin"] boolValue]) return;
    NSString *key=FMAppKey(app);
    if(!key.length || [key isEqualToString:@"ui"] || [key isEqualToString:@"builtin/SideStore"]) return;
    // 始终记录最后活跃的应用标识，供“启动自动打开上次应用”功能使用
    SetPref(@"lastActiveAppKey",key);
    // 最近打开始终记录（不只在置顶开关开时）：从列表点开的软件
    // 要优先排最上，排序时读这份记录；开关只管是否全量按最近排。
    id stored=[HostDefaults() objectForKey:Pref(@"recentOpenedAppKeys")];
    NSArray *previous=[stored isKindOfClass:NSArray.class]?stored:@[];
    if([previous.firstObject isEqualToString:key]) return;
    NSMutableArray<NSString *> *recent=[NSMutableArray arrayWithObject:key];
    for(id item in previous) {
        if([item isKindOfClass:NSString.class] && ![item isEqualToString:key] && recent.count<40)
            [recent addObject:item];
    }
    SetPref(@"recentOpenedAppKeys",recent);
}


// File work stays off the UI thread. Launch waits for sharing so the next
// shared Guest sees the updated dylib rather than racing the copy.
static void FMSyncSharedTweaks(void (^completion)(void)) {
    if(!FMHostUI() || ![LCOrbitTweakSync automaticSyncEnabled]) {
        if(completion) completion();
        return;
    }
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once,^{queue=dispatch_queue_create("LCOrbit.automatic-sharing",DISPATCH_QUEUE_SERIAL);});
    dispatch_async(queue,^{
        [LCOrbitTweakSync syncAutomaticallyIfNeeded];
        if(completion) dispatch_async(dispatch_get_main_queue(),completion);
    });
}

// Local diagnostics: bounded rotation, no app content, certificates or secrets.
static void FMLog(NSString *event, NSString *detail) {
    [LCOrbitLog appendEvent:event details:detail kind:@"runtime"];
}


// Public Guest APIs are implemented in LCOrbitGuestService for all future modules.
static NSArray<NSDictionary*> *InstalledApps(void) { return [LCOrbitGuestService installedApps]; }

// One drawer opening used to walk the inventory four to five times: the toggle,
// the active-app bookkeeping and every visibleApps caller each rescanned both
// roots, parsed LCAppInfo.plist plus Info.plist per app and canonicalised every
// folder. A snapshot holds a single opening to one scan. Writes invalidate it
// explicitly, so hidden/locked state never comes back stale.
static NSArray<NSDictionary*> *FMInstalledAppsSnapshot;
static CFTimeInterval FMInstalledAppsSnapshotAt;
static BOOL FMInstalledAppsSnapshotValid;
static void FMInvalidateInstalledApps(void) {
    FMInstalledAppsSnapshotValid=NO;
    FMInstalledAppsSnapshot=nil;
}
static NSArray<NSDictionary*> *InstalledAppsCached(void) {
    CFTimeInterval now=CACurrentMediaTime();
    if(FMInstalledAppsSnapshotValid && FMInstalledAppsSnapshot && now-FMInstalledAppsSnapshotAt<1.5)
        return FMInstalledAppsSnapshot;
    NSArray<NSDictionary*> *fresh=InstalledApps();
    FMInstalledAppsSnapshot=fresh?:@[];
    FMInstalledAppsSnapshotAt=now;
    FMInstalledAppsSnapshotValid=YES;
    return FMInstalledAppsSnapshot;
}

static BOOL FMSetAppHidden(NSDictionary *app, BOOL hidden) {
    NSString *folder=app[@"folder"];
    if(![folder isKindOfClass:NSString.class] || !folder.length) return NO;
    // 统一走 LCATHostBridge：同步 LC 内存中的 LCAppInfo + 写 LCAppInfo.plist。
    // 还原改坞前的原逻辑：隐藏连带上锁、取消隐藏连带解锁（原版
    // FMSetAppHidden 即如此）。上一批解耦只改 isHidden，取消隐藏后
    // isLocked 残留，没隐藏的应用也挂锁标。
    // 同名应用私有/共享两份一起改，避免一份隐藏一份显示。
    Class bridge=NSClassFromString(@"LCATHostBridge");
    SEL sel=@selector(setAppFolderPath:hidden:);
    NSMutableSet<NSString *> *folders=[NSMutableSet setWithObject:folder];
    NSString *path=app[@"path"];
    if([path isKindOfClass:NSString.class] && path.length) {
        for(NSDictionary *item in InstalledAppsCached()) {
            if([item[@"path"] isEqualToString:path] &&
               [item[@"folder"] isKindOfClass:NSString.class] && [item[@"folder"] length])
                [folders addObject:item[@"folder"]];
        }
    }
    BOOL ok=YES;
    for(NSString *target in folders) {
        BOOL one=NO;
        if(bridge && [bridge respondsToSelector:sel]) {
            one=((BOOL (*)(id,SEL,id,BOOL))objc_msgSend)(bridge,sel,target,hidden);
        } else {
            NSString *file=[target stringByAppendingPathComponent:@"LCAppInfo.plist"];
            NSMutableDictionary *info=[NSMutableDictionary dictionaryWithContentsOfFile:file]
                ?: [NSMutableDictionary dictionary];
            info[@"isHidden"]=@(hidden);
            info[@"isLocked"]=@(hidden);
            NSError *error=nil;
            NSData *data=[NSPropertyListSerialization dataWithPropertyList:info
                format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
            one=data && [data writeToFile:file options:NSDataWritingAtomic error:&error];
        }
        ok=one && ok;
    }
    // 成功、部分成功、失败都失效缓存并通知刷新：失败时界面不能
    // 继续显示旧状态（可能一份已改一份没改），重扫以真实状态为准。
    FMInvalidateInstalledApps();
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCAppHiddenStateChanged"
                                                      object:@"floatingMenu"];
    FMLog(ok?@"app-hide-toggle":@"app-hide-failed",
          [NSString stringWithFormat:@"app=%@ hidden=%d copies=%lu",
          FMAppKey(app),hidden,(unsigned long)folders.count]);
    return ok;
}

// UIScreen describes the display's base appearance; a Guest's UIWindowScene
// can report its own forced Light/Dark appearance instead of the device choice.
// Read screen traits first so "Follow System" does not inherit Guest styling.
static __weak UIWindowScene *FMStyleScene;
static UIUserInterfaceStyle FMLastResolvedSystemStyle=UIUserInterfaceStyleLight;
static BOOL FMValidStyle(UIUserInterfaceStyle style) {
    return style==UIUserInterfaceStyleLight || style==UIUserInterfaceStyleDark;
}
static UIUserInterfaceStyle FMSystemAppearance(void) {
    UIUserInterfaceStyle style=UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    if(!FMValidStyle(style)) {
        style=FMStyleScene.traitCollection.userInterfaceStyle;
        if(!FMValidStyle(style)) {
            for(UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                if(![scene isKindOfClass:UIWindowScene.class] ||
                   scene.activationState!=UISceneActivationStateForegroundActive) continue;
                style=((UIWindowScene *)scene).traitCollection.userInterfaceStyle;
                if(FMValidStyle(style)) break;
            }
        }
    }
    // Retain the last resolved style during transient Unspecified traits.
    if(FMValidStyle(style)) FMLastResolvedSystemStyle=style;
    return FMLastResolvedSystemStyle;
}
static UIUserInterfaceStyle FMMenuOverride(void) {
    // Fixed Follow System, but pin it explicitly: Unspecified inherits the
    // Guest's UIUserInterfaceStyle=Light / parent-window trait in some apps.
    // Override only our module view, never LCOrbit's shared UIWindow.
    return FMSystemAppearance();
}
static BOOL FMMenuDark(void) { return FMSystemAppearance()==UIUserInterfaceStyleDark; }
typedef NS_ENUM(NSUInteger, FMColorRole) {
    FMColorAccent, FMColorText, FMColorSecondary, FMColorBackground,
    FMColorSurface, FMColorGlass, FMColorRow, FMColorTool, FMColorBorder
};
static UIColor *FMFromHex(NSString *hex, unsigned fallback) {
    unsigned rgb=fallback;
    if([hex isKindOfClass:NSString.class] && hex.length==7 && [hex hasPrefix:@"#"]) {
        unsigned value=0;
        NSScanner *scanner=[NSScanner scannerWithString:[hex substringFromIndex:1]];
        if([scanner scanHexInt:&value] && scanner.isAtEnd) rgb=value;
    }
    return RGBA(((rgb>>16)&255)/255.,((rgb>>8)&255)/255.,(rgb&255)/255.,1);
}
static UIColor *FMMix(UIColor *a,UIColor *b,CGFloat ratio) {
    CGFloat ar=0,ag=0,ab=0,alpha=0,br=0,bg=0,bb=0;
    [a getRed:&ar green:&ag blue:&ab alpha:&alpha];
    [b getRed:&br green:&bg blue:&bb alpha:&alpha];
    ratio=Clamp(ratio,0,1);
    return RGBA(ar+(br-ar)*ratio,ag+(bg-ag)*ratio,ab+(bb-ab)*ratio,1);
}
static UIColor *FMAccentFor(BOOL dark) {
    if(BoolPref(@"easterEggIOSTheme", NO)) {
        return FMFromHex(dark?@"#0A84FF":@"#007AFF", dark?0x0A84FF:0x007AFF);
    }
    return FMFromHex(nil,dark?0x8AC9FF:0x245DAB);
}
static UIColor *FMThemeColor(FMColorRole role) {
    BOOL dark=FMMenuDark();
    if(BoolPref(@"easterEggIOSTheme", NO)) {
        switch(role) {
            case FMColorAccent:
                return FMFromHex(dark?@"#0A84FF":@"#007AFF", dark?0x0A84FF:0x007AFF);
            case FMColorText:
                return FMFromHex(dark?@"#FFFFFF":@"#000000", dark?0xFFFFFF:0x000000);
            case FMColorSecondary:
                return FMFromHex(@"#8E8E93", 0x8E8E93);
            case FMColorBackground:
                return FMFromHex(dark?@"#000000":@"#F2F2F7", dark?0x000000:0xF2F2F7);
            case FMColorSurface:
                return FMFromHex(dark?@"#1C1C1E":@"#FFFFFF", dark?0x1C1C1E:0xFFFFFF);
            case FMColorGlass:
                return FMFromHex(dark?@"#2C2C2E":@"#E5E5EA", dark?0x2C2C2E:0xE5E5EA);
            case FMColorRow:
                return FMFromHex(dark?@"#1C1C1E":@"#FFFFFF", dark?0x1C1C1E:0xFFFFFF);
            case FMColorTool:
                return FMFromHex(dark?@"#2C2C2E":@"#E5E5EA", dark?0x2C2C2E:0xE5E5EA);
            case FMColorBorder:
                return FMFromHex(dark?@"#38383A":@"#D1D1D6", dark?0x38383A:0xD1D1D6);
        }
    }
    UIColor *accent=FMAccentFor(dark);
    UIColor *surface=FMFromHex(nil,dark?0x1A2537:0xFFFFFF);
    switch(role) {
        case FMColorAccent: return accent;
        case FMColorText: return FMFromHex(nil,dark?0xF3F7FF:0x182638);
        case FMColorSecondary: return FMFromHex(nil,dark?0xC3CEDE:0x4B5B6C);
        case FMColorBackground: return FMMix(FMFromHex(nil,dark?0x0B1220:0xF7F9FD),accent,dark?.12:.085);
        case FMColorSurface: return FMMix(surface,accent,dark?.21:.075);
        case FMColorGlass: return FMMix(FMFromHex(nil,dark?0x22334A:0xF2F8FF),accent,.38);
        case FMColorRow: return FMMix(surface,accent,dark?.36:.18);
        case FMColorTool: return FMMix(surface,accent,dark?.43:.24);
        case FMColorBorder: return FMMix(FMFromHex(nil,dark?0x6B829A:0x97A8B8),accent,.36);
    }
    return surface;
}
static UIColor *FMAccent(void) { return FMThemeColor(FMColorAccent); }
static UIColor *FMSwitchGreen(void) {
    return [UIColor colorWithRed:52/255.0 green:199/255.0 blue:89/255.0 alpha:1.0];
}
// 宠物商店页（LCOrbitPetSettingsVC 等）用的主题：把微珠现有配色喂给上游
// LCOrbitSettingsTheme，宠物页与微珠设置页同色。移植自上游 FMCurrentSettingsTheme。
static LCOrbitSettingsTheme *FMCurrentSettingsTheme(void) {
    LCOrbitSettingsTheme *theme=[LCOrbitSettingsTheme new];
    theme.background=FMThemeColor(FMColorBackground);
    theme.surface=FMThemeColor(FMColorSurface);
    theme.muted=FMThemeColor(FMColorTool);
    theme.text=FMThemeColor(FMColorText);
    theme.secondary=FMThemeColor(FMColorSecondary);
    theme.border=FMThemeColor(FMColorBorder);
    theme.accent=FMAccent();
    theme.switchGreen=FMSwitchGreen();
    theme.dark=FMMenuDark();
    return theme;
}
// 宠物形态判定：先读快照里的 petInBead（便宜），关着时不碰宠物运行时，
// 没选宠物/没开形态时悬浮球与原来完全一致。
static BOOL FMPetFormEnabled(void) {
    return BoolPref(@"petInBead",NO) &&
        LCOrbitPetRuntime.sharedRuntime.shouldDisplayPetInBead;
}
static CGFloat FMPetOrbSize(void) {
    return (CGFloat)LCOrbitClampPetSize((NSInteger)lround(FloatPref(@"petSize",85)));
}
// 宠物靠边/探头/可见三档的中心 X（上游 FMPetCenterX，公式在 LCOrbitPetCenterX）。
static CGFloat FMPetCenterX(UIView *host, LCOrbitPetPosition position, BOOL onLeft, CGFloat size) {
    return CGRectGetMinX(host.bounds)+LCOrbitPetCenterX(position,onLeft,CGRectGetWidth(host.bounds),size);
}
static CGFloat FMPetCenterY(UIView *host, CGFloat size, CGFloat requested) {
    CGFloat top=CGRectGetMinY(host.bounds)+host.safeAreaInsets.top+size*.5+6;
    CGFloat bottom=CGRectGetMaxY(host.bounds)-host.safeAreaInsets.bottom-size*.5-8;
    return Clamp(requested,top,MAX(top,bottom));
}
// 经典宠物（无主题 motion 规格）的靠边隐藏/探头由宿主移动悬浮球实现；
// 带主题 motion 的宠物自己移动 superview，只需关掉 autoresizing。
// 移植自上游 FMConnectPetMotion。
static void FMConnectPetMotion(LCOrbitPetBeadView *pet,UIView *body) {
    if(pet.usesThemeMotion) {
        pet.autoresizingMask=UIViewAutoresizingNone;
        return;
    }
    __weak UIView *weakBody=body;
    __weak LCOrbitPetBeadView *weakPet=pet;
    pet.onDockStateChanged=^(LCOrbitPetPosition position,CGFloat alpha,BOOL cancelledPeek) {
        UIView *orb=weakBody;
        LCOrbitPetBeadView *sprite=weakPet;
        UIView *host=orb.superview;
        if(!host || sprite.superview!=orb) return;
        if(sprite.dragging) {
            sprite.alpha=1;
            return;
        }
        CGFloat size=orb.bounds.size.width;
        CGFloat targetX=FMPetCenterX(host,position,sprite.onLeft,size);
        CGFloat targetY=FMPetCenterY(host,size,orb.center.y);
        orb.transform=CGAffineTransformIdentity;
        void (^move)(void)=^{
            orb.center=CGPointMake(targetX,targetY);
            sprite.alpha=alpha;
        };
        UIViewAnimationOptions options=UIViewAnimationOptionBeginFromCurrentState|UIViewAnimationOptionAllowUserInteraction;
        if(position==LCOrbitPetPositionDocked) {
            [UIView animateWithDuration:cancelledPeek?.35:.45 delay:0
                options:options|UIViewAnimationOptionCurveEaseInOut animations:move completion:nil];
        } else {
            [UIView animateWithDuration:position==LCOrbitPetPositionPeeking?.45:.35 delay:0
                usingSpringWithDamping:.8 initialSpringVelocity:.6
                options:options|UIViewAnimationOptionCurveEaseOut animations:move completion:nil];
        }
    };
}
static CGFloat FMOrbScale(void) {
    // 悬浮球大小三档 36/48/72，默认 72（orbScale=72/54）；旧滑杆存值就近归档。
    return Clamp(FloatPref(@"orbScale",72.0/54.0),36.0/54.0,72.0/54.0);
}
static CGFloat FMOrbDiameter(void);
// Ball appearance (managed in 悬浮球管理): size options 36/48/72 (default 72),
// blink interval 0.5-3.0s (default 1.5), colour is an index into the palette.
static NSArray<UIColor *> *FMOrbColors(void) {
    return @[UIColor.whiteColor,
             [UIColor colorWithRed:.10 green:.10 blue:.12 alpha:1],
             [UIColor colorWithRed:.04 green:.52 blue:1 alpha:1],
             [UIColor colorWithRed:.20 green:.78 blue:.35 alpha:1],
             [UIColor colorWithRed:1 green:.58 blue:0 alpha:1],
             [UIColor colorWithRed:1 green:.23 blue:.19 alpha:1],
             [UIColor colorWithRed:.62 green:.36 blue:1 alpha:1]];
}
static NSInteger FMOrbColorIndex(void) {
    return (NSInteger)Clamp(FloatPref(@"fmOrbColor",5),0,6);
}
// 小圆点闪烁选项：0.5-3.0 秒，每 0.5 一档，默认 1.5；旧存值就近归档。
static CGFloat FMOrbBlinkInterval(void) {
    CGFloat value=FloatPref(@"fmOrbBlinkInterval",1.5);
    if(!isfinite(value)) value=1.5;
    return round(Clamp(value,.5,3.0)*2)/2;
}
static NSString *FMOrbBlinkText(CGFloat value) {
    NSString *text=[NSString stringWithFormat:@"%.1f",Clamp(value,.5,3.0)];
    while([text hasSuffix:@"0"]) text=[text substringToIndex:text.length-1];
    if([text hasSuffix:@"."]) text=[text substringToIndex:text.length-1];
    return [text stringByAppendingString:@" 秒"];
}
// Floating dock (悬浮坞): the classic drawer is now always the edge-docked
// vertical icon strip from LC's multitask settings screenshot -- icons only,
// house tile at the foot returns home. The old list/compact choice is gone;
// compactMode is kept only as a legacy stored key.
static BOOL FMDockStyle(void) { return YES; }
// 悬浮坞无设置项：宽度固定 80、图标 56，运行呼吸灯固定雾霭蓝。
static CGFloat FMDockWidth(void) { return 80; }
static CGFloat FMDockIconSize(void) { return 56; }
static CGFloat FMDockRowHeight(void) { return MAX(63,FMDockIconSize()+10); }
static UIColor *FMDockBreathColor(void) {
    return [UIColor colorWithRed:.04 green:.52 blue:1 alpha:1]; // 雾霭蓝
}
static NSArray<NSDictionary *> *FMOrbStyleOptions(void) {
    static NSArray *options;static dispatch_once_t once;
    dispatch_once(&once, ^{ options=@[
        @{@"key":@"fadeDelay",@"title":@"闲置多久后淡化",@"min":@(1),@"max":@(6),@"default":@(3),@"unit":@"秒",@"step":@(1)},
        @{@"key":@"fadedOpacity",@"title":@"淡化后的透明度",@"min":@(0.05),@"max":@(0.6),@"default":@(0.35),@"unit":@"%",@"step":@(0.05)},
    ]; });
    return options;
}
static NSArray<NSDictionary *> *FMMenuStyleOptions(void) {
    // 坞样式已固定（宽度 80、图标 56）：这些只剩固定默认值供几何计算，
    // 旧存值由 FMCleanupLegacyPreferenceKeys 迁移清掉，不再无入口生效。
    return @[
        @{@"key":@"menuExtension",@"title":@"上下延展长度",@"min":@28,@"max":@28,@"default":@28,@"unit":@"点",@"step":@1},
        @{@"key":@"menuCornerRadius",@"title":@"外框圆角半径",@"min":@26,@"max":@26,@"default":@26,@"unit":@"点",@"step":@1},
        @{@"key":@"menuCurveSoftness",@"title":@"凹角弧度",@"min":@.64,@"max":@.64,@"default":@.64,@"unit":@"%",@"step":@.01},
        @{@"key":@"menuListIconSize",@"title":@"列表模式图标大小",@"min":@36,@"max":@36,@"default":@36,@"unit":@"点",@"step":@1},
        @{@"key":@"menuTopPadding",@"title":@"上方留白",@"min":@0,@"max":@0,@"default":@0,@"unit":@"点",@"step":@1}
    ];
}
// 坞样式固定值（min=max=default）：直接回默认，不读旧存值。
static CGFloat FMMenuStyleValue(NSString *key) {
    for(NSDictionary *option in FMMenuStyleOptions())
        if([option[@"key"] isEqualToString:key]) return [option[@"default"] doubleValue];
    return 0;
}
static CGFloat FMOrbStyleValue(NSString *key) {
    // 闲置淡化默认改回 3 秒（上一版默认 5 秒）：只迁上一版已迁移过的
    // 用户（revision=1 且存值恰为旧默认 5）到 3；从未迁移过的存值 5
    // 是更早手动选的，不动；其他档位不动。迁后记 revision=2，
    // 之后手动选回 5 秒不再动。无存值走新默认 3。
    if([key isEqualToString:@"fadeDelay"]) {
        id revision=[HostDefaults() objectForKey:Pref(@"fmFadeDelayDefaultRevision")];
        if(![revision respondsToSelector:@selector(integerValue)] || [revision integerValue]<2) {
            id stored=[HostDefaults() objectForKey:Pref(@"fadeDelay")];
            if(revision && [stored respondsToSelector:@selector(doubleValue)] && fabs([stored doubleValue]-5)<.001)
                [HostDefaults() setObject:@3 forKey:Pref(@"fadeDelay")];
            [HostDefaults() setObject:@2 forKey:Pref(@"fmFadeDelayDefaultRevision")];
        }
    }
    // 淡化后透明度默认 20% 改 35%：存值恰为旧默认且未迁移过则一次性
    // 迁移并记 revision，之后手动选回 20% 不再动；其他档位不动。
    // 存值无法区分手动选与旧默认写入，统一迁一次（同长按 revision 机制）。
    if([key isEqualToString:@"fadedOpacity"] &&
       ![HostDefaults() objectForKey:Pref(@"fmFadedOpacityDefaultRevision")]) {
        id stored=[HostDefaults() objectForKey:Pref(@"fadedOpacity")];
        if([stored respondsToSelector:@selector(doubleValue)] && fabs([stored doubleValue]-0.2)<.001)
            [HostDefaults() setObject:@0.35 forKey:Pref(@"fadedOpacity")];
        [HostDefaults() setObject:@1 forKey:Pref(@"fmFadedOpacityDefaultRevision")];
    }
    for(NSDictionary *option in FMOrbStyleOptions()) if([option[@"key"] isEqualToString:key]) {
        CGFloat fallback=[option[@"default"] doubleValue];
        CGFloat value=FloatPref(key,fallback);
        return Clamp(isfinite(value)?value:fallback,[option[@"min"] doubleValue],[option[@"max"] doubleValue]);
    }
    return 0;
}
// The side silhouettes (the docked handle, the drawer) are members of one
// nine-segment family (M C L C L C L C Z), so any frame between two of them moves
// a handful of parameters instead of blending Bezier controls, which would bulge
// the shoulders. Values describe a right-hand dock; callers mirror the finished
// path for a left dock. A root flare with a negative vertical size is a convex
// corner of the body instead of a concave flare onto the wall.
typedef struct {
    CGFloat left,top,wall,bottom; // inner edge, top and bottom at the wall, docking wall
    CGFloat rx,ryt,ryb;           // root flares: horizontal size, vertical size of the top and the bottom one
    CGFloat a,b;                  // flare handle ratios (vertical / horizontal)
    CGFloat rdx,rdy,kx,ky;        // inner corners: radii and handle lengths
} FMNotchParams;
static inline CGFloat FMLerp(CGFloat from,CGFloat to,CGFloat t) { return from+(to-from)*t; }
static inline CGFloat FMSmooth(CGFloat x) { x=Clamp(x,0,1); return x*x*(3-2*x); }
static UIBezierPath *FMNotchFamilyPath(FMNotchParams p) {
    CGFloat x1=p.wall-p.rx,x2=p.left+p.rdx;
    CGFloat t0=p.top+p.ryt,b0=p.bottom-p.ryb;
    UIBezierPath *path=[UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(p.wall,p.top)];
    [path addCurveToPoint:CGPointMake(x1,t0)
            controlPoint1:CGPointMake(p.wall,p.top+p.ryt*p.a)
            controlPoint2:CGPointMake(x1+p.rx*p.b,t0)];
    [path addLineToPoint:CGPointMake(x2,t0)];
    [path addCurveToPoint:CGPointMake(p.left,t0+p.rdy)
            controlPoint1:CGPointMake(x2-p.kx,t0)
            controlPoint2:CGPointMake(p.left,t0+p.rdy-p.ky)];
    [path addLineToPoint:CGPointMake(p.left,b0-p.rdy)];
    [path addCurveToPoint:CGPointMake(x2,b0)
            controlPoint1:CGPointMake(p.left,b0-p.rdy+p.ky)
            controlPoint2:CGPointMake(x2-p.kx,b0)];
    [path addLineToPoint:CGPointMake(x1,b0)];
    [path addCurveToPoint:CGPointMake(p.wall,p.bottom)
            controlPoint1:CGPointMake(x1+p.rx*p.b,b0)
            controlPoint2:CGPointMake(p.wall,p.bottom-p.ryb*p.a)];
    [path closePath];
    return path;
}
// The drawer's head: an ordinary rounded corner against the wall, with only its foot
// flowing into the screen edge, or the sweep at both ends it used to have. Read as a
// number, because the geometry tests reach the settings through FloatPref alone.
static BOOL FMDrawerRoundedTop(void) { return YES; }
// The open drawer, exactly as FMSideNotchPath draws it.
static FMNotchParams FMDrawerNotchParams(CGFloat w,CGFloat h,BOOL compact) {
    CGFloat r=MIN(FMMenuStyleValue(@"menuExtension")*(compact?26./28:30./28),MIN(w*.48,h*.17));
    CGFloat radius=MIN(FMMenuStyleValue(@"menuCornerRadius")*(compact?1:30./26),MIN(w-r,h*.25));
    CGFloat softness=FMMenuStyleValue(@"menuCurveSoftness");
    // A root flare with a negative vertical size is a convex corner of the body instead of a
    // flare onto the wall, so the head becomes an ordinary corner by moving the wall's start
    // down by the corner's own height and taking the flare back up by the same amount.
    BOOL rounded=FMDrawerRoundedTop();
    FMNotchParams p={0,rounded?radius:0,w,h,r,rounded?-radius:r,r,softness,1,
                     radius,radius,radius,radius*(1-(1-softness)*1.25)};
    return p;
}
// A mirrored, gently concave inner shoulder joins the side edge to the drawer.
// The glass and its shadow use exactly the same path.
static UIBezierPath *FMSideNotchPath(CGRect bounds, BOOL dockLeft, BOOL compact, BOOL collapsed) {
    CGFloat w=CGRectGetWidth(bounds),h=CGRectGetHeight(bounds);
    UIBezierPath *path;
    if(collapsed) {
        path=[UIBezierPath bezierPathWithOvalInRect:bounds];
    } else {
        CGFloat r=MIN(FMMenuStyleValue(@"menuExtension")*(compact?26./28:30./28),MIN(w*.48,h*.17));
        path=[UIBezierPath bezierPath];
        CGFloat radius=MIN(FMMenuStyleValue(@"menuCornerRadius")*(compact?1:30./26),MIN(w-r,h*.25));
        CGFloat softness=FMMenuStyleValue(@"menuCurveSoftness");
        // Keep extension and the inward-facing corner radius independent. top is where the
        // wall begins and t0 the body's own top edge: a rounded head drops the one and lifts
        // the other, a swept head is the mirror of the foot. Same curve either way, and the
        // same one FMDrawerNotchParams describes.
        BOOL rounded=FMDrawerRoundedTop();
        CGFloat top=rounded?radius:0,t0=rounded?0:r;
        [path moveToPoint:CGPointMake(w,top)];
        [path addCurveToPoint:CGPointMake(w-r,t0)
                controlPoint1:CGPointMake(w,top+(t0-top)*softness)
                controlPoint2:CGPointMake(w,t0)];
        CGFloat inner=radius;
        [path addLineToPoint:CGPointMake(inner,t0)];
        [path addCurveToPoint:CGPointMake(0,t0+radius)
                controlPoint1:CGPointMake(0,t0)
                controlPoint2:CGPointMake(0,t0+radius*(1-softness)*1.25)];
        [path addLineToPoint:CGPointMake(0,h-r-radius)];
        [path addCurveToPoint:CGPointMake(inner,h-r)
                controlPoint1:CGPointMake(0,h-r-radius*(1-softness)*1.25)
                controlPoint2:CGPointMake(0,h-r)];
        [path addLineToPoint:CGPointMake(w-r,h-r)];
        [path addCurveToPoint:CGPointMake(w,h)
                controlPoint1:CGPointMake(w,h-r)
                controlPoint2:CGPointMake(w,h-r*softness)];
        [path closePath];
    }
    if(dockLeft) {
        CGAffineTransform flip=CGAffineTransformMake(-1,0,0,1,w,0);
        [path applyTransform:flip];
    }
    return path;
}
static void FMApplySideNotch(UIView *glass,CALayer *shadow,BOOL dockLeft,BOOL compact,BOOL collapsed) {
    UIBezierPath *outline=FMSideNotchPath(glass.bounds,dockLeft,compact,collapsed);
    CAShapeLayer *clip=[CAShapeLayer layer];
    clip.frame=glass.bounds;
    clip.path=outline.CGPath;
    // Rounded-rectangle clipping would cut off the reverse shoulders.
    glass.layer.cornerRadius=0;
    glass.layer.borderWidth=0;
    glass.layer.mask=clip;
    shadow.shadowPath=outline.CGPath;
    // Native glass shades a rectangular boundary. Trace only the custom
    // contour so the reverse shoulders retain a quiet glass-edge highlight.
    CAShapeLayer *rim=[CAShapeLayer layer];
    rim.frame=glass.bounds;
    rim.path=outline.CGPath;
    rim.fillColor=UIColor.clearColor.CGColor;
    // The docked handle is a small shape with nothing but its own outline to stand on,
    // and on a pale screen a fainter one than this disappears into the wallpaper.
    rim.strokeColor=[(collapsed && !FMMenuDark()?UIColor.blackColor:UIColor.whiteColor) colorWithAlphaComponent:
        collapsed?(FMMenuDark()?.42:.32):(FMMenuDark()?.32:.58)].CGColor;
    rim.lineWidth=collapsed?.7:.75;
    [glass.layer addSublayer:rim];
    if(!collapsed) {
        // A broad, low-opacity reflection gives the custom silhouette depth
        // without replacing the live system material with an opaque fill.
        CAGradientLayer *reflection=[CAGradientLayer layer];
        reflection.frame=glass.bounds;
        reflection.colors=@[(id)[UIColor.whiteColor colorWithAlphaComponent:.13].CGColor,
                            (id)[UIColor.whiteColor colorWithAlphaComponent:.025].CGColor,
                            (id)[UIColor.blackColor colorWithAlphaComponent:.08].CGColor,
                            (id)[UIColor.whiteColor colorWithAlphaComponent:.07].CGColor];
        reflection.locations=@[@0,@.24,@.72,@1];
        reflection.startPoint=CGPointMake(dockLeft?1:0,0);
        reflection.endPoint=CGPointMake(dockLeft?0:1,1);
        [glass.layer insertSublayer:reflection atIndex:1];
    }
}
// FMDrawerMotion:begin
// The drawer grows out of the docked handle as one continuous outline, a move
// between two members of the notch family (see FMNotchParams).
static FMNotchParams FMNotchLerp(FMNotchParams a,FMNotchParams b,CGFloat t) {
    FMNotchParams p={FMLerp(a.left,b.left,t),FMLerp(a.top,b.top,t),FMLerp(a.wall,b.wall,t),FMLerp(a.bottom,b.bottom,t),
        FMLerp(a.rx,b.rx,t),FMLerp(a.ryt,b.ryt,t),FMLerp(a.ryb,b.ryb,t),FMLerp(a.a,b.a,t),FMLerp(a.b,b.b,t),
        FMLerp(a.rdx,b.rdx,t),FMLerp(a.rdy,b.rdy,t),FMLerp(a.kx,b.kx,t),FMLerp(a.ky,b.ky,t)};
    return p;
}
// Width follows the finger one to one. Height starts later (t^1.3) so the first
// thing that appears is a round head. A capsule turns into the droplet within the
// first fifth of the way, as in the wloc dock, which is where the softness
// setting shows; from there both styles move alike. capsule and droplet are the
// two handles around one centre (pass the droplet twice for the droplet style).
static FMNotchParams FMNotchMorphParams(FMNotchParams capsule,FMNotchParams droplet,FMNotchParams drawer,CGFloat t) {
    t=Clamp(t,0,1);
    FMNotchParams bead=FMNotchLerp(droplet,capsule,1-FMSmooth(t/.2));
    CGFloat tw=t,th=pow(t,1.3);
    FMNotchParams p;
    p.left=FMLerp(bead.left,drawer.left,tw);
    p.top=FMLerp(bead.top,drawer.top,th);
    p.bottom=FMLerp(bead.bottom,drawer.bottom,th);
    p.wall=drawer.wall;
    p.rx=FMLerp(bead.rx,drawer.rx,tw);
    p.ryt=FMLerp(bead.ryt,drawer.ryt,th);
    p.ryb=FMLerp(bead.ryb,drawer.ryb,th);
    p.a=FMLerp(bead.a,drawer.a,t);
    p.b=FMLerp(bead.b,drawer.b,t);
    // A corner can neither pass the start of the root flare nor leave the
    // straight side shorter than zero. Its radii grow from the handle's to the
    // drawer's over the first 40% of the way.
    CGFloat reach=(p.wall-p.rx)-p.left;
    CGFloat room=((p.bottom-p.ryb)-(p.top+p.ryt))*.5;
    CGFloat grow=FMSmooth(t/.4);
    p.rdx=MAX(0,MIN(FMLerp(bead.rdx,drawer.rdx,grow),reach));
    p.rdy=MAX(0,MIN(FMLerp(bead.rdy,drawer.rdy,grow),room));
    CGFloat blend=FMSmooth(t/.5);
    p.kx=p.rdx*FMLerp(bead.kx/MAX(bead.rdx,1e-6),drawer.kx/MAX(drawer.rdx,1e-6),blend);
    p.ky=p.rdy*FMLerp(bead.ky/MAX(bead.rdy,1e-6),drawer.ky/MAX(drawer.rdy,1e-6),blend);
    return p;
}
// The silhouette at progress t, in the drawer's own coordinates. drawer comes
// from FMDrawerNotchParams for these same bounds (callers keep it for the whole
// transition so a frame never reads preferences). Progress 1 is the regular
// drawer outline so the last frame matches a normal build exactly.
static UIBezierPath *FMDrawerMorphPath(CGRect bounds,FMNotchParams capsule,FMNotchParams droplet,FMNotchParams drawer,BOOL dockLeft,BOOL compact,CGFloat t) {
    if(t>=1) return FMSideNotchPath(bounds,dockLeft,compact,NO);
    UIBezierPath *path=FMNotchFamilyPath(FMNotchMorphParams(capsule,droplet,drawer,t));
    if(dockLeft) [path applyTransform:CGAffineTransformMake(-1,0,0,1,CGRectGetWidth(bounds),0)];
    return path;
}
// Release after dragging the open drawer toward its edge. A fast flick
// decides alone; otherwise the progress it would reach in 0.12 s must fall
// below 0.62. progress is 1 when fully open, travel in screen points.
static BOOL FMDrawerShouldCloseAfterDrag(CGFloat progress,CGFloat outwardVelocity,CGFloat travel) {
    if(outwardVelocity>450) return YES;
    if(outwardVelocity<-450) return NO;
    return progress-outwardVelocity*.12/MAX(travel,1)<.62;
}
// Spring advanced by exactly dt seconds. It is the closed form, so the result
// does not depend on the frame rate. omega is the natural frequency in rad/s
// (2*pi/response); zeta is the damping ratio: 1 never overshoots, below 1 it
// overshoots by exp(-pi*zeta/sqrt(1-zeta^2)) (about 5.4% at .68) and rings down.
static void FMSpringStep(CGFloat *x,CGFloat *v,CGFloat target,CGFloat omega,CGFloat zeta,CGFloat dt) {
    CGFloat u=*x-target;
    if(zeta>=.999) {
        CGFloat c=*v+omega*u,decay=exp(-omega*dt);
        *x=target+(u+c*dt)*decay;
        *v=(*v-omega*c*dt)*decay;
        return;
    }
    CGFloat damping=zeta*omega,ringing=omega*sqrt(1-zeta*zeta);
    CGFloat decay=exp(-damping*dt),cosine=cos(ringing*dt),sine=sin(ringing*dt);
    CGFloat b=(*v+damping*u)/ringing;
    *x=target+decay*(u*cosine+b*sine);
    *v=decay*((*v)*cosine-(u*omega*omega+damping*(*v))/ringing*sine);
}
// Elastic resistance past a limit: it starts at slope one, so the finger and the
// drawer move together at first, and it never exceeds limit.
static CGFloat FMRubberBand(CGFloat over,CGFloat limit) {
    over=MAX(0,over);
    limit=MAX(limit,1e-6);
    return limit*(1-1/(1+over/limit));
}
// Progress as a finger drags it: beyond fully open the drawer stretches against
// rising resistance, up to about 6%, and springs back when released.
static CGFloat FMRubberProgress(CGFloat progress) {
    return progress<=1?progress:1+FMRubberBand(progress-1,.06);
}
// Pop-in of the drawer contents, after the wloc dock: the index-th of count
// elements (0 is the lowest one) starts this many seconds after the shell is
// wide enough. Neighbours are .05 s apart, squeezed so a long list still
// finishes its stagger within a third of a second.
static CGFloat FMPopDelay(NSUInteger index,NSUInteger count) {
    CGFloat step=MIN(.05,.3/MAX(1.,(CGFloat)count-1));
    return .02+(CGFloat)index*step;
}
// 坞图标动画写死逐个弹出，无设置项。
// A SwiftUI-style spring (response in seconds, damping fraction) as the
// mass-one stiffness and damping coefficient CASpringAnimation takes.
static CGFloat FMSpringStiffness(CGFloat response) {
    CGFloat omega=2*M_PI/MAX(response,1e-3);
    return omega*omega;
}
static CGFloat FMSpringDamping(CGFloat response,CGFloat fraction) {
    return 2*fraction*sqrt(FMSpringStiffness(response));
}
// The drawer and settings preview apply the same outline in a disabled-actions transaction.
static void FMSetDrawerOutline(UIView *glass,CALayer *shadow,UIBezierPath *outline) {
    CAShapeLayer *clip=(CAShapeLayer *)glass.layer.mask;
    if([clip isKindOfClass:CAShapeLayer.class]) clip.path=outline.CGPath;
    for(CALayer *layer in glass.layer.sublayers)
        if([layer isKindOfClass:CAShapeLayer.class] && [layer.name isEqualToString:@"fm.panel.rim"])
            ((CAShapeLayer *)layer).path=outline.CGPath;
    shadow.shadowPath=outline.CGPath;
}

static BOOL FMClearGlassEnabled(void) { return NO; }
static CGFloat FMGlassTintStrength(void) { return .16; }
// Clear keeps the full system glass visible. The accent supplies the selected
// theme's identity without placing an opaque sheet below the material.
static CGFloat FMClearGlassTintStrength(void) { return .18; }
static CGFloat FMReadableRowAlpha(void) {
    if(UIAccessibilityIsReduceTransparencyEnabled()) return .94;
    if(UIAccessibilityDarkerSystemColorsEnabled()) return FMClearGlassEnabled()?.72:.90;
    return FMClearGlassEnabled()?(FMMenuDark()?.55:.52):.84;
}
// Original glass outer ball. Inside it, the former solid white circle
// keeps its original size (~40% of the ball diameter) but becomes a
// transparent ring with a white outline; a smaller solid dot nested in
// its centre is the only part that takes the colour/blink settings.
static CGFloat FMOrbDiameter(void) {
    CGFloat raw=54*FMOrbScale(),best=72,bestDiff=CGFLOAT_MAX;
    for(NSNumber *option in @[@36,@48,@72]) {
        CGFloat diff=fabs(raw-option.doubleValue);
        if(diff<bestDiff) { bestDiff=diff;best=option.doubleValue; }
    }
    return best;
}
static void FMAddOrbBall(UIView *glass) {
    CGFloat d=MIN(glass.bounds.size.width,glass.bounds.size.height);
    if(d<=0) return;
    BOOL dark=FMMenuDark();
    // Former white circle, same size, now transparent with a white rim.
    CAShapeLayer *ring=[CAShapeLayer layer];
    ring.name=@"fm.orb.ring";
    ring.frame=glass.bounds;
    CGFloat ringInset=d*.30;
    ring.path=[UIBezierPath bezierPathWithOvalInRect:CGRectInset(glass.bounds,ringInset,ringInset)].CGPath;
    ring.fillColor=UIColor.clearColor.CGColor;
    ring.strokeColor=[UIColor.whiteColor colorWithAlphaComponent:.5].CGColor;
    ring.lineWidth=MAX(1.2,d*.03);
    [glass.layer addSublayer:ring];
    // Small centre dot (~15% of the ball diameter); colour and blink from
    // the floating-button settings apply to this dot only (red, blinking every
    // 0.5s by default), never to the glass shell or the white ring.
    CAShapeLayer *core=[CAShapeLayer layer];
    core.name=@"fm.orb.dot";
    core.frame=glass.bounds;
    CGFloat coreInset=d*.425;
    core.path=[UIBezierPath bezierPathWithOvalInRect:CGRectInset(glass.bounds,coreInset,coreInset)].CGPath;
    core.fillColor=[FMOrbColors()[FMOrbColorIndex()] colorWithAlphaComponent:.95].CGColor;
    core.strokeColor=UIColor.clearColor.CGColor;
    core.lineWidth=0;
    core.shadowColor=UIColor.blackColor.CGColor;
    core.shadowOffset=CGSizeMake(0,.5);
    core.shadowOpacity=dark?.25:.18;
    core.shadowRadius=1.5;
    [glass.layer addSublayer:core];
    CGFloat blink=FMOrbBlinkInterval();
    if(blink>=.1) {
        CABasicAnimation *pulse=[CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue=@1; pulse.toValue=@.18;
        pulse.duration=blink*.5; pulse.autoreverses=YES;
        pulse.repeatCount=HUGE_VALF;
        pulse.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [core addAnimation:pulse forKey:@"fm.orb.blink"];
    }
}
static void FMSwizzle(Class cls, SEL orig, SEL swiz) {
    Method origMethod = class_getInstanceMethod(cls, orig);
    Method swizMethod = class_getInstanceMethod(cls, swiz);
    if(!origMethod || !swizMethod) return;
    if(class_addMethod(cls, orig, method_getImplementation(swizMethod), method_getTypeEncoding(swizMethod))) {
        class_replaceMethod(cls, swiz, method_getImplementation(origMethod), method_getTypeEncoding(origMethod));
    } else {
        method_exchangeImplementations(origMethod, swizMethod);
    }
}

static BOOL FMShouldEnforceScreenAwake(void) {
    if(!FMKeepScreenAwake()) return NO;
    if(UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return NO;
    if(@available(iOS 13.0, *)) {
        for(UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if([s isKindOfClass:UIWindowScene.class] &&
               s.activationState == UISceneActivationStateForegroundActive) {
                return YES;
            }
        }
        return NO;
    }
    return YES;
}

@interface UIApplication (FMScreenAwakeGuard)
- (void)fm_setIdleTimerDisabled:(BOOL)disabled;
@end

@implementation UIApplication (FMScreenAwakeGuard)
- (void)fm_setIdleTimerDisabled:(BOOL)disabled {
    if(FMShouldEnforceScreenAwake()) {
        [self fm_setIdleTimerDisabled:YES];
        return;
    }
    [self fm_setIdleTimerDisabled:disabled];
}
@end

static void FMEnsureWindowOrientationLayout(CGSize finalSize);
@interface UIViewController (FMOrientationUnlockDecl)
- (UIInterfaceOrientationMask)fm_supportedInterfaceOrientations;
@end

// 左横屏 = 设备向左转（界面 LandscapeRight）；右横屏 = 界面 LandscapeLeft。
// 「左横屏自适应」只在 App 原支持方向上补左横屏，不删不压游戏自己的
// 方向（右横屏/竖屏/倒置竖屏原样保留，打开方向也跟游戏走）；
// 「锁定禁右横屏」是独立开关，开启时才从结果里剔除右横屏。
static UIInterfaceOrientationMask FMAdaptedSupportedOrientations(UIInterfaceOrientationMask original) {
    UIInterfaceOrientationMask result=original;
    if(FMUnlockOrientation())
        result|=UIInterfaceOrientationMaskLandscapeRight;
    if(FMLockBanRightLandscape()) {
        result&=~UIInterfaceOrientationMaskLandscapeLeft;
        if(!result) result=UIInterfaceOrientationMaskPortrait;
    }
    return result;
}
static UIInterfaceOrientationMask FMCurrentSupportedOrientations(UIViewController *vc) {
    UIInterfaceOrientationMask original=vc?[vc fm_supportedInterfaceOrientations]
        :UIInterfaceOrientationMaskPortrait;
    return FMAdaptedSupportedOrientations(original);
}
static BOOL FMOrientationAdaptationActive(void) {
    return FMUnlockOrientation() || FMLockBanRightLandscape();
}

@interface UIViewController (FMOrientationUnlock)
- (UIInterfaceOrientationMask)fm_supportedInterfaceOrientations;
- (UIInterfaceOrientationMask)fm___supportedInterfaceOrientations;
- (UIInterfaceOrientationMask)fm__supportedInterfaceOrientations;
- (UIInterfaceOrientation)fm_preferredInterfaceOrientationForPresentation;
- (BOOL)fm_shouldAutorotate;
- (BOOL)fm_shouldAutorotateToInterfaceOrientation:(NSInteger)orientation;
- (void)fm_viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator;
@end

@implementation UIViewController (FMOrientationUnlock)
- (UIInterfaceOrientationMask)fm_supportedInterfaceOrientations {
    return FMCurrentSupportedOrientations(self);
}
- (UIInterfaceOrientationMask)fm___supportedInterfaceOrientations {
    return FMCurrentSupportedOrientations(self);
}
- (UIInterfaceOrientationMask)fm__supportedInterfaceOrientations {
    return FMCurrentSupportedOrientations(self);
}
- (UIInterfaceOrientation)fm_preferredInterfaceOrientationForPresentation {
    // 打开方向跟游戏走，自适应不再压成竖屏/左横屏。
    UIInterfaceOrientation original=[self fm_preferredInterfaceOrientationForPresentation];
    if(FMLockBanRightLandscape() &&
       original==UIInterfaceOrientationLandscapeLeft)
        return FMUnlockOrientation() ? UIInterfaceOrientationLandscapeRight
                                     : UIInterfaceOrientationPortrait;
    return original;
}
- (BOOL)fm_shouldAutorotate {
    // 是否自动旋转跟游戏走，自适应不强制打开。
    return [self fm_shouldAutorotate];
}
- (BOOL)fm_shouldAutorotateToInterfaceOrientation:(NSInteger)orientation {
    if(FMLockBanRightLandscape() &&
       orientation == UIInterfaceOrientationLandscapeLeft) return NO;
    if(FMUnlockOrientation() &&
       orientation == UIInterfaceOrientationLandscapeRight) return YES;
    return [self fm_shouldAutorotateToInterfaceOrientation:orientation];
}
- (void)fm_viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [self fm_viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    // 旋转期单一所有权：FMEnsure 只由 transition completion 以最终
    // size 触发一次。设备方向/窗口可见/layout 三路触发已删，旋转
    // 动画期间不再有人强写窗口几何与 UIKit 打架。
    if(FMOrientationAdaptationActive() && coordinator) {
        __weak UIViewController *weakSelf=self;
        [coordinator animateAlongsideTransition:nil
            completion:^(id<UIViewControllerTransitionCoordinatorContext> _Nonnull context) {
            // 只认与窗口最终 bounds 一致的 size（根/全屏控制器），
            // 子控制器的小尺寸 completion 不写窗口几何。
            UIWindow *window=weakSelf.view.window;
            if(window && fabs(size.width-window.bounds.size.width)<=1.0 &&
               fabs(size.height-window.bounds.size.height)<=1.0)
                FMEnsureWindowOrientationLayout(size);
        }];
    }
}
@end

static UIInterfaceOrientationMask FMHooked_appDelegate_supportedInterfaceOrientations(id self, SEL _cmd, UIApplication *application, UIWindow *window) {
    SEL origSel = NSSelectorFromString(@"fm_orig_supportedInterfaceOrientationsForWindow:");
    UIInterfaceOrientationMask original=UIInterfaceOrientationMaskPortrait;
    if([self respondsToSelector:origSel]) {
        original=((UIInterfaceOrientationMask(*)(id, SEL, id, id))objc_msgSend)(self, origSel, application, window);
    }
    return FMAdaptedSupportedOrientations(original);
}

static void FMHookAppDelegate(id<UIApplicationDelegate> delegate) {
    if(!delegate) return;
    Class cls = [delegate class];
    SEL sel = @selector(application:supportedInterfaceOrientationsForWindow:);
    SEL origSel = NSSelectorFromString(@"fm_orig_supportedInterfaceOrientationsForWindow:");
    if([cls instancesRespondToSelector:origSel]) return;
    Method origMethod = class_getInstanceMethod(cls, sel);
    if(origMethod) {
        class_addMethod(cls, origSel, method_getImplementation(origMethod), method_getTypeEncoding(origMethod));
        method_setImplementation(origMethod, (IMP)FMHooked_appDelegate_supportedInterfaceOrientations);
    } else {
        class_addMethod(cls, sel, (IMP)FMHooked_appDelegate_supportedInterfaceOrientations, "Q@:@@");
    }
}

@interface UIApplication (FMOrientationUnlock)
- (void)fm_setDelegate:(id<UIApplicationDelegate>)delegate;
- (UIInterfaceOrientationMask)fm_supportedInterfaceOrientationsForWindow:(UIWindow *)window;
@end

@implementation UIApplication (FMOrientationUnlock)
- (void)fm_setDelegate:(id<UIApplicationDelegate>)delegate {
    if(delegate) FMHookAppDelegate(delegate);
    [self fm_setDelegate:delegate];
}
- (UIInterfaceOrientationMask)fm_supportedInterfaceOrientationsForWindow:(UIWindow *)window {
    UIInterfaceOrientationMask original=[self fm_supportedInterfaceOrientationsForWindow:window];
    return FMAdaptedSupportedOrientations(original);
}
@end

static Class FMOverlayWindowClass(void) {
    static Class cls; if(!cls) cls=NSClassFromString(@"LCOrbitOverlayWindow"); return cls;
}
static Class FMOverlayControllerClass(void) {
    static Class cls; if(!cls) cls=NSClassFromString(@"LCOrbitOverlayController"); return cls;
}
static Class FMSettingsRootClass(void) {
    static Class cls; if(!cls) cls=NSClassFromString(@"FMSettingsRootController"); return cls;
}
static void FMEnsureWindowOrientationLayout(CGSize finalSize) {
    if(!FMOrientationAdaptationActive()) return;
    static BOOL isEnsuring = NO;
    if(isEnsuring) return;
    isEnsuring = YES;
    
    @try {
        // 只认 completion 给的最终 size，不再读设备方向猜横竖：
        // 竖屏落定不干涉 Window 布局；横屏目标就是最终 size 本身。
        if(finalSize.width<=finalSize.height ||
           !isfinite(finalSize.width) || !isfinite(finalSize.height)) {
            isEnsuring = NO;
            return;
        }
        CGRect targetBounds = CGRectMake(0, 0, finalSize.width, finalSize.height);
        CGFloat targetW = targetBounds.size.width;
        CGFloat targetH = targetBounds.size.height;
        
        NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
        if(@available(iOS 13.0, *)) {
            for(UIScene *s in UIApplication.sharedApplication.connectedScenes) {
                if([s isKindOfClass:UIWindowScene.class]) {
                    [windows addObjectsFromArray:((UIWindowScene *)s).windows];
                }
            }
        }
        if(windows.count == 0) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [windows addObjectsFromArray:UIApplication.sharedApplication.windows];
#pragma clang diagnostic pop
        }
        
        // 签名去重：目标几何+各窗口当前 bounds/root bounds 全同则
        // 上次已写到位，多个控制器同次 completion 直接放行，
        // 不再重复强写 frame/bounds 引发闪烁。窗口被外部改动时
        // bounds 进签名，必然重新写。
        NSMutableString *signature=[NSMutableString stringWithFormat:@"%@|",NSStringFromCGRect(targetBounds)];
        for(UIWindow *w in windows)
            [signature appendFormat:@"%p:%@:%@;",w,NSStringFromCGRect(w.bounds),
                NSStringFromCGRect(w.rootViewController.isViewLoaded?w.rootViewController.view.bounds:CGRectZero)];
        static NSString *lastSignature=nil;
        if([signature isEqualToString:lastSignature]) { isEnsuring=NO; return; }
        for(UIWindow *w in windows) {
            if(w.windowLevel >= UIWindowLevelAlert) continue;
            if([w isKindOfClass:FMOverlayWindowClass()]) continue;
            if(fabs(w.bounds.size.width - targetW) > 1.0 || fabs(w.bounds.size.height - targetH) > 1.0) {
                w.frame = targetBounds;
                w.bounds = targetBounds;
                UIViewController *root = w.rootViewController;
                if(root && root.isViewLoaded) {
                    if([root isKindOfClass:FMOverlayControllerClass()]) continue;
                    if([root isKindOfClass:FMSettingsRootClass()]) continue;
                    root.view.frame = targetBounds;
                    root.view.bounds = targetBounds;
                    [root.view setNeedsLayout];
                }
            }
        }
        // 记录写后签名，下一次同状态触发去重。
        NSMutableString *written=[NSMutableString stringWithFormat:@"%@|",NSStringFromCGRect(targetBounds)];
        for(UIWindow *w in windows)
            [written appendFormat:@"%p:%@:%@;",w,NSStringFromCGRect(w.bounds),
                NSStringFromCGRect(w.rootViewController.isViewLoaded?w.rootViewController.view.bounds:CGRectZero)];
        lastSignature=[written copy];
    } @catch(NSException *e) {
    }
    
    isEnsuring = NO;
}

static void FMInstallOrientationHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
        
        FMSwizzle(UIViewController.class, @selector(supportedInterfaceOrientations), @selector(fm_supportedInterfaceOrientations));
        SEL dunder = NSSelectorFromString(@"__supportedInterfaceOrientations");
        if(class_getInstanceMethod(UIViewController.class, dunder)) {
            FMSwizzle(UIViewController.class, dunder, @selector(fm___supportedInterfaceOrientations));
        }
        SEL single = NSSelectorFromString(@"_supportedInterfaceOrientations");
        if(class_getInstanceMethod(UIViewController.class, single)) {
            FMSwizzle(UIViewController.class, single, @selector(fm__supportedInterfaceOrientations));
        }
        FMSwizzle(UIViewController.class, @selector(preferredInterfaceOrientationForPresentation), @selector(fm_preferredInterfaceOrientationForPresentation));
        FMSwizzle(UIViewController.class, @selector(shouldAutorotate), @selector(fm_shouldAutorotate));
        SEL shouldTo = NSSelectorFromString(@"shouldAutorotateToInterfaceOrientation:");
        if(class_getInstanceMethod(UIViewController.class, shouldTo)) {
            FMSwizzle(UIViewController.class, shouldTo, @selector(fm_shouldAutorotateToInterfaceOrientation:));
        }
        FMSwizzle(UIViewController.class, @selector(viewWillTransitionToSize:withTransitionCoordinator:), @selector(fm_viewWillTransitionToSize:withTransitionCoordinator:));
        
        FMSwizzle(UIApplication.class, @selector(setDelegate:), @selector(fm_setDelegate:));
        FMSwizzle(UIApplication.class, @selector(supportedInterfaceOrientationsForWindow:), @selector(fm_supportedInterfaceOrientationsForWindow:));
        FMSwizzle(UIApplication.class, @selector(setIdleTimerDisabled:), @selector(fm_setIdleTimerDisabled:));
        if(UIApplication.sharedApplication.delegate) {
            FMHookAppDelegate(UIApplication.sharedApplication.delegate);
        }
        
    });
}

static void FMApplyNavigationTheme(UINavigationController *nav) {
    if(!nav) return;
    UINavigationBarAppearance *appearance=[UINavigationBarAppearance new];
    [appearance configureWithOpaqueBackground];
    BOOL iosTheme = BoolPref(@"easterEggIOSTheme", NO);
    UIColor *navBg = iosTheme ? FMThemeColor(FMColorBackground) : [FMThemeColor(FMColorSurface) colorWithAlphaComponent:.96];
    appearance.backgroundColor=navBg;
    if(iosTheme) {
        appearance.shadowColor=[UIColor clearColor];
    }
    appearance.titleTextAttributes=@{
        NSForegroundColorAttributeName:FMThemeColor(FMColorText),
        NSFontAttributeName:[UIFont systemFontOfSize:17 weight:UIFontWeightBold]
    };
    appearance.largeTitleTextAttributes=@{
        NSForegroundColorAttributeName:FMThemeColor(FMColorText),
        NSFontAttributeName:[UIFont systemFontOfSize:34 weight:UIFontWeightBold]
    };
    nav.navigationBar.standardAppearance=appearance;
    nav.navigationBar.scrollEdgeAppearance=appearance;
    nav.navigationBar.compactAppearance=appearance;
    nav.navigationBar.tintColor=FMAccent();
}
static UIView *FMGlassContent(UIView *surface) {
    for(UIView *child in surface.subviews)
        if([child isKindOfClass:UIVisualEffectView.class])
            return ((UIVisualEffectView *)child).contentView;
    return surface;
}
// LiveContainer exports the full-size icon (often 1024x1024) into LCAppIconLight.png.
// A drawer row is at most ~50pt, so decoding the original costs megabytes of backing
// store per app and blows up the moment a device has more apps than the cache holds.
static size_t FMImageCost(UIImage *image) {
    if(![image isKindOfClass:UIImage.class]) return 0;
    CGImageRef cg=image.CGImage;
    if(!cg) return (size_t)MAX(1,image.size.width*image.size.height*4);
    return (size_t)CGImageGetBytesPerRow(cg)*(size_t)CGImageGetHeight(cg);
}
static UIImage *FMResampleIcon(UIImage *image, CGFloat pixels) {
    if(!image || pixels<=0) return image;
    CGImageRef cg=image.CGImage;
    if(!cg) return image;
    CGFloat widest=MAX((CGFloat)CGImageGetWidth(cg),(CGFloat)CGImageGetHeight(cg));
    if(widest<=pixels*1.05) return image;
    CGFloat ratio=pixels/widest;
    CGSize target=CGSizeMake(MAX(1,floor(CGImageGetWidth(cg)*ratio)),
                             MAX(1,floor(CGImageGetHeight(cg)*ratio)));
    UIGraphicsImageRendererFormat *format=UIGraphicsImageRendererFormat.defaultFormat;
    format.scale=1; format.opaque=NO;
    UIGraphicsImageRenderer *renderer=[[UIGraphicsImageRenderer alloc] initWithSize:target format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx){
        [image drawInRect:CGRectMake(0,0,target.width,target.height)];
    }];
}
// pixels is the on-screen edge already multiplied by the screen scale.
static UIImage *FMGuestIconSized(NSDictionary *app, CGFloat pixels) {
    NSString *folder=app[@"folder"];
    if(![folder isKindOfClass:NSString.class] || !folder.length) return nil;
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        cache=[NSCache new];
        cache.countLimit=400;
        cache.totalCostLimit=32*1024*1024;
    });
    // Bucket to 4px steps so the handful of real row sizes share one entry.
    NSInteger edge=(NSInteger)MIN(1024.0,MAX(24.0,round(pixels/4.0)*4.0));
    NSString *cacheKey=[NSString stringWithFormat:@"%@#%ld",folder,(long)edge];
    id saved=[cache objectForKey:cacheKey];
    if(saved) return saved==NSNull.null?nil:saved;
    NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"Info.plist"]];
    if(![info isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *icons=info[@"CFBundleIcons"];
    if(![icons isKindOfClass:NSDictionary.class]) icons=info[@"CFBundleIcons~ipad"];
    NSDictionary *primary=[icons isKindOfClass:NSDictionary.class]?icons[@"CFBundlePrimaryIcon"]:nil;
    NSMutableArray<NSString*> *names=[NSMutableArray array];
    if([primary[@"CFBundleIconName"] isKindOfClass:NSString.class])
        [names addObject:primary[@"CFBundleIconName"]];
    NSArray *files=primary[@"CFBundleIconFiles"];
    if([files isKindOfClass:NSArray.class]) {
        for(id name in [files reverseObjectEnumerator])
            if([name isKindOfClass:NSString.class]) [names addObject:name];
    }
    for(id name in @[info[@"CFBundleIconFile"]?:@"", @"AppIcon60x60",@"AppIcon",@"Icon"])
        if([name isKindOfClass:NSString.class] && [name length]) [names addObject:name];
    // LC already exports the real rendered icon to these cache files.
    // This is the exact same source LCAppInfo.iconIsDarkIcon: displays in LC.
    UIImage *result=[UIImage imageWithContentsOfFile:
        [folder stringByAppendingPathComponent:@"LCAppIconLight.png"]];
    if(!result) result=[UIImage imageWithContentsOfFile:
        [folder stringByAppendingPathComponent:@"LCAppIconDark.png"]];
    NSBundle *bundle=[NSBundle bundleWithPath:folder];
    NSFileManager *fm=NSFileManager.defaultManager;
    for(NSString *name in result?@[]:names) {
        if(![name isKindOfClass:NSString.class] || !name.length) continue;
        @try {
            result=[UIImage imageNamed:name inBundle:bundle compatibleWithTraitCollection:nil];
            if(result) break;
        } @catch(NSException *ex) {}
        NSString *base=name.stringByDeletingPathExtension;
        NSArray<NSString*> *variants=@[name,[base stringByAppendingString:@"@3x.png"],
            [base stringByAppendingString:@"@2x.png"],[base stringByAppendingString:@".png"],
            [base stringByAppendingString:@".jpg"]];
        for(NSString *variant in variants) {
            NSString *full=[folder stringByAppendingPathComponent:variant];
            if([fm fileExistsAtPath:full]) {
                result=[UIImage imageWithContentsOfFile:full];
                if(result) break;
            }
        }
        if(result) break;
    }
    if(result) result=FMResampleIcon(result,(CGFloat)edge);
    if(result) [cache setObject:result forKey:cacheKey cost:FMImageCost(result)];
    else [cache setObject:NSNull.null forKey:cacheKey cost:0];
    return result;
}

@interface FMHitButton : UIButton
@property(nonatomic,weak) LCOrbitPetBeadView *pet;
@end
@implementation FMHitButton
// 整个圆圈都能按：热区是按钮 bounds 外扩 6pt 的方形（最小 48pt），
// 圆圈内任意位置（含边缘）都命中，吸附露出半颗时露出部分照样可按。
// 宠物形态只认宠物本体热区，靠边隐藏时不挡屏幕边缘触摸（上游同款）。
- (BOOL)pointInside:(CGPoint)p withEvent:(UIEvent *)event {
    if(self.pet && !CGRectIsEmpty(self.pet.petHitRect))
        return CGRectContainsPoint(self.pet.petHitRect,p);
    CGFloat width=MAX(48.,CGRectGetWidth(self.bounds)+12.);
    CGFloat height=MAX(48.,CGRectGetHeight(self.bounds)+12.);
    CGRect hit=CGRectMake((CGRectGetWidth(self.bounds)-width)*.5,
                          (CGRectGetHeight(self.bounds)-height)*.5,width,height);
    return CGRectContainsPoint(hit,p);
}
@end

// 悬浮球拖动：移动超过 8pt 才真正开始 pan。门槛必须在这里拦，
// 不能用 gestureRecognizerShouldBegin: 返回 NO——那只在 pan 试图
// 开始时问一次，手指刚动一两 pt 时 translation 还没到 8，返回 NO
// 会让 pan 在本次触摸里永久失败，之后拖多远都不动（真机拖不动
// 就是这个）。这里在门槛内吞掉 touchesMoved、保持 Possible，
// 轻点松手时 pan 正常失败、单击照常成立；拖过 8pt 才把事件
// 交给 super 开始拖动，单击/双击随之失败、松手不开坞。
@interface FMOrbPanGestureRecognizer : UIPanGestureRecognizer
@end
@implementation FMOrbPanGestureRecognizer {
    CGPoint _touchStart;
    BOOL _tracking;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    UITouch *touch=touches.anyObject;
    _touchStart=[touch locationInView:self.view];
    _tracking=touches.count==1;
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if(self.state==UIGestureRecognizerStatePossible && _tracking) {
        CGPoint p=[touches.anyObject locationInView:self.view];
        if(hypot(p.x-_touchStart.x,p.y-_touchStart.y)<=8) return;
    }
    [super touchesMoved:touches withEvent:event];
}
- (void)reset {
    [super reset];
    _tracking=NO;
}
@end

// 关闭按钮：视觉图标尺寸不变，仅向左下扩大点击热区（贴右上角的 xmark 更容易命中）。
@interface FMCloseHitButton : UIButton
@end
@implementation FMCloseHitButton
- (BOOL)pointInside:(CGPoint)p withEvent:(UIEvent *)event {
    CGRect hit=CGRectInset(self.bounds,-8,-8);
    return CGRectContainsPoint(hit,p);
}
@end

@interface FMGroupedRowControl : UIControl
@property(nonatomic,strong) UIColor *idleBackgroundColor;
@end

@implementation FMGroupedRowControl
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if(!self.userInteractionEnabled) return;
    if(highlighted) {
        BOOL dark = FMMenuDark();
        self.backgroundColor = dark ? [UIColor colorWithWhite:1.0 alpha:0.12] : [UIColor colorWithWhite:0.0 alpha:0.08];
    } else {
        self.backgroundColor = self.idleBackgroundColor ?: [UIColor clearColor];
    }
}
@end

static UIView *FMCreateGroupedCard(NSArray<UIView *> *rows, CGFloat indent) {
    if(!rows.count) return nil;
    UIView *card=[UIView new];
    card.translatesAutoresizingMaskIntoConstraints=NO;
    card.backgroundColor=FMThemeColor(FMColorSurface);
    card.layer.cornerRadius=12;
    card.layer.masksToBounds=YES;
    card.clipsToBounds=YES;
    
    UIStackView *stack=[UIStackView new];
    stack.translatesAutoresizingMaskIntoConstraints=NO;
    stack.axis=UILayoutConstraintAxisVertical;
    stack.alignment=UIStackViewAlignmentFill;
    stack.spacing=0;
    [card addSubview:stack];
    
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor]
    ]];
    
    BOOL dark=FMMenuDark();
    UIColor *sepColor=dark ? [UIColor colorWithWhite:1.0 alpha:0.12] : [UIColor colorWithWhite:0.0 alpha:0.09];
    
    for(NSUInteger i=0; i<rows.count; i++) {
        UIView *row=rows[i];
        if([row isKindOfClass:[FMGroupedRowControl class]]) {
            ((FMGroupedRowControl *)row).idleBackgroundColor=[UIColor clearColor];
        }
        row.backgroundColor=[UIColor clearColor];
        row.layer.cornerRadius=0;
        [stack addArrangedSubview:row];
        
        if(i < rows.count - 1) {
            UIView *sepContainer=[UIView new];
            sepContainer.translatesAutoresizingMaskIntoConstraints=NO;
            sepContainer.backgroundColor=[UIColor clearColor];
            [sepContainer.heightAnchor constraintEqualToConstant:1.0 / [UIScreen mainScreen].scale].active=YES;
            
            UIView *sepLine=[UIView new];
            sepLine.translatesAutoresizingMaskIntoConstraints=NO;
            sepLine.backgroundColor=sepColor;
            [sepContainer addSubview:sepLine];
            
            [NSLayoutConstraint activateConstraints:@[
                [sepLine.topAnchor constraintEqualToAnchor:sepContainer.topAnchor],
                [sepLine.bottomAnchor constraintEqualToAnchor:sepContainer.bottomAnchor],
                [sepLine.leadingAnchor constraintEqualToAnchor:sepContainer.leadingAnchor constant:indent],
                [sepLine.trailingAnchor constraintEqualToAnchor:sepContainer.trailingAnchor constant:-16]
            ]];
            [stack addArrangedSubview:sepContainer];
        }
    }
    return card;
}

static UIControl *FMSettingsNavigationRow(NSString *name,NSString *subtitle,NSString *symbol,UIColor *badgeColor,id target,SEL action) {
    FMGroupedRowControl *row=[FMGroupedRowControl new];
    row.translatesAutoresizingMaskIntoConstraints=NO;
    row.layer.cornerRadius=12;
    row.backgroundColor=FMThemeColor(FMColorSurface);
    row.idleBackgroundColor=FMThemeColor(FMColorSurface);

    UIView *badge=nil;
    if(symbol.length) {
        badge=[UIView new];
        badge.translatesAutoresizingMaskIntoConstraints=NO;
        badge.layer.cornerRadius=8;
        badge.layer.masksToBounds=YES;
        badge.backgroundColor=badgeColor?:[UIColor colorWithRed:0 green:122/255.0 blue:255/255.0 alpha:1.0];
        [row addSubview:badge];

        UIImageSymbolConfiguration *config=[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
        UIImage *baseImg=[UIImage systemImageNamed:symbol withConfiguration:config] ?: [UIImage systemImageNamed:symbol];
        UIImageView *icon=[[UIImageView alloc] initWithImage:
            [baseImg imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];
        icon.translatesAutoresizingMaskIntoConstraints=NO;
        icon.tintColor=UIColor.whiteColor;
        icon.contentMode=UIViewContentModeScaleAspectFit;
        [badge addSubview:icon];

        [NSLayoutConstraint activateConstraints:@[
            [badge.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:14],
            [badge.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [badge.widthAnchor constraintEqualToConstant:32],
            [badge.heightAnchor constraintEqualToConstant:32],
            [icon.centerXAnchor constraintEqualToAnchor:badge.centerXAnchor],
            [icon.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:19],
            [icon.heightAnchor constraintEqualToConstant:19]
        ]];
    }

    UIStackView *textStack=[UIStackView new];
    textStack.translatesAutoresizingMaskIntoConstraints=NO;
    textStack.axis=UILayoutConstraintAxisVertical;
    textStack.alignment=UIStackViewAlignmentLeading;
    textStack.spacing=3;
    textStack.userInteractionEnabled=NO;
    [row addSubview:textStack];

    UILabel *title=[UILabel new];
    title.text=name;
    title.textColor=FMThemeColor(FMColorText);
    title.font=[UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    title.numberOfLines=1;
    title.adjustsFontSizeToFitWidth=YES;
    title.minimumScaleFactor=0.7;
    title.tag=9236;
    [textStack addArrangedSubview:title];

    if(subtitle.length) {
        UILabel *detail=[UILabel new];
        detail.text=subtitle;
        detail.textColor=FMThemeColor(FMColorSecondary);
        detail.font=[UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        detail.numberOfLines=1;
        detail.tag=9235;
        [textStack addArrangedSubview:detail];
    }

    UIImageView *arrow=[[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
    arrow.tintColor=FMThemeColor(FMColorSecondary);
    arrow.translatesAutoresizingMaskIntoConstraints=NO;
    [row addSubview:arrow];

    NSLayoutXAxisAnchor *leadingAnchor = badge ? badge.trailingAnchor : row.leadingAnchor;
    CGFloat leadingConst = badge ? 12 : 16;
    [NSLayoutConstraint activateConstraints:@[
        [textStack.leadingAnchor constraintEqualToAnchor:leadingAnchor constant:leadingConst],
        [textStack.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [textStack.trailingAnchor constraintLessThanOrEqualToAnchor:arrow.leadingAnchor constant:-10],
        [arrow.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16],
        [arrow.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [arrow.heightAnchor constraintEqualToConstant:14],
        [arrow.widthAnchor constraintEqualToConstant:9]
    ]];
    if(action) [row addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    else {arrow.hidden=YES;row.userInteractionEnabled=NO;}
    row.accessibilityLabel=subtitle.length?[NSString stringWithFormat:@"%@，%@",name,subtitle]:name;
    row.accessibilityTraits=action?UIAccessibilityTraitButton:UIAccessibilityTraitStaticText;
    return row;
}


@interface FMSettingsRootController : UIViewController
@property(nonatomic,strong) UIScrollView *contentScroll;
@property(nonatomic,assign) BOOL checkingUpdate;
@property(nonatomic,assign) BOOL requestedAutomaticUpdate;
@property(nonatomic,strong) NSMutableSet<NSString *> *automaticallyOfferedVersions;
@property(nonatomic,strong) id updateReleaseObserver;
@property(nonatomic,strong) id updateActivationObserver;
@property(nonatomic,assign) NSInteger easterEggTapCount;
@property(nonatomic,assign) NSTimeInterval lastEasterEggTapTime;
- (void)tryAutomaticUpdatePrompt;
- (void)rebuild;
@end
@interface FMSettingsSectionController : UIViewController
@property(nonatomic,copy) NSString *sectionKey;
@property(nonatomic,strong) UIScrollView *contentScroll;
- (instancetype)initWithSection:(NSString *)key;
- (void)rebuild;
@end
static id FMWillTransitionObserver=nil;
static id FMLayoutChangeObserver=nil;
static id FMScreenAwakeActiveObserver=nil;
static id FMScreenAwakeBackgroundObserver=nil;
static id FMScreenAwakeResignObserver=nil;

// One element of the drawer popping in like the wloc dock icons: it starts
// small, transparent and pushed toward the wall, then springs into place
// (response .42 s, damping .62, about 8% overshoot). The spring and its slight
// overshoot are what make the stagger feel smooth and alive; flattening it into
// a plain ease reads stiff. The model layer already holds the final state; the
// backwards fill keeps the first frame in place while the delay runs.
static void FMPopInLayer(CALayer *layer,CGFloat hidden,CFTimeInterval delay) {
    CGFloat stiffness=FMSpringStiffness(.42),damping=FMSpringDamping(.42,.62);
    NSArray<NSArray *> *specs=@[@[@"opacity",@0,@1],@[@"transform.scale",@.6,@1],
                                @[@"transform.translation.x",@(hidden),@0]];
    NSMutableArray<CAAnimation *> *parts=[NSMutableArray array];
    CFTimeInterval length=0;
    for(NSArray *spec in specs) {
        CASpringAnimation *spring=[CASpringAnimation animationWithKeyPath:spec[0]];
        spring.mass=1;spring.stiffness=stiffness;spring.damping=damping;spring.initialVelocity=0;
        spring.fromValue=spec[1];spring.toValue=spec[2];
        spring.duration=spring.settlingDuration;
        length=MAX(length,spring.duration);
        [parts addObject:spring];
    }
    CAAnimationGroup *group=[CAAnimationGroup animation];
    group.animations=parts;
    group.duration=length;
    group.beginTime=[layer convertTime:CACurrentMediaTime() fromLayer:nil]+delay;
    group.fillMode=kCAFillModeBackwards;
    [layer addAnimation:group forKey:@"fm.pop.in"];
}
// A divider only fades in, after everything else has popped.
static void FMPopInDivider(CALayer *layer,CFTimeInterval delay) {
    CABasicAnimation *fade=[CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue=@0;fade.toValue=@1;
    fade.duration=.4;
    fade.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    fade.beginTime=[layer convertTime:CACurrentMediaTime() fromLayer:nil]+delay;
    fade.fillMode=kCAFillModeBackwards;
    [layer addAnimation:fade forKey:@"fm.pop.in"];
}
// Pulling back: quick and without a bounce, so nothing hangs outside a shell
// that has already shrunk away. The layer stays hidden until the drawer goes.
static void FMPopOutLayer(CALayer *layer,CGFloat hidden,BOOL fadeOnly) {
    CGFloat shown=layer.presentationLayer?layer.presentationLayer.opacity:layer.opacity;
    [layer removeAnimationForKey:@"fm.pop.in"];
    NSArray<NSArray *> *specs=fadeOnly?@[@[@"opacity",@(shown),@0]]:
        @[@[@"opacity",@(shown),@0],@[@"transform.scale",@1,@.6],@[@"transform.translation.x",@0,@(hidden)]];
    NSMutableArray<CAAnimation *> *parts=[NSMutableArray array];
    for(NSArray *spec in specs) {
        CABasicAnimation *move=[CABasicAnimation animationWithKeyPath:spec[0]];
        move.fromValue=spec[1];move.toValue=spec[2];
        move.duration=.14;
        move.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        [parts addObject:move];
    }
    CAAnimationGroup *group=[CAAnimationGroup animation];
    group.animations=parts;
    group.duration=.14;
    group.fillMode=kCAFillModeForwards;
    group.removedOnCompletion=NO;
    [layer addAnimation:group forKey:@"fm.pop.out"];
}
// Plays the drawer contents in or out. Each item is @{view,row,gap}: lowest row first and,
// within a row, the one nearest the wall first, always one after another (逐个弹出).
// Dividers only fade, after the rest. The real drawer and the settings preview both go through here.
static void FMPopItems(NSArray<NSDictionary *> *items,NSArray<UIView *> *dividers,BOOL left,BOOL reveal) {
    NSArray<NSDictionary *> *ordered=[items sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b) {
        NSComparisonResult lowerFirst=[b[@"row"] compare:a[@"row"]];
        return lowerFirst!=NSOrderedSame?lowerFirst:[a[@"gap"] compare:b[@"gap"]];
    }];
    CGFloat toWall=left?-1:1;
    NSUInteger count=ordered.count;
    for(NSUInteger index=0;index<count;index++) {
        UIView *view=ordered[index][@"view"];
        CGFloat hidden=toWall*(MIN(56.,56.)+16); // vaeann popHiddenOffsetX
        if(reveal) {
            [view.layer removeAnimationForKey:@"fm.pop.out"];
            FMPopInLayer(view.layer,hidden,FMPopDelay(index,count));
        } else FMPopOutLayer(view.layer,hidden,NO);
    }
    for(UIView *divider in dividers) {
        if(reveal) {
            [divider.layer removeAnimationForKey:@"fm.pop.out"];
            FMPopInDivider(divider.layer,FMPopDelay(count,count+1));
        } else FMPopOutLayer(divider.layer,0,YES);
    }
}

@interface FMManager : NSObject <UIScrollViewDelegate,UIGestureRecognizerDelegate>
@property(nonatomic,strong) UIWindow *window;
@property(nonatomic,strong) UIView *overlayView;
@property(nonatomic,strong) LCOrbitContext *orbitContext;
@property(nonatomic,strong) UIButton *orb;
@property(nonatomic,weak) LCOrbitPetBeadView *beadPet;
@property(nonatomic,assign) CGSize petOrbHostSize;
@property(nonatomic,assign) BOOL petSettingsRedrawScheduled;
@property(nonatomic,strong) UIView *panel;
@property(nonatomic,assign) CGFloat panelContentScale;
@property(nonatomic,assign) CGFloat panelFooterHeight;
@property(nonatomic,strong) UIView *dismissLayer;
@property(nonatomic,strong) NSMutableArray<UIView*> *manageRows;
@property(nonatomic,weak) UIScrollView *settingsScroll;
@property(nonatomic,weak) UIScrollView *appsScroll;
@property(nonatomic,assign) BOOL appsScrollRestorePending;
@property(nonatomic,assign) BOOL appsRefreshScheduled;
@property(nonatomic,assign) BOOL inventoryRefreshPending;
@property(nonatomic,assign) NSUInteger morphGeneration;
@property(nonatomic,assign) NSUInteger launchGeneration;
@property(nonatomic,assign) BOOL launchPending;
@property(nonatomic,assign) BOOL launchMultitaskMode;
@property(nonatomic,assign) NSTimeInterval dockHoldUntil;
@property(nonatomic,strong) UIWindow *settingsWindow;
@property(nonatomic,strong) UIView *orbPreviewHost;
@property(nonatomic,strong) UINavigationController *settingsNavigation;
@property(nonatomic,strong) CAEmitterLayer *snowEmitterLayer;
@property(nonatomic,weak) UIWindow *previousKeyWindow;
@property(nonatomic,assign) UIUserInterfaceStyle lastSystemStyle;
@property(nonatomic,assign) UIUserInterfaceStyle lastMenuStyle;
@property(nonatomic,weak) UIWindowScene *appearanceScene;
@property(nonatomic,strong) id appearanceRegistration;
@property(nonatomic,assign) BOOL appearanceRefreshPending;
@property(nonatomic,assign) BOOL appearancePollScheduled;
@property(nonatomic,assign) NSUInteger appearancePollGeneration;
@property(nonatomic,assign) CGFloat settingsScrollOffset;
@property(nonatomic,assign) CGFloat appsScrollOffset;
@property(nonatomic,assign) CGFloat orbY;
@property(nonatomic,assign) BOOL left;
@property(nonatomic,assign) BOOL isOpen;
@property(nonatomic,strong) NSTimer *orbFadeTimer;
@property(nonatomic,strong) NSTimer *orbSnapTimer;
@property(nonatomic,assign) BOOL orbSnapped;
@property(nonatomic,assign) BOOL orbFaded;
@property(nonatomic,assign) CGFloat orbNormalAlpha;
@property(nonatomic,strong) id screenTouchObserver;
@property(nonatomic,assign) BOOL orbUpdateChecking;
@property(nonatomic,strong) NSTimer *orbUpdateTimer;
@property(nonatomic,strong) NSTimer *hostTabPollTimer;
@property(nonatomic,assign) NSInteger lastHostTabAllowsBead;
@property(nonatomic,copy) NSString *page;
@property(nonatomic,strong) NSArray<NSDictionary*> *apps;
// visibleApps sorts a copy on every call and one drawer build calls it seven
// times. Remember the last result until the inventory or the order changes.
+ (instancetype)shared;
- (void)installIfPossible;
- (void)checkOrbUpdateIfNeeded;
- (void)presentFirstUseGuideIfNeeded;
- (void)checkOrbUpdateForced;
- (void)syncAutomaticUpdateTimer;
- (void)draw;
- (void)startHostTabPollingIfNeeded;
- (void)stopHostTabPolling;
- (void)refreshSystemAppearance;
- (void)scheduleAppearanceCheck;
- (void)cancelAppearanceCheck;
- (void)detachFromScene;
- (void)observeAppearanceInScene:(UIWindowScene *)scene;
- (void)queueAppearanceRefresh;
- (void)refreshUI;
- (void)drawOrb;
- (void)refreshOrbPreview;
- (void)cancelOrbFade;
- (void)refreshAppsContent;
- (void)requestAppsRefresh;
- (void)refreshInventoryInBackground;
- (BOOL)usesAdaptiveDrawer;
- (BOOL)presentAdaptiveDrawer;
- (void)persistAppsScroll;
- (void)loadAppsScroll;
- (void)rememberCurrentApp;
- (NSArray<NSDictionary *> *)orderedAppsForMenu;
- (NSArray<NSDictionary *> *)orderedAppsForMenuWithRecent:(BOOL)recentFirst;
- (NSArray<NSDictionary *> *)orderedAppsForMenuWithRecent:(BOOL)recentFirst
                                            excludeBuiltin:(BOOL)excludeBuiltin;
- (void)closeSettings;
- (void)populateSettingsCategory:(NSString *)category stack:(UIStackView *)stack;
- (void)compatibilityPage:(UIStackView *)stack;
- (void)updateSettingsContent;
- (void)appendResetStyleRow:(UIStackView *)stack;
- (void)launchApp:(NSDictionary *)app;
- (void)closeDockImmediately;
- (void)goHome;
- (void)landOnAppList;
- (void)switchToApp:(NSDictionary *)app;
- (void)invalidatePendingLaunch;
- (void)showMessage:(NSString *)title details:(NSString *)detail;
- (void)showMultitaskMenuExpanded:(BOOL)expanded;
- (void)openSettingsInScene:(UIWindowScene *)scene;
- (void)syncScreenAwakeState;
- (void)checkAutoLaunchLastAppIfNeeded;
- (UIView *)switchRowWithTitle:(NSString *)title key:(NSString *)key defaultValue:(BOOL)def tag:(NSInteger)tag;
- (UIView *)switchColumnWithTitle:(NSString *)title key:(NSString *)key defaultValue:(BOOL)def tag:(NSInteger)tag;
- (UIView *)settingSwitch:(UIStackView*)s title:(NSString*)title key:(NSString*)key defaultValue:(BOOL)def tag:(NSInteger)tag;
- (UIView *)settingSlider:(UIStackView*)s title:(NSString*)title key:(NSString*)key min:(float)min max:(float)max def:(float)def tag:(NSInteger)tag;
- (NSString *)sliderValueText:(NSInteger)tag value:(CGFloat)value;
- (void)updateEasterEggSnowEffect;
- (void)stopEasterEggSnowEffect;
- (void)triggerEasterEggConfetti;
@end

// LCFloatingMenu 品牌徽标：紫色圆底 + 白色闪电，尺寸由 diameter 决定。
// 用于 App 图标右下角的 JIT 需求角标（与锁定/隐藏徽标同尺寸）。
static UIImage *FMLogoBadgeImage(CGFloat diameter) {
    if(diameter<=0) return nil;
    UIGraphicsImageRenderer *renderer=[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(diameter,diameter)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef c=context.CGContext;
        CGContextSetFillColorWithColor(c,[UIColor colorWithRed:130/255.0 green:82/255.0 blue:190/255.0 alpha:1.0].CGColor);
        CGContextFillEllipseInRect(c,CGRectMake(0,0,diameter,diameter));
        UIImageSymbolConfiguration *conf=[UIImageSymbolConfiguration
            configurationWithPointSize:round(diameter*.52) weight:UIImageSymbolWeightBold];
        UIImage *bolt=[UIImage systemImageNamed:@"bolt.fill" withConfiguration:conf];
        bolt=[bolt imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
        if(!bolt) return;
        CGSize size=bolt.size;
        [bolt drawInRect:CGRectMake((diameter-size.width)*.5,(diameter-size.height)*.5,size.width,size.height)];
    }];
}

// 首次弹窗正文排版：主要标题标红加粗并带冒号；本版更新与使用说明
// 两部分正文统一用 • 小圆点条目，正文不标红。弹窗标题仍为蓝色。
static NSAttributedString *FMFirstUseGuideText(BOOL includeUpdates) {
    UIColor *red=[UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0];
    UIColor *body=[UIColor colorWithWhite:0.12 alpha:1.0];
    UIFont *heading=[UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    UIFont *text=[UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    NSMutableParagraphStyle *headingStyle=[[NSMutableParagraphStyle alloc] init];
    headingStyle.lineSpacing=3.0;
    headingStyle.paragraphSpacing=8.0;
    NSMutableParagraphStyle *bulletStyle=[[NSMutableParagraphStyle alloc] init];
    bulletStyle.lineSpacing=3.0;
    bulletStyle.paragraphSpacing=7.0;
    bulletStyle.firstLineHeadIndent=0.0;
    bulletStyle.headIndent=15.0;
    NSMutableParagraphStyle *usageHeadingStyle=[[NSMutableParagraphStyle alloc] init];
    usageHeadingStyle.lineSpacing=3.0;
    usageHeadingStyle.paragraphSpacingBefore=14.0;
    usageHeadingStyle.paragraphSpacing=8.0;
    NSMutableAttributedString *result=[[NSMutableAttributedString alloc] init];
    void (^append)(NSString *,UIFont *,UIColor *,NSParagraphStyle *)=
        ^(NSString *string,UIFont *font,UIColor *color,NSParagraphStyle *style){
            [result appendAttributedString:[[NSAttributedString alloc]
                initWithString:string attributes:@{
                    NSFontAttributeName:font,
                    NSForegroundColorAttributeName:color,
                    NSParagraphStyleAttributeName:style,
                }]];
        };
    if(includeUpdates) {
        append(@"本版更新：\n",heading,red,headingStyle);
        NSArray<NSString *> *bullets=@[
            @"• 内置源：默认添加 OneDuo 官方源、热门软件合集、AltGallery，删后不加回。\n",
            @"• 联动 LC-iOSNative：两处设置页新增其仓库入口，点开直达 iOS原生桌面插件。\n",
            @"• 竖屏/横屏背景相册选择修复：选图后正常进裁剪并生效。\n",
            @"• 严谨检查修正：旧插件冲突保护做实、死代码清理、相册图与弹窗守卫。\n",
            @"• 标签与 IPA 版本不一致不再误报更新。\n",
            @"• 关联仓库暂无 IPA 显示已关联，不再报未匹配。\n",
            @"• HTTP 插件源保存时警告，可仍要保存。\n",
            @"• 角标回前台不再闪烁，源页搜索离开收键盘。\n",
            @"• 适配官方 LC 新版插件管理，宿主加载如常。\n",
            @"• 自更新找包适配新版 LC：UIAddOns、global 与根目录三种放法都能定位。\n",
            @"• 关闭自动检测更新后，更新角标与更新页刷新按钮一并隐藏。\n",
            @"• 新增宠物形象：微珠设置页进宠物商店，免费下载形象换悬浮球样子。\n",
            @"• 新增 GitHub 加速代理：设置里可开关、测速选线，下载失败自动换线。\n",
            @"• 新增闪退日志：闪退自动记录，设置里可查看、复制、分享，下次打开会弹窗提示。\n",
        ];
        for(NSString *bullet in bullets) append(bullet,text,body,bulletStyle);
    }
    append(includeUpdates?@"悬浮按钮使用说明：\n":@"使用说明：\n",
           heading,red,includeUpdates?usageHeadingStyle:headingStyle);
    NSArray<NSString *> *usage=@[
        @"• 单击打开悬浮坞，双击进入新布局，三击 iPhone 布局，长按 iPad 布局（开启多任务时；关闭多任务时双击或未淡化时长按进设置，淡化后长按拖动移动）。\n",
        @"• 在 LC 列表页双指长按进微珠设置页（悬浮球关掉后也靠这个入口恢复）。\n",
        @"• 闲置时吸附进边缘一半，左滑恢复完整按钮。\n",
        @"• 按住悬浮按钮即可拖动移动。开启摇一摇/隐藏显示按钮。",
    ];
    for(NSString *bullet in usage) append(bullet,text,body,bulletStyle);
    return result;
}

@implementation FMManager {
    CGPoint _panStartPoint;
    CGPoint _panOriginalCenter;
    BOOL _isPanning;
    BOOL _panWasSnapped,_panSnapRestored,_holdDragMode,_panFromFaded;
    NSDictionary *_panPreferences;
    __weak UIButton *_panOrb;
    // Bead <-> drawer morph. Progress 0 is the docked bead, 1 the open drawer;
    // a finger or a spring moves it, and every transition goes through it.
    FMNotchParams _morphBead,_morphBall,_morphDrawer;
    CGPoint _morphRestCenter,_morphShift;
    CGFloat _morphProgress,_morphVelocity,_morphTarget,_morphTravel;
    // Outline rate limiting: when the last exact outline was made, the progress it was made
    // at, how much overshoot the transform already carries, and the tick itself.
    CFTimeInterval _morphFrameAt,_morphFrameTick;
    CGFloat _morphShownT;
    CGFloat _morphBeadAlpha,_morphShadow,_morphElapsed,_panelDragStart;
    CGFloat _morphScale,_morphOmega,_morphZeta;
    CFTimeInterval _morphTick;
    CADisplayLink *_morphLink;
    BOOL _morphCompact,_morphActive,_morphDragging,_morphOpening,_morphFromBead;
    BOOL _drawDeferred,_panelDragLive;
    BOOL _transitionToLandscape;
    BOOL _layoutChangePendingDuringPan;
    NSUInteger _layoutRefreshGeneration;
    BOOL _dockSawActiveGuest;
    BOOL _classicDockForced; // 单击开悬浮坞：本次打开走经典坞，不进任务布局
    BOOL _popRevealed,_popStarted;
    CFTimeInterval _hideToggledAt;
}
+ (instancetype)shared {
    static FMManager *m;
    static dispatch_once_t once;
    dispatch_once(&once,^{m=[FMManager new];});
    return m;
}
- (UIWindowScene *)foregroundScene {
    if(@available(iOS 13.0,*)) {
        for(UIScene *s in UIApplication.sharedApplication.connectedScenes) {
            if([s isKindOfClass:UIWindowScene.class] &&
               s.activationState==UISceneActivationStateForegroundActive)
                return (UIWindowScene*)s;
        }
    }
    return nil;
}
- (void)installIfPossible {
    FMCleanupLegacyPreferenceKeys();
    [self startHostTabPollingIfNeeded];
    UIWindowScene *scene=[self foregroundScene];
    if(!scene || (!GuestInfo() && !FMHostUI())) return;
    // During scene transitions UIKit can briefly report invalid geometry.
    // Never feed NaN, infinite, or zero dimensions into a CALayer.
    CGRect sceneBounds=scene.coordinateSpace.bounds;
    if(!isfinite(sceneBounds.origin.x) || !isfinite(sceneBounds.origin.y) ||
       !isfinite(sceneBounds.size.width) || !isfinite(sceneBounds.size.height) ||
       sceneBounds.size.width<=0 || sceneBounds.size.height<=0) return;
    SEL sideSel=NSSelectorFromString(@"isSideStore");
    SEL procSel=NSSelectorFromString(@"isLiveProcess");
    if(![NSUserDefaults respondsToSelector:sideSel] || ![NSUserDefaults respondsToSelector:procSel]) return;
    if(((BOOL(*)(id,SEL))objc_msgSend)(NSUserDefaults.class,sideSel) ||
       ((BOOL(*)(id,SEL))objc_msgSend)(NSUserDefaults.class,procSel)) return;
    if(self.window && self.window.windowScene != scene) [self detachFromScene];
    // detach 停了 tab 轮询；换 scene 继续安装时在此重启（模块关时
    // startHostTabPollingIfNeeded 内的门控会挡住，不复活）。
    [self startHostTabPollingIfNeeded];
    FMStyleScene=scene;
    [self observeAppearanceInScene:scene];
    if(self.window) {
        CGRect nextFrame=scene.coordinateSpace.bounds;
        if(!CGRectEqualToRect(self.window.frame,nextFrame)) {
            [self.orbitContext.overlays updateFrame];
            if(self.settingsWindow) {
                self.settingsWindow.frame=nextFrame;
                [self updateSettingsContent];
            } else [self draw];
        }
        [self refreshSystemAppearance];
        [self scheduleAppearanceCheck];
        [self checkOrbUpdateIfNeeded];
        [self presentFirstUseGuideIfNeeded];
        if(FMHostUI()) [self checkAutoLaunchLastAppIfNeeded];
        return;
    }
    self.overlayView=[self.orbitContext.overlays mountModule:@"FloatingMenu" inScene:scene];
    if(!self.overlayView) return;
    self.window=self.orbitContext.overlays.window;
    self.lastSystemStyle=FMSystemAppearance();
    self.lastMenuStyle=FMSystemAppearance();
    // Never style Core's shared UIWindow: each module owns only its own layer.
    self.overlayView.overrideUserInterfaceStyle=FMMenuOverride();
    self.orbY=Clamp(FloatPref(@"orbY",.50),.10,.90);
    self.left=BoolPref(@"onLeft",NO);
    self.page=@"apps";
    self.apps=InstalledAppsCached();
    [self rememberCurrentApp];
    // 宠物文件夹的安全作用域书签先恢复，宠物扫描才读得到自定义目录。
    LCOrbitRestorePetStorageAccess();
    if(!self.screenTouchObserver) {
        __weak typeof(self) weakSelf=self;
        self.screenTouchObserver=[NSNotificationCenter.defaultCenter addObserverForName:@"LCOrbitScreenTouchedNotification" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            [weakSelf wakeOrb];
        }];
        // 宠物选择/参数变化（商店选宠、设置页滑杆、删除当前宠物）后重绘悬浮球；
        // 设置页开着时只刷预览，关设置时 draw 会按新形态重建。
        [NSNotificationCenter.defaultCenter addObserverForName:LCOrbitPetSelectionDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            __strong typeof(weakSelf) self=weakSelf;
            if(!self || _isPanning || _morphActive) return;
            if(self.settingsWindow) [self refreshOrbPreview];
            else if(self.window) [self draw];
        }];
        // 桌面改了应用隐藏后坞列表也要刷新（自己的改动已在 toggle 里刷新）。
        [NSNotificationCenter.defaultCenter addObserverForName:@"LCAppHiddenStateChanged" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            if([note.object isEqual:@"floatingMenu"]) return;
            FMInvalidateInstalledApps();
            __strong typeof(weakSelf) self=weakSelf;
            if(self.isOpen && self.panel) {
                self.apps=InstalledAppsCached();
                [self refreshAppsContent];
            }
        }];
    }
    static BOOL fmKeepAliveObserversInstalled=NO;
    if(!fmKeepAliveObserversInstalled) {
        fmKeepAliveObserversInstalled=YES;
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            FMKeepAliveStart();
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            FMKeepAliveStop(); // 回前台停播，不打断音乐
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoPowerStateDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            // 进低电量停保活；退出低电量且仍在后台则按原开关恢复。
            FMKeepAliveSync();
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            if([note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue]==AVAudioSessionInterruptionTypeEnded)
                FMKeepAliveSync();
        }];
        // 任务关完立刻停保活（省电保护开时），不等 30 秒定时器兜底。
        [NSNotificationCenter.defaultCenter addObserverForName:LCOrbitMultitaskConfigurationChangedNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            if(FMKeepAlivePlayer.isPlaying && FMKeepAlivePowerSaveShouldStop()) {
                FMLog(@"fm-keepalive-powersave-stop",@"tasks-closed");
                FMKeepAliveStop();
            }
        }];
    }
    // 设备方向通知一路已删：它在界面方向落定前就触发 draw，
    // 横屏隐藏判定还认竖屏、微珠先重绘一帧再被 completion 藏掉，
    // 就是旋转闪一下。重绘只留 Overlay completion 一路。
    // will-transition 只做提前隐藏：目标横屏且自动隐藏开时，
    // alongside 阶段先藏球，落定 draw 再做完整清理；转回竖屏
    // 或取消旋转时 completion draw 会重建球，不会卡在隐藏。
    if(!FMWillTransitionObserver) {
        __weak typeof(self) weakSelf=self;
        // queue:nil 同步投递（alongside 在主线程发）：排队到下一
        // runloop 还会露一帧，提前藏就白藏了。
        FMWillTransitionObserver=[NSNotificationCenter.defaultCenter addObserverForName:@"LCOrbitOverlayWillTransitionNotification" object:nil queue:nil usingBlock:^(NSNotification * _Nonnull note) {
            __strong typeof(weakSelf) self=weakSelf;
            if(!self) return;
            CGSize target=[note.userInfo[@"size"] CGSizeValue];
            if(self->_isPanning) {
                // 拖动中旋转：不藏正在拖的球、不丢这次变化，松手后
                // 按新尺寸/方向统一重绘（横屏隐藏也在那时生效）。
                self->_layoutChangePendingDuringPan=YES;
                self->_transitionToLandscape=
                    target.width>target.height && BoolPref(@"fmHideInLandscape",YES);
                return;
            }
            // 闩锁到 completion：旋转中 interfaceOrientation 还没翻，
            // 期间任何 draw（轮询/触摸/外观）都会按竖屏把球重建露
            // 一帧。draw 认闩锁，落定通知清闩锁后按真实方向判定。
            self->_transitionToLandscape=
                target.width>target.height && BoolPref(@"fmHideInLandscape",YES);
            if(self->_transitionToLandscape) {
                self.orb.hidden=YES;
                self.panel.hidden=YES;
                self.dismissLayer.hidden=YES;
            }
        }];
    }
    if(!FMLayoutChangeObserver) {
        __weak typeof(self) weakSelf=self;
        FMLayoutChangeObserver=[NSNotificationCenter.defaultCenter addObserverForName:@"LCOrbitOverlayLayoutDidChangeNotification" object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            __strong typeof(weakSelf) self=weakSelf;
            if(self) self->_transitionToLandscape=NO;
            [weakSelf handleOrientationOrLayoutChange];
        }];
    }
    if(!FMScreenAwakeActiveObserver) {
        __weak typeof(self) weakSelf=self;
        FMScreenAwakeActiveObserver=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            // 回前台恢复宠物目录访问并让宠物重读参数（上游同款）。
            if(LCOrbitModulesEnabled() && BoolPref(@"petInBead",NO)) {
                LCOrbitRestorePetStorageAccess();
                [LCOrbitPetRuntime.sharedRuntime notifyParametersChanged];
            }
            [weakSelf syncScreenAwakeState];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.25*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                [weakSelf syncScreenAwakeState];
            });
        }];
    }
    if(!FMScreenAwakeBackgroundObserver) {
        FMScreenAwakeBackgroundObserver=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            UIApplication.sharedApplication.idleTimerDisabled=NO;
        }];
    }
    if(!FMScreenAwakeResignObserver) {
        FMScreenAwakeResignObserver=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification * _Nonnull note) {
            UIApplication.sharedApplication.idleTimerDisabled=NO;
        }];
    }
    [self syncScreenAwakeState];
    FMLog(@"overlay-ready",[NSString stringWithFormat:@"available=%lu context=%@",
        (unsigned long)self.apps.count,FMHostUI()?@"lc-host":@"guest"]);
    [self draw];
    [self scheduleAppearanceCheck];
    [self checkOrbUpdateIfNeeded];
    [self presentFirstUseGuideIfNeeded];
    if(FMHostUI()) {
        [self checkAutoLaunchLastAppIfNeeded];
    }
}
- (void)syncScreenAwakeState {
    BOOL shouldDisable=FMShouldEnforceScreenAwake();
    dispatch_async(dispatch_get_main_queue(), ^{
        if(UIApplication.sharedApplication.isIdleTimerDisabled!=shouldDisable) {
            UIApplication.sharedApplication.idleTimerDisabled=shouldDisable;
        }
    });
}
- (void)handleOrientationOrLayoutChange {
    if(_isPanning) { _layoutChangePendingDuringPan=YES; return; }
    // iPad 分屏拖动会连发布局变化：合并到停顿后只重绘一次，
    // 避免每帧 draw 闪烁。旋转落定同样走这一合并路径。
    NSUInteger generation=++_layoutRefreshGeneration;
    __weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.12*NSEC_PER_SEC)),
                   dispatch_get_main_queue(),^{
        typeof(self) manager=weakSelf;
        if(!manager || manager->_layoutRefreshGeneration!=generation) return;
        if(manager->_isPanning) {
            manager->_layoutChangePendingDuringPan=YES;
            return;
        }
        [manager refreshLayoutForOrientation];
    });
}
- (void)refreshLayoutForOrientation {
    if(_isPanning || !self.window) return;
    UIWindowScene *scene=self.window.windowScene?:[self foregroundScene];
    if(!scene) return;
    CGRect sceneBounds=scene.coordinateSpace.bounds;
    if(!isfinite(sceneBounds.size.width) || !isfinite(sceneBounds.size.height) ||
       sceneBounds.size.width<=0 || sceneBounds.size.height<=0) return;
    [self.orbitContext.overlays updateFrame];
    if(self.settingsWindow) {
        self.settingsWindow.frame=sceneBounds;
        [self updateSettingsContent];
    } else {
        [self draw];
    }
}
- (CGFloat)orbWidth { return FMPetFormEnabled()?FMPetOrbSize():FMOrbDiameter(); }
- (CGFloat)orbHeight { return FMPetFormEnabled()?FMPetOrbSize():FMOrbDiameter(); }
- (CGRect)orbFrame {
    CGRect b=self.window.bounds;
    CGFloat w=self.orbWidth,h=self.orbHeight; // Real orb: full size. The ~15% shrink belongs to the settings preview only (refreshOrbPreview).
    if(FMPetFormEnabled()) {
        // 宠物形态：悬浮对象就是宠物本身，中心 X 与靠边/探头公式同源，
        // 避免重绘时从可见位跳到靠边位（上游 orbFrame 宠物分支）。
        UIView *host=self.overlayView?:self.window;
        CGFloat centerX=FMPetCenterX(host,LCOrbitPetPositionVisible,self.left,w);
        CGFloat centerY=FMPetCenterY(host,h,CGRectGetMinY(b)+b.size.height*self.orbY);
        return CGRectMake(centerX-w*.5,centerY-h*.5,w,h);
    }
    CGFloat x=self.left?8:b.size.width-w-8;
    CGFloat top=MAX(25,self.window.safeAreaInsets.top+6);
    CGFloat bottom=MAX(24,self.window.safeAreaInsets.bottom+8);
    CGFloat latest=b.size.height-h-bottom;
    CGFloat y=latest<top?MAX(0,(b.size.height-h)*.5):Clamp(b.size.height*self.orbY-h*.5,top,latest);
    return CGRectMake(x,y,w,h);
}
// One native glass shell owns the foreground via contentView. Rows and tools
// use ordinary fills, avoiding nested refraction behind small text and symbols.
- (UIView *)glass:(CGRect)frame radius:(CGFloat)radius strong:(BOOL)strong {
    UIView *surface=[[UIView alloc] initWithFrame:frame];
    // A Guest can force Light globally. Pin the glass subtree's UIKit traits
    // to our selected theme instead of trusting the parent window or scene.
    surface.overrideUserInterfaceStyle=FMMenuOverride();
    surface.backgroundColor=UIColor.clearColor;
    surface.layer.cornerRadius=radius;
    surface.clipsToBounds=YES;
    UIVisualEffect *effect=nil;
    BOOL nativeGlass=NO;
    BOOL clear=FMClearGlassEnabled();
    if(@available(iOS 26.0,*)) {
        // Resolve native UIKit glass at runtime: macOS 15 GitHub runners ship
        // an older iOS SDK without UIGlassEffect declarations. This retains
        // native glass on iOS 26+ without requiring its compile-time headers.
        Class glassClass=NSClassFromString(@"UIGlassEffect");
        SEL factory=NSSelectorFromString(@"effectWithStyle:");
        if(glassClass && [glassClass respondsToSelector:factory]) {
            // UIGlassEffectStyleRegular=0, UIGlassEffectStyleClear=1.
            NSInteger style=clear?1:0;
            id glassEffect=((id(*)(id,SEL,NSInteger))objc_msgSend)(glassClass,factory,style);
            if([glassEffect isKindOfClass:UIVisualEffect.class]) {
                SEL setInteractive=NSSelectorFromString(@"setInteractive:");
                if([glassEffect respondsToSelector:setInteractive])
                    ((void(*)(id,SEL,BOOL))objc_msgSend)(glassEffect,setInteractive,!strong);
                SEL setTint=NSSelectorFromString(@"setTintColor:");
                if([glassEffect respondsToSelector:setTint]) {
                    BOOL easterEgg=BoolPref(@"easterEggIOSTheme",NO);
                    UIColor *tintBase=(clear && !easterEgg)?FMAccent():FMThemeColor(FMColorGlass);
                    CGFloat strength=(clear && !easterEgg)?FMClearGlassTintStrength():FMGlassTintStrength();
                    UIColor *tint=[tintBase colorWithAlphaComponent:strength];
                    ((void(*)(id,SEL,id))objc_msgSend)(glassEffect,setTint,tint);
                }
                effect=(UIVisualEffect *)glassEffect;
                nativeGlass=YES;
            }
        }
    }
    if(!effect) {
        BOOL dark=FMMenuDark();
        UIBlurEffectStyle style=strong?
            (dark?UIBlurEffectStyleSystemMaterialDark:UIBlurEffectStyleSystemMaterialLight):
            (dark?UIBlurEffectStyleSystemThinMaterialDark:UIBlurEffectStyleSystemThinMaterialLight);
        effect=[UIBlurEffect effectWithStyle:style];
    }
    if(nativeGlass && clear && UIAccessibilityIsReduceTransparencyEnabled()) {
        // Accessibility is the only case for a whole-surface backing.
        // The normal Clear path must not sample a mostly opaque flat panel.
        UIView *backing=[[UIView alloc] initWithFrame:surface.bounds];
        backing.backgroundColor=[FMThemeColor(FMColorSurface) colorWithAlphaComponent:.94];
        backing.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        backing.userInteractionEnabled=NO;
        [surface addSubview:backing];
    }
    UIVisualEffectView *material=nil;
    if(effect) {
        material=[[UIVisualEffectView alloc] initWithEffect:effect];
        material.overrideUserInterfaceStyle=FMMenuOverride();
        material.frame=surface.bounds;
        material.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        material.userInteractionEnabled=YES;
        [surface addSubview:material];
    }
    if(nativeGlass && !strong && FMMenuDark()) {
        // iOS 26+ glass adapts optically to the background even when the
        // effect view has a Dark trait. In a forced-Light Guest its thin bead
        // consequently becomes nearly white while the expanded menu is dark.
        // Tint only the collapsed bead's glass content, keeping real system
        // refraction underneath and preserving both expanded and Light modes.
        UIView *nightBacking=[[UIView alloc] initWithFrame:material.contentView.bounds];
        nightBacking.tag=9217; // Runtime contrast regression identifier.
        nightBacking.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        nightBacking.backgroundColor=[FMThemeColor(FMColorBackground) colorWithAlphaComponent:.68];
        nightBacking.userInteractionEnabled=NO;
        [material.contentView addSubview:nightBacking];
    }
    // Regular glass adapts to the sampled background on iOS 26+.
    // A dark drawer over a light host/guest used the same weak backing as
    // daytime, so the light application could visibly wash through it.
    // Keep daytime and the explicit Clear setting's lighter treatment intact.
    //
    // 精简模式保持原样：窄抽屉里那层不透明的夜间底把磨砂压成了实心色块，
    // 拖拽时尤其明显。这一档只做宿主界面原有的轻微底衬。
    BOOL compactDrawer=FMDockStyle();
    BOOL wantsBacking=strong && (FMHostUI() || (nativeGlass && FMMenuDark() && !compactDrawer));
    if(wantsBacking) {
        UIView *backing=[[UIView alloc] initWithFrame:material.contentView.bounds];
        backing.tag=9231; // Material backing, not content: the drawer morph leaves it alone.
        backing.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        BOOL night=FMMenuDark() && !compactDrawer;
        UIColor *base=night?FMThemeColor(FMColorBackground):FMThemeColor(FMColorSurface);
        CGFloat opacity=night?(clear?.56:.74):(clear?.42:.26);
        backing.backgroundColor=[base colorWithAlphaComponent:opacity];
        backing.userInteractionEnabled=NO;
        [material.contentView addSubview:backing];
    }
    if(!nativeGlass) {
        // Only older iOS receives the limited compatibility approximation.
        UIView *scrim=[[UIView alloc] initWithFrame:surface.bounds];
        scrim.tag=9231;
        scrim.backgroundColor=[FMThemeColor(FMColorGlass) colorWithAlphaComponent:
            strong?(FMMenuDark()?.25:.34):.10];
        scrim.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        scrim.userInteractionEnabled=NO;
        [material.contentView addSubview:scrim];
        surface.layer.borderWidth=.6;
        surface.layer.borderColor=[FMThemeColor(FMColorBorder) colorWithAlphaComponent:.32].CGColor;
    }
    return surface;
}
- (void)captureAppsScroll {
    if(!self.appsScroll || self.appsScrollRestorePending) return;
    CGFloat y=self.appsScroll.contentOffset.y;
    if(isfinite(y)) self.appsScrollOffset=MAX(0,y);
}
- (void)persistAppsScroll {
    if(BoolPref(@"recentAppsFirst",YES)) return; // Opening resets to top; do not overwrite saved OFF-mode position.
    [self captureAppsScroll];
    CGFloat y=self.appsScrollOffset;
    if(!isfinite(y)) return;
    // The LCOrbit JSON settings live under LC_HOME_PATH and can be read by the
    // next Guest process. Persist only at gesture/transition boundaries.
    id old=[HostDefaults() objectForKey:Pref(@"appsScrollOffset")];
    if(![old isKindOfClass:NSNumber.class] || fabs([old doubleValue]-y)>.5) {
        SetPref(@"appsScrollOffset",@(y));
        FMLog(@"apps-scroll-saved",[NSString stringWithFormat:@"offset=%.1f",y]);
    }
}
- (void)loadAppsScroll {
    if(BoolPref(@"recentAppsFirst",YES)) {
        self.appsScrollOffset=0;
        FMLog(@"apps-scroll-reset",@"recent-apps-first");
        return;
    }
    id saved=[HostDefaults() objectForKey:Pref(@"appsScrollOffset")];
    if([saved isKindOfClass:NSNumber.class] && isfinite([saved doubleValue])) {
        self.appsScrollOffset=MAX(0,[saved doubleValue]);
        FMLog(@"apps-scroll-loaded",[NSString stringWithFormat:@"offset=%.1f",self.appsScrollOffset]);
    }
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if(scrollView!=self.appsScroll || self.appsScrollRestorePending) return;
    CGFloat y=scrollView.contentOffset.y;
    if(isfinite(y)) self.appsScrollOffset=MAX(0,y);
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if(scrollView==self.appsScroll && !decelerate) [self persistAppsScroll];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if(scrollView==self.appsScroll) [self persistAppsScroll];
}
- (void)removePanel {
    // Closing a running task refreshes this panel. Both the compact icon list
    // and the normal app rows must retain their shared scroll position.
    [self captureAppsScroll];
    // Whatever was animating this panel ends with it.
    [self endDrawerMorph];
    _drawDeferred=NO;
    self.morphGeneration++;
    self.appsScroll=nil;
    self.appsScrollRestorePending=NO;
    [self.panel removeFromSuperview]; self.panel=nil;
    [self.dismissLayer removeFromSuperview]; self.dismissLayer=nil;
}

static BOOL FMFirstUseGuideShownCached=NO;
// 首次使用说明：每个版本首次打开弹一遍，同版本只弹一次。等 LC 主界面 App 页稳定、无设置窗/坞/
// 其他弹窗（更新弹窗优先）时才弹；被挡住就留在队列里，由宿主轮询
// 与下次 install 重试。标记在真正呈现完成后才写，避免没弹成就记已读。
- (void)presentFirstUseGuideIfNeeded {
    static BOOL presenting=NO;
    // 关悬浮球模块时不弹首次说明，也不写已读标记；重开后照常弹。
    if(!FMModuleEnabled()) return;
    if(FMFirstUseGuideShownCached) return;
    if([StringPref(@"fmFirstUseGuideShownVersion",@"") isEqualToString:FM_MENU_VERSION]) { FMFirstUseGuideShownCached=YES; return; }
    if(presenting || !FMHostUI()) return;
    if(self.settingsWindow || self.isOpen || self.launchPending ||
       UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) return;
    UIWindowScene *scene=self.window.windowScene ?: [self foregroundScene];
    if(!scene || !FMHostTabAllowsBead(scene) ||
       [LCOrbitMultitask hasVisibleTaskWindow]) return;
    UIViewController *presenter=nil;
    for(UIWindow *window in scene.windows) {
        if(window.hidden || window.alpha<0.01 ||
           window.windowLevel>=UIWindowLevelAlert) continue;
        UIViewController *root=window.rootViewController;
        if(!root) continue;
        NSString *rootCls=NSStringFromClass(root.class);
        if([rootCls isEqualToString:@"LCOrbitOverlayViewController"]) continue;
        if([root isKindOfClass:UINavigationController.class] &&
           [NSStringFromClass(((UINavigationController *)root).topViewController.class)
               isEqualToString:@"FMSettingsRootController"]) continue;
        presenter=root;
        break;
    }
    if(!presenter || !presenter.view.window) return;
    while(YES) {
        if(presenter.presentedViewController) return; // 更新等弹窗先行，排队等下轮
        if([presenter isKindOfClass:UITabBarController.class])
            presenter=((UITabBarController *)presenter).selectedViewController;
        else if([presenter isKindOfClass:UINavigationController.class])
            presenter=((UINavigationController *)presenter).topViewController;
        else break;
        if(!presenter) return;
    }
    if(!presenter.view.window || presenter.isBeingPresented ||
       presenter.isBeingDismissed) return;
    presenting=YES;
    // 正文较长时统一弹窗卡内滚动（上限 300pt），标题与按钮固定。
    LCATGlassAlertController *alert=[LCATGlassAlertController
        alertControllerWithTitle:[NSString stringWithFormat:@"v%@ 更新内容",FM_MENU_VERSION]
        message:nil
        preferredStyle:LCATGlassAlertStyleAlert];
    alert.attributedMessage=FMFirstUseGuideText(YES);
    LCATGlassAlertAction *ok=[LCATGlassAlertAction actionWithTitle:@"知道了"
        style:LCATGlassAlertActionStyleDefault handler:nil];
    [alert addAction:ok];
    alert.preferredAction=ok; // 蓝底白字
    [presenter presentViewController:alert animated:YES completion:^{
        SetPref(@"fmFirstUseGuideShownVersion",FM_MENU_VERSION);
        FMFirstUseGuideShownCached=YES;
        presenting=NO;
    }];
}
- (void)syncAutomaticUpdateTimer {
    if(!BoolPref(@"autoCheckUpdate",YES)) {
        [self.orbUpdateTimer invalidate];
        self.orbUpdateTimer=nil;
        return;
    }
    if(!self.orbUpdateTimer) {
        __weak typeof(self) weakSelf=self;
        self.orbUpdateTimer=[NSTimer scheduledTimerWithTimeInterval:FMUpdateRefreshInterval repeats:YES block:^(NSTimer *timer) {
            [weakSelf checkOrbUpdateIfNeeded];
        }];
    }
}
// Automatic detection must be visible where the user actually is: the
// LC home page. Previously a found update was only cached and offered
// inside bead Settings, so with the switch on nothing ever appeared on
// entering LC ("自动检测更新打开了没效果").
- (void)offerAutomaticUpdateOnHost:(NSDictionary *)release {
    if(!release || !BoolPref(@"autoCheckUpdate",YES)) return;
    if(!FMHostUI() || self.settingsWindow || self.isOpen ||
       UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) return;
    id skipped=[HostDefaults() objectForKey:Pref(@"skippedUpdateVersion")] ?: [NSUserDefaults.standardUserDefaults stringForKey:@"LC-SanHeYi.skippedUpdateVersion"];
    NSString *skippedVersion=[skipped isKindOfClass:NSString.class]?skipped:nil;
    NSDictionary *valid=[LCOrbitUpdateRelease validatedRelease:release error:nil];
    if(!valid || ![LCOrbitUpdateRelease shouldOfferRelease:valid installedVersion:FM_MENU_VERSION
        skippedVersion:skippedVersion]) return;
    static NSMutableSet<NSString *> *offeredVersions;
    if(!offeredVersions) offeredVersions=[NSMutableSet set];
    NSString *version=valid[@"version"];
    if([offeredVersions containsObject:version]) return;
    [offeredVersions addObject:version];
    Class cls=NSClassFromString(@"LCUpdaterSelfUpdate");
    id updater=cls?[cls performSelector:@selector(sharedUpdater)]:nil;
    if(!updater) { [offeredVersions removeObject:version]; return; }
    __weak typeof(self) weakSelf=self;
    void (^done)(id,NSError *)=^(id info,NSError *error){
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self) owner=weakSelf;
            if(!owner) return;
            BOOL newer=info && [[info valueForKey:@"isNewer"] boolValue];
            if(!newer || !BoolPref(@"autoCheckUpdate",YES) || !FMHostUI() ||
               owner.settingsWindow || owner.isOpen ||
               UIApplication.sharedApplication.applicationState!=UIApplicationStateActive ||
               !LCUpdaterPresentPluginUpdateAlert(nil)) {
                // Not shown: allow a later foreground/install to offer again.
                [offeredVersions removeObject:version];
            }
        });
    };
    ((void (*)(id,SEL,BOOL,id))objc_msgSend)(updater,@selector(checkForUpdateForced:completion:),YES,done);
}
- (void)checkOrbUpdateIfNeeded { [self checkOrbUpdateForced:NO]; }
- (void)checkOrbUpdateForced { [self checkOrbUpdateForced:YES]; }
- (void)checkOrbUpdateForced:(BOOL)forced {
    [self syncAutomaticUpdateTimer];
    if(!BoolPref(@"autoCheckUpdate",YES)) return;
    if(self.orbUpdateChecking || !self.window || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)
        return;
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    NSTimeInterval last=[defaults doubleForKey:FMUpdateCacheTime];
    NSTimeInterval success=[defaults doubleForKey:FMUpdateCacheSuccess];
    // Forced (switch just turned on) ignores the throttle: turning
    // auto-check on must check now, not after the refresh interval.
    if(!forced && last>0 && now>=last && now-last<(success>=last?FMUpdateRefreshInterval:FMUpdateRetryInterval)) {
        // Throttled fetch, but a cached newer release must still prompt
        // on the LC home page instead of waiting out the interval.
        [self offerAutomaticUpdateOnHost:
            [NSUserDefaults.standardUserDefaults objectForKey:FMUpdateCacheRelease]];
        return;
    }
    self.orbUpdateChecking=YES;
    [defaults setDouble:now forKey:FMUpdateCacheTime];
    __weak typeof(self) weakSelf=self;
    FMFetchUpdateRelease(12,^(NSDictionary *release,NSError *error,NSUInteger sequence) {
        dispatch_async(dispatch_get_main_queue(), ^{
            FMManager *owner=weakSelf;
            owner.orbUpdateChecking=NO;
            if(!BoolPref(@"autoCheckUpdate",YES)) return;
            if(!release) return; // failures never clear a known update
            // Cache only: the settings page offers the update; the ball
            // itself carries no red-dot indicator. Notify even when the
            // cached release is unchanged, or an already-known update
            // would never be offered to an open settings page.
            NSDictionary *accepted=FMCacheUpdateRelease(release,sequence);
            [NSNotificationCenter.defaultCenter postNotificationName:FMUpdateReleaseAvailable object:nil];
            [owner offerAutomaticUpdateOnHost:accepted];
        });
    });
}

// 闲置 5 秒自动吸附：原来圆圈整体缩进边缘一半，不重画、不偏移
// 红点/白圈。吸附态左滑（左贴边则右滑）恢复完整按钮，上下滑动
// 跟手移动；单击/双击动作前先无动画恢复位置。闲置淡化后长按
// 武装拖动，未淡化时长按进设置。
- (void)syncOrbHoldMovement {
    for(UIGestureRecognizer *g in self.orb.gestureRecognizers)
        if([g isKindOfClass:UILongPressGestureRecognizer.class])
            ((UILongPressGestureRecognizer *)g).allowableMovement=(self.orbFaded||_panFromFaded||_holdDragMode)?10000:10;
}
- (void)scheduleOrbSnap {
    [self.orbSnapTimer invalidate];
    self.orbSnapTimer=nil;
    if(self.isOpen || !self.orb || self.orbSnapped || _isPanning || _morphActive) return;
    __weak typeof(self) weakSelf=self;
    self.orbSnapTimer=[NSTimer scheduledTimerWithTimeInterval:5.0 repeats:NO block:^(NSTimer * _Nonnull timer) {
        [weakSelf snapOrb];
    }];
}
- (void)cancelOrbSnap {
    [self.orbSnapTimer invalidate];
    self.orbSnapTimer=nil;
}
- (CGFloat)orbSnappedCenterX {
    return self.left?0:self.window.bounds.size.width;
}
- (void)snapOrb {
    if(_morphActive || _isPanning || self.isOpen || !self.orb || !self.window ||
       self.settingsWindow || self.orbSnapped) return;
    self.orbSnapped=YES;
    CGPoint destination=CGPointMake([self orbSnappedCenterX],self.orb.center.y);
    if(UIAccessibilityIsReduceMotionEnabled()) {
        self.orb.center=destination;
    } else {
        [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.85
            initialSpringVelocity:.2
            options:UIViewAnimationOptionBeginFromCurrentState|UIViewAnimationOptionAllowUserInteraction
            animations:^{ self.orb.center=destination; } completion:nil];
    }
}
- (void)unsnapOrbAnimated:(BOOL)animated {
    if(!self.orbSnapped) return;
    self.orbSnapped=NO;
    [self cancelOrbSnap];
    if(!self.orb || !self.window) return;
    self.orbY=Clamp(self.orb.center.y/self.window.bounds.size.height,.1,.9);
    CGPoint destination=CGPointMake(CGRectGetMidX([self orbFrame]),self.orb.center.y);
    if(animated && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.34 delay:0 usingSpringWithDamping:0.78
            initialSpringVelocity:.25
            options:UIViewAnimationOptionBeginFromCurrentState|UIViewAnimationOptionAllowUserInteraction
            animations:^{ self.orb.center=destination; } completion:nil];
    } else {
        [self.orb.layer removeAllAnimations];
        self.orb.center=destination;
    }
}
- (void)scheduleOrbFade {
    // 宠物形态的透明度/靠边隐藏由宠物状态机负责，不套用微珠的淡化与吸附。
    if(FMPetFormEnabled()) { [self cancelOrbFade]; return; }
    [self scheduleOrbSnap];
    [self.orbFadeTimer invalidate];
    if(!BoolPref(@"idleFade",YES)) return;
    if(self.isOpen || !self.orb) return;
    __weak typeof(self) weakSelf=self;
    self.orbFadeTimer=[NSTimer scheduledTimerWithTimeInterval:FMOrbStyleValue(@"fadeDelay") repeats:NO block:^(NSTimer * _Nonnull timer) {
        [weakSelf fadeOrb];
    }];
}
- (void)cancelOrbFade {
    [self cancelOrbSnap];
    [self.orbFadeTimer invalidate];
    self.orbFadeTimer=nil;
}
- (void)fadeOrb {
    if(FMPetFormEnabled()) return;
    if(_morphActive || self.isOpen || !self.orb || self.orbFaded) return;
    self.orbFaded=YES;
    [self syncOrbHoldMovement];
    [UIView animateWithDuration:0.45 delay:0 options:UIViewAnimationOptionCurveEaseInOut|UIViewAnimationOptionAllowUserInteraction animations:^{
        self.orb.alpha=FMOrbStyleValue(@"fadedOpacity");
    } completion:nil];
}
- (void)wakeOrb {
    if(!self.orb || self.isOpen || _morphActive || self.beadPet) return;
    [self cancelOrbFade];
    BOOL wasFaded = self.orbFaded || self.orb.alpha < (self.orbNormalAlpha?:0.72) - 0.05;
    if(wasFaded) {
        self.orbFaded=NO;
        [self syncOrbHoldMovement];
        [UIView animateWithDuration:0.20 delay:0 options:UIViewAnimationOptionCurveEaseInOut|UIViewAnimationOptionAllowUserInteraction animations:^{
            self.orb.alpha=self.orbNormalAlpha?:0.72;
        } completion:nil];
    }
    // 吸附与闲置淡化独立：关淡化也要重新调度 5 秒吸附，
    // scheduleOrbFade 内部只门控淡化计时。
    [self scheduleOrbFade];
}

- (void)drawOrb {
    if(_isPanning || _morphActive) return;
    [self cancelOrbFade];
    BOOL petForm=FMPetFormEnabled();
    // 宠物已在位且尺寸/宿主没变时不重建：重建会重置宠物状态机
    // （靠边隐藏计时、探头节奏）。只同步开合状态（上游同款早退）。
    if(petForm && self.beadPet && self.orb && self.orb.superview==self.overlayView &&
       fabs(self.orb.bounds.size.width-FMPetOrbSize())<.5 &&
       CGSizeEqualToSize(self.petOrbHostSize,self.overlayView.bounds.size)) {
        self.beadPet.onLeft=self.left;
        self.beadPet.menuPresented=self.isOpen;
        self.beadPet.hidden=self.isOpen;
        self.orb.alpha=self.isOpen?0:1;
        self.orb.userInteractionEnabled=!self.isOpen;
        self.orb.accessibilityElementsHidden=self.isOpen;
        return;
    }
    for(UIView *sub in [self.overlayView.subviews copy]) {
        if([sub isKindOfClass:[FMHitButton class]] || sub.tag==9200 || sub==self.orb) {
            [sub removeFromSuperview];
        }
    }
    self.orb=nil;
    self.beadPet=nil;
    CGRect f=[self orbFrame];
    FMHitButton *button=[FMHitButton buttonWithType:UIButtonTypeCustom];
    button.tag=9200;
    button.frame=f;
    if(petForm) {
        // 宠物形象直接占满悬浮球：不画玻璃圆球、不加投影，
        // 手势（单击开坞/双击/长按/拖动）与圆球共用下面同一套。
        LCOrbitPetBeadView *pet=[[LCOrbitPetBeadView alloc] initWithFrame:button.bounds
                                                                placement:LCOrbitPetPlacementBead];
        pet.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        pet.onLeft=self.left;
        pet.menuPresented=self.isOpen;
        pet.hidden=self.isOpen;
        FMConnectPetMotion(pet,button);
        pet.userInteractionEnabled=NO;
        button.pet=pet;
        [button addSubview:pet];
        self.beadPet=pet;
        self.petOrbHostSize=self.overlayView.bounds.size;
    } else {
        button.layer.shadowColor=UIColor.blackColor.CGColor;
        button.layer.shadowOpacity=FMMenuDark()?.30:.18;
        button.layer.shadowRadius=10;
        button.layer.shadowOffset=CGSizeMake(0,3);
        UIView *bead=[self glass:button.bounds radius:f.size.width*.5 strong:NO];
        FMAddOrbBall(bead);
        button.layer.shadowPath=[UIBezierPath bezierPathWithOvalInRect:button.bounds].CGPath;
        bead.userInteractionEnabled=NO;
        bead.tag=9202;
        [button addSubview:bead];
    }
    CGFloat alpha=BoolPref([@"override." stringByAppendingString:GuestID()],NO)?
        FloatPref([@"appAlpha." stringByAppendingString:GuestID()],FloatPref(@"idleAlpha",.72)):
        FloatPref(@"idleAlpha",.72);
    self.orbNormalAlpha=petForm?1.0:Clamp(alpha,.20,1);
    self.orbSnapped=NO;
    self.orbFaded=NO;
    button.alpha=self.isOpen?0:self.orbNormalAlpha;
    button.userInteractionEnabled=!self.isOpen;
    button.accessibilityElementsHidden=self.isOpen;
    button.accessibilityLabel=petForm?@"LC 桌面宠物":@"LC 悬浮菜单";
    // The per-app anti-mistouch option keeps opening on double tap only.
    // Otherwise multitask keeps its layout toggle, while classic mode uses
    // double tap for settings (single tap still opens the dock).
    BOOL antiMistouch=BoolPref([@"override." stringByAppendingString:GuestID()],NO) &&
        BoolPref([@"doubleTap." stringByAppendingString:GuestID()],NO);
    button.accessibilityHint=antiMistouch?@"双击打开悬浮坞，未淡化时长按进入 iPad 布局，淡化后长按拖动移动":
        ([LCOrbitMultitask isEnabled]?@"单击打开悬浮坞，双击进入新布局，三击 iPhone 布局，未淡化时长按进入 iPad 布局，淡化后长按拖动移动":
         @"单击打开悬浮坞，双击或未淡化时长按进入菜单设置，淡化后长按拖动移动");
    button.accessibilityTraits=UIAccessibilityTraitButton;
    // No TouchDown wake target: waking/scheduling idle fade on touch-down
    // must never sit in front of the tap recognizers. A faded orb still
    // receives the tap; toggle cancels the fade and restores alpha.
    // Original tap handling: system tap recognizers. Anti-mistouch apps
    // open on double tap only; otherwise single tap waits for the double
    // tap recognizer to fail, exactly as the original floating menu did.
    // 定版手势（多任务开）：单击坞、双击新布局、三击 iPhone、
    // 长按 iPad。单击等双击失败、双击等三击失败，逐级判定；
    // 防误触应用只有双击开坞（长按仍进 iPad 布局）。
    UITapGestureRecognizer *tripleTap=nil;
    if(!antiMistouch && [LCOrbitMultitask isEnabled]) {
        tripleTap=[[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(orbTripleTap:)];
        tripleTap.numberOfTapsRequired=3;
    }
    UITapGestureRecognizer *doubleTap=[[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(orbDoubleTap:)];
    doubleTap.numberOfTapsRequired=2;
    if(tripleTap) [doubleTap requireGestureRecognizerToFail:tripleTap];
    UITapGestureRecognizer *singleTap=nil;
    if(!antiMistouch) {
        singleTap=[[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(orbSingleTap:)];
        singleTap.numberOfTapsRequired=1;
        [singleTap requireGestureRecognizerToFail:doubleTap];
    }
    UILongPressGestureRecognizer *hold=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(hold:)];
    hold.minimumPressDuration=FMLongPressDuration();
    hold.allowableMovement=10; // 淡化后由 syncOrbHoldMovement 放宽，长按武装拖动
    hold.delegate=self;
    FMOrbPanGestureRecognizer *pan=[[FMOrbPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)];
    pan.delegate=self; // 8pt 拖动门槛在 FMOrbPanGestureRecognizer 内
    pan.delaysTouchesBegan = NO;
    pan.delaysTouchesEnded = NO;
    pan.cancelsTouchesInView = YES;
    // 手势防冲突：单击/双击必须等长按与拖动都失败才成立。轻点且
    // 移动不超过拖动门槛（8pt）时两者在松手时失败、单击照常开坞；
    // 按住到长按时长（未淡化进 iPad 布局/设置、淡化后震一下武装拖动）或
    // 直接拖过门槛时，点按随之失败，松手不再误触发单击/双击。
    for(UITapGestureRecognizer *tap in tripleTap?@[tripleTap,doubleTap,singleTap]:(singleTap?@[doubleTap,singleTap]:@[doubleTap])) {
        [tap requireGestureRecognizerToFail:hold];
        [tap requireGestureRecognizerToFail:pan];
        [button addGestureRecognizer:tap];
    }
    [button addGestureRecognizer:hold];
    [button addGestureRecognizer:pan];
    [self.overlayView addSubview:button];
    self.orb=button;
    // 冷启动/重绘后重新调度闲置时淡出化（此前只在交互后调度，冷启动不淡）。
    if(!self.isOpen) [self scheduleOrbFade];
}
// Layout is gesture-driven, not a settings entry. Multitask on: single
// tap opens the classic floating dock, double tap the new layout, triple
// tap the iPhone layout, long press the iPad layout. Multitask off:
// single tap opens the dock, double tap / long press opens settings.
- (void)applyTaskSwitcherPresentation:(NSInteger)presentation {
    // isEnabled 已含宿主判定，guest 里手势走进设置、不到这里。
    if(![LCOrbitMultitask isEnabled]) return;
    if([LCOrbitMultitask taskSwitcherPresentation]==presentation) return;
    NSError *error=nil;
    if([LCOrbitMultitask setTaskSwitcherPresentation:presentation error:&error])
        FMLog(@"multitask-presentation",presentation==2?@"new":(presentation==1?@"ipad":@"iphone"));
    else
        FMLog(@"multitask-presentation-failed",error.localizedDescription?:@"unknown");
}
- (BOOL)orbAntiMistouchEnabled {
    return BoolPref([@"override." stringByAppendingString:GuestID()],NO) &&
           BoolPref([@"doubleTap." stringByAppendingString:GuestID()],NO);
}
- (void)orbSingleTap:(UITapGestureRecognizer *)gesture {
    if(gesture.state!=UIGestureRecognizerStateEnded)return;
    [self orbSingleTapAction];
}
- (void)orbDoubleTap:(UITapGestureRecognizer *)gesture {
    if(gesture.state!=UIGestureRecognizerStateEnded)return;
    [self orbDoubleTapAction];
}
- (void)orbTripleTap:(UITapGestureRecognizer *)gesture {
    if(gesture.state!=UIGestureRecognizerStateEnded)return;
    [self orbLayoutTapAction:0]; // 三击 iPhone 布局
}
- (void)orbSingleTapAction {
    // 单击只开悬浮坞（经典坞面），不进任务布局；存储的布局值不动。
    [self unsnapOrbAnimated:NO];
    _classicDockForced=!self.isOpen;
    [self toggle];
    if(!self.isOpen) _classicDockForced=NO;
}
- (void)orbLayoutTapAction:(NSInteger)presentation {
    [self unsnapOrbAnimated:NO];
    _classicDockForced=NO;
    [self applyTaskSwitcherPresentation:presentation];
    [self toggle];
}
- (void)orbDoubleTapAction {
    if([self orbAntiMistouchEnabled]) {
        [self orbSingleTapAction]; // 防误触：双击开坞
        return;
    }
    if(![LCOrbitMultitask isEnabled]) {
        [self unsnapOrbAnimated:NO];
        FMHaptic(UIImpactFeedbackStyleMedium,.55);
        FMLog(@"settings-gesture",@"orb-double-tap");
        [self openSettings];
        return;
    }
    [self orbLayoutTapAction:2]; // 双击新布局
}
- (void)hold:(UILongPressGestureRecognizer *)gesture {
    if(gesture.state==UIGestureRecognizerStateBegan) {
        FMHaptic(UIImpactFeedbackStyleMedium,.55);
        _holdDragMode=self.orbFaded || _panFromFaded;
        if(_holdDragMode) {
            // 闲置淡化后长按武装拖动（pan 执行移动），不进设置；
            // 未淡化时长按走下面进设置。吸附中也先恢复完整按钮。
            [self unsnapOrbAnimated:NO];
            _panSnapRestored=YES;
            if(_isPanning) {
                _panStartPoint=[gesture locationInView:self.overlayView];
                _panOriginalCenter=self.orb.center;
            } else {
                [self cancelOrbFade];
                self.orbFaded=NO;
                [self syncOrbHoldMovement];
                self.orb.alpha=1;
                if(!UIAccessibilityIsReduceMotionEnabled())
                    [UIView animateWithDuration:.18 animations:^{ self.orb.transform=CGAffineTransformMakeScale(1.07,1.07); }];
            }
            FMLog(@"orb-gesture",@"orb-long-press-drag");
            return;
        }
        // 未淡化（含吸附未淡化）长按：多任务开进 iPad 布局，
        // 关进设置；吸附态先无动画恢复完整位置。设置入口在
        // 坞齿轮/房子长按/面板长按。
        if([LCOrbitMultitask isEnabled]) {
            FMLog(@"orb-gesture",@"orb-long-press-ipad");
            [self orbLayoutTapAction:1];
            return;
        }
        [self unsnapOrbAnimated:NO];
        FMLog(@"settings-gesture",@"orb-long-press");
        [self openSettings];
    } else if(gesture.state==UIGestureRecognizerStateEnded ||
              gesture.state==UIGestureRecognizerStateCancelled ||
              gesture.state==UIGestureRecognizerStateFailed) {
        if(_holdDragMode && !_isPanning && self.orb) {
            [UIView animateWithDuration:.18 animations:^{ self.orb.transform=CGAffineTransformIdentity; }];
            [self scheduleOrbFade];
        }
        _holdDragMode=NO;
        if(!_isPanning) _panFromFaded=NO;
        [self syncOrbHoldMovement];
    }
}
- (void)holdPanel:(UILongPressGestureRecognizer *)gesture {
    if(gesture.state!=UIGestureRecognizerStateBegan) return;
    FMHaptic(UIImpactFeedbackStyleMedium,.55);
    FMLog(@"settings-gesture",@"panel-long-press");
    [self openSettings];
}
- (void)stopHostTabPolling {
    // 省电：进后台（保活时进程仍在跑）停 tab 轮询，回前台由
    // 生命周期事件走 installIfPossible 重启。
    [self.hostTabPollTimer invalidate];
    self.hostTabPollTimer=nil;
    self.lastHostTabAllowsBead=-1;
}
- (void)startHostTabPollingIfNeeded {
    // 模块关时不启动 tab 轮询（detach 已停的 timer 不被重装路径复活）。
    // 后台不启动：保活期间其它路径调 installIfPossible 也不复活轮询，
    // 等 DidBecomeActive 再启（冷启动 Inactive 阶段同理，激活后补启）。
    if(self.hostTabPollTimer || !FMHostUI() || !FMModuleEnabled() ||
       UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) return;
    self.lastHostTabAllowsBead=-1;
    __weak typeof(self) weakSelf=self;
    // 省电：0.5s 轮询并设 tolerance；只在显隐状态变化时重绘。
    self.hostTabPollTimer=[NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        __strong typeof(weakSelf) self=weakSelf;
        if(!self || self.settingsWindow) return;
        // 经典单开从应用内点房子切回 LC 后，落到 APP 界面。意图只能
        // 在没有任务窗口盖着列表时消费：旧版窗口还盖着就选中页签并
        // 清意图，用户看到的仍是应用，表现为点房子没反应。
        if(BoolPref(@"fmReturnAppTab",NO) && FMSelectAppTab() &&
           ![LCOrbitMultitask hasVisibleTaskWindow])
            SetPref(@"fmReturnAppTab",@NO);
        UIWindowScene *scene=self.window.windowScene ?: [self foregroundScene];
        NSInteger allows=FMHostTabAllowsBead(scene) ? 1 : 0;
        [self presentFirstUseGuideIfNeeded];
        if(allows!=self.lastHostTabAllowsBead) {
            self.lastHostTabAllowsBead=allows;
            if(self.window) [self draw];
        }
    }];
    self.hostTabPollTimer.tolerance=0.2;
}
- (void)draw {
    FMBeginPreferenceSnapshot();
    @try {
    if(!self.window) return;
    // A scene detached mid-flight leaves a morph with no drawer to animate.
    if(_morphActive && !self.panel) [self endDrawerMorph];
    // 已关坞时不能被展开动画挡住重绘：点房子回列表后 draw 若只记
    // deferred，动画链一断坞就一直盖在列表上（视频残留坞）。
    if(_morphActive && !self.isOpen) [self removePanel];
    // A drag or settle owns the bead and the drawer; redraw when it is done.
    if(_morphActive) { _drawDeferred=YES; return; }
    if(_isPanning) return;
    if(self.settingsWindow) { [self updateSettingsContent]; return; }
    FMShakeSync();
    static dispatch_once_t shakeObs; dispatch_once(&shakeObs, ^{
        [[NSNotificationCenter defaultCenter] addObserverForName:@"FMShakeToggleNotification" object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(NSNotification *n){ [self draw]; }];
    });
    BOOL visible=[LCOrbitMultitask shouldShowFloatingMenu] && !FMShakeHidden &&
                 FMHostTabAllowsBead(self.window.windowScene); // 宿主只在 App 标签显示
    // 横屏隐藏认 interfaceOrientation，不认 bounds 宽高：旋转动画
    // 中间帧 bounds 先变宽会误藏、落定又显，来回闪。
    UIWindowScene *drawScene=self.window.windowScene ?: [self foregroundScene];
    if(visible && BoolPref(@"fmHideInLandscape",YES) &&
       (_transitionToLandscape ||
        UIInterfaceOrientationIsLandscape(drawScene.interfaceOrientation))) visible=NO;
    [self.orbitContext.overlays setModule:@"FloatingMenu" visible:visible];
    if(!visible) {
        self.isOpen=NO;
        [self removePanel];
        [self cancelOrbFade];self.orbSnapped=NO;
        [self.orb removeFromSuperview];self.orb=nil;
        return;
    }
    // 回到 LC 列表后坞不能还开着盖在列表上（视频里列表页残留坞），但
    // 不能无条件收：未开多任务时在列表里单击悬浮球就是主动开坞，宿主
    // 界面本来就没有活动 Guest 窗口，无条件收会把单击开坞直接吞掉。
    // 只收残留坞——开坞时见过活动 Guest、回到宿主后活动 Guest 已消失
    // 的那一次；主动在列表里打开的坞（开坞时无活动 Guest）保留。
    // 以真实可见窗口为准：activeWindow 旧版带开关门控、原生窗口
    // 判定旧版不带开关，两种口径都让残留坞收不掉。
    BOOL hasActiveGuest=[LCOrbitMultitask hasVisibleTaskWindow];
    if(FMHostUI() && self.isOpen && !hasActiveGuest &&
       (_dockSawActiveGuest || BoolPref(@"fmReturnAppTab",NO))) {
        self.isOpen=NO;
        _dockSawActiveGuest=NO;
    } else if(hasActiveGuest && self.isOpen) {
        _dockSawActiveGuest=YES;
    }
    if(self.isOpen && [self.page isEqualToString:@"apps"] && [self usesAdaptiveDrawer]) {
        [self presentAdaptiveDrawer];
        return;
    }
    [self removePanel];
    [self drawOrb];
    if(self.isOpen) {
        [self buildPanel];
        // A transient scene with no panel space must keep a usable edge tab.
        if(!self.panel) {
            self.isOpen=NO;
            [self drawOrb];
        }
        [self.overlayView bringSubviewToFront:self.orb];
    }
    } @finally { FMEndPreferenceSnapshot(); }
}

// AssistiveTouch-style drag: the ball follows the finger freely and snaps to
// the nearest side edge on release. A tap opens the app switcher.
- (void)pan:(UIPanGestureRecognizer *)g {
    if(g.state==UIGestureRecognizerStateBegan) {
        _panPreferences=nil;
    }
    FMBeginPreferenceSnapshotUsingValues(_panPreferences);
    @try {
    CGPoint p=[g locationInView:self.overlayView];
    if(g.state!=UIGestureRecognizerStateBegan && self.orb!=_panOrb) {
        _isPanning=NO;
        return;
    }
    if(g.state==UIGestureRecognizerStateBegan) {
        if(_morphActive) [self completeDrawerMorphNow];
        _isPanning=YES;
        _panWasSnapped=self.orbSnapped;
        _panSnapRestored=NO;
        _panFromFaded=self.orbFaded;
        _panOrb=self.orb;
        _panPreferences=FMSnapshot.values;
        CGPoint translation=[g translationInView:self.overlayView];
        _panStartPoint=CGPointMake(p.x-translation.x,p.y-translation.y);
        _panOriginalCenter=self.orb.center;
        [self.orb.layer removeAllAnimations];
        [self cancelOrbFade];
        self.beadPet.dragging=YES;
        self.orbFaded=NO;
        [self syncOrbHoldMovement];
        self.orb.alpha=1;
        if(!UIAccessibilityIsReduceMotionEnabled())
            [UIView animateWithDuration:.18 animations:^{ self.orb.transform=CGAffineTransformMakeScale(1.07,1.07); }];
    } else if(g.state==UIGestureRecognizerStateChanged) {
        _isPanning=YES;
        CGFloat w=self.window.bounds.size.width,h=self.window.bounds.size.height;
        if(_panWasSnapped && !_panSnapRestored) {
            CGPoint move=CGPointMake(p.x-_panStartPoint.x,p.y-_panStartPoint.y);
            CGFloat inward=self.left?move.x:-move.x;
            if(inward>14 && fabs(move.x)>fabs(move.y)) {
                // 左滑恢复（左贴边为右滑）：弹回完整按钮并继续拖动；
                // 不改变长按口径（淡化后拖动、未淡化进设置）。
                _panSnapRestored=YES;
                [self unsnapOrbAnimated:YES];
                _panStartPoint=p;
                _panOriginalCenter=self.orb.center;
            } else {
                // 上下滑动跟手移动，横向保持吸附在边缘。
                CGFloat half=self.orbWidth*.5;
                UIEdgeInsets safe=self.window.safeAreaInsets;
                CGFloat minY=MAX(60,safe.top+6)+half;
                CGFloat maxY=MAX(minY,h-MAX(36,safe.bottom+8)-half);
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                self.orb.center=CGPointMake([self orbSnappedCenterX],
                    Clamp(_panOriginalCenter.y+move.y,minY,maxY));
                [CATransaction commit];
            }
        } else {
        CGFloat half=self.orbWidth*.5;
        UIEdgeInsets safe=self.window.safeAreaInsets;
        CGFloat minX=half+2,maxX=MAX(minX,w-half-2);
        CGFloat minY=MAX(60,safe.top+6)+half;
        CGFloat maxY=MAX(minY,h-MAX(36,safe.bottom+8)-half);
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.orb.center=CGPointMake(Clamp(_panOriginalCenter.x+(p.x-_panStartPoint.x),minX,maxX),
                                    Clamp(_panOriginalCenter.y+(p.y-_panStartPoint.y),minY,maxY));
        [CATransaction commit];
        }
    } else if(g.state==UIGestureRecognizerStateEnded ||
              g.state==UIGestureRecognizerStateCancelled ||
              g.state==UIGestureRecognizerStateFailed) {
        _isPanning=NO;
        self.beadPet.dragging=NO;
        _panFromFaded=NO;
        [self syncOrbHoldMovement];
        if(_layoutChangePendingDuringPan) {
            // 拖动期间旋转/分屏的布局变化松手后补上，不留旧位置。
            _layoutChangePendingDuringPan=NO;
            _transitionToLandscape=NO;
            __weak typeof(self) weakSelf=self;
            dispatch_async(dispatch_get_main_queue(),^{
                [weakSelf refreshLayoutForOrientation];
            });
        }
        if(_panWasSnapped && !_panSnapRestored) {
            if(g.state==UIGestureRecognizerStateEnded) {
                self.orbY=Clamp(self.orb.center.y/self.window.bounds.size.height,.1,.9);
                SetPref(@"orbY",@(self.orbY));
            }
            UIButton *snapped=self.orb;
            CGPoint destination=CGPointMake([self orbSnappedCenterX],
                                            CGRectGetMidY([self orbFrame]));
            if(UIAccessibilityIsReduceMotionEnabled()) {
                snapped.transform=CGAffineTransformIdentity;
                snapped.center=destination;
                [self scheduleOrbFade];
            } else {
                [UIView animateWithDuration:0.34 delay:0 usingSpringWithDamping:0.78
                    initialSpringVelocity:.25
                    options:UIViewAnimationOptionBeginFromCurrentState|UIViewAnimationOptionAllowUserInteraction
                    animations:^{ snapped.center=destination;
                                  snapped.transform=CGAffineTransformIdentity; }
                    completion:^(BOOL finished){
                        if(finished && self.orb==snapped) [self scheduleOrbFade];
                    }];
            }
        } else {
        if(g.state==UIGestureRecognizerStateEnded) {
            self.left=self.orb.center.x<self.window.bounds.size.width*.5;
            self.orbY=Clamp(self.orb.center.y/self.window.bounds.size.height,.1,.9);
            SetPref(@"onLeft",@(self.left));SetPref(@"orbY",@(self.orbY));
            self.beadPet.onLeft=self.left;
        }
        UIButton *dragged=self.orb;
        CGPoint destination=CGPointMake(CGRectGetMidX([self orbFrame]),
                                        CGRectGetMidY([self orbFrame]));
        if(UIAccessibilityIsReduceMotionEnabled()) {
            dragged.transform=CGAffineTransformIdentity;
            dragged.center=destination;
            [self scheduleOrbFade];
        } else {
            [UIView animateWithDuration:0.34 delay:0
                usingSpringWithDamping:0.78
                initialSpringVelocity:.25
                options:UIViewAnimationOptionBeginFromCurrentState|UIViewAnimationOptionAllowUserInteraction
                animations:^{ dragged.center=destination;
                              dragged.transform=CGAffineTransformIdentity; }
                completion:^(BOOL finished){
                    if(finished && self.orb==dragged) [self scheduleOrbFade];
                }];
        }
        }
    }
    } @finally {
        _panPreferences=_isPanning?FMSnapshot.values:nil;
        FMEndPreferenceSnapshot();
    }
}
- (void)announceDrawerState {
    FMLog(self.isOpen?@"menu-open":@"menu-close",nil);
    FMHaptic(UIImpactFeedbackStyleRigid,.45);
}
// A pull that was let go far enough: the state flips now, the spring finishes.
// The fading bead must not be grabbable again while the drawer comes out (the
// gesture that pulled it has already ended, so this cannot cancel it).
- (void)commitDrawerClose {
    [self persistAppsScroll];
    self.isOpen=NO;
    [self announceDrawerState];
    self.orbFaded=NO;
    [self scheduleOrbFade];
}
// 点空白只收坞、永不展开；展开动画中先落定再收。
- (void)closeDockFromBlank {
    if(_morphActive) [self completeDrawerMorphNow];
    if(self.isOpen) [self toggle];
}
- (void)toggle {
    FMBeginPreferenceSnapshot();
    @try {
    // A drag or settle already owns the drawer; its release decides the state.
    if(_morphActive) return;
    BOOL opening=!self.isOpen;
    if(opening && [self usesAdaptiveDrawer]) {
        [self cancelOrbFade];
        // The adaptive switcher bypasses announceDrawerState. Confirm only a
        // successful user opening, never a redraw or a failed presentation.
        if([self presentAdaptiveDrawer]) FMHaptic(UIImpactFeedbackStyleRigid,.45);
        return;
    }
    if(opening) {
        [self cancelOrbFade];
        [self loadAppsScroll];
    } else {
        [self persistAppsScroll];
    }
    self.isOpen=opening; self.page=@"apps";
    // 主动开坞时记下当下有没有活动 Guest：列表里单击开坞为 NO，draw
    // 不会误收；应用里开坞为 YES，回列表后残留坞会被收掉。
    // Only a dock opened inside a guest counts as residual when back on
    // the host list; a manual tap-open on the host must never be closed
    // by draw's residual-dock cleanup (incl. a stuck fmReturnAppTab).
    _dockSawActiveGuest=opening && !FMHostUI() && [LCOrbitMultitask hasVisibleTaskWindow];
    if(opening && FMHostUI()) SetPref(@"fmReturnAppTab",@NO);
    if(self.isOpen) {
        self.apps=InstalledAppsCached();
        [self rememberCurrentApp];
    }
    [self announceDrawerState];
    if(!opening) {
        self.orbFaded=NO;
        self.orb.alpha=self.orbNormalAlpha?:0.72;
        [self scheduleOrbFade];
    }
    if(FMPetFormEnabled()) {
        // 宠物形态不走圆球 morph：坞直接开合，宠物由 drawOrb 早退同步显隐。
        [self draw];
    } else if(opening) {
        [self draw];
        if(self.panel && self.orb) [self morphDrawerOpen:YES];
    } else if(self.panel && self.orb) {
        [self morphDrawerOpen:NO];
    } else [self draw];
    } @finally { FMEndPreferenceSnapshot(); }
}

// ---------------------------------------------------------------------------
// Bead <-> drawer morph. The drawer is one glass shell whose outline grows out
// of the docked bead. A finger sets the progress directly while dragging; a
// critically damped spring finishes it after release or a tap. With Reduce
// Motion the drawer simply appears and disappears.

// Reads the resting geometry of the freshly built drawer and the docked bead.
// The drawer is slid toward the screen edge by the gap between the two walls
// (landscape safe area) and along its height so the bead lies inside it.
- (BOOL)prepareDrawerMorph {
    UIView *panel=self.panel,*glass=[panel viewWithTag:9230],*orb=self.orb;
    CAShapeLayer *clip=(CAShapeLayer *)glass.layer.mask;
    if(!panel || !orb || !self.window || ![clip isKindOfClass:CAShapeLayer.class]) return NO;
    CGFloat scale=panel.transform.a;
    if(!isfinite(scale) || scale<=0) return NO;
    CGFloat unit=1/scale;
    CGRect rest=panel.frame,bead=orb.frame;
    CGFloat pw=CGRectGetWidth(glass.bounds),ph=CGRectGetHeight(glass.bounds);
    CGFloat dx=self.left?CGRectGetMinX(bead)-CGRectGetMinX(rest):CGRectGetMaxX(bead)-CGRectGetMaxX(rest);
    // The morph starts as the glass ball itself: a circle against the wall,
    // expressed in the same notch family the drawer outline uses.
    CGFloat diameter=FMOrbDiameter()*unit;
    if(diameter>=pw || diameter>ph) return NO;
    CGFloat centre=(CGRectGetMidY(bead)-CGRectGetMinY(rest))*unit;
    CGFloat held=Clamp(centre,diameter*.5,ph-diameter*.5);
    CGFloat r=diameter*.5,k=r*.55228475;
    FMNotchParams ball={pw-diameter,held,pw,held,r,-r,-r,.55228475,.55228475,r,r,k,k};
    _morphBead=ball;_morphBall=ball;
    CGFloat shift=centre-held;
    _morphScale=scale;
    _morphRestCenter=panel.center;
    _morphShift=CGPointMake(dx,shift*scale);
    _morphCompact=FMDockStyle();
    // Read the style once per transition; the preference store is a file.
    _morphDrawer=FMDrawerNotchParams(pw,ph,_morphCompact);
    _morphShadow=panel.layer.shadowOpacity;
    // The inner edge moves linearly between these two screen positions, so a
    // finger that travels this far has taken the drawer from bead to fully open.
    _morphTravel=MAX(1,self.left?CGRectGetMaxX(rest)-CGRectGetMaxX(bead):CGRectGetMinX(bead)-CGRectGetMinX(rest));
    _morphBeadAlpha=self.orbNormalAlpha?:.72;
    _morphFrameAt=0;
    _morphShownT=-1;
    // One outline rebuild per display frame is all a drag can show; faster input than the
    // screen would only be thrown away.
    CGFloat maximum=UIScreen.mainScreen.maximumFramesPerSecond;
    _morphFrameTick=maximum>90?1./maximum+.0005:1./60.+.0005;
    return YES;
}
// One frame of the morph. Everything that changes with progress is set here,
// so a drag, a settle and the first and last frames cannot disagree.
- (void)applyMorphProgress:(CGFloat)progress {
    UIView *panel=self.panel,*glass=[panel viewWithTag:9230];
    CAShapeLayer *clip=(CAShapeLayer *)glass.layer.mask;
    if(!panel || ![clip isKindOfClass:CAShapeLayer.class]) return;
    // The outline stops at fully open; progress beyond 1 (a spring overshooting
    // or a finger pulling past the end) shows as a stretch toward the screen.
    CGFloat raw=MAX(progress,0),t=MIN(raw,1),stretch=Clamp(raw-1,0,.08);
    _morphProgress=raw;
    // The two expensive parts of a frame are the outline geometry and the pop-in bookkeeping,
    // and a drag delivers both far faster than the screen can show them. Both are therefore
    // rated at the display rate: an interior frame keeps the outline it already has and only
    // moves it, the first frame and the last one are always exact.
    BOOL ends=(t<=0||t>=1),fresh=NO;
    BOOL changed=t!=_morphShownT || !clip.path;
    if(changed && (ends || !clip.path || _morphShownT<=1e-4)) {
        fresh=YES;
    } else if(changed && CACurrentMediaTime()-_morphFrameAt>=_morphFrameTick) {
        fresh=YES;
    }
    if(fresh) {
        _morphFrameAt=CACurrentMediaTime();
        // Hold the Bezier wrapper for the whole frame: its CGPath is borrowed.
        __attribute__((objc_precise_lifetime)) UIBezierPath *outline=
            FMDrawerMorphPath(glass.bounds,_morphBead,_morphBall,_morphDrawer,self.left,_morphCompact,t);
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        FMSetDrawerOutline(glass,panel.layer,outline);
        [CATransaction commit];
        // The outline matches this progress exactly, so the transform only carries overshoot.
        _morphShownT=t;
    }
    // A frame that was skipped is caught up by scaling the drawer the last exact frame was
    // measured for. Between those two the shapes differ by a few points, which reads as the
    // same shape moving rather than as a jump.
    CGFloat along=_morphShownT>1e-4?t/_morphShownT:1,owed=stretch;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // Stretch about the docking wall: scaling about the center moves the wall
    // too, so the center slides back by half the added width.
    panel.transform=CGAffineTransformMakeScale(_morphScale*(along+owed),_morphScale);
    CGFloat slide=(self.left?1:-1)*owed*CGRectGetWidth(glass.bounds)*_morphScale*.5;
    // 跳帧补缩放以中心为轴会把贴边那侧也拉离墙边，图标被右边裁掉、
    // 玻璃壳先空着。按贴边侧补偿中心，墙边始终不动。
    CGFloat wallSlide=(self.left?-1:1)*(1-along)*CGRectGetWidth(glass.bounds)*_morphScale*.5;
    panel.center=CGPointMake(_morphRestCenter.x+_morphShift.x*(1-t)+slide+wallSlide,_morphRestCenter.y+_morphShift.y*(1-t));
    [CATransaction commit];
    // The bead fades out above the glass that replaces it; the panel itself
    // stays opaque, since alpha below one on an ancestor of a visual effect
    // view can flatten the material. The contents stay hidden until the shell
    // is half open, then pop in one after another; they go out together once
    // it falls back below the lower line.
    BOOL reveal=_popRevealed?t>=.16:t>=.24,flipped=reveal!=_popRevealed;
    _popRevealed=reveal;
    if(reveal) _popStarted=YES;
    if(flipped) {
        for(UIView *child in FMGlassContent(glass).subviews)
            if(child.tag!=9217 && child.tag!=9231) child.alpha=_popStarted?1:0;
        [self popContent:reveal];
    }
    self.dismissLayer.alpha=FMSmooth(t);
    self.orb.alpha=_morphBeadAlpha*(1-FMSmooth(t/.3));
}
// The drawer contents come in one after another, like the wloc dock icons:
// the lowest first (within a row, the one nearest the wall first), then upward,
// the dividers last. Only rows in view take part. Going out is all at once. The pop-in
// setting can make them come all at once instead, or not animate at all.
- (void)popContent:(BOOL)reveal {
    UIView *glass=[self.panel viewWithTag:9230],*content=FMGlassContent(glass);
    if(!glass || content==glass) return;
    [glass layoutIfNeeded];
    CGFloat wall=self.left?0:CGRectGetWidth(glass.bounds);
    NSMutableArray<NSDictionary *> *items=[NSMutableArray array];
    NSMutableArray<UIView *> *dividers=[NSMutableArray array];
    void (^add)(UIView *)=^(UIView *view) {
        CGRect frame=[view convertRect:view.bounds toView:glass];
        [items addObject:@{@"view":view,@"row":@(lround(CGRectGetMidY(frame)/8)),
                           @"gap":@(fabs(CGRectGetMidX(frame)-wall))}];
    };
    for(UIView *view in [content viewWithTag:9232].subviews) {
        if([view isKindOfClass:UIControl.class]) add(view); else [dividers addObject:view];
    }
    UIScrollView *scroll=self.appsScroll;
    CGRect window=scroll?[scroll convertRect:scroll.bounds toView:glass]:CGRectZero;
    for(UIView *view in scroll.subviews) {
        if(![view isKindOfClass:UIStackView.class]) continue;
        for(UIView *row in ((UIStackView *)view).arrangedSubviews)
            if(CGRectIntersectsRect([row convertRect:row.bounds toView:glass],window)) {
                if(row.tag==9234) [dividers addObject:row]; else add(row);
            }
        break;
    }
    FMPopItems(items,dividers,self.left,reveal);
}
// Plays the open or close transition of a drawer that is already built.
- (void)morphDrawerOpen:(BOOL)open {
    if(UIAccessibilityIsReduceMotionEnabled()) {
        if(!open) [self draw];
        return;
    }
    // A shell that is already on screen but cannot morph would otherwise open
    // with no animation at all.
    if(![self prepareDrawerMorph]) {
        if(!open) { [self draw]; return; }
        // Land the drawer in its final state, then let the items pop in from it.
        _morphOpening=YES;_morphTarget=1;_morphFromBead=NO;_morphActive=NO;
        _popRevealed=YES;_popStarted=YES;
        [self popContent:YES];
        [self finishDrawerMorph];
        return;
    }
    _morphFromBead=NO;
    // Opening starts with the contents hidden; closing starts with them out.
    _popRevealed=!open;_popStarted=!open;
    [self.overlayView bringSubviewToFront:self.orb];
    [self applyMorphProgress:open?0:1];
    [self settleDrawerMorphOpen:open velocity:0];
}
// Hands the progress to the spring. velocity is in progress per second.
- (void)settleDrawerMorphOpen:(BOOL)open velocity:(CGFloat)velocity {
    _morphActive=YES;
    _morphDragging=NO;
    _morphOpening=open;
    _morphTarget=open?1:0;
    _morphVelocity=Clamp(velocity,-24,24);
    if(UIAccessibilityIsReduceMotionEnabled()) {
        _morphVelocity=0;
        [self applyMorphProgress:_morphTarget];
        [self finishDrawerMorph];
        return;
    }
    // vaeann slide spring both ways: duration .36, damping .86.
    _morphOmega=2*M_PI/.36;
    _morphZeta=.86;
    _morphTick=0;
    _morphElapsed=0;
    _panelDragLive=NO;
    self.panel.userInteractionEnabled=NO;
    self.dismissLayer.userInteractionEnabled=NO;
    if(!_morphLink) {
        _morphLink=[CADisplayLink displayLinkWithTarget:self selector:@selector(morphFrame:)];
        [_morphLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}
- (void)morphFrame:(CADisplayLink *)link {
    if(!self.panel) { [self endDrawerMorph]; return; }
    CFTimeInterval dt=_morphTick>0?MIN(link.timestamp-_morphTick,1/20.):1/60.;
    _morphTick=link.timestamp;
    _morphElapsed+=dt;
    CGFloat x=_morphProgress,v=_morphVelocity;
    FMSpringStep(&x,&v,_morphTarget,_morphOmega,_morphZeta,dt);
    _morphVelocity=v;
    // Opening is done when the bounce has died down to about a point; closing is
    // done the moment the shell reaches the bead (it cannot go further in).
    BOOL arrived=_morphTarget>.5?(fabs(x-1)<.004 && fabs(v)<.15):x<=.0015;
    arrived=arrived || _morphElapsed>1.2;
    [self applyMorphProgress:arrived?_morphTarget:x];
    if(arrived) [self finishDrawerMorph];
}
- (void)endDrawerMorph {
    [_morphLink invalidate];
    _morphLink=nil;
    _morphActive=NO;_morphDragging=NO;_panelDragLive=NO;
}
// The spring has arrived. Open: hand the drawer back to the user. Closed: a
// pull that was let go early never moved the bead, so only the drawer goes;
// a close from the open drawer rebuilds the docked bead.
- (void)finishDrawerMorph {
    BOOL open=_morphOpening,fromBead=_morphFromBead;
    [self endDrawerMorph];
    if(open) {
        self.panel.userInteractionEnabled=YES;
        self.dismissLayer.userInteractionEnabled=YES;
        self.orb.userInteractionEnabled=NO;
        self.orb.accessibilityElementsHidden=YES;
        if(_drawDeferred) { _drawDeferred=NO; [self draw]; }
    } else if(fromBead && !self.isOpen) {
        BOOL redraw=_drawDeferred;
        [self removePanel];
        if(redraw) { [self draw]; return; }
        self.orbFaded=NO;
        self.orb.alpha=self.orbNormalAlpha?:0.72;
        [self scheduleOrbFade];
    } else {
        _drawDeferred=NO;
        [self draw];
    }
}
// Skips the rest of a settle: used when a new gesture arrives mid-flight.
- (void)completeDrawerMorphNow {
    if(!_morphActive) return;
    if(_morphDragging) { [self abortDrawerMorph]; return; }
    // A redraw asked for meanwhile would replace the bead being grabbed.
    _drawDeferred=NO;
    [self applyMorphProgress:_morphTarget];
    [self finishDrawerMorph];
}
// Drops a drawer that was growing out of the bead without any ceremony.
- (void)abortDrawerMorph {
    if(!_morphActive) return;
    [self removePanel];
    self.orbFaded=NO;
    self.orb.alpha=self.orbNormalAlpha?:0.72;
    [self scheduleOrbFade];
}
// Dragging the open drawer toward its docking edge shrinks it back into the
// bead under the finger, and a flick or a long enough drag closes it.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    // 只有闲置淡化后长按武装拖动时，长按与 pan 才同时识别；
    // 未淡化时长按进设置，拖动应取消长按、不能拖到一半弹设置。
    if(!self.orbFaded && !_panFromFaded && !_holdDragMode) return NO;
    if(gestureRecognizer.view.tag!=9200 || otherGestureRecognizer.view.tag!=9200) return NO;
    return ([gestureRecognizer isKindOfClass:UILongPressGestureRecognizer.class] &&
            [otherGestureRecognizer isKindOfClass:UIPanGestureRecognizer.class]) ||
           ([gestureRecognizer isKindOfClass:UIPanGestureRecognizer.class] &&
            [otherGestureRecognizer isKindOfClass:UILongPressGestureRecognizer.class]);
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if([gestureRecognizer isKindOfClass:UILongPressGestureRecognizer.class]) {
        if(gestureRecognizer.view.tag==9200) return YES; // orb long-press (settings when unfaded, drag when faded)
        // A long press over an app row belongs to the icon (hide/restore);
        // anywhere else on the dock it opens settings.
        CGPoint point=[gestureRecognizer locationInView:self.appsScroll];
        BOOL overRow=[self appRowIndexAtPoint:point]!=NSNotFound;
        return !overRow;
    }
    if(![gestureRecognizer isKindOfClass:UIPanGestureRecognizer.class]) return YES;
    // 悬浮球拖动（tag 9200）：8pt 门槛已在 FMOrbPanGestureRecognizer
    // 的 touchesMoved 里拦，这里必须放行——shouldBegin 只问一次，
    // 刚动时 translation 没到 8 就返回 NO 会让 pan 本次触摸永久
    // 失败、整颗球拖不动。
    if(gestureRecognizer.view.tag==9200) return YES;
    if(!self.isOpen || _morphActive || UIAccessibilityIsReduceMotionEnabled()) return NO;
    CGPoint move=[(UIPanGestureRecognizer *)gestureRecognizer translationInView:self.overlayView];
    // Only a deliberate horizontal drag toward the edge belongs to the drawer;
    // everything else stays with the list and its buttons.
    return fabs(move.x)>fabs(move.y)*1.2 && (self.left?move.x<0:move.x>0);
}
- (void)panelPan:(UIPanGestureRecognizer *)g {
    CGPoint p=[g locationInView:self.overlayView];
    if(g.state==UIGestureRecognizerStateBegan) {
        _panelDragStart=p.x;
        _panelDragLive=!_morphActive && self.isOpen && [self prepareDrawerMorph];
        if(!_panelDragLive) return;
        [self cancelOrbFade];
        _morphActive=YES;_morphDragging=YES;_morphOpening=NO;_morphFromBead=NO;
        _morphProgress=1;
        _popRevealed=YES;_popStarted=YES;
        [self.orb.layer removeAnimationForKey:@"opacity"];
        self.dismissLayer.userInteractionEnabled=NO;
        [self.overlayView bringSubviewToFront:self.orb];
        [self applyMorphProgress:1];
        return;
    }
    if(!_panelDragLive) return;
    CGFloat outward=self.left?_panelDragStart-p.x:p.x-_panelDragStart;
    if(g.state==UIGestureRecognizerStateChanged) {
        [self applyMorphProgress:FMRubberProgress(1-outward/_morphTravel)];
    } else if(g.state==UIGestureRecognizerStateEnded) {
        CGPoint v=[g velocityInView:self.overlayView];
        CGFloat outwardV=self.left?-v.x:v.x;
        BOOL close=FMDrawerShouldCloseAfterDrag(_morphProgress,outwardV,_morphTravel);
        if(close) [self commitDrawerClose];
        [self settleDrawerMorphOpen:!close velocity:-outwardV/_morphTravel];
    } else if(g.state==UIGestureRecognizerStateCancelled || g.state==UIGestureRecognizerStateFailed) {
        [self settleDrawerMorphOpen:YES velocity:0];
    }
}
// Whether a point in the apps scroll view sits over an app row (used so the
// dock's long-press-for-settings yields to the icon long-press).
- (UIControl *)switchControlIn:(UIView *)view {
    if([view isKindOfClass:UIControl.class] &&
       [[(UIControl *)view actionsForTarget:self forControlEvent:UIControlEventTouchUpInside]
            containsObject:NSStringFromSelector(@selector(switchFromRow:))]) return (UIControl *)view;
    for(UIView *child in view.subviews) {
        UIControl *found=[self switchControlIn:child];
        if(found) return found;
    }
    return nil;
}
- (NSUInteger)appRowIndexAtPoint:(CGPoint)point {
    UIScrollView *scroll=self.appsScroll;
    if(!scroll) return NSNotFound;
    for(UIView *view in scroll.subviews) {
        if(![view isKindOfClass:UIStackView.class]) continue;
        NSUInteger index=0;
        for(UIView *row in ((UIStackView *)view).arrangedSubviews) {
            if([self switchControlIn:row] &&
               CGRectContainsPoint([row convertRect:row.bounds toView:scroll],point))
                return index;
            index++;
        }
        break;
    }
    return NSNotFound;
}
- (UILabel *)label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight {
    UILabel *l=[UILabel new]; l.text=text; l.font=[UIFont systemFontOfSize:size weight:weight];
    l.textColor=FMThemeColor(FMColorText); l.numberOfLines=0; return l;
}
- (UIView *)rowForTitle:(NSString *)title icon:(NSString *)icon height:(CGFloat)height action:(SEL)action {
    UIControl *row=[[UIControl alloc] initWithFrame:CGRectMake(0,0,278,height)];
    row.backgroundColor=FMThemeColor(FMColorSurface);
    row.layer.cornerRadius=MIN(18,height*.38);
    row.layer.borderWidth=.4;
    row.layer.borderColor=FMThemeColor(FMColorBorder).CGColor;
    UIImageView *symbol=[[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:icon withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium]]];
    symbol.tintColor=FMAccent();
    symbol.contentMode=UIViewContentModeScaleAspectFit;
    symbol.frame=CGRectMake(13,(height-22)/2,22,22);
    [row addSubview:symbol];
    UILabel *name=[self label:title size:14 weight:UIFontWeightMedium];
    name.frame=CGRectMake(47,0,225,height);
    [row addSubview:name];
    if(action) [row addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return row;
}
// The icon plate is a continuous rounded rect with clipsToBounds (that clip is what
// trims the system icon's 1px highlight ring), so a status badge parked flush in the
// bottom-right corner gets its outer sliver shaved off by the corner arc. Nudge the
// badge inside the arc instead of shrinking it: a circular badge of diameter `side`
// stays clear once its centre sits r*(1-1/sqrt2) further in along both edges, where
// r = size*.225 is the plate's corner radius.
static CGFloat FMBadgeCornerInset(CGFloat size,CGFloat side) {
    CGFloat r=size*.225;
    CGFloat needed=MAX(0,(r-side*.5))*(1.0-1.0/M_SQRT2);
    return MAX(0.5,needed+0.5);
}
// A restrained emerald status light, not a large success badge.
// The outer halo breathes subtly; the solid center always stays readable.
static UIView *FMRunningBreathingLight(CGFloat size) {
    UIView *light=[[UIView alloc] initWithFrame:CGRectMake(0,0,size,size)];
    light.userInteractionEnabled=NO;
    light.accessibilityIdentifier=@"fm.running.breathing-light";
    UIView *halo=[[UIView alloc] initWithFrame:CGRectInset(light.bounds,1,1)];
    halo.layer.cornerRadius=CGRectGetWidth(halo.bounds)*.5;
    halo.backgroundColor=[FMDockBreathColor() colorWithAlphaComponent:.28];
    [light addSubview:halo];
    CGFloat coreSize=MAX(5,MIN(7,size*.50));
    UIView *core=[[UIView alloc] initWithFrame:CGRectMake((size-coreSize)*.5,(size-coreSize)*.5,coreSize,coreSize)];
    core.backgroundColor=FMDockBreathColor();
    core.layer.cornerRadius=coreSize*.5;
    core.layer.shadowColor=core.backgroundColor.CGColor;
    core.layer.shadowRadius=2;
    core.layer.shadowOpacity=.30;
    core.layer.shadowOffset=CGSizeZero;
    [light addSubview:core];
    if(!UIAccessibilityIsReduceMotionEnabled()) {
        CABasicAnimation *breath=[CABasicAnimation animationWithKeyPath:@"opacity"];
        breath.fromValue=@.18;breath.toValue=@.78;
        breath.duration=1.85;breath.autoreverses=YES;breath.repeatCount=HUGE_VALF;
        breath.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [halo.layer addAnimation:breath forKey:@"fm.running.breath"];
    }
    return light;
}
static void FMDrawAppIcon(UIView *box,NSDictionary *app,CGFloat size,BOOL current) {
    box.layer.cornerRadius=size*.225;
    if (@available(iOS 13.0, *)) {
        box.layer.cornerCurve=kCACornerCurveContinuous;
    }
    box.clipsToBounds=YES;
    box.layer.masksToBounds=YES;
    box.backgroundColor=UIColor.clearColor;
    UIImage *real=FMGuestIconSized(app,(size+3)*MAX(1.0,UIScreen.mainScreen.scale));
    if(real) {
        // 彻底消除四角白边：系统 IconServices 生成的图标图片外圈自带 1px 高光描边与四角抗锯齿高亮杂色，
        // 将图片略微外扩 1.5pt（3x 屏幕约 4.5 物理像素），由 box 的超椭圆连续曲率统一进行严格 masksToBounds 裁切，
        // 物理级将原图外圈的所有系统高光描边和白角推出视界外，彻底消除白边！
        CGFloat bleed=1.5;
        UIImageView *iv=[[UIImageView alloc] initWithFrame:CGRectMake(-bleed,-bleed,size+bleed*2,size+bleed*2)];
        iv.image=[real imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        iv.contentMode=UIViewContentModeScaleAspectFill;
        iv.userInteractionEnabled=NO;
        iv.clipsToBounds=YES;
        [box addSubview:iv];
    } else {
        box.backgroundColor=[FMThemeColor(FMColorRow) colorWithAlphaComponent:.50];
        UIImageView *fallback=[[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"app.fill"]];
        fallback.tintColor=FMAccent();fallback.contentMode=UIViewContentModeScaleAspectFit;
        fallback.frame=CGRectInset(box.bounds,size*.26,size*.26);
        fallback.userInteractionEnabled=NO;
        [box addSubview:fallback];
    }
    BOOL blocked=![app[@"launchable"] boolValue] && ![app[@"builtin"] boolValue];
    BOOL hidden=[app[@"hidden"] boolValue];
    BOOL locked=[app[@"locked"] boolValue];
    if(current) {
        CGFloat side=MIN(13,MAX(10,size*.30));
        CGFloat inset=FMBadgeCornerInset(size,side);
        UIView *light=FMRunningBreathingLight(side);
        light.frame=CGRectMake(size-side-inset,size-side-inset,side,side);
        light.userInteractionEnabled=NO;
        [box addSubview:light];
    } else if(hidden) {
        // App 被隐藏时：整体覆盖一层加重的暗色半透明蒙版
        UIView *darkMask=[[UIView alloc] initWithFrame:box.bounds];
        darkMask.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        darkMask.backgroundColor=[UIColor colorWithWhite:0.0 alpha:0.70];
        darkMask.userInteractionEnabled=NO;
        [box addSubview:darkMask];

        // 原生 lock.circle.fill 红底白锁角标。位置需内缩到圆角弧内，否则右下角被裁。
        CGFloat side=MIN(16,MAX(14,size*.34));
        CGFloat inset=FMBadgeCornerInset(size,side);
        UIImageView *mark=[[UIImageView alloc] initWithFrame:CGRectMake(size-side-inset,size-side-inset,side,side)];
        mark.contentMode=UIViewContentModeScaleAspectFit;
        mark.userInteractionEnabled=NO;

        UIImageSymbolConfiguration *sym=[UIImageSymbolConfiguration configurationWithPointSize:side*0.95 weight:UIImageSymbolWeightSemibold];
        if(@available(iOS 15.0, *)) {
            sym=[sym configurationByApplyingConfiguration:[UIImageSymbolConfiguration configurationWithPaletteColors:@[UIColor.whiteColor, UIColor.systemRedColor]]];
            mark.image=[UIImage systemImageNamed:@"lock.circle.fill" withConfiguration:sym];
        } else {
            mark.tintColor=UIColor.systemRedColor;
            mark.image=[[UIImage systemImageNamed:@"lock.circle.fill" withConfiguration:sym] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
        [box addSubview:mark];
    } else if(locked) {
        // 单独在 LiveContainer 设置锁定：原生 lock.circle.fill 暖橙黄底白锁角标（与红底白锁同尺寸）
        CGFloat side=MIN(16,MAX(14,size*.34));
        CGFloat inset=FMBadgeCornerInset(size,side);
        UIImageView *mark=[[UIImageView alloc] initWithFrame:CGRectMake(size-side-inset,size-side-inset,side,side)];
        mark.contentMode=UIViewContentModeScaleAspectFit;
        mark.userInteractionEnabled=NO;

        UIColor *warmYellow=[UIColor colorWithRed:226.0/255.0 green:154.0/255.0 blue:46.0/255.0 alpha:1.0];
        UIImageSymbolConfiguration *sym=[UIImageSymbolConfiguration configurationWithPointSize:side*0.95 weight:UIImageSymbolWeightSemibold];
        if(@available(iOS 15.0, *)) {
            sym=[sym configurationByApplyingConfiguration:[UIImageSymbolConfiguration configurationWithPaletteColors:@[UIColor.whiteColor, warmYellow]]];
            mark.image=[UIImage systemImageNamed:@"lock.circle.fill" withConfiguration:sym];
        } else {
            mark.tintColor=warmYellow;
            mark.image=[[UIImage systemImageNamed:@"lock.circle.fill" withConfiguration:sym] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
        [box addSubview:mark];
    } else if(blocked) {
        // JIT 需求角标：改用 LCFloatingMenu 紫色圆形闪电徽标（fm.logo），
        // 尺寸与左侧锁定/隐藏徽标完全一致，替换原来的灰色感叹号。
        // 该徽标是近方形自绘图形，四角都是实的，更需要避开圆角裁切。
        CGFloat side=MIN(16,MAX(14,size*.34));
        CGFloat inset=FMBadgeCornerInset(size,side);
        UIImageView *mark=[[UIImageView alloc] initWithFrame:CGRectMake(size-side-inset,size-side-inset,side,side)];
        mark.contentMode=UIViewContentModeScaleAspectFit;
        mark.image=FMLogoBadgeImage(side);
        mark.userInteractionEnabled=NO;
        [box addSubview:mark];
    }

}

- (UIView *)iconViewForApp:(NSDictionary*)app size:(CGFloat)size {
    UIButton *box=[UIButton buttonWithType:UIButtonTypeCustom];
    box.frame=CGRectMake(0,0,size,size);
    box.tag=9233;
    BOOL current=[LCOrbitGuestService isCurrentGuest:app];
    FMDrawAppIcon(box,app,size,current);
    objc_setAssociatedObject(box,@selector(switchFromRow:),app,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [box addTarget:self action:@selector(switchFromRow:) forControlEvents:UIControlEventTouchUpInside];

    if(![app[@"builtin"] boolValue] && !current) {
        UILongPressGestureRecognizer *hold=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(appIconHold:)];
        hold.minimumPressDuration=FMLongPressDuration(); // 图标隐藏跟随长按时长
        objc_setAssociatedObject(hold,@selector(appIconHold:),app,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [box addGestureRecognizer:hold];
    }
    return box;
}
- (void)toggleAppHide:(NSDictionary *)app {
    if(!app || [app[@"builtin"] boolValue]) return;
    // 同名私有/共享两份状态不一致时（旧数据一份藏一份显），任一份被藏
    // 即算隐藏：长按可见那份先把两份一起恢复，而不是再藏一次越改越乱。
    BOOL current=[app[@"hidden"] boolValue];
    if(!current && [app[@"path"] length]) {
        for(NSDictionary *item in InstalledAppsCached()) {
            if([item[@"path"] isEqualToString:app[@"path"]] && [item[@"hidden"] boolValue]) {
                current=YES;break;
            }
        }
    }
    BOOL target=!current;
    // 当前应用不许隐藏，但已被隐藏的当前应用要能恢复。
    if(target && [LCOrbitGuestService isCurrentGuest:app]) {
        [self showMessage:@"不能隐藏当前应用" details:@"先切到其他应用或回 LC 列表，再隐藏它。"];
        return;
    }
    BOOL ok=FMSetAppHidden(app, target);
    _hideToggledAt=CACurrentMediaTime();
    if(ok && HapticStrength()>0) {
        if(@available(iOS 13.0, *)) {
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
        }
    }
    // 失败也重扫重绘，不显示旧状态，并明确提示。
    self.apps=InstalledAppsCached();
    [self draw];
    if(!ok)
        [self showMessage:target?@"隐藏失败":@"取消隐藏失败"
                  details:@"状态已按实际结果刷新，请重试或在 LC 列表里操作。"];
}
- (void)appIconHold:(UILongPressGestureRecognizer *)g {
    // 长按图标隐藏/恢复（无侧滑速切，按住不会误触切换）。
    if(g.state==UIGestureRecognizerStateBegan) {
        NSDictionary *app=objc_getAssociatedObject(g, @selector(appIconHold:));
        [self toggleAppHide:app];
    }
}
- (CGFloat)taskCloseSize {
    return 48/MAX(.50,self.panelContentScale?:1);
}
- (CGFloat)appRowHeight {
    return MAX(56,[self taskCloseSize]);
}
- (UIView *)appRow:(NSDictionary *)app {
    // Standard mode extends the drawer without changing its optical material.
    CGFloat height=[self appRowHeight];
    UIControl *row=[[UIControl alloc] initWithFrame:CGRectMake(0,0,216,height)];
    row.backgroundColor=UIColor.clearColor;
    row.layer.cornerRadius=17;
    // Localized contrast only under list text, not behind the entire glass.
    row.backgroundColor=[FMThemeColor(FMColorRow) colorWithAlphaComponent:
        FMHostUI()?(FMClearGlassEnabled()?.79:.88):FMReadableRowAlpha()];
    CGFloat iconSize=FMMenuStyleValue(@"menuListIconSize");
    UIView *icon=[self iconViewForApp:app size:iconSize];
    icon.frame=CGRectMake(12,(height-iconSize)*.5,iconSize,iconSize);
    [row addSubview:icon];
        UILabel *title=[self label:FMAppRowTitle(app) size:13 weight:UIFontWeightSemibold];
    title.translatesAutoresizingMaskIntoConstraints=NO;
    title.numberOfLines=1;
    title.lineBreakMode=NSLineBreakByTruncatingTail;
    [row addSubview:title];
    BOOL current=[LCOrbitGuestService isCurrentGuest:app];
    BOOL running=[LCOrbitMultitask isRunningGuest:app];
    UIImageView *arrow=[[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"chevron.right"]];
    arrow.translatesAutoresizingMaskIntoConstraints=NO;
    arrow.tintColor=FMThemeColor(FMColorText);
    arrow.contentMode=UIViewContentModeScaleAspectFit;
    arrow.hidden=running || current;
    [row addSubview:arrow];
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:8],
        [title.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:arrow.leadingAnchor constant:-4],
        [arrow.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [arrow.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-4],
        [arrow.widthAnchor constraintEqualToConstant:18],
        [arrow.heightAnchor constraintEqualToConstant:18]
    ]];
    row.accessibilityLabel=FMAppCaption(app);
    row.accessibilityTraits=UIAccessibilityTraitButton;
    row.enabled=!current;
    objc_setAssociatedObject(row,@selector(switchFromRow:),app,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [row addTarget:self action:@selector(switchFromRow:)
        forControlEvents:UIControlEventTouchUpInside];
    if(!running) return row;
    // Sibling controls keep close taps independent of the row's switch action.
    UIView *container=[[UIView alloc] initWithFrame:row.frame];
    CGFloat closeSize=[self taskCloseSize];
    row.frame=CGRectMake(0,0,container.bounds.size.width-closeSize-4,height);
    row.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [container addSubview:row];
    UIButton *close=[FMCloseHitButton buttonWithType:UIButtonTypeCustom];
    close.frame=CGRectMake(container.bounds.size.width-closeSize,(height-closeSize)*.5,
                           closeSize,closeSize);
    close.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin;
    UIImageSymbolConfiguration *symbol=[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightSemibold];
    [close setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:symbol] forState:UIControlStateNormal];
    close.tintColor=UIColor.systemRedColor;
    close.accessibilityLabel=[@"关闭 " stringByAppendingString:FMAppCaption(app)];
    objc_setAssociatedObject(close,@selector(closeTaskFromButton:),app,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [close addTarget:self action:@selector(closeTaskFromButton:) forControlEvents:UIControlEventTouchUpInside];
    [container addSubview:close];
    return container;
}
- (UIStackView *)stack {
    UIStackView *s=[UIStackView new]; s.axis=UILayoutConstraintAxisVertical;
    s.spacing=9; s.alignment=UIStackViewAlignmentFill; s.distribution=UIStackViewDistributionFill;
    s.translatesAutoresizingMaskIntoConstraints=NO;
    return s;
}
- (void)spacer:(UIStackView *)stack size:(CGFloat)height {
    UIView *spacer=[UIView new];[spacer.heightAnchor constraintEqualToConstant:height].active=YES;
    [stack addArrangedSubview:spacer];
}
- (void)addRow:(UIView *)row height:(CGFloat)height to:(UIStackView *)stack {
    [row.heightAnchor constraintEqualToConstant:height].active=YES;
    [stack addArrangedSubview:row];
}
// Where the drawer's content starts, measured from the top of its glass. A head that
// sweeps onto the wall has to clear the sweep; a rounded one only has to clear its own
// corner, and that corner hugs the top edge closely enough that a row's far end meets it
// below four points at the widest settings. 上方留白 is added to whichever it is.
- (CGFloat)menuHeadroom:(BOOL)compact {
    CGFloat shoulder=FMMenuStyleValue(@"menuExtension")*(compact?22./28:1);
    CGFloat base=FMDrawerRoundedTop()?(compact?6:8):(compact?shoulder+8:shoulder+6);
    // A negative setting lifts the whole block; it can reach the top edge but not pass it.
    return MAX(0,base+FMMenuStyleValue(@"menuTopPadding"));
}
- (void)buildPanel {
    [LCOrbitMultitask recordExistingWindows];
    CGRect bounds=self.window.bounds;
    CGFloat safeTop=MAX(38,self.window.safeAreaInsets.top+6);
    CGFloat safeBottom=MAX(26,self.window.safeAreaInsets.bottom+10);
    BOOL hostUI=FMHostUI();
    // UIKit's home-indicator inset does not reserve LC's floating tab bar.
    if(hostUI) safeBottom=MAX(safeBottom,100);
    CGFloat available=bounds.size.height-safeTop-safeBottom;
    // Split-view transitions may temporarily leave no room for a valid panel.
    if(!isfinite(available) || available<96 || bounds.size.width<90) return;
    BOOL small=[self.page isEqualToString:@"apps"];
    BOOL compact=FMDockStyle();
    CGFloat shoulder=FMMenuStyleValue(@"menuExtension")*(compact?22./28:1);
    // Compact drawer is 76pt before scaling; only the icon column scrolls.
    // Keep the 63pt logical row hit region even when users choose 50% visual scale.
    UIEdgeInsets safe=self.window.safeAreaInsets;
    CGFloat usableWidth=bounds.size.width-safe.left-safe.right;
    CGFloat pw=MIN(small?FMDockWidth():346,usableWidth-24);
    if(pw<=0) return;
    // A real side drawer: apps and actions share one continuous vertical
    // capsule. Heights depend on the number of visible guests and footer keys.
    // 坞高度按坞内实际显示数算：内置 SideStore 坞内隐藏，不占一行。
    NSUInteger appCount=0;
    for(NSDictionary *app in [self visibleApps])
        if(![app[@"builtin"] boolValue]) appCount++;
    // 收藏区是坞列表顶部的纵向分区（宽度 80、图标 56 不变、逐个弹出），
    // 不再预留横向收藏条的高度；appPage 负责分隔线与星标。
    // Dock footer: house (回 APP 界面) first, then PiP stop while active.
    NSUInteger compactActions=3+([LCOrbitMultitask isPiPActive]?1:0); // 收缩+房子+设置齿轮(+画中画)
    CGFloat actualScale=small?MIN(1.0,
                                   (usableWidth-20)/pw):1;
    if(!isfinite(actualScale) || actualScale<.50) return;
    CGFloat footerHeight=0,top=0,bottom=0;
    BOOL fits=NO;
    // Fit complete controls before choosing panel height. A short scene trades
    // the favorites strip and padding for a usable list, never overlapping it.
    for(NSUInteger attempt=0;attempt<12;attempt++) {
        self.panelContentScale=actualScale;
        BOOL tight=available/actualScale<360;
        footerHeight=compact?(tight?MAX(50,44/actualScale)*compactActions+4:10+compactActions*FMDockRowHeight()+3):
                              (small?44:(tight?MAX(60,44/actualScale)+8:74));
        CGFloat headroom=[self menuHeadroom:compact];
        top=headroom;
        bottom=footerHeight+6+shoulder;
        CGFloat rowHeight=compact?FMDockRowHeight():[self appRowHeight];
        if(!small || (top+bottom+rowHeight)*actualScale<=available) { fits=YES;break; }
        if(actualScale<=.50) break;
        actualScale=MAX(.50,actualScale*.95);
    }
    if(!fits) return;
    self.panelFooterHeight=footerHeight;
    CGFloat target=small?(compact?MIN(566,top+bottom+MAX(1,MIN(appCount,5))*(FMDockRowHeight()+2)+18):
        top+bottom+MAX(1,MIN(appCount,5))*([self appRowHeight]+4)):610;
    if(small) target=MAX(target,top+bottom+(compact?FMDockRowHeight():[self appRowHeight]));
    if([self.page isEqualToString:@"manage"]) target=620;
    if([self.page isEqualToString:@"diy"]) target=675;
    CGFloat ph=MIN(available/actualScale,target);
    if(!isfinite(ph) || ph<=0 || !isfinite(pw) || pw<=0) return;
    if(hostUI && small) {
        FMLog(@"panel-layout",[NSString stringWithFormat:@"context=lc-host mode=%@ size=%.0fx%.0f safeBottom=%.0f actions=%lu apps=%lu",
            compact?@"compact":@"normal",pw,ph,safeBottom,
            (unsigned long)(compact?compactActions:2),(unsigned long)appCount]);
    }
    CGFloat visualW=pw*actualScale, visualH=ph*actualScale;
    CGFloat edgeInset=(self.left?safe.left:safe.right)+(small?0:10);
    CGFloat centerX=self.left?(edgeInset+visualW*.5):(bounds.size.width-edgeInset-visualW*.5);
    CGFloat topY=small?Clamp(CGRectGetMidY(self.orb.frame)-visualH*.48,
                          safeTop,bounds.size.height-safeBottom-visualH)
                   :safeTop+(available-visualH)*.5;
    CGFloat centerY=topY+visualH*.5;
    UIControl *under=[[UIControl alloc] initWithFrame:bounds];
    // The dock must not cover the page: its dismiss layer stays fully
    // transparent (no fullscreen blur or dim), so the page behind it
    // remains clear; tapping outside still closes the dock.
    under.backgroundColor=small?UIColor.clearColor
                               :[UIColor.blackColor colorWithAlphaComponent:.06];
    [under addTarget:self action:@selector(closeDockFromBlank) forControlEvents:UIControlEventTouchUpInside];
    [self.overlayView addSubview:under];
    self.dismissLayer=under;
    UIView *shadow=[[UIView alloc] initWithFrame:CGRectMake(0,0,pw,ph)];
    shadow.center=CGPointMake(centerX,centerY);
    if(small) {
        // Long-press anywhere on the drawer to enter menu settings, without
        // replacing normal taps on apps, task-close badges, or the footer.
        UILongPressGestureRecognizer *settingsHold=
            [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                          action:@selector(holdPanel:)];
        // 与悬浮球一致：长按时长跟随设置「悬浮球管理」里的长按时长。
        settingsHold.minimumPressDuration=FMLongPressDuration();
        settingsHold.delegate=self; // yields to the icon long-press over app rows
        [shadow addGestureRecognizer:settingsHold];
        shadow.accessibilityHint=@"长按打开微珠菜单设置";
        // Dragging the drawer toward its docking edge closes it with the finger.
        UIPanGestureRecognizer *edgePan=[[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                                action:@selector(panelPan:)];
        edgePan.delegate=self;
        [shadow addGestureRecognizer:edgePan];
    }
    BOOL night=FMMenuDark();
    UIColor *shadowTint=UIColor.blackColor;
    shadow.layer.shadowColor=shadowTint.CGColor;
    shadow.layer.shadowOpacity=small?(night?.30:.18):.18;
    shadow.layer.shadowRadius=small?18:22;
    shadow.layer.shadowOffset=CGSizeMake(0,3);
    // Both layouts share the same inward-curved side-notch silhouette.
    CGFloat radius=small?(compact?MIN(36,pw*.42):29):32;
    UIView *glass=[self glass:shadow.bounds radius:radius strong:YES];
    glass.tag=9230; // The drawer morph reshapes this view's clip, rim and shadow.
    if(small) {
        FMApplySideNotch(glass,shadow.layer,self.left,compact,NO);
        for(CALayer *layer in glass.layer.sublayers)
            if([layer isKindOfClass:CAShapeLayer.class]) layer.name=@"fm.panel.rim";
    }
    [shadow addSubview:glass];
    // The native material supplies depth; the shared notch adds only its rim.
    UIScrollView *scroll=[[UIScrollView alloc] initWithFrame:CGRectInset(glass.bounds,14,14)];
    scroll.showsVerticalScrollIndicator=NO;
    scroll.alwaysBounceVertical=NO;
    scroll.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    scroll.contentInset=UIEdgeInsetsMake(0,0,4,0);
    [FMGlassContent(glass) addSubview:scroll];
    if(small) {
        // Only the central application list scrolls; footer never moves.
        scroll.frame=CGRectMake(compact?3:12,top,pw-(compact?6:24),
                                ph-top-bottom);
        scroll.clipsToBounds=YES;
        [self buildAppFooter:glass];
    }
    UIStackView *stack=[self stack];
    stack.spacing=small?(compact?3:4):10;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor]
    ]];
    if(small) {
        self.appsScroll=scroll;
        scroll.delegate=self;
        self.appsScrollRestorePending=YES;
        [self appPage:stack];
        CGFloat offset=self.appsScrollOffset;
        dispatch_async(dispatch_get_main_queue(), ^{
            if(self.appsScroll!=scroll || !scroll.superview) return;
            [scroll.superview layoutIfNeeded];
            [scroll layoutIfNeeded];
            CGFloat maxY=MAX(0,scroll.contentSize.height-scroll.bounds.size.height+
                                  scroll.adjustedContentInset.bottom);
            [scroll setContentOffset:CGPointMake(0,MIN(MAX(0,offset),maxY)) animated:NO];
            self.appsScrollRestorePending=NO;
        });
    } else {
        self.settingsScroll=scroll;
        [self settingsPage:stack];
        CGFloat offset=self.settingsScrollOffset;
        dispatch_async(dispatch_get_main_queue(), ^{
            if(self.settingsScroll != scroll || !scroll.superview) return;
            [scroll layoutIfNeeded];
            CGFloat maxY=MAX(0,scroll.contentSize.height-scroll.bounds.size.height);
            [scroll setContentOffset:CGPointMake(0,MIN(offset,maxY)) animated:NO];
        });
    }
    [self.overlayView addSubview:shadow];
    self.panel=shadow;
    // Never reposition the bead when opening a compact drawer.
    // drawOrb uses the saved orbY/onLeft values on both open and close;
    // mutating its center here caused the handle to jump every time.
    shadow.alpha=1;
    shadow.transform=CGAffineTransformMakeScale(actualScale,actualScale);
}
- (NSArray<NSDictionary*> *)allAppsSorted {
    NSMutableArray *found=[self.apps mutableCopy] ?: [NSMutableArray array];
    NSArray *order=[HostDefaults() arrayForKey:Pref(@"menuOrder")];
    if([order isKindOfClass:NSArray.class] && order.count) {
        // indexOfObject: inside the comparator is a linear scan on an NSArray of
        // strings; a 50-app drawer then pays O(n log n * n) string comparisons.
        // Build the first-occurrence table once instead.
        NSMutableDictionary<NSString*,NSNumber*> *rank=[NSMutableDictionary dictionaryWithCapacity:order.count];
        for(NSUInteger i=0;i<order.count;i++) {
            id key=order[i];
            if([key isKindOfClass:NSString.class] && !rank[key]) rank[key]=@(i);
        }
        [found sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b){
            BOOL hiddenA=[a[@"hidden"] boolValue];
            BOOL hiddenB=[b[@"hidden"] boolValue];
            if(hiddenA!=hiddenB) return hiddenA?NSOrderedDescending:NSOrderedAscending;
            NSNumber *ar=rank[a[@"identity"] ?: a[@"path"] ?: @""];
            NSNumber *br=rank[b[@"identity"] ?: b[@"path"] ?: @""];
            // Read pre-fix preferences without merging new private/shared keys.
            if(!ar && a[@"path"]) ar=rank[a[@"path"]];
            if(!br && b[@"path"]) br=rank[b[@"path"]];
            NSUInteger ai=ar?ar.unsignedIntegerValue:NSNotFound;
            NSUInteger bi=br?br.unsignedIntegerValue:NSNotFound;
            if(ai!=bi) return ai<bi?NSOrderedAscending:NSOrderedDescending;
            return [a[@"title"] localizedStandardCompare:b[@"title"]];
        }];
    } else {
        [found sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b){
            BOOL hiddenA=[a[@"hidden"] boolValue];
            BOOL hiddenB=[b[@"hidden"] boolValue];
            if(hiddenA!=hiddenB) return hiddenA?NSOrderedDescending:NSOrderedAscending;
            return [a[@"title"] localizedStandardCompare:b[@"title"]];
        }];
    }
    return found;
}
- (NSArray<NSDictionary*> *)visibleApps {
    // 坞内藏掉已隐藏应用：不显示、不占位、不进收藏区。
    // 管理页排序/收藏编辑走 allAppsSorted 全量，存值不丢。
    NSMutableArray *visible=[NSMutableArray array];
    for(NSDictionary *app in [self allAppsSorted])
        if(![app[@"hidden"] boolValue]) [visible addObject:app];
    return visible;
}
// 记录当前活跃页面状态：若处于子 App 则记录该 App；若处于 LiveContainer 主页则记录 @"ui"
- (void)rememberCurrentApp {
    if(FMHostUI()) {
        if([LCOrbitMultitask isEnabled] || [LCOrbitMultitask hasVisibleTaskWindow]) {
            id activeWin=[LCOrbitMultitask activeWindow];
            if(!activeWin) {
                // 无活跃子窗口时分两种情况，必须区分：
                // 1) 用户主动关闭了 App（走 forgetWindow，窗口从 TaskWindows 移除），
                //    此时应记录主页 —— 否则「关掉 App 回主页再杀后台」重进会错误拉起旧 App。
                // 2) 系统在后台回收子 App 窗口（只走 didHideWindow，窗口对象仍存活），
                //    此时不能覆盖原值 —— 否则「系统自动杀进程后」会丢记录只进主页。
                if([LCOrbitMultitask windows].count==0 &&
                   (sHasAttemptedAutoLaunch || !BoolPref(@"autoLaunchLastApp",NO)))
                    SetPref(@"lastActiveAppKey",@"ui");
                return;
            }
            for(NSDictionary *app in (self.apps.count?self.apps:InstalledAppsCached())) {
                if([LCOrbitMultitask isCurrentGuest:app]) {
                    FMRememberOpenedApp(app);
                    return;
                }
            }
            if(sHasAttemptedAutoLaunch || !BoolPref(@"autoLaunchLastApp",NO))
                SetPref(@"lastActiveAppKey",@"ui");
            return;
        } else {
            // 经典模式下的宿主环境即为 LiveContainer 主页。冷启动自动
            // 启动判定前不能覆盖上次 App，否则判定读到的永远是主页。
            if(sHasAttemptedAutoLaunch || !BoolPref(@"autoLaunchLastApp",NO))
                SetPref(@"lastActiveAppKey",@"ui");
            return;
        }
    }
    // 处于子 App 内部环境
    for(NSDictionary *app in (self.apps.count?self.apps:InstalledAppsCached())) {
        if([LCOrbitGuestService isCurrentGuest:app]) {
            FMRememberOpenedApp(app);
            break;
        }
    }
}
- (NSArray<NSDictionary *> *)orderedAppsForMenu {
    // 本入口只供坞面使用：经典坞（appPage）与任务切换器坞
    // （presentAdaptiveDrawer 传给 TaskSwitcher 的 apps）。内置
    // SideStore 在坞内隐藏（排序前过滤，不占收藏名额）；管理页
    // 「应用列表」走 orderedAppsForMenuWithRecent:NO 全量清单，
    // 仍正常显示它，收藏/排序存值也不因坞过滤丢失。
    return [self orderedAppsForMenuWithRecent:BoolPref(@"recentAppsFirst",YES)
                              excludeBuiltin:YES];
}
// 坞与管理页共用同一顺序口径：隐藏分区最后；收藏（最多 4 个、按收藏
// 先后）在坞顶部优先；其后 recentFirst 开时按最近打开、关时严格按
// 手动排序（当前/最近第一不再恒置顶，当前应用只保留绿点标识）。
// 管理页传 recentFirst=NO 编辑手动序；坞面另传 excludeBuiltin=YES，
// 其余顺序与管理页一致。
- (NSArray<NSDictionary *> *)orderedAppsForMenuWithRecent:(BOOL)recentFirst {
    return [self orderedAppsForMenuWithRecent:recentFirst excludeBuiltin:NO];
}
- (NSArray<NSDictionary *> *)orderedAppsForMenuWithRecent:(BOOL)recentFirst
                                            excludeBuiltin:(BOOL)excludeBuiltin {
    // 坞面（excludeBuiltin=YES）过滤隐藏应用；管理页全量编辑顺序。
    NSArray<NSDictionary *> *apps=excludeBuiltin?[self visibleApps]:[self allAppsSorted];
    if(excludeBuiltin) {
        NSMutableArray<NSDictionary *> *filtered=[NSMutableArray arrayWithCapacity:apps.count];
        for(NSDictionary *app in apps)
            if(![app[@"builtin"] boolValue]) [filtered addObject:app];
        apps=filtered;
    }
    if(apps.count<2) return apps;
    NSArray<NSString *> *favorites=[self favorites];
    NSMutableDictionary<NSString *,NSNumber *> *favoriteRank=[NSMutableDictionary dictionary];
    for(NSString *key in favorites) {
        if(favoriteRank.count>=4) break;
        for(NSDictionary *app in apps) {
            if([app[@"hidden"] boolValue]) continue;
            if([key isEqualToString:FMAppKey(app)] || [key isEqualToString:app[@"path"]]) {
                if(!favoriteRank[FMAppKey(app)])
                    favoriteRank[FMAppKey(app)]=@(favoriteRank.count);
                break;
            }
        }
    }
    id preference=[HostDefaults() objectForKey:Pref(@"recentOpenedAppKeys")];
    NSArray *recent=[preference isKindOfClass:NSArray.class]?preference:@[];
    NSMutableDictionary<NSString *,NSNumber *> *recentRank=[NSMutableDictionary dictionary];
    NSMutableDictionary<NSValue *,NSNumber *> *manualRank=[NSMutableDictionary dictionary];
    for(NSUInteger i=0;i<apps.count;i++) {
        NSDictionary *app=apps[i];
        manualRank[[NSValue valueWithPointer:(__bridge const void *)app]]=@(i);
        if(!recentFirst) continue;
        NSString *key=FMAppKey(app);
        NSUInteger recentIndex=[recent indexOfObject:key];
        if(recentIndex==NSNotFound && [app[@"path"] length]) {
            NSString *suffix=[@"/" stringByAppendingString:app[@"path"]];
            for(NSUInteger r=0;r<recent.count;r++)
                if([recent[r] isKindOfClass:NSString.class] && [recent[r] hasSuffix:suffix]) { recentIndex=r; break; }
        }
        if(recentIndex!=NSNotFound && key) recentRank[key]=@(recentIndex);
    }
    NSMutableArray<NSDictionary *> *sorted=[apps mutableCopy];
    [sorted sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b) {
        BOOL hiddenA=[a[@"hidden"] boolValue];
        BOOL hiddenB=[b[@"hidden"] boolValue];
        if(hiddenA!=hiddenB) return hiddenA?NSOrderedDescending:NSOrderedAscending;
        NSNumber *fa=favoriteRank[FMAppKey(a)],*fb=favoriteRank[FMAppKey(b)];
        NSUInteger favA=fa?fa.unsignedIntegerValue:NSNotFound;
        NSUInteger favB=fb?fb.unsignedIntegerValue:NSNotFound;
        if(favA!=favB) return favA<favB?NSOrderedAscending:NSOrderedDescending;
        if(recentFirst && !fa && !fb) {
            NSNumber *ra=recentRank[FMAppKey(a)],*rb=recentRank[FMAppKey(b)];
            NSUInteger indexA=ra?ra.unsignedIntegerValue:NSNotFound;
            NSUInteger indexB=rb?rb.unsignedIntegerValue:NSNotFound;
            if(indexA!=indexB) return indexA<indexB?NSOrderedAscending:NSOrderedDescending;
        }
        NSNumber *ma=manualRank[[NSValue valueWithPointer:(__bridge const void *)a]];
        NSNumber *mb=manualRank[[NSValue valueWithPointer:(__bridge const void *)b]];
        NSUInteger manualA=ma?ma.unsignedIntegerValue:NSNotFound;
        NSUInteger manualB=mb?mb.unsignedIntegerValue:NSNotFound;
        return manualA<manualB?NSOrderedAscending:manualA>manualB?NSOrderedDescending:NSOrderedSame;
    }];
    return sorted;
}
- (NSArray<NSString*> *)favorites {
    NSArray *v=[HostDefaults() arrayForKey:Pref(@"favoritePaths")];
    return [v isKindOfClass:NSArray.class]?v:@[];
}
- (NSArray<NSString*> *)unavailableFavorites {
    // Guest inventories can be partial. Expose absent identities for explicit
    // removal without assuming that a missing entry has been uninstalled.
    NSMutableArray *missing=[NSMutableArray array];
    NSArray *apps=[self allAppsSorted]; // 隐藏的收藏不算未显示
    for(NSString *key in [self favorites]) {
        BOOL found=NO;
        for(NSDictionary *app in apps)
            if([key isEqualToString:FMAppKey(app)] || [key isEqualToString:app[@"path"]]) {
                found=YES;break;
            }
        if(!found) [missing addObject:key];
    }
    return missing;
}
- (void)appPage:(UIStackView *)stack {
    [LCOrbitMultitask recordExistingWindows];
    // 已隐藏应用坞内不显示（visibleApps 已过滤），无隐藏堆叠。
    NSArray<NSDictionary*> *apps=[self orderedAppsForMenu];
    NSArray<NSDictionary *> *displayApps=apps;
    NSArray<NSDictionary *> *normalApps=apps;

    if(FMDockStyle()) {
        // 收藏区：顶部最多 4 个收藏（星标），与下面普通应用用分隔线隔开；
        // 行高/图标/逐个弹出与普通行完全一致，不破坏单任务坞效果。
        NSMutableSet<NSString *> *favoriteKeys=[NSMutableSet set];
        for(NSDictionary *pinned in [self pinnedApps])
            if(FMAppKey(pinned).length) [favoriteKeys addObject:FMAppKey(pinned)];
        BOOL favoriteSeparatorAdded=NO;
        for(NSDictionary *app in displayApps) {
            BOOL isFavorite=[favoriteKeys containsObject:FMAppKey(app)] &&
                ![app[@"hidden"] boolValue];
            if(!isFavorite && favoriteKeys.count && !favoriteSeparatorAdded &&
               normalApps.count>favoriteKeys.count) {
                favoriteSeparatorAdded=YES;
                UIView *separator=FMMakeGlowSeparator(CGRectMake(13,4,54,1.0));
                separator.tag=9234; // popContent 里按分隔线淡入，不逐个弹出
                UIView *separatorRow=[[UIView alloc] initWithFrame:CGRectMake(0,0,80,9)];
                separatorRow.tag=9234;
                separatorRow.userInteractionEnabled=NO;
                [separatorRow addSubview:separator];
                [self addRow:separatorRow height:9 to:stack];
            }
            // Preserve the 63pt full-width hit area, independent of the
            // smaller 46pt icon and its painted backing.
            UIControl *row=[[UIControl alloc] initWithFrame:CGRectMake(0,0,88,FMDockRowHeight())];
            row.backgroundColor=UIColor.clearColor;
            // The 63pt row stays clickable, but its painted backing is inset
            // around the app icon so compact/single-task tiles feel lighter. The plate
            // used to be drawn in the LC host only; it is what gives an icon its seat on
            // the glass, so it is a setting now and a Guest gets one too.
            row.accessibilityLabel=isFavorite
                ?[FMAppCaption(app) stringByAppendingString:@"，已收藏"]
                :FMAppCaption(app);
            row.accessibilityTraits=UIAccessibilityTraitButton;
            row.enabled=![LCOrbitGuestService isCurrentGuest:app];
            if(isFavorite) {
                UIImageView *star=[[UIImageView alloc] initWithImage:
                    [UIImage systemImageNamed:@"star.fill"]];
                star.frame=CGRectMake(1,1,14,14);
                star.tintColor=[UIColor colorWithRed:1 green:.72 blue:.10 alpha:1];
                star.contentMode=UIViewContentModeScaleAspectFit;
                star.userInteractionEnabled=NO;
                [row addSubview:star];
            }
            CGFloat iconSize=FMDockIconSize();
            UIView *icon=[self iconViewForApp:app size:iconSize];
            icon.translatesAutoresizingMaskIntoConstraints=NO;
            [row addSubview:icon];
            [NSLayoutConstraint activateConstraints:@[
                [icon.centerXAnchor constraintEqualToAnchor:row.centerXAnchor],
                [icon.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
                [icon.widthAnchor constraintEqualToConstant:iconSize],
                [icon.heightAnchor constraintEqualToConstant:iconSize]
            ]];
            objc_setAssociatedObject(row,@selector(switchFromRow:),
                                     app,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [row addTarget:self action:@selector(switchFromRow:)
                forControlEvents:UIControlEventTouchUpInside];
            if([LCOrbitMultitask isRunningGuest:app]) {
                CGFloat closeSize=MIN(32,24/MAX(.70,self.panelContentScale?:1));
                UIView *container=[[UIView alloc] initWithFrame:CGRectMake(0,0,70,FMDockRowHeight())];
                // A bounded corner target preserves the icon's center for
                // switching and keeps running/nonrunning rows equally tall.
                row.translatesAutoresizingMaskIntoConstraints=NO;
                [container addSubview:row];
                [NSLayoutConstraint activateConstraints:@[
                    [row.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
                    [row.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
                    [row.topAnchor constraintEqualToAnchor:container.topAnchor],
                    [row.heightAnchor constraintEqualToConstant:FMDockRowHeight()]
                ]];
                UIButton *close=[FMCloseHitButton buttonWithType:UIButtonTypeCustom];
                close.translatesAutoresizingMaskIntoConstraints=NO;
                close.contentHorizontalAlignment=UIControlContentHorizontalAlignmentRight;
                close.contentVerticalAlignment=UIControlContentVerticalAlignmentTop;
                UIImageSymbolConfiguration *symbol=[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
                [close setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:symbol] forState:UIControlStateNormal];
                close.tintColor=UIColor.systemRedColor;
                close.accessibilityLabel=[@"关闭 " stringByAppendingString:FMAppCaption(app)];
                objc_setAssociatedObject(close,@selector(closeTaskFromButton:),app,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                [close addTarget:self action:@selector(closeTaskFromButton:) forControlEvents:UIControlEventTouchUpInside];
                [container addSubview:close];
                [NSLayoutConstraint activateConstraints:@[
                    [close.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-2],
                    [close.topAnchor constraintEqualToAnchor:container.topAnchor],
                    [close.widthAnchor constraintEqualToConstant:closeSize],
                    [close.heightAnchor constraintEqualToConstant:closeSize]
                ]];
                [self addRow:container height:FMDockRowHeight() to:stack];
            } else [self addRow:row height:FMDockRowHeight() to:stack];
        }
    } else {
        for(NSDictionary *app in displayApps) {
            [self addRow:[self appRow:app] height:[self appRowHeight] to:stack];
        }
    }
    if(!apps.count) {
        UILabel *empty=[self label:@"暂无应用" size:13 weight:UIFontWeightMedium];
        empty.textAlignment=NSTextAlignmentCenter;
        empty.textColor=FMClearGlassEnabled()?FMThemeColor(FMColorText):FMThemeColor(FMColorSecondary);
        [self addRow:empty height:FMDockStyle()?FMDockRowHeight():[self appRowHeight] to:stack];
    }
}
// 收藏区（坞顶部，最多 4 个、按收藏先后）：隐藏的收藏不进收藏区，
// 仍留在隐藏分区；全部应用都收藏时也照常显示。内置 SideStore
// 坞内隐藏，即使曾被收藏也不占收藏区名额（存值保留）。
- (NSArray<NSDictionary *> *)pinnedApps {
    NSArray<NSDictionary *> *apps=[self visibleApps];
    NSMutableArray<NSDictionary *> *pinned=[NSMutableArray array];
    for(NSString *key in [self favorites]) {
        if(pinned.count>=4) break;
        for(NSDictionary *item in apps) {
            if([item[@"hidden"] boolValue] || [item[@"builtin"] boolValue]) continue;
            if([key isEqualToString:FMAppKey(item)] || [key isEqualToString:item[@"path"]]) {
                if(![pinned containsObject:item]) [pinned addObject:item];
                break;
            }
        }
    }
    return pinned;
}
- (void)buildAppFooter:(UIView *)glass {
    BOOL compact=FMDockStyle();
    NSMutableArray<NSArray*> *items=[NSMutableArray array];
    if(compact) {
        // The house tile returns to LC's APP interface. No restart tile:
        // 从坞点进应用后多出的刷新按钮就是它，已去掉。
        // 收坞按钮在房子上面（底部区第一行），样式与房子按钮完全
        // 一样，只把小房子图标换成 chevron.down 箭头。
        [items addObject:@[@"chevron.down",
            NSStringFromSelector(@selector(closeDockFromBlank)),@"收缩悬浮坞"]];
        [items addObject:@[@"house.fill",NSStringFromSelector(@selector(compactReturnHome)),@"返回 APP 界面"]];
        [items addObject:@[@"gearshape.fill",NSStringFromSelector(@selector(openSettings)),@"设置"]];
        // AVKit's PiP close affordance varies across iOS versions. Give the
        // dock an explicit stop control only while PiP is active.
        if([LCOrbitMultitask isPiPActive])
            [items addObject:@[@"pip.exit",NSStringFromSelector(@selector(closePictureInPicture)),@"关闭画中画"]];
    } else {
        // 房子/关闭当前按真实状态给：没开多任务但列表打开的窗口盖着
        // 列表时也要有房子可点（旧版宿主没开多任务就没有房子入口）。
        BOOL taskWindowVisible=FMHostUI() && [LCOrbitMultitask hasVisibleTaskWindow];
        if([LCOrbitMultitask isEnabled] || taskWindowVisible || !FMHostUI()) {
            [items addObject:@[@"house.fill",NSStringFromSelector(@selector(goHome)),
                [LCOrbitMultitask isEnabled]?@"返回 LC，保留运行任务":@"返回 APP 界面"]];
        }
        if([LCOrbitMultitask isEnabled] || taskWindowVisible) {
            [items addObject:@[@"xmark.circle",NSStringFromSelector(@selector(closeMultitaskGuest)),@"关闭当前任务"]];
            if([LCOrbitMultitask isPiPActive])
                [items addObject:@[@"pip.exit",NSStringFromSelector(@selector(closePictureInPicture)),@"关闭画中画"]];
        }
        [items addObjectsFromArray:@[
            @[@"gearshape.fill",NSStringFromSelector(@selector(openSettings)),@"设置"],
            @[self.left?@"chevron.compact.left":@"chevron.compact.right",NSStringFromSelector(@selector(toggle)),@"收起菜单"]
        ]];
    }
    CGFloat w=glass.bounds.size.width;
    CGFloat height=self.panelFooterHeight;
    UIView *footer=[[UIView alloc] initWithFrame:CGRectMake(compact?3:12,
                       glass.bounds.size.height-height-6-(compact?22:28),w-(compact?6:24),height)];
    footer.backgroundColor=UIColor.clearColor;
    footer.tag=9232; // The drawer pop-in animates its buttons one by one.
    [FMGlassContent(glass) addSubview:footer];
    if(compact) {
        // Keep one continuous drawer shell rather than nesting another
        // pill-shaped control panel inside it.
        UIView *separator=FMMakeGlowSeparator(CGRectMake(13,0,footer.bounds.size.width-26,1.0));
        [footer addSubview:separator];
    }
    CGFloat slot=compact?(height-4)/MAX(1,items.count):footer.bounds.size.width/items.count;
    for(NSUInteger i=0;i<items.count;i++) {
        NSArray *spec=items[i];
        CGRect hit=compact?
            CGRectMake(0,4+i*slot,footer.bounds.size.width,slot):
            CGRectMake(i*slot,0,slot,height);
        UIControl *button=[[UIControl alloc] initWithFrame:hit];
        button.backgroundColor=UIColor.clearColor;
        button.accessibilityLabel=spec[2];
        button.accessibilityTraits=UIAccessibilityTraitButton;
        button.accessibilityHint=@"轻触执行";
        CGFloat tileSize=compact?FMDockIconSize():36;
        UIView *tile=[[UIView alloc] initWithFrame:
            CGRectMake((hit.size.width-tileSize)*.5,(hit.size.height-tileSize)*.5,
                       tileSize,tileSize)];
        if(!compact) {
            button.frame=CGRectOffset(tile.frame,hit.origin.x,hit.origin.y);
            tile.frame=button.bounds;
        }
        tile.layer.cornerRadius=tileSize*.26;
        tile.layer.cornerCurve=kCACornerCurveContinuous;
        tile.backgroundColor=compact?[UIColor.whiteColor colorWithAlphaComponent:FMMenuDark()?.10:.18]:FMClearGlassEnabled()?
            [FMThemeColor(FMColorTool) colorWithAlphaComponent:
                 UIAccessibilityIsReduceTransparencyEnabled()?.94:.48]:
            FMThemeColor(FMColorTool);
        tile.userInteractionEnabled=NO;
        tile.layer.borderWidth=.8;
        tile.layer.borderColor=[UIColor.whiteColor colorWithAlphaComponent:
                                  FMMenuDark()?.55:.28].CGColor;
        // The exact same optical tile size/radius rhythm as the Guest icons.
        tile.layer.shadowColor=UIColor.blackColor.CGColor;
        tile.layer.shadowOpacity=FMMenuDark()?.20:.09;
        tile.layer.shadowRadius=3;
        [button addSubview:tile];
        UIImageSymbolConfiguration *conf=[UIImageSymbolConfiguration
           configurationWithPointSize:compact?tileSize*.44:22
           weight:UIImageSymbolWeightSemibold];
        UIImageView *glyph=[[UIImageView alloc] initWithImage:
                                     [UIImage systemImageNamed:spec[0] withConfiguration:conf]];
        glyph.frame=CGRectInset(tile.bounds,compact?tileSize*.22:7,compact?tileSize*.22:7);
        glyph.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        glyph.contentMode=UIViewContentModeScaleAspectFit;
        BOOL easterEgg=BoolPref(@"easterEggIOSTheme",NO);
        glyph.tintColor=compact?FMThemeColor(FMColorText):(FMClearGlassEnabled()||easterEgg)?FMThemeColor(FMColorText):FMAccent();
        glyph.userInteractionEnabled=NO;
        [tile addSubview:glyph];
        [button addTarget:self action:NSSelectorFromString(spec[1])
                    forControlEvents:UIControlEventTouchUpInside];
        if([spec[0] isEqualToString:@"house.fill"]) {
            UILongPressGestureRecognizer *homeHold=[[UILongPressGestureRecognizer alloc]
                initWithTarget:self action:@selector(holdHomeButton:)];
            homeHold.minimumPressDuration=FMLongPressDuration(); // 房子长按跟随长按时长
            [button addGestureRecognizer:homeHold];
        }
        [footer addSubview:button];
    }
}
- (void)refreshUI {
    if(self.settingsWindow) [self updateSettingsContent];
    else [self draw];
}
- (void)refreshInventoryInBackground {
    if(self.inventoryRefreshPending || !self.window) return;
    self.inventoryRefreshPending=YES;
    UIWindow *window=self.window;
    NSArray *previousApps=self.apps;
    __weak typeof(self) weakSelf=self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSArray *apps=nil;
        [LCOrbitStorage beginReadSnapshot:nil];
        @try { apps=InstalledApps(); }
        @finally { [LCOrbitStorage endReadSnapshot]; }
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self) manager=weakSelf;
            if(!manager) return;
            manager.inventoryRefreshPending=NO;
            if(manager.window!=window || manager.apps!=previousApps) return;
            manager.apps=apps?:@[];
            if(manager.isOpen && manager.panel) [manager requestAppsRefresh];
        });
    });
}
// A task closing changes only the running badges/actions, not the drawer's
// glass, layout, handle, or scroll view. Update those rows in-place instead
// of tearing down the entire overlay (which caused a visible glass flash).
- (void)refreshAppsContent {
    FMBeginPreferenceSnapshot();
    @try {
    if(!self.isOpen || !self.panel || !self.appsScroll ||
       ![self.page isEqualToString:@"apps"]) return;
    UIScrollView *scroll=self.appsScroll;
    UIStackView *stack=nil;
    for(UIView *view in scroll.subviews)
        if([view isKindOfClass:UIStackView.class]) {stack=(UIStackView *)view;break;}
    if(!stack) { [self draw];return; }
    [self captureAppsScroll];
    CGFloat saved=self.appsScrollOffset;
    self.appsScrollRestorePending=YES;
    for(UIView *row in [stack.arrangedSubviews copy]) {
        [stack removeArrangedSubview:row];
        [row removeFromSuperview];
    }
    [self appPage:stack];
    [scroll layoutIfNeeded];
    CGFloat maxY=MAX(0,scroll.contentSize.height-scroll.bounds.size.height+
                          scroll.adjustedContentInset.bottom);
    [scroll setContentOffset:CGPointMake(0,MIN(MAX(0,saved),maxY)) animated:NO];
    self.appsScrollRestorePending=NO;
    } @finally { FMEndPreferenceSnapshot(); }
}
- (void)requestAppsRefresh {
    // didActivateWindow and forgetWindow may notify during one close. Merge
    // their updates into a single frame, preserving the native glass shell.
    if(self.appsRefreshScheduled) return;
    self.appsRefreshScheduled=YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.appsRefreshScheduled=NO;
        if(self.isOpen && self.panel && self.appsScroll &&
           [LCOrbitMultitask shouldShowFloatingMenu]) [self refreshAppsContent];
        else if(![LCOrbitMultitask shouldShowFloatingMenu]) [self draw];
    });
}
- (void)holdHomeButton:(UILongPressGestureRecognizer *)gesture {
    if(gesture.state!=UIGestureRecognizerStateBegan) return;
    FMHaptic(UIImpactFeedbackStyleLight,.40);
    FMLog(@"settings-gesture",@"home-button-long-press");
    [self openSettings];
}
- (void)openSettings {
    [self openSettingsInScene:self.window.windowScene?:[self foregroundScene]];
}
- (void)openSettingsInScene:(UIWindowScene *)scene {
    if(self.settingsWindow || !scene) return;
    if(!self.orbitContext) self.orbitContext=[LCOrbitCore sharedCore].context;
    // The Guest is still running, but its window must not receive any taps
    // while native navigation is open. This is a separate opaque UIWindow.
    [self persistAppsScroll];
    self.page=@"settings";
    self.isOpen=NO;
    [self removePanel];
    [self.orb removeFromSuperview];self.orb=nil;
    self.previousKeyWindow=nil;
    for(UIWindow *candidate in scene.windows) {
        if(candidate.isKeyWindow && candidate!=self.window) {
            self.previousKeyWindow=candidate;
            break;
        }
    }
    [self.orbitContext.overlays setModule:@"FloatingMenu" visible:NO];
    UIWindow *settings=[[UIWindow alloc] initWithWindowScene:scene];
    settings.frame=scene.coordinateSpace.bounds;
    settings.windowLevel=UIWindowLevelNormal+90;
    settings.backgroundColor=FMThemeColor(FMColorBackground);
    settings.overrideUserInterfaceStyle=FMMenuOverride();
    FMSettingsRootController *home=[FMSettingsRootController new];
    UINavigationController *nav=[[UINavigationController alloc] initWithRootViewController:home];
    nav.navigationBar.prefersLargeTitles=YES;
    FMApplyNavigationTheme(nav);
    home.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"chevron.left"] style:UIBarButtonItemStylePlain
        target:self action:@selector(closeSettings)];
    home.navigationItem.leftBarButtonItem.accessibilityLabel=@"返回";
    settings.rootViewController=nav;
    self.settingsNavigation=nav;
    self.settingsWindow=settings;
    [settings makeKeyAndVisible];
    self.orbPreviewHost=[[UIView alloc] initWithFrame:settings.bounds];
    self.orbPreviewHost.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    self.orbPreviewHost.userInteractionEnabled=NO;
    self.orbPreviewHost.accessibilityElementsHidden=YES;
    [settings addSubview:self.orbPreviewHost];
    [self refreshOrbPreview];
    [self updateEasterEggSnowEffect];
    FMLog(@"settings-open",@"navigation-window");
}
- (void)closeSettings {
    if(!self.settingsWindow) return;
    [self stopEasterEggSnowEffect];
    UIWindow *prior=self.previousKeyWindow;
    UIWindow *old=self.settingsWindow;
    UIWindowScene *scene=old.windowScene;
    [self.orbPreviewHost removeFromSuperview];self.orbPreviewHost=nil;
    self.settingsWindow=nil;
    self.settingsNavigation=nil;
    self.previousKeyWindow=nil;
    old.hidden=YES;
    old.rootViewController=nil;
    BOOL visible=[LCOrbitMultitask shouldShowFloatingMenu] && FMHostTabAllowsBead(scene);
    [self.orbitContext.overlays setModule:@"FloatingMenu" visible:visible];
    if(prior && prior!=old && !prior.hidden) [prior makeKeyWindow];
    else {
        // Try to return keyboard status to a normal Guest window.
        for(UIWindow *candidate in scene.windows) {
            if(candidate!=self.window && candidate!=old && !candidate.hidden &&
               candidate.windowLevel<UIWindowLevelAlert) {
                [candidate makeKeyWindow]; break;
            }
        }
    }
    self.page=@"apps";
    // Back returns to LC with just the orb; it must not reopen the
    // drawer/switcher as if the orb had been single-tapped.
    self.isOpen=NO;
    if(visible) [self rememberCurrentApp];
    FMLog(@"settings-close",FMHostUI()?@"lc-host-foreground":@"guest-foreground");
    [self draw];
}
- (UIView *)orbPreviewWithFrame:(CGRect)frame left:(BOOL)left {
    UIView *body=[[UIView alloc] initWithFrame:frame];
    body.tag=9211;body.userInteractionEnabled=NO;
    if(FMPetFormEnabled()) {
        // 设置预览与悬浮球同形态：宠物直接占满预览框，不画玻璃圆球。
        LCOrbitPetBeadView *pet=[[LCOrbitPetBeadView alloc] initWithFrame:body.bounds
                                                                placement:LCOrbitPetPlacementBead];
        pet.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        pet.onLeft=left;
        pet.menuPresented=YES;
        pet.userInteractionEnabled=NO;
        [body addSubview:pet];
        return body;
    }
    UIView *glass=[self glass:body.bounds radius:frame.size.width*.5 strong:NO];
    body.layer.shadowColor=UIColor.blackColor.CGColor;
    body.layer.shadowOpacity=FMMenuDark()?.30:.18;
    body.layer.shadowRadius=10;
    body.layer.shadowOffset=CGSizeMake(0,3);
    body.layer.shadowPath=[UIBezierPath bezierPathWithOvalInRect:body.bounds].CGPath;
    FMAddOrbBall(glass);
    [body addSubview:glass];
    CGFloat alpha=BoolPref([@"override." stringByAppendingString:GuestID()],NO)?
        FloatPref([@"appAlpha." stringByAppendingString:GuestID()],FloatPref(@"idleAlpha",.72)):
        FloatPref(@"idleAlpha",.72);
    body.alpha=Clamp(alpha,.20,1);
    return body;
}
- (void)refreshOrbPreview {
    UIView *host=self.orbPreviewHost;if(!host) return;
    if(self.settingsWindow) host.frame=self.settingsWindow.bounds;
    for(UIView *view in [host.subviews copy]) [view removeFromSuperview];
    CGFloat w=self.orbWidth*.85,h=self.orbHeight*.85; // Settings preview only, ~15% smaller; never shrink the real orb.
    CGFloat position=Clamp(FloatPref(@"orbY",self.orbY>0?self.orbY:.5),.1,.9);
    CGFloat y=Clamp(host.bounds.size.height*position-h*.5,0,MAX(0,host.bounds.size.height-h));
    BOOL left=BoolPref(@"onLeft",self.left);
    [host addSubview:[self orbPreviewWithFrame:CGRectMake(left?8:host.bounds.size.width-w-8,y,w,h) left:left]];
}
- (void)updateSettingsContent {
    [self refreshOrbPreview];
    [self updateEasterEggSnowEffect];
    self.settingsWindow.backgroundColor=FMThemeColor(FMColorBackground);
    FMApplyNavigationTheme(self.settingsNavigation);
    // Refresh all loaded pages so Back never reveals the previous palette.
    for(UIViewController *controller in self.settingsNavigation.viewControllers) {
        if(!controller.isViewLoaded) continue;
        controller.view.backgroundColor=FMThemeColor(FMColorBackground);
        if([controller isKindOfClass:FMSettingsSectionController.class])
            [(FMSettingsSectionController*)controller rebuild];
        else if([controller isKindOfClass:FMSettingsRootController.class])
            [(FMSettingsRootController*)controller rebuild];
        else if([controller isKindOfClass:LCOrbitSharedTweaksViewController.class])
            [(LCOrbitSharedTweaksViewController*)controller
                updateBackground:FMThemeColor(FMColorBackground)
                surface:FMThemeColor(FMColorSurface)
                text:FMThemeColor(FMColorText)
                secondary:FMThemeColor(FMColorSecondary)
                accent:FMAccent()];
    }
}
- (void)populateSettingsCategory:(NSString *)category stack:(UIStackView *)s {
    if([category isEqualToString:@"behavior"]) {
        {
            BOOL moduleOn=[[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"];
            [self section:@"多任务" sub:@"默认开启多任务并保留其他任务。开启时单击开悬浮坞、双击新布局、三击 iPhone 布局、未淡化时长按 iPad 布局；未开启时单击开悬浮坞、双击或未淡化时长按进设置；淡化后长按拖动移动。在 LC 列表页双指长按进微珠设置页。闲置时吸附进边缘一半，左滑恢复完整按钮。显示应用栏只控制多任务切换器底部的应用栏，不控制单任务悬浮坞。" in:s];
            UIView *mt1=[self switchColumnWithTitle:@"开启多任务" key:@"fullscreenMultitask" defaultValue:YES tag:19];
            UIView *mt2=[self switchColumnWithTitle:@"显示应用栏" key:@"fmShowDock" defaultValue:YES tag:45];
            UIView *mt3=[self switchColumnWithTitle:@"悬浮球开关" key:@"__moduleFloatingMenu" defaultValue:moduleOn tag:47];
            UIStackView *mtRow=[UIStackView new];
            mtRow.translatesAutoresizingMaskIntoConstraints=NO;
            mtRow.axis=UILayoutConstraintAxisHorizontal;
            mtRow.alignment=UIStackViewAlignmentFill;
            mtRow.distribution=UIStackViewDistributionFillEqually;
            mtRow.spacing=0;
            [mtRow addArrangedSubview:mt1];
            [mtRow addArrangedSubview:mt2];
            [mtRow addArrangedSubview:mt3];
            // Vertical hairlines between the three columns.
            BOOL mtDark=FMMenuDark();
            for(int i=1;i<3;i++) {
                UIView *mtSep=[UIView new];
                mtSep.translatesAutoresizingMaskIntoConstraints=NO;
                mtSep.backgroundColor=mtDark ? [UIColor colorWithWhite:1.0 alpha:0.12] : [UIColor colorWithWhite:0.0 alpha:0.09];
                [mtRow addSubview:mtSep];
                [NSLayoutConstraint activateConstraints:@[
                    [mtSep.widthAnchor constraintEqualToConstant:1.0/[UIScreen mainScreen].scale],
                    [mtSep.topAnchor constraintEqualToAnchor:mtRow.topAnchor constant:12],
                    [mtSep.bottomAnchor constraintEqualToAnchor:mtRow.bottomAnchor constant:-12]
                ]];
                // Proportional position: centerX at 1/3 and 2/3 of the row width.
                [NSLayoutConstraint constraintWithItem:mtSep
                    attribute:NSLayoutAttributeCenterX relatedBy:NSLayoutRelationEqual
                    toItem:mtRow attribute:NSLayoutAttributeTrailing
                    multiplier:(CGFloat)i/3.0 constant:0].active=YES;
            }
            UIView *mtCard=FMCreateGroupedCard(@[mtRow],16);
            if(mtCard) [s addArrangedSubview:mtCard];
            if(!moduleOn) {
                // 模块关时多任务/应用栏置灰不生效；微珠模块本身保持可点，
                // 否则同排后会被整卡置灰锁死、无法在本页重新打开。
                mt1.alpha=.45;mt1.userInteractionEnabled=NO;
                mt2.alpha=.45;mt2.userInteractionEnabled=NO;
                [self note:@"悬浮球开关当前已关闭：「开启多任务」即使打开也不会生效。先打开右侧「悬浮球开关」再调整。" in:s];
            }
            if(FMHostUI()) {
                [self note:@"关闭悬浮球开关后悬浮球消失、本页会关闭；\n恢复入口：在 LC 列表页双指长按进微珠设置页，重新打开本页再打开此开关。" in:s];
            } else {
                // guest 内不给开关（与搬动前一致）：第三列置灰，只留状态说明。
                mt3.alpha=.45;mt3.userInteractionEnabled=NO;
                [self note:moduleOn?@"悬浮球开关当前已开启（在 LC 本体设置页可关闭/恢复）。"
                                    :@"悬浮球开关当前已关闭，请在 LC 列表页双指长按进微珠设置页，再打开此开关。" in:s];
            }
            [self spacer:s size:14];
            if(!FMHostUI()) [self note:@"多任务需要运行在 LiveContainer 本体：在 LiveContainer 设置里连点版本号 5 次进入开发者模式，开启「Load Tweaks to LiveContainer Itself」。" in:s];
        }
        [self section:@"屏幕与旋转" sub:@"左横屏自适应只在 App 原方向上补左横屏（设备向左转），不压游戏自己的方向；锁定禁右横屏可单独开启，从 App 原方向里剔除右横屏。播放视频时可保持屏幕常亮防息屏。" in:s];
        UIView *sw1=[self switchColumnWithTitle:@"左横屏自适应" key:@"unlockOrientation" defaultValue:YES tag:22];
        UIView *sw2=[self switchColumnWithTitle:@"锁定禁右横屏" key:@"lockBanRightLandscape" defaultValue:NO tag:24];
        UIView *sw3=[self switchColumnWithTitle:@"保持屏幕常亮" key:@"keepScreenAwake" defaultValue:NO tag:23];
        UIStackView *rotRow=[UIStackView new];
        rotRow.translatesAutoresizingMaskIntoConstraints=NO;
        rotRow.axis=UILayoutConstraintAxisHorizontal;
        rotRow.alignment=UIStackViewAlignmentFill;
        rotRow.distribution=UIStackViewDistributionFillEqually;
        rotRow.spacing=0;
        [rotRow addArrangedSubview:sw1];
        [rotRow addArrangedSubview:sw2];
        [rotRow addArrangedSubview:sw3];
        // Vertical hairlines between the three columns.
        BOOL rotDark=FMMenuDark();
        for(int i=1;i<3;i++) {
            UIView *sep=[UIView new];
            sep.translatesAutoresizingMaskIntoConstraints=NO;
            sep.backgroundColor=rotDark ? [UIColor colorWithWhite:1.0 alpha:0.12] : [UIColor colorWithWhite:0.0 alpha:0.09];
            [rotRow addSubview:sep];
            [NSLayoutConstraint activateConstraints:@[
                [sep.widthAnchor constraintEqualToConstant:1.0/[UIScreen mainScreen].scale],
                [sep.topAnchor constraintEqualToAnchor:rotRow.topAnchor constant:12],
                [sep.bottomAnchor constraintEqualToAnchor:rotRow.bottomAnchor constant:-12]
            ]];
            // Proportional position: centerX at 1/3 and 2/3 of the row width.
            [NSLayoutConstraint constraintWithItem:sep
                attribute:NSLayoutAttributeCenterX relatedBy:NSLayoutRelationEqual
                toItem:rotRow attribute:NSLayoutAttributeTrailing
                multiplier:(CGFloat)i/3.0 constant:0].active=YES;
        }
        UIView *rotCard=FMCreateGroupedCard(@[rotRow],16);
        if(rotCard) [s addArrangedSubview:rotCard];
        [self note:@"LiveContainer 右横屏有 BUG：需要避开时单独开锁定禁右横屏，左横屏自适应本身不再禁右横屏。" in:s];
        [self spacer:s size:14];
        [self section:@"后台保活" sub:@"进后台播放无声音频防回收，回前台自动停播且不打断音乐。时长 0 为无限。最小化省电保护在 LC 本体判定：任务关完自动停保活；在 App 内（guest）保活由该 App 进程播放，关掉该 App 即停止。" in:s];
        [self settingSwitch:s title:@"后台保活（无声音频）" key:@"fmKeepAliveEnabled" defaultValue:YES tag:42];
        [self settingSlider:s title:@"保活时长（分钟，0=无限）" key:@"fmKeepAliveMinutes" min:0 max:480 def:60 tag:114];
        [self settingSwitch:s title:@"最小化省电保护" key:@"fmKeepAlivePowerSave" defaultValue:YES tag:43];
        [self spacer:s size:14];
        [self section:@"悬浮球管理" sub:nil in:s];
        // Two rows of two equal-width columns; FillEqually adapts to width.
        UIView *sw4=[self switchColumnWithTitle:@"打开的app置顶" key:@"recentAppsFirst" defaultValue:YES tag:20];
        // 启动时自动打开上次退出或使用的页面（若在 LC 主页退出则停留在主页，在子 App 退出则打开子 App）
        UIView *sw7=[self switchColumnWithTitle:@"启动上次的页面" key:@"autoLaunchLastApp" defaultValue:NO tag:26];
        UIView *swShake=[self switchColumnWithTitle:@"摇一摇隐藏/显示" key:@"fmShakeToggle" defaultValue:YES tag:44];
        UIView *swIdle=[self switchColumnWithTitle:@"闲置时渐渐淡出" key:@"idleFade" defaultValue:YES tag:46];
        UIView *swLandscape=[self switchColumnWithTitle:@"横屏自动隐藏按钮" key:@"fmHideInLandscape" defaultValue:YES tag:41];
        UIView *swHaptic=[self switchColumnWithTitle:@"打开触觉震动感" key:@"haptic" defaultValue:YES tag:1];
        BOOL appDark=FMMenuDark();
        UIColor *appSepColor=appDark ? [UIColor colorWithWhite:1.0 alpha:0.12] : [UIColor colorWithWhite:0.0 alpha:0.09];
        UIView *fadeDelayColumn=nil;
        UIView *secondsPair=[self secondsPairRowWithFadeColumn:&fadeDelayColumn];
        NSMutableArray<UIView *> *appRows=[NSMutableArray array];
        for(NSArray<UIView *> *pair in @[@[sw4,sw7],@[swShake,swLandscape],@[swIdle,swHaptic]]) {
            UIStackView *appRow=[UIStackView new];
            appRow.translatesAutoresizingMaskIntoConstraints=NO;
            appRow.axis=UILayoutConstraintAxisHorizontal;
            appRow.alignment=UIStackViewAlignmentFill;
            appRow.distribution=UIStackViewDistributionFillEqually;
            appRow.spacing=0;
            [appRow addArrangedSubview:pair[0]];
            [appRow addArrangedSubview:pair[1]];
            // Vertical hairline between the two columns.
            UIView *sep=[UIView new];
            sep.translatesAutoresizingMaskIntoConstraints=NO;
            sep.backgroundColor=appSepColor;
            [appRow addSubview:sep];
            [NSLayoutConstraint activateConstraints:@[
                [sep.widthAnchor constraintEqualToConstant:1.0/[UIScreen mainScreen].scale],
                [sep.topAnchor constraintEqualToAnchor:appRow.topAnchor constant:12],
                [sep.bottomAnchor constraintEqualToAnchor:appRow.bottomAnchor constant:-12],
                [sep.centerXAnchor constraintEqualToAnchor:appRow.centerXAnchor]
            ]];
            [appRows addObject:appRow];
        }
        [appRows addObject:secondsPair];
        // Horizontal hairlines between the rows.
        NSMutableArray<UIView *> *cardRows=[NSMutableArray array];
        for(NSUInteger i=0;i<appRows.count;i++) {
            if(i) {
                UIView *rowSep=[UIView new];
                rowSep.translatesAutoresizingMaskIntoConstraints=NO;
                rowSep.backgroundColor=appSepColor;
                [rowSep.heightAnchor constraintEqualToConstant:1.0/[UIScreen mainScreen].scale].active=YES;
                [cardRows addObject:rowSep];
            }
            [cardRows addObject:appRows[i]];
        }
        UIView *appCard=FMCreateGroupedCard(cardRows,16);
        if(appCard) [s addArrangedSubview:appCard];
        [self spacer:s size:14];
        [self settingOrbAppearance:s];
        [self settingSlider:s title:@"微珠透明度" key:@"idleAlpha" min:.20 max:1 def:.72 tag:119];
        (void)FMOrbStyleValue(@"fadedOpacity"); // 先跑旧默认迁移，滑杆回显新默认
        UIView *fadedOpacityCard=[self settingSlider:s title:@"淡化后的透明度" key:@"fadedOpacity" min:.05 max:.6 def:.35 tag:121];
        if(!BoolPref(@"idleFade",YES)) {
            fadeDelayColumn.alpha=.45;fadeDelayColumn.userInteractionEnabled=NO;
            fadedOpacityCard.alpha=.45;fadedOpacityCard.userInteractionEnabled=NO;
            [self note:@"闲置时渐渐淡出已关闭，这两项不生效；打开后可调整。" in:s];
        }
    } else if([category isEqualToString:@"compatibility"]) {
        [self compatibilityPage:s];
    } else if([category isEqualToString:@"apps"]) {
        [self managePage:s];
        [self spacer:s size:20];
        [self perAppPage:s];
    }
}
- (void)observeAppearanceInScene:(UIWindowScene *)scene {
    if(self.appearanceScene==scene) return;
    if(@available(iOS 17.0,*)) {
        if(self.appearanceScene && self.appearanceRegistration)
            [self.appearanceScene unregisterForTraitChanges:self.appearanceRegistration];
        __weak typeof(self) weakSelf=self;
        self.appearanceRegistration=[scene registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
            withHandler:^(id<UITraitEnvironment> environment, UITraitCollection *previous) {
                [weakSelf queueAppearanceRefresh];
            }];
    }
    self.appearanceScene=scene;
    // A new scene may have the same system style but a different inherited UI.
    self.lastSystemStyle=UIUserInterfaceStyleUnspecified;
    self.lastMenuStyle=UIUserInterfaceStyleUnspecified;
}
- (void)queueAppearanceRefresh {
    if(self.appearanceRefreshPending) return;
    self.appearanceRefreshPending=YES;
    __weak typeof(self) weakSelf=self;
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) manager=weakSelf;
        if(!manager) return;
        manager.appearanceRefreshPending=NO;
        [manager refreshSystemAppearance];
    });
}
- (void)refreshSystemAppearance {
    if(!self.window) return;
    FMStyleScene=self.window.windowScene;
    UIUserInterfaceStyle style=FMSystemAppearance();
    UIUserInterfaceStyle renderedStyle=FMSystemAppearance();
    UIUserInterfaceStyle override=FMMenuOverride();
    BOOL changed=style!=self.lastSystemStyle || renderedStyle!=self.lastMenuStyle ||
        self.overlayView.overrideUserInterfaceStyle!=override;
    self.lastSystemStyle=style;
    self.lastMenuStyle=renderedStyle;
    // Never allow the Guest's inherited scene trait to recolor the module.
    // Follow System is pinned explicitly and refreshed on appearance changes.
    self.overlayView.overrideUserInterfaceStyle=override;
    if(self.settingsWindow) {
        changed=changed || self.settingsWindow.overrideUserInterfaceStyle!=override;
        self.settingsWindow.overrideUserInterfaceStyle=override;
    }
    if(!changed) return;
    if(self.settingsWindow) [self updateSettingsContent];
    else [self draw];
    FMLog(@"system-appearance",[NSString stringWithFormat:@"screen=%ld scene=%ld menu=%ld",
        (long)UIScreen.mainScreen.traitCollection.userInterfaceStyle,
        (long)self.window.windowScene.traitCollection.userInterfaceStyle,
        (long)renderedStyle]);
}
- (void)cancelAppearanceCheck {
    self.appearancePollGeneration++;
    self.appearancePollScheduled=NO;
    [self rememberCurrentApp];
}
- (void)scheduleAppearanceCheck {
    if(self.appearancePollScheduled || !self.window || !self.orbitContext ||
       UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) return;
    self.appearancePollScheduled=YES;
    NSUInteger generation=self.appearancePollGeneration;
    UIWindow *expectedWindow=self.window;
    __weak typeof(self) weakSelf=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        typeof(self) manager=weakSelf;
        // Old jobs must never revive a new poll loop after disable or Scene replacement.
        if(!manager || manager.appearancePollGeneration!=generation ||
           manager.window!=expectedWindow || !manager.orbitContext) return;
        manager.appearancePollScheduled=NO;
        if(UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) return;
        [manager refreshSystemAppearance];
        [manager scheduleAppearanceCheck];
    });
}
- (void)detachFromScene {
    _transitionToLandscape=NO;
    _layoutChangePendingDuringPan=NO;
    _isPanning=NO;
    _panOrb=nil;
    // 关模块（orbitWillStop）与 scene 断开都走 detach：tab 轮询一并停，
    // 不再每 0.5s 空转调 presentFirstUseGuideIfNeeded/draw 判定。
    // 换 scene 重装时 installIfPossible 会重新 start（模块开才启动）。
    [self.hostTabPollTimer invalidate];
    self.hostTabPollTimer=nil;
    self.lastHostTabAllowsBead=-1;
    [self.orbUpdateTimer invalidate];
    self.orbUpdateTimer=nil;
    [self invalidatePendingLaunch];
    [self cancelAppearanceCheck];
    if(@available(iOS 17.0,*)) {
        if(self.appearanceScene && self.appearanceRegistration)
            [self.appearanceScene unregisterForTraitChanges:self.appearanceRegistration];
    }
    self.appearanceRegistration=nil;
    self.appearanceScene=nil;
    FMStyleScene=nil;
    UIWindow *settings=self.settingsWindow;
    UIWindow *prior=self.previousKeyWindow;
    BOOL restoreKey=settings.isKeyWindow && prior && !prior.hidden &&
        prior.windowScene==settings.windowScene &&
        settings.windowScene.activationState==UISceneActivationStateForegroundActive;
    [self.orbPreviewHost removeFromSuperview];self.orbPreviewHost=nil;
    self.settingsWindow=nil;
    self.settingsNavigation=nil;
    self.settingsScroll=nil;
    // The next scene/process may create a new manager instance.
    if(self.appsScroll) [self persistAppsScroll];
    self.appsScroll=nil;
    self.appsScrollRestorePending=NO;
    self.previousKeyWindow=nil;
    settings.hidden=YES;
    settings.rootViewController=nil;
    if(restoreKey) [prior makeKeyWindow];
    [self.orbitContext.overlays unmountModule:@"FloatingMenu"];
    self.overlayView=nil;
    self.window=nil;
    self.orb=nil;
    self.panel=nil;
    self.dismissLayer=nil;
    self.isOpen=NO;
}
- (UIView *)switchRowWithTitle:(NSString *)title key:(NSString *)key defaultValue:(BOOL)def tag:(NSInteger)tag {
    UIView *row=[UIView new];
    row.translatesAutoresizingMaskIntoConstraints=NO;
    [row.heightAnchor constraintEqualToConstant:52].active=YES;
    UILabel *l=[self label:title size:15 weight:UIFontWeightMedium];
    l.translatesAutoresizingMaskIntoConstraints=NO;
    l.adjustsFontSizeToFitWidth=YES;
    l.minimumScaleFactor=.79;
    [row addSubview:l];
    UISwitch *sw=[UISwitch new]; sw.on=BoolPref(key,def); sw.tag=tag;
    if(tag==47) sw.on=[[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"];
    if(tag==19) sw.enabled=FMHostUI() && [[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"];
    sw.translatesAutoresizingMaskIntoConstraints=NO;
    sw.onTintColor=FMSwitchGreen();
    [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    [row addSubview:sw];
    [NSLayoutConstraint activateConstraints:@[
        [l.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:16],
        [l.trailingAnchor constraintLessThanOrEqualToAnchor:sw.leadingAnchor constant:-10],
        [l.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16],
        [sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor]
    ]];
    return row;
}
// Side-by-side switch column: title centered on top, switch below,
// so several fit in a single row without squeezing the titles.
- (UIView *)switchColumnWithTitle:(NSString *)title key:(NSString *)key defaultValue:(BOOL)def tag:(NSInteger)tag {
    UIView *col=[UIView new];
    col.translatesAutoresizingMaskIntoConstraints=NO;
    [col.heightAnchor constraintEqualToConstant:84].active=YES;
    UILabel *l=[self label:title size:14 weight:UIFontWeightMedium];
    l.translatesAutoresizingMaskIntoConstraints=NO;
    l.textAlignment=NSTextAlignmentCenter;
    l.adjustsFontSizeToFitWidth=YES;
    l.minimumScaleFactor=.75;
    [col addSubview:l];
    UISwitch *sw=[UISwitch new]; sw.on=BoolPref(key,def); sw.tag=tag;
    if(tag==47) sw.on=[[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"];
    sw.translatesAutoresizingMaskIntoConstraints=NO;
    sw.onTintColor=FMSwitchGreen();
    [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    [col addSubview:sw];
    [NSLayoutConstraint activateConstraints:@[
        [l.leadingAnchor constraintEqualToAnchor:col.leadingAnchor constant:6],
        [l.trailingAnchor constraintEqualToAnchor:col.trailingAnchor constant:-6],
        [l.topAnchor constraintEqualToAnchor:col.topAnchor constant:14],
        [sw.centerXAnchor constraintEqualToAnchor:col.centerXAnchor],
        [sw.topAnchor constraintEqualToAnchor:l.bottomAnchor constant:10]
    ]];
    return col;
}
- (UIView *)settingSwitch:(UIStackView*)s title:(NSString*)title key:(NSString*)key defaultValue:(BOOL)def tag:(NSInteger)tag {
    UIView *row=[self switchRowWithTitle:title key:key defaultValue:def tag:tag];
    UIView *card=FMCreateGroupedCard(@[row],16);
    if(card) [s addArrangedSubview:card];
    return card;
}
// 长按时长 / 闲置多久后淡化点击选秒列（与开关列同高同式）。
- (UIView *)secondsColumnWithTitle:(NSString *)title value:(NSString *)value tag:(NSInteger)tag {
    UIView *col=[UIView new];
    col.translatesAutoresizingMaskIntoConstraints=NO;
    [col.heightAnchor constraintEqualToConstant:84].active=YES;
    UILabel *l=[self label:title size:14 weight:UIFontWeightMedium];
    l.translatesAutoresizingMaskIntoConstraints=NO;
    l.textAlignment=NSTextAlignmentCenter;
    l.adjustsFontSizeToFitWidth=YES;
    l.minimumScaleFactor=.75;
    [col addSubview:l];
    UIButton *button=[UIButton buttonWithType:UIButtonTypeCustom];
    button.tag=tag;
    [button setTitle:[value stringByAppendingString:@"  ▾"] forState:UIControlStateNormal];
    button.titleLabel.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [button setTitleColor:FMThemeColor(FMColorText) forState:UIControlStateNormal];
    button.backgroundColor=FMMenuDark() ? [UIColor colorWithWhite:1.0 alpha:0.12]
                                        : [UIColor colorWithWhite:0.0 alpha:0.06];
    button.layer.cornerRadius=18;
    button.layer.cornerCurve=kCACornerCurveContinuous;
    button.accessibilityLabel=title;
    button.accessibilityValue=value;
    button.translatesAutoresizingMaskIntoConstraints=NO;
    [button addTarget:self action:@selector(secondsPickerTapped:) forControlEvents:UIControlEventTouchUpInside];
    [col addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [l.leadingAnchor constraintEqualToAnchor:col.leadingAnchor constant:6],
        [l.trailingAnchor constraintEqualToAnchor:col.trailingAnchor constant:-6],
        [l.topAnchor constraintEqualToAnchor:col.topAnchor constant:14],
        [button.centerXAnchor constraintEqualToAnchor:col.centerXAnchor],
        [button.topAnchor constraintEqualToAnchor:l.bottomAnchor constant:10],
        [button.widthAnchor constraintEqualToConstant:88],
        [button.heightAnchor constraintEqualToConstant:36]
    ]];
    return col;
}
// 长按时长 / 闲置多久后淡化：悬浮球管理内与开关同款两列卡片，长按默认 1 秒、闲置默认 3 秒。
// 返回闲置列，闲置时淡出化关闭时只置灰该列。
- (UIView *)secondsPairRowWithFadeColumn:(UIView **)fadeColumn {
    UIView *longPress=[self secondsColumnWithTitle:@"长按时长进设置"
        value:FMLongPressSeconds(FMLongPressDuration()) tag:115];
    NSInteger delay=(NSInteger)lround(FMOrbStyleValue(@"fadeDelay"));
    UIView *fadeDelay=[self secondsColumnWithTitle:@"闲置多久后淡化"
        value:[NSString stringWithFormat:@"%ld 秒",(long)delay] tag:120];
    if(fadeColumn) *fadeColumn=fadeDelay;
    UIStackView *row=[UIStackView new];
    row.translatesAutoresizingMaskIntoConstraints=NO;
    row.axis=UILayoutConstraintAxisHorizontal;
    row.alignment=UIStackViewAlignmentFill;
    row.distribution=UIStackViewDistributionFillEqually;
    row.spacing=0;
    [row addArrangedSubview:longPress];
    [row addArrangedSubview:fadeDelay];
    UIView *sep=[UIView new];
    sep.translatesAutoresizingMaskIntoConstraints=NO;
    sep.backgroundColor=FMMenuDark() ? [UIColor colorWithWhite:1.0 alpha:0.12]
                                     : [UIColor colorWithWhite:0.0 alpha:0.09];
    [row addSubview:sep];
    [NSLayoutConstraint activateConstraints:@[
        [sep.widthAnchor constraintEqualToConstant:1.0/[UIScreen mainScreen].scale],
        [sep.topAnchor constraintEqualToAnchor:row.topAnchor constant:12],
        [sep.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-12],
        [sep.centerXAnchor constraintEqualToAnchor:row.centerXAnchor]
    ]];
    return row;
}
- (void)secondsPickerTapped:(UIButton *)button {
    // 115 长按时长 / 120 闲置淡化 / 125 小圆点闪烁 / 126 悬浮球大小
    UIViewController *presenter=self.settingsNavigation.topViewController ?: self.window.rootViewController;
    if(!presenter || presenter.presentedViewController) return;
    NSString *title=@{@(115):@"长按时长进设置",@(120):@"闲置多久后淡化",
                      @(125):@"小圆点闪烁",@(126):@"悬浮球大小"}[@(button.tag)];
    if(!title) return;
    LCATGlassAlertController *alert=[LCATGlassAlertController
        alertControllerWithTitle:title
        message:nil preferredStyle:LCATGlassAlertStyleActionSheet];
    __weak typeof(self) weakSelf=self;
    __weak UIButton *weakButton=button;
    NSMutableArray<NSNumber *> *options=[NSMutableArray array];
    if(button.tag==115) [options addObjectsFromArray:FMLongPressOptions()];
    else if(button.tag==120) { for(NSInteger i=1;i<=6;i++) [options addObject:@(i)]; }
    else if(button.tag==125) { for(NSInteger i=1;i<=6;i++) [options addObject:@(i*.5)]; }
    else [options addObjectsFromArray:@[@36,@48,@72]];
    for(NSNumber *option in options) {
        CGFloat value=option.doubleValue;
        NSString *text=button.tag==115?FMLongPressSeconds(value)
            :button.tag==125?[NSString stringWithFormat:@"%.1f 秒",value]
            :button.tag==126?[NSString stringWithFormat:@"%ld",(long)lround(value)]
            :[NSString stringWithFormat:@"%ld 秒",(long)lround(value)];
        BOOL current=button.tag==115?fabs(FMLongPressDuration()-value)<.001
            :button.tag==120?(NSInteger)lround(FMOrbStyleValue(@"fadeDelay"))==(NSInteger)lround(value)
            :button.tag==125?fabs(FMOrbBlinkInterval()-value)<.001
            :fabs(FMOrbDiameter()-value)<.001;
        [alert addAction:[LCATGlassAlertAction
            actionWithTitle:current?[text stringByAppendingString:@"  ✓"]:text
            style:LCATGlassAlertActionStyleDefault
            handler:^(LCATGlassAlertAction *action) {
                typeof(self) manager=weakSelf;
                if(!manager) return;
                if(button.tag==115) {
                    SetPref(@"fmLongPressDuration",@(value));
                    [manager draw]; // 重建微珠使长按时长立即生效
                } else if(button.tag==120) {
                    SetPref(@"fadeDelay",@(value));
                    [manager scheduleOrbFade];
                } else if(button.tag==125) {
                    SetPref(@"fmOrbBlinkInterval",@(value));
                    [manager refreshOrbPreview];
                } else {
                    SetPref(@"orbScale",@(value/54.0));
                    [manager refreshOrbPreview];
                    [manager draw];
                }
                [weakButton setTitle:[text stringByAppendingString:@"  ▾"]
                            forState:UIControlStateNormal];
                weakButton.accessibilityValue=text;
            }]];
    }
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"取消"
        style:LCATGlassAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

// 小圆点闪烁（0.5–3.0 秒，默认 1.5）/ 悬浮球大小（36/48/72，默认 72）
// 两列并排、与长按时长同款点击弹出选择；小圆点颜色整行。共用原偏好键。
- (UIView *)settingOrbAppearance:(UIStackView *)s {
    UIView *blinkRow=[self secondsColumnWithTitle:@"小圆点闪烁"
        value:[NSString stringWithFormat:@"%.1f 秒",FMOrbBlinkInterval()] tag:125];
    UIView *sizeRow=[self secondsColumnWithTitle:@"悬浮球大小"
        value:[NSString stringWithFormat:@"%ld",(long)lround(FMOrbDiameter())] tag:126];
    UIView *colorRow=[UIView new];
    colorRow.translatesAutoresizingMaskIntoConstraints=NO;
    [colorRow.heightAnchor constraintEqualToConstant:62].active=YES;
    UILabel *colorName=[self label:@"小圆点颜色" size:13 weight:UIFontWeightMedium];
    colorName.translatesAutoresizingMaskIntoConstraints=NO;
    [colorRow addSubview:colorName];
    UIStackView *dots=[UIStackView new];
    dots.translatesAutoresizingMaskIntoConstraints=NO;
    dots.axis=UILayoutConstraintAxisHorizontal;
    dots.alignment=UIStackViewAlignmentCenter;
    dots.distribution=UIStackViewDistributionEqualSpacing;
    [colorRow addSubview:dots];
    NSArray<NSString *> *names=@[@"白色",@"黑色",@"蓝色",@"绿色",@"橙色",@"红色",@"紫色"];
    NSInteger selected=FMOrbColorIndex();
    for(NSInteger i=0;i<7;i++) {
        UIButton *dot=[UIButton buttonWithType:UIButtonTypeCustom];
        dot.tag=2100+i;
        dot.backgroundColor=FMOrbColors()[i];
        dot.layer.cornerRadius=11;
        dot.layer.borderWidth=i==selected?2.5:.8;
        dot.layer.borderColor=(i==selected?FMThemeColor(FMColorText)
            :[FMThemeColor(FMColorSecondary) colorWithAlphaComponent:.45]).CGColor;
        dot.accessibilityLabel=names[i];
        dot.translatesAutoresizingMaskIntoConstraints=NO;
        [dot.widthAnchor constraintEqualToConstant:22].active=YES;
        [dot.heightAnchor constraintEqualToConstant:22].active=YES;
        [dot addTarget:self action:@selector(orbColorTapped:) forControlEvents:UIControlEventTouchUpInside];
        [dots addArrangedSubview:dot];
    }
    [NSLayoutConstraint activateConstraints:@[
        [colorName.leadingAnchor constraintEqualToAnchor:colorRow.leadingAnchor constant:13],
        [colorName.topAnchor constraintEqualToAnchor:colorRow.topAnchor constant:10],
        [dots.leadingAnchor constraintEqualToAnchor:colorRow.leadingAnchor constant:13],
        [dots.trailingAnchor constraintEqualToAnchor:colorRow.trailingAnchor constant:-13],
        [dots.topAnchor constraintEqualToAnchor:colorName.bottomAnchor constant:6],
        [dots.heightAnchor constraintEqualToConstant:22]
    ]];
    UIStackView *pair=[UIStackView new];
    pair.translatesAutoresizingMaskIntoConstraints=NO;
    pair.axis=UILayoutConstraintAxisHorizontal;
    pair.alignment=UIStackViewAlignmentFill;
    pair.distribution=UIStackViewDistributionFillEqually;
    pair.spacing=0;
    [pair addArrangedSubview:blinkRow];
    [pair addArrangedSubview:sizeRow];
    UIView *sep=[UIView new];
    sep.translatesAutoresizingMaskIntoConstraints=NO;
    sep.backgroundColor=FMMenuDark() ? [UIColor colorWithWhite:1.0 alpha:0.12]
                                     : [UIColor colorWithWhite:0.0 alpha:0.09];
    [pair addSubview:sep];
    [NSLayoutConstraint activateConstraints:@[
        [sep.widthAnchor constraintEqualToConstant:1.0/[UIScreen mainScreen].scale],
        [sep.topAnchor constraintEqualToAnchor:pair.topAnchor constant:12],
        [sep.bottomAnchor constraintEqualToAnchor:pair.bottomAnchor constant:-12],
        [sep.centerXAnchor constraintEqualToAnchor:pair.centerXAnchor]
    ]];
    UIView *card=FMCreateGroupedCard(@[pair,colorRow],16);
    if(card) [s addArrangedSubview:card];
    return nil;
}
- (void)orbColorTapped:(UIButton *)dot {
    NSInteger index=dot.tag-2100;
    if(index<0||index>6) return;
    SetPref(@"fmOrbColor",@(index));
    for(UIView *view in dot.superview.subviews) {
        if(![view isKindOfClass:UIButton.class]) continue;
        BOOL selected=view.tag==dot.tag;
        view.layer.borderWidth=selected?2.5:.8;
        view.layer.borderColor=(selected?FMThemeColor(FMColorText)
            :[FMThemeColor(FMColorSecondary) colorWithAlphaComponent:.45]).CGColor;
    }
    [self refreshOrbPreview];
}
- (UIView *)settingSlider:(UIStackView*)s title:(NSString*)title key:(NSString*)key min:(float)min max:(float)max def:(float)def tag:(NSInteger)tag {
    // 标题左、当前数值右、滑杆下：保活时长/透明度等都回显数值。
    UIView *row=[UIView new];
    row.translatesAutoresizingMaskIntoConstraints=NO;
    [row.heightAnchor constraintEqualToConstant:62].active=YES;
    UILabel *l=[self label:title size:14 weight:UIFontWeightMedium];
    l.translatesAutoresizingMaskIntoConstraints=NO;
    [row addSubview:l];
    UILabel *val=[self label:@"" size:12 weight:UIFontWeightMedium];
    val.tag=tag+1000;
    val.textAlignment=NSTextAlignmentRight;
    val.textColor=FMThemeColor(FMColorSecondary);
    val.translatesAutoresizingMaskIntoConstraints=NO;
    [val setContentHuggingPriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
    [val setContentCompressionResistancePriority:1000 forAxis:UILayoutConstraintAxisHorizontal];
    [row addSubview:val];
    UISlider *slider=[UISlider new];slider.minimumValue=min;slider.maximumValue=max;
    slider.value=Clamp(FloatPref(key,def),min,max);slider.tag=tag;
    slider.accessibilityLabel=title;
    slider.tintColor=FMAccent();
    slider.translatesAutoresizingMaskIntoConstraints=NO;
    [slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [row addSubview:slider];
    [NSLayoutConstraint activateConstraints:@[
        [l.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:16],
        [l.topAnchor constraintEqualToAnchor:row.topAnchor constant:10],
        [val.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16],
        [val.firstBaselineAnchor constraintEqualToAnchor:l.firstBaselineAnchor],
        [val.leadingAnchor constraintGreaterThanOrEqualToAnchor:l.trailingAnchor constant:8],
        [slider.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:16],
        [slider.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-16],
        [slider.topAnchor constraintEqualToAnchor:l.bottomAnchor constant:6]
    ]];
    val.text=[self sliderValueText:tag value:slider.value];
    UIView *card=FMCreateGroupedCard(@[row],16);
    if(card) [s addArrangedSubview:card];
    return card;
}
- (NSString *)sliderValueText:(NSInteger)tag value:(CGFloat)value {
    if(tag==114) { // 保活时长（分钟）
        NSInteger minutes=(NSInteger)lround(Clamp(value,0,480));
        return minutes<=0?@"无限":[NSString stringWithFormat:@"%ld 分钟",(long)minutes];
    }
    if(tag==12 || tag==119 || tag==121) // 透明度 / 淡化后的透明度
        return [NSString stringWithFormat:@"%d%%",(int)lround(Clamp(value,0,1)*100)];
    return [NSString stringWithFormat:@"%.2f",value];
}
- (void)note:(NSString *)text in:(UIStackView *)stack {
    UILabel *description=[self label:text size:12 weight:UIFontWeightRegular];
    description.textColor=FMThemeColor(FMColorSecondary);
    [stack addArrangedSubview:description];
}
- (void)section:(NSString *)title sub:(NSString *)sub in:(UIStackView *)stack {
    UILabel *heading=[self label:title size:13 weight:UIFontWeightSemibold];
    heading.textColor=FMThemeColor(FMColorSecondary);
    [stack addArrangedSubview:heading];
    if(sub.length) [self note:sub in:stack];
}
- (void)settingsPage:(UIStackView*)s {
    // 打开的app置顶 / 触觉震动只在悬浮球管理保留一处，避免重复开关。

    [self managePage:s];
    [self spacer:s size:10];
    [self perAppPage:s];
}
static UIImage *FMCreateConfettiImage(UIColor *color, CGSize size) {
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, size.width, size.height) cornerRadius:2.0];
    [color setFill];
    [path fill];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

typedef NS_ENUM(NSInteger, FMSnowflakeStyle) {
    FMSnowflakeStyleDendritic = 0, // 经典多分支六角雪花
    FMSnowflakeStyleStellar   = 1, // 尖锐六芒星冰晶
    FMSnowflakeStyleSparkle   = 2, // 四角十字闪烁星芒
    FMSnowflakeStyleSoftDot   = 3  // 柔光微粒雪球
};

static UIImage *FMCreateWinterSnowImage(FMSnowflakeStyle style) {
    if(style == FMSnowflakeStyleDendritic) {
        CGSize size = CGSizeMake(44, 44);
        UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
        CGContextRef ctx = UIGraphicsGetCurrentContext();
        CGContextSetStrokeColorWithColor(ctx, [UIColor whiteColor].CGColor);
        CGContextSetLineWidth(ctx, 1.2);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGPoint center = CGPointMake(22, 22);
        CGFloat radius = 19;
        for(int i = 0; i < 6; i++) {
            CGFloat angle = i * M_PI / 3.0;
            CGFloat cosA = cos(angle), sinA = sin(angle);
            CGFloat endX = center.x + radius * cosA;
            CGFloat endY = center.y + radius * sinA;
            CGContextMoveToPoint(ctx, center.x, center.y);
            CGContextAddLineToPoint(ctx, endX, endY);
            
            // 外分支
            CGFloat d1 = 12.4;
            CGFloat bx1 = center.x + d1 * cosA, by1 = center.y + d1 * sinA;
            CGFloat a1_1 = angle + M_PI / 3.6, a1_2 = angle - M_PI / 3.6;
            CGFloat l1 = 5.5;
            CGContextMoveToPoint(ctx, bx1, by1);
            CGContextAddLineToPoint(ctx, bx1 + l1 * cos(a1_1), by1 + l1 * sin(a1_1));
            CGContextMoveToPoint(ctx, bx1, by1);
            CGContextAddLineToPoint(ctx, bx1 + l1 * cos(a1_2), by1 + l1 * sin(a1_2));
            
            // 内分支
            CGFloat d2 = 7.0;
            CGFloat bx2 = center.x + d2 * cosA, by2 = center.y + d2 * sinA;
            CGFloat l2 = 3.8;
            CGContextMoveToPoint(ctx, bx2, by2);
            CGContextAddLineToPoint(ctx, bx2 + l2 * cos(a1_1), by2 + l2 * sin(a1_1));
            CGContextMoveToPoint(ctx, bx2, by2);
            CGContextAddLineToPoint(ctx, bx2 + l2 * cos(a1_2), by2 + l2 * sin(a1_2));
        }
        CGContextStrokePath(ctx);
        UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        return img;
    } else if(style == FMSnowflakeStyleStellar) {
        CGSize size = CGSizeMake(40, 40);
        UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
        CGContextRef ctx = UIGraphicsGetCurrentContext();
        CGContextSetStrokeColorWithColor(ctx, [UIColor whiteColor].CGColor);
        CGContextSetLineWidth(ctx, 1.1);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGPoint center = CGPointMake(20, 20);
        for(int i = 0; i < 6; i++) {
            CGFloat angle = i * M_PI / 3.0;
            CGContextMoveToPoint(ctx, center.x, center.y);
            CGContextAddLineToPoint(ctx, center.x + 18 * cos(angle), center.y + 18 * sin(angle));
            
            CGFloat d = 10.0;
            CGFloat bx = center.x + d * cos(angle), by = center.y + d * sin(angle);
            CGFloat a1 = angle + M_PI / 3.0, a2 = angle - M_PI / 3.0;
            CGFloat l = 4.0;
            CGContextMoveToPoint(ctx, bx, by);
            CGContextAddLineToPoint(ctx, bx + l * cos(a1), by + l * sin(a1));
            CGContextMoveToPoint(ctx, bx, by);
            CGContextAddLineToPoint(ctx, bx + l * cos(a2), by + l * sin(a2));
        }
        CGContextStrokePath(ctx);
        UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        return img;
    } else if(style == FMSnowflakeStyleSparkle) {
        CGSize size = CGSizeMake(32, 32);
        UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
        CGContextRef ctx = UIGraphicsGetCurrentContext();
        CGContextSetFillColorWithColor(ctx, [UIColor whiteColor].CGColor);
        CGPoint center = CGPointMake(16, 16);
        UIBezierPath *star = [UIBezierPath bezierPath];
        [star moveToPoint:CGPointMake(center.x, center.y - 14)];
        [star addQuadCurveToPoint:CGPointMake(center.x + 14, center.y) controlPoint:CGPointMake(center.x + 2, center.y - 2)];
        [star addQuadCurveToPoint:CGPointMake(center.x, center.y + 14) controlPoint:CGPointMake(center.x + 2, center.y + 2)];
        [star addQuadCurveToPoint:CGPointMake(center.x - 14, center.y) controlPoint:CGPointMake(center.x - 2, center.y + 2)];
        [star addQuadCurveToPoint:CGPointMake(center.x, center.y - 14) controlPoint:CGPointMake(center.x - 2, center.y - 2)];
        [star closePath];
        [star fill];
        UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        return img;
    } else { // SoftDot
        CGSize size = CGSizeMake(20, 20);
        UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
        CGContextRef ctx = UIGraphicsGetCurrentContext();
        CGPoint center = CGPointMake(10, 10);
        CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
        CGFloat locations[] = {0.0, 0.40, 1.0};
        NSArray *colorsArr = @[
            (id)[UIColor colorWithWhite:1.0 alpha:1.0].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.60].CGColor,
            (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor
        ];
        CGGradientRef gradient = CGGradientCreateWithColors(colorSpace, (__bridge CFArrayRef)colorsArr, locations);
        CGContextDrawRadialGradient(ctx, gradient, center, 0, center, 9, kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(colorSpace);
        UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        return img;
    }
}

- (void)triggerEasterEggConfetti {
    UIWindow *window = self.settingsWindow;
    if(!window) return;
    CAEmitterLayer *confetti = [CAEmitterLayer layer];
    confetti.emitterPosition = CGPointMake(window.bounds.size.width * 0.5, -20);
    confetti.emitterShape = kCAEmitterLayerLine;
    confetti.emitterSize = CGSizeMake(window.bounds.size.width, 1);
    NSArray<UIColor *> *colors = @[
        [UIColor colorWithRed:255/255.0 green:45/255.0 blue:85/255.0 alpha:1.0],
        [UIColor colorWithRed:175/255.0 green:82/255.0 blue:222/255.0 alpha:1.0],
        [UIColor colorWithRed:10/255.0 green:132/255.0 blue:255/255.0 alpha:1.0],
        [UIColor colorWithRed:255/255.0 green:204/255.0 blue:0/255.0 alpha:1.0],
        [UIColor colorWithRed:52/255.0 green:199/255.0 blue:89/255.0 alpha:1.0],
        [UIColor colorWithRed:255/255.0 green:149/255.0 blue:0/255.0 alpha:1.0],
        [UIColor colorWithRed:88/255.0 green:86/255.0 blue:214/255.0 alpha:1.0]
    ];
    NSMutableArray<CAEmitterCell *> *cells = [NSMutableArray array];
    for(UIColor *color in colors) {
        CAEmitterCell *cell = [CAEmitterCell emitterCell];
        cell.contents = (__bridge id)FMCreateConfettiImage(color, CGSizeMake(12, 6)).CGImage;
        cell.birthRate = 20;
        cell.lifetime = 4.5;
        cell.lifetimeRange = 1.0;
        cell.velocity = 220;
        cell.velocityRange = 80;
        cell.yAcceleration = 260;
        cell.emissionLongitude = (CGFloat)M_PI_2;
        cell.emissionRange = (CGFloat)M_PI_4;
        cell.spin = 3.5;
        cell.spinRange = 6.0;
        cell.scale = 0.85;
        cell.scaleRange = 0.35;
        [cells addObject:cell];
    }
    confetti.emitterCells = cells;
    confetti.zPosition = 1000;
    [window.layer addSublayer:confetti];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        confetti.birthRate = 0;
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [confetti removeFromSuperlayer];
    });
}

- (void)updateEasterEggSnowEffect {
    BOOL enabled = BoolPref(@"easterEggIOSTheme", NO) && self.settingsWindow != nil;
    if(!enabled) {
        [self stopEasterEggSnowEffect];
        return;
    }
    BOOL dark = FMMenuDark();
    // 柔和灵动半透明，绝不遮挡文字，呈现自然通透空气感
    CGFloat alpha = dark ? 0.60 : 0.45;
    
    // 梦幻冬日彩虹调色板 (Rainbow / Multicolor)
    UIColor *cPink   = [UIColor colorWithRed:255/255.0 green:85/255.0  blue:155/255.0 alpha:alpha];
    UIColor *cViolet = [UIColor colorWithRed:180/255.0 green:90/255.0  blue:245/255.0 alpha:alpha];
    UIColor *cBlue   = [UIColor colorWithRed:75/255.0  green:185/255.0 blue:255/255.0 alpha:alpha];
    UIColor *cGold   = [UIColor colorWithRed:255/255.0 green:205/255.0 blue:40/255.0  alpha:alpha];
    UIColor *cMint   = [UIColor colorWithRed:60/255.0  green:220/255.0 blue:140/255.0 alpha:alpha];
    UIColor *cCyan   = [UIColor colorWithRed:30/255.0  green:215/255.0 blue:235/255.0 alpha:alpha];
    UIColor *cWhite  = [UIColor colorWithWhite:1.0 alpha:dark ? 0.75 : 0.55];
    
    NSArray<UIColor *> *allColors = @[cPink, cViolet, cBlue, cGold, cMint, cCyan, cWhite];

    if(!self.snowEmitterLayer && self.settingsWindow) {
        CAEmitterLayer *snow = [CAEmitterLayer layer];
        // 关键：将时间轴向前预热 3.5 秒，让粒子在图层刚展示的第 0 毫秒就已经铺满整个屏幕上方与空中，进门即见漫天飘雪，无需等待下落
        snow.beginTime = CACurrentMediaTime() - 3.5;
        CGRect b = self.settingsWindow.bounds;
        snow.emitterPosition = CGPointMake(b.size.width * 0.5, -20);
        snow.emitterShape = kCAEmitterLayerLine;
        snow.emitterSize = CGSizeMake(b.size.width * 1.35, 1);
        
        CGImageRef dendImg  = FMCreateWinterSnowImage(FMSnowflakeStyleDendritic).CGImage;
        CGImageRef starImg  = FMCreateWinterSnowImage(FMSnowflakeStyleStellar).CGImage;
        CGImageRef sparkImg = FMCreateWinterSnowImage(FMSnowflakeStyleSparkle).CGImage;
        CGImageRef dotImg   = FMCreateWinterSnowImage(FMSnowflakeStyleSoftDot).CGImage;
        
        NSMutableArray<CAEmitterCell *> *cells = [NSMutableArray array];
        
        // 1. 小巧精致多枝雪花 (Dendritic - 细微精巧六角冰花，直径约 12~18pt)
        NSArray<UIColor *> *dendColors = @[cPink, cBlue, cViolet, cWhite];
        for(NSUInteger i = 0; i < dendColors.count; i++) {
            CAEmitterCell *cell = [CAEmitterCell emitterCell];
            cell.contents = (__bridge id)dendImg;
            cell.color = dendColors[i].CGColor;
            cell.birthRate = 0.8;
            cell.lifetime = 14.0;
            cell.velocity = 38 + i * 5;
            cell.velocityRange = 16;
            cell.yAcceleration = 13;
            cell.xAcceleration = ((i % 2 == 0) ? 1 : -1) * 2.4;
            cell.emissionLongitude = (CGFloat)M_PI_2;
            cell.emissionRange = (CGFloat)(M_PI / 9.0);
            cell.spin = 0.5 + i * 0.2;
            cell.spinRange = 1.0;
            cell.scale = 0.32;
            cell.scaleRange = 0.08; // 0.24 ~ 0.40 精巧细致，绝不巨大
            [cells addObject:cell];
        }
        
        // 2. 六角晶体雪花 (Stellar Crystals - 直径约 10~15pt)
        NSArray<UIColor *> *starColors = @[cGold, cCyan, cMint, cPink];
        for(NSUInteger i = 0; i < starColors.count; i++) {
            CAEmitterCell *cell = [CAEmitterCell emitterCell];
            cell.contents = (__bridge id)starImg;
            cell.color = starColors[i].CGColor;
            cell.birthRate = 1.0;
            cell.lifetime = 13.0;
            cell.velocity = 44 + i * 5;
            cell.velocityRange = 18;
            cell.yAcceleration = 15;
            cell.xAcceleration = ((i % 2 == 0) ? -1 : 1) * 3.0;
            cell.emissionLongitude = (CGFloat)M_PI_2;
            cell.emissionRange = (CGFloat)(M_PI / 8.0);
            cell.spin = 0.7 + i * 0.2;
            cell.spinRange = 1.2;
            cell.scale = 0.28;
            cell.scaleRange = 0.07; // 0.21 ~ 0.35
            [cells addObject:cell];
        }
        
        // 3. 四角闪烁星芒 (Sparkle Stars ✨ - 直径约 8~12pt，轻盈闪动)
        NSArray<UIColor *> *sparkColors = @[cGold, cWhite, cBlue, cViolet];
        for(NSUInteger i = 0; i < sparkColors.count; i++) {
            CAEmitterCell *cell = [CAEmitterCell emitterCell];
            cell.contents = (__bridge id)sparkImg;
            cell.color = sparkColors[i].CGColor;
            cell.birthRate = 1.2;
            cell.lifetime = 12.0;
            cell.velocity = 40 + i * 6;
            cell.velocityRange = 20;
            cell.yAcceleration = 14;
            cell.xAcceleration = ((i % 2 == 0) ? 1 : -1) * 2.4;
            cell.emissionLongitude = (CGFloat)M_PI_2;
            cell.emissionRange = (CGFloat)(M_PI / 7.0);
            cell.spin = 1.0;
            cell.spinRange = 1.8;
            cell.scale = 0.22;
            cell.scaleRange = 0.06; // 0.16 ~ 0.28 璀璨灵动
            [cells addObject:cell];
        }
        
        // 4. 柔光雪尘点 (Soft Glowing Snow Dots ⚪ - 直径约 4~8pt)
        NSArray<UIColor *> *dotColors = @[cWhite, cPink, cBlue];
        for(NSUInteger i = 0; i < dotColors.count; i++) {
            CAEmitterCell *cell = [CAEmitterCell emitterCell];
            cell.contents = (__bridge id)dotImg;
            cell.color = dotColors[i].CGColor;
            cell.birthRate = 2.2;
            cell.lifetime = 11.0;
            cell.velocity = 30 + i * 5;
            cell.velocityRange = 15;
            cell.yAcceleration = 11;
            cell.xAcceleration = ((i % 2 == 0) ? -1 : 1) * 2.0;
            cell.emissionLongitude = (CGFloat)M_PI_2;
            cell.emissionRange = (CGFloat)(M_PI / 6.0);
            cell.scale = 0.25;
            cell.scaleRange = 0.10; // 柔和微尘
            [cells addObject:cell];
        }
        
        snow.emitterCells = cells;
        snow.zPosition = 998;
        [self.settingsWindow.layer addSublayer:snow];
        self.snowEmitterLayer = snow;
    } else if(self.snowEmitterLayer && self.settingsWindow) {
        CGRect b = self.settingsWindow.bounds;
        self.snowEmitterLayer.emitterPosition = CGPointMake(b.size.width * 0.5, -20);
        self.snowEmitterLayer.emitterSize = CGSizeMake(b.size.width * 1.35, 1);
        for(NSUInteger i = 0; i < self.snowEmitterLayer.emitterCells.count; i++) {
            UIColor *c = allColors[i % allColors.count];
            self.snowEmitterLayer.emitterCells[i].color = c.CGColor;
        }
    }
}

- (void)stopEasterEggSnowEffect {
    if(self.snowEmitterLayer) {
        [self.snowEmitterLayer removeFromSuperlayer];
        self.snowEmitterLayer = nil;
    }
}

// Style preferences back to their defaults.
- (void)resetDockSettings {
    for(NSDictionary *option in FMOrbStyleOptions()) SetPref(option[@"key"],option[@"default"]);
    SetPref(@"fmFadeDelayDefaultRevision",@2); // 恢复默认写 3 秒/35%，迁移标记一并落盘
    SetPref(@"fmFadedOpacityDefaultRevision",@1);
    SetPref(@"orbScale",@(72.0/54.0));
    SetPref(@"fmOrbBlinkInterval",@1.5);SetPref(@"fmOrbColor",@5);
    SetPref(@"idleAlpha",@(.72));SetPref(@"idleFade",@YES);
    // 无入口旧样式键只清理不写回（与启动迁移同一清单）。
    for(NSString *key in @[@"compactMode",@"panelScale",@"iconFrame",
        @"roundedTop",@"previewFollowsMode",@"glassTint",@"clearGlass",
        @"menuExtension",@"menuCornerRadius",@"menuCurveSoftness",
        @"menuCompactIconSize",@"menuListIconSize",@"menuTopPadding",
        @"orbSnapDuration",@"orbSnapDamping",@"autoFade",@"preferDarkIcons",
        @"autoSyncSharedTweaks",@"orbWidth"])
        [HostDefaults() removeObjectForKey:Pref(key)];
}

- (void)pinApp:(UIControl *)button {
    NSDictionary *app=objc_getAssociatedObject(button,@selector(pinApp:));
    NSString *path=FMAppKey(app);
    if(!path.length) return;
    NSMutableArray *pins=[[self favorites] mutableCopy];
    if([pins containsObject:path] || [pins containsObject:app[@"path"]]) {
        [pins removeObject:path];[pins removeObject:app[@"path"]];
    }
    else {
        if(pins.count>=4) {
            [self showMessage:@"常用应用已满" details:@"最多固定 4 个应用，请先取消一个固定项。"];
            return;
        }
        [pins addObject:path];
    }
    SetPref(@"favoritePaths",pins);
    [self refreshUI];
}
- (void)removeFavorite:(UIControl *)button {
    NSString *key=objc_getAssociatedObject(button,@selector(removeFavorite:));
    if(!key.length) return;
    NSMutableArray *pins=[[self favorites] mutableCopy];
    if(![pins containsObject:key]) return;
    [pins removeObject:key];
    SetPref(@"favoritePaths",pins);
    [self refreshUI];
}
- (void)sortDrag:(UILongPressGestureRecognizer *)gesture {
    if(!self.manageRows.count) return;
    UIView *sourceRow=gesture.view;
    NSDictionary *app=objc_getAssociatedObject(sourceRow,@selector(sortDrag:));
    if(!app || ![sourceRow.superview isKindOfClass:UIStackView.class]) return;
    UIStackView *group=(UIStackView *)sourceRow.superview;
    NSMutableDictionary *state=objc_getAssociatedObject(gesture,@selector(sortDrag:));
    CGPoint finger=[gesture locationInView:group];
    if(gesture.state==UIGestureRecognizerStateBegan) {
        [group layoutIfNeeded];
        NSUInteger original=[group.arrangedSubviews indexOfObjectIdenticalTo:sourceRow];
        if(original==NSNotFound) return;
        UIView *lifted=[sourceRow snapshotViewAfterScreenUpdates:NO];
        if(!lifted) {
            // Detached/transitioning UIKit views can return nil here. Draw
            // the row into an image so the drag still has a lifted surface.
            UIGraphicsImageRenderer *renderer=[[UIGraphicsImageRenderer alloc]
                initWithSize:sourceRow.bounds.size];
            UIImage *snapshot=[renderer imageWithActions:^(UIGraphicsImageRendererContext *context){
                [sourceRow.layer renderInContext:context.CGContext];
            }];
            lifted=[[UIImageView alloc] initWithImage:snapshot];
        }
        lifted.frame=sourceRow.frame;
        lifted.userInteractionEnabled=NO;
        lifted.layer.cornerRadius=13;
        lifted.layer.masksToBounds=NO;
        lifted.layer.shadowColor=UIColor.blackColor.CGColor;
        lifted.layer.shadowOpacity=.20;
        lifted.layer.shadowRadius=11;
        lifted.layer.shadowOffset=CGSizeMake(0,5);
        // Keep the original arranged row in the stack as a real 68pt slot.
        // Only its contents are hidden: moving that slot makes neighbors
        // animate away and leaves a clearly visible destination vacancy.
        for(UIView *child in sourceRow.subviews) child.alpha=0;
        sourceRow.backgroundColor=[FMAccent() colorWithAlphaComponent:.095];
        sourceRow.layer.cornerRadius=12;
        sourceRow.layer.borderWidth=.9;
        sourceRow.layer.borderColor=[FMAccent() colorWithAlphaComponent:.36].CGColor;
        [group addSubview:lifted];
        [group bringSubviewToFront:lifted];
        state=[@{@"group":group,@"lifted":lifted,
                 @"startY":@(finger.y),@"centerY":@(CGRectGetMidY(sourceRow.frame)),
                 @"original":@(original),@"index":@(original)} mutableCopy];
        objc_setAssociatedObject(gesture,@selector(sortDrag:),state,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        FMHaptic(UIImpactFeedbackStyleLight,.40);
        FMLog(@"menu-reorder-start",FMAppKey(app));
    } else if(gesture.state==UIGestureRecognizerStateChanged && state) {
        UIView *lifted=state[@"lifted"];
        CGFloat y=[state[@"centerY"] doubleValue]+finger.y-[state[@"startY"] doubleValue];
        lifted.center=CGPointMake(CGRectGetMidX(sourceRow.frame),y);
        // Compute insertion against real, untransformed row frames, rather
        // than against the floating snapshot. The vacancy travels live.
        NSUInteger destination=0;
        for(UIView *row in group.arrangedSubviews) {
            if(row==sourceRow) continue;
            if(y>CGRectGetMidY(row.frame)) destination++;
        }
        if(destination!=[state[@"index"] unsignedIntegerValue]) {
            [group layoutIfNeeded];
            [group insertArrangedSubview:sourceRow atIndex:destination];
            state[@"index"]=@(destination);
            [UIView animateWithDuration:.23 delay:0
                options:UIViewAnimationOptionBeginFromCurrentState|UIViewAnimationOptionCurveEaseInOut
                animations:^{ [group layoutIfNeeded]; }
                completion:nil];
            // A subtle tick signals the slot has moved, not every frame.
            FMHaptic(UIImpactFeedbackStyleLight,.22);
        }
    } else if(gesture.state==UIGestureRecognizerStateEnded ||
              gesture.state==UIGestureRecognizerStateCancelled ||
              gesture.state==UIGestureRecognizerStateFailed) {
        BOOL cancelled=gesture.state!=UIGestureRecognizerStateEnded;
        NSArray *items=[self orderedAppsForMenuWithRecent:NO];
        NSUInteger from=[items indexOfObject:app];
        NSUInteger destination=from;
        if(state) {
            NSUInteger index=[state[@"index"] unsignedIntegerValue];
            destination=cancelled?[state[@"original"] unsignedIntegerValue]:index;
            if(cancelled && destination!=index) {
                [group layoutIfNeeded];
                [group insertArrangedSubview:sourceRow atIndex:destination];
                [UIView animateWithDuration:.20 delay:0
                    options:UIViewAnimationOptionBeginFromCurrentState
                    animations:^{ [group layoutIfNeeded]; } completion:nil];
            }
        } else if(!cancelled) {
            // Also support interruption/recovery if a recognizer has no
            // matching Began callback; never leave the app unmovable.
            UIView *surface=self.settingsNavigation.topViewController.view ?: self.panel;
            if(!surface) return;
            CGPoint location=[gesture locationInView:surface];
            NSUInteger insertion=0;
            for(NSUInteger i=0;i<self.manageRows.count;i++) {
                if(i==from) continue;
                UIView *row=self.manageRows[i];
                CGRect rect=[row convertRect:row.bounds toView:surface];
                if(location.y>CGRectGetMidY(rect)) insertion=i+1;
            }
            destination=insertion>from?insertion-1:insertion;
        }
        if(!cancelled && from!=NSNotFound && destination!=NSNotFound &&
           destination<items.count && from!=destination) {
            NSMutableArray *order=[NSMutableArray arrayWithCapacity:items.count];
            for(NSDictionary *item in items) [order addObject:FMAppKey(item)];
            NSString *moving=order[from];
            [order removeObjectAtIndex:from];
            [order insertObject:moving atIndex:destination];
            SetPref(@"menuOrder",order);
            // 收藏区内拖拽同步收藏先后；未显示的收藏保留在末尾不丢名额。
            NSArray<NSString *> *pins=[self favorites];
            if(pins.count) {
                NSMutableArray<NSString *> *reordered=[NSMutableArray array];
                for(NSString *key in order)
                    if([pins containsObject:key]) [reordered addObject:key];
                for(NSString *key in pins)
                    if(![reordered containsObject:key]) [reordered addObject:key];
                if(![reordered isEqualToArray:pins]) SetPref(@"favoritePaths",reordered);
            }
            FMLog(@"menu-reordered",@"animated-slot");
        }
        if(state) {
            UIView *lifted=state[@"lifted"];
            objc_setAssociatedObject(gesture,@selector(sortDrag:),nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [group layoutIfNeeded];
            [UIView animateWithDuration:.22 delay:0
                options:UIViewAnimationOptionBeginFromCurrentState|UIViewAnimationOptionCurveEaseOut
                animations:^{
                    lifted.frame=sourceRow.frame;
                    lifted.alpha=.93;
                } completion:^(BOOL finished) {
                    [lifted removeFromSuperview];
                    for(UIView *child in sourceRow.subviews) child.alpha=1;
                    sourceRow.backgroundColor=UIColor.clearColor;
                    sourceRow.layer.borderWidth=0;
                    sourceRow.layer.borderColor=nil;
                    sourceRow.layer.cornerRadius=0;
                    [self refreshUI];
                }];
        } else if(!cancelled) [self refreshUI];
    }
}
- (void)managePage:(UIStackView*)stack {
    BOOL hostUI=FMHostUI();
    BOOL multitaskOn=[LCOrbitMultitask isUserMultitaskEnabled];
    [self section:@"应用列表" sub:hostUI?
        (multitaskOn
            ?@"左侧圆圈收藏（坞顶部优先，最多 4 个）· 长按整行排序（与坞顺序一致）· 右侧开关控制离开 LC 自动画中画"
            :@"左侧圆圈收藏（坞顶部优先，最多 4 个）· 长按整行排序（与坞顺序一致）· 自动画中画需先开启多任务，当前已置灰"):
        @"左侧圆圈收藏（坞顶部优先，最多 4 个）· 长按整行排序（与坞顺序一致）" in:stack];
    NSArray<NSDictionary*> *apps=[self orderedAppsForMenuWithRecent:NO];
    NSArray<NSString *> *pins=[self favorites];
    self.manageRows=[NSMutableArray arrayWithCapacity:apps.count];
    UIStackView *group=[UIStackView new];
    group.axis=UILayoutConstraintAxisVertical;
    group.alignment=UIStackViewAlignmentFill;
    group.distribution=UIStackViewDistributionFill;
    group.spacing=0;
    group.backgroundColor=FMThemeColor(FMColorSurface);
    group.layer.cornerRadius=17;
    // Don't clip a lifted row during the full-row drag gesture.
    group.clipsToBounds=NO;
    [stack addArrangedSubview:group];
    for(NSUInteger i=0;i<apps.count;i++) {
        NSDictionary *app=apps[i];
        BOOL showsAutoPiP=hostUI && ![app[@"builtin"] boolValue];
        UIView *row=[UIView new];
        row.backgroundColor=UIColor.clearColor;
        [row.heightAnchor constraintEqualToConstant:68].active=YES;
        [group addArrangedSubview:row];
        // Selected circular control = favorite. The four-favorite limit and
        // scoped private/shared identity are handled by the existing pinApp:.
        BOOL favored=[pins containsObject:FMAppKey(app)] || [pins containsObject:app[@"path"]];
        UIButton *selection=[UIButton buttonWithType:UIButtonTypeCustom];
        selection.translatesAutoresizingMaskIntoConstraints=NO;
        UIImageSymbolConfiguration *symConfig=[UIImageSymbolConfiguration
            configurationWithPointSize:22 weight:UIImageSymbolWeightRegular];
        UIColor *iosBlue=[UIColor systemBlueColor];
        UIColor *iosGray;
        if(@available(iOS 13.0, *)) {
            iosGray=[UIColor systemGrayColor];
        } else {
            iosGray=[UIColor colorWithRed:142/255.0 green:142/255.0 blue:147/255.0 alpha:1.0];
        }
        if(favored) {
            selection.tintColor=iosBlue;
            UIImage *img=nil;
            if(@available(iOS 15.0, *)) {
                UIImageSymbolConfiguration *palette=[UIImageSymbolConfiguration
                    configurationWithPaletteColors:@[UIColor.whiteColor, iosBlue]];
                img=[UIImage systemImageNamed:@"checkmark.circle.fill"
                             withConfiguration:[symConfig configurationByApplyingConfiguration:palette]];
            } else {
                img=[[UIImage systemImageNamed:@"checkmark.circle.fill"
                             withConfiguration:symConfig] imageWithTintColor:iosBlue renderingMode:UIImageRenderingModeAlwaysOriginal];
            }
            [selection setImage:[img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal]
                       forState:UIControlStateNormal];
        } else {
            selection.tintColor=iosGray;
            UIImage *img=[[UIImage systemImageNamed:@"circle"
                         withConfiguration:symConfig] imageWithTintColor:iosGray renderingMode:UIImageRenderingModeAlwaysOriginal];
            [selection setImage:img forState:UIControlStateNormal];
        }
        selection.accessibilityLabel=[NSString stringWithFormat:@"%@，%@",
            app[@"title"]?:@"App",favored?@"已收藏，点击取消":@"未收藏，点击收藏"];
        selection.accessibilityTraits=UIAccessibilityTraitButton|
            (favored?UIAccessibilityTraitSelected:0);
        objc_setAssociatedObject(selection,@selector(pinApp:),app,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [selection addTarget:self action:@selector(pinApp:) forControlEvents:UIControlEventTouchUpInside];
        [row addSubview:selection];
        UIView *icon=[self iconViewForApp:app size:42];
        icon.translatesAutoresizingMaskIntoConstraints=NO;
        icon.userInteractionEnabled=NO;
        [row addSubview:icon];
        UILabel *name=[self label:app[@"title"] size:15 weight:UIFontWeightMedium];
        name.translatesAutoresizingMaskIntoConstraints=NO;
        name.numberOfLines=1;
        name.lineBreakMode=NSLineBreakByTruncatingTail;
        [row addSubview:name];
        [NSLayoutConstraint activateConstraints:@[
            [selection.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:9],
            [selection.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [selection.widthAnchor constraintEqualToConstant:42],
            [selection.heightAnchor constraintEqualToConstant:54],
            [icon.leadingAnchor constraintEqualToAnchor:selection.trailingAnchor constant:5],
            [icon.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:42],
            [icon.heightAnchor constraintEqualToConstant:42],
            [name.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:11],
            [name.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [name.trailingAnchor constraintLessThanOrEqualToAnchor:row.trailingAnchor constant:-16]
        ]];
        if(showsAutoPiP) {
            UISwitch *control=[UISwitch new];
            control.translatesAutoresizingMaskIntoConstraints=NO;
            control.onTintColor=FMSwitchGreen();
            control.on=[LCOrbitMultitask automaticPiPEnabledForGuest:app];
            // 自动画中画依赖多任务：未开启时置灰不可拨，存值保留不丢。
            control.enabled=multitaskOn;
            control.alpha=multitaskOn?1:.45;
            NSString *title=app[@"title"]?:app[@"path"]?:@"App";
            control.accessibilityLabel=[title stringByAppendingString:@"，离开 LC 自动画中画"];
            [control setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                    forAxis:UILayoutConstraintAxisHorizontal];
            objc_setAssociatedObject(control,@selector(automaticPiPChanged:),app,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [control addTarget:self action:@selector(automaticPiPChanged:)
                forControlEvents:UIControlEventValueChanged];
            [row addSubview:control];
            [NSLayoutConstraint activateConstraints:@[
                [control.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-15],
                [control.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
                [name.trailingAnchor constraintLessThanOrEqualToAnchor:control.leadingAnchor constant:-10]
            ]];
        }
        UILongPressGestureRecognizer *drag=[[UILongPressGestureRecognizer alloc]
            initWithTarget:self action:@selector(sortDrag:)];
        drag.minimumPressDuration=FMLongPressDuration();
        drag.cancelsTouchesInView=YES;
        [row addGestureRecognizer:drag];
        objc_setAssociatedObject(row,@selector(sortDrag:),app,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        row.accessibilityIdentifier=[@"fm.manage.row." stringByAppendingString:FMAppKey(app)];
        if(i+1<apps.count) {
            UIView *divider=[UIView new];
            divider.translatesAutoresizingMaskIntoConstraints=NO;
            divider.backgroundColor=[FMThemeColor(FMColorBorder) colorWithAlphaComponent:.38];
            [row addSubview:divider];
            [NSLayoutConstraint activateConstraints:@[
                [divider.leadingAnchor constraintEqualToAnchor:name.leadingAnchor],
                [divider.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
                [divider.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
                [divider.heightAnchor constraintEqualToConstant:.5]
            ]];
        }
        [self.manageRows addObject:row];
    }
    if(!apps.count) {
        UILabel *empty=[self label:@"暂无可管理的应用" size:14 weight:UIFontWeightRegular];
        empty.textColor=FMThemeColor(FMColorSecondary);
        empty.textAlignment=NSTextAlignmentCenter;
        [self addRow:empty height:64 to:group];
    }
    NSArray<NSString *> *missing=[self unavailableFavorites];
    if(missing.count) {
        [self spacer:stack size:12];
        [self section:@"未显示的收藏"
            sub:@"以下收藏未出现在当前应用列表中，仍保留原标识。轻触可取消收藏并释放名额。" in:stack];
        for(NSString *key in missing) {
            UIView *row=[self rowForTitle:key icon:@"star.slash" height:54 action:@selector(removeFavorite:)];
            row.accessibilityLabel=[@"取消收藏 " stringByAppendingString:key];
            objc_setAssociatedObject(row,@selector(removeFavorite:),key,OBJC_ASSOCIATION_COPY_NONATOMIC);
            [self addRow:row height:54 to:stack];
        }
    }
}

- (void)compatibilityPage:(UIStackView *)stack {
    [self section:@"应用兼容性" sub:@"默认：完整窗口由 App 自行避让；UIKit：实验性同步宿主安全区，不压缩 App 画面；物理：将窗口避开顶部，可能压缩部分内容。部分 App 需关闭任务后重启。" in:stack];
    [self spacer:stack size:10];
    [self section:@"Guest UIKit 诊断" sub:@"仅用于排查多任务 App 的真实安全区。开启后重启目标 App；需要目标 App 已加载共享微珠 dylib。只记录窗口、控件类型和几何信息，不记录页面文字。" in:stack];
    UISegmentedControl *guestDiag=[[UISegmentedControl alloc] initWithItems:@[@"关闭",@"记录"]];
    guestDiag.selectedSegmentIndex=[LCOrbitGuestUIKitDiagnostics isEnabled]?1:0;
    guestDiag.accessibilityLabel=@"LiveProcess UIKit 布局诊断";
    [guestDiag addTarget:self action:@selector(guestUIKitDiagnosticsChanged:)
            forControlEvents:UIControlEventValueChanged];
    [self addRow:guestDiag height:40 to:stack];
    [self spacer:stack size:14];

    // Settings is a one-off screen, not the drawer's hot path; keep the
    // uncached scan so the switches never render a stale inventory.
    NSArray<NSDictionary *> *apps=InstalledApps();
    NSMutableArray<UIView *> *rows=[NSMutableArray arrayWithCapacity:apps.count];
    for(NSDictionary *app in apps) {
        // LC's scene bundleId is the relative installation path, not CFBundleIdentifier.
        NSString *bundle=app[@"path"];
        NSString *title=app[@"title"]?:bundle?:@"App";
        UIView *row=[UIView new];
        UIView *icon=[self iconViewForApp:app size:42];
        icon.translatesAutoresizingMaskIntoConstraints=NO;
        icon.userInteractionEnabled=NO;
        [row addSubview:icon];
        UILabel *name=[self label:title size:15 weight:UIFontWeightMedium];
        name.translatesAutoresizingMaskIntoConstraints=NO;
        name.numberOfLines=1;
        name.lineBreakMode=NSLineBreakByTruncatingTail;
        [row addSubview:name];
        UISegmentedControl *mode=[[UISegmentedControl alloc] initWithItems:@[@"默认",@"UIKit",@"物理"]];
        mode.translatesAutoresizingMaskIntoConstraints=NO;
        mode.selectedSegmentIndex=[LCOrbitMultitask topInsetModeForBundle:bundle];
        mode.enabled=bundle.length>0;
        mode.accessibilityLabel=[title stringByAppendingString:@"，顶部安全区模式"];
        [mode setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        objc_setAssociatedObject(mode,@selector(guestTopInsetModeChanged:),bundle,OBJC_ASSOCIATION_COPY_NONATOMIC);
        [mode addTarget:self action:@selector(guestTopInsetModeChanged:) forControlEvents:UIControlEventValueChanged];
        [row addSubview:mode];
        [NSLayoutConstraint activateConstraints:@[
            [row.heightAnchor constraintEqualToConstant:68],
            [icon.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:15],
            [icon.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:42],
            [icon.heightAnchor constraintEqualToConstant:42],
            [name.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:11],
            [name.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [name.trailingAnchor constraintLessThanOrEqualToAnchor:mode.leadingAnchor constant:-8],
            [mode.widthAnchor constraintEqualToConstant:174],
            [mode.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-12],
            [mode.centerYAnchor constraintEqualToAnchor:row.centerYAnchor]
        ]];
        [rows addObject:row];
    }
    UIView *card=FMCreateGroupedCard(rows,68);
    if(card) [stack addArrangedSubview:card];
    if(!apps.count) [self note:@"暂无已安装的应用" in:stack];
}
- (void)guestUIKitDiagnosticsChanged:(UISegmentedControl *)control {
    [LCOrbitGuestUIKitDiagnostics setEnabled:control.selectedSegmentIndex==1];
    control.selectedSegmentIndex=[LCOrbitGuestUIKitDiagnostics isEnabled]?1:0;
}
- (void)guestTopInsetModeChanged:(UISegmentedControl *)control {
    NSString *bundle=objc_getAssociatedObject(control,@selector(guestTopInsetModeChanged:));
    if(bundle.length) {
        [LCOrbitMultitask setTopInsetMode:control.selectedSegmentIndex forBundle:bundle];
        // 回读真实存值显示，避免选了 UIKit/物理又跳回默认。
        control.selectedSegmentIndex=[LCOrbitMultitask topInsetModeForBundle:bundle];
    }
}

- (void)perAppPage:(UIStackView*)s {
    BOOL overrideOn=BoolPref([@"override." stringByAppendingString:GuestID()],NO);
    [self section:FMHostUI()?@"LC 主界面独立设置":@"当前 App 独立设置"
        sub:overrideOn?GuestID()
            :[NSString stringWithFormat:@"%@\n独立设置未启用：下面两项不生效，已置灰；打开「启用独立设置」后可调整。",GuestID()] in:s];
    [self settingSwitch:s title:@"启用独立设置" key:[@"override." stringByAppendingString:GuestID()] defaultValue:NO tag:7];
    [self spacer:s size:4];
    [self section:@"外观与位置" sub:nil in:s];
    UIView *alphaCard=[self settingSlider:s title:@"当前 App 微珠透明度" key:[@"appAlpha." stringByAppendingString:GuestID()] min:.20 max:1 def:FloatPref(@"idleAlpha",.72) tag:12];
    UIView *doubleTapCard=[self settingSwitch:s title:@"双击展开（游戏防误触）" key:[@"doubleTap." stringByAppendingString:GuestID()] defaultValue:NO tag:8];
    if(!overrideOn) {
        alphaCard.alpha=.45;alphaCard.userInteractionEnabled=NO;
        doubleTapCard.alpha=.45;doubleTapCard.userInteractionEnabled=NO;
    }
}
- (void)automaticPiPChanged:(UISwitch *)control {
    NSDictionary *app=objc_getAssociatedObject(control,@selector(automaticPiPChanged:));
    NSError *error=nil;
    if(!app || ![LCOrbitMultitask setAutomaticPiPEnabled:control.isOn forGuest:app error:&error]) {
        control.on=app?[LCOrbitMultitask automaticPiPEnabledForGuest:app]:NO;
        [self showMessage:@"设置未保存" details:error.localizedDescription?:@"无法设置此 App 的自动画中画。"];
    }
}
- (void)switchChanged:(UISwitch*)sw {
    if(sw.tag==47) {
        // 微珠模块开关：关后本页关闭，恢复入口见开关下方说明。
        [[LCOrbitCore sharedCore] setModule:@"FloatingMenu" enabled:sw.isOn];
        sw.on=[[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"];
        FMSetModuleOn(sw.on);
        FMShakeSync(); FMKeepAliveSync();
        if(!sw.on) UIApplication.sharedApplication.idleTimerDisabled=NO;
        if(sw.isOn) [self refreshUI];
        return;
    }
    if(sw.tag==19) {
        NSError *error=nil;
        if(![LCOrbitMultitask setEnabled:sw.isOn error:&error]) {
            // 失败时按用户开关真实状态恢复（guest 里 isEnabled 恒假，
            // 旧版会把开关刷成关，与宿主看到的状态不一致）。
            sw.on=[LCOrbitMultitask isUserMultitaskEnabled];
            [self showMessage:@"无法调整多任务" details:error.localizedDescription];
        }
        [self refreshUI];return;
    }
    NSString *key=nil;
    switch(sw.tag) {
        case 1:key=@"haptic";break;
        case 7:key=[@"override." stringByAppendingString:GuestID()];break;
        case 8:key=[@"doubleTap." stringByAppendingString:GuestID()];break;
        case 20:key=@"recentAppsFirst";break;
        case 22:key=@"unlockOrientation";break;
        case 23:key=@"keepScreenAwake";break;
        case 24:key=@"lockBanRightLandscape";break;
        case 26:key=@"autoLaunchLastApp";break;
        case 41:key=@"fmHideInLandscape";break;
        case 42:key=@"fmKeepAliveEnabled";break;
        case 43:key=@"fmKeepAlivePowerSave";break;
        case 44:key=@"fmShakeToggle";break;
        case 45:key=@"fmShowDock";break;
        case 46:key=@"idleFade";break;
        default:return;
    }
    SetPref(key,@(sw.isOn));
    if(sw.tag==1 && sw.isOn) FMHaptic(UIImpactFeedbackStyleLight,.40); // 打开时震一下预览
    if(sw.tag==24) {
        FMLog(@"lock-ban-right-landscape",sw.isOn?@"on":@"off");
    }
    if(sw.tag==26) {
        FMLog(@"auto-launch-last-app",sw.isOn?@"on":@"off");
    }
    if(sw.tag==23) {
        [self syncScreenAwakeState];
        FMLog(@"keep-screen-awake",sw.isOn?@"on":@"off");
    }
    if(sw.tag==20) {
        if(sw.isOn) { self.appsScrollOffset=0; [self rememberCurrentApp]; }
        FMLog(@"recent-apps-first",sw.isOn?@"on":@"off");
    }
    if(sw.tag==45) [LCOrbitTaskSwitcher refreshDockVisibility]; // 已打开切换器即时刷新应用栏
    if(sw.tag==7) [self refreshUI]; // 独立设置门控置灰即时反映
    else if(sw.tag==8||sw.tag==41) [self draw];
    if(sw.tag==42||sw.tag==43) FMKeepAliveSync();
    if(sw.tag==44) FMShakeSync();
    if(sw.tag==46) {
        if(sw.isOn) [self scheduleOrbFade]; else [self wakeOrb];
        [self refreshUI]; // 淡出滑杆置灰即时反映
    }
}
// The per-app bead opacity slider.
- (void)sliderChanged:(UISlider*)slider {
    if(slider.tag==114) {
        CGFloat minutes=round(Clamp(slider.value,0,480));
        slider.value=minutes;
        ((UILabel *)[slider.superview viewWithTag:1114]).text=
            [self sliderValueText:114 value:minutes];
        SetPref(@"fmKeepAliveMinutes",@(minutes));
        return;
    }
    if(slider.tag==121) {
        CGFloat opacity=round(Clamp(slider.value,.05,.6)*20)/20;
        slider.value=opacity;
        ((UILabel *)[slider.superview viewWithTag:1121]).text=
            [self sliderValueText:121 value:opacity];
        SetPref(@"fadedOpacity",@(opacity));
        SetPref(@"fmFadedOpacityDefaultRevision",@1);
        if(self.orbFaded) self.orb.alpha=opacity;
        return;
    }
    if(slider.tag==119) {
        CGFloat alpha=Clamp(slider.value,.20,1);
        ((UILabel *)[slider.superview viewWithTag:1119]).text=
            [self sliderValueText:119 value:alpha];
        SetPref(@"idleAlpha",@(alpha));
        [self refreshOrbPreview];
        if(!BoolPref([@"override." stringByAppendingString:GuestID()],NO)) {
            self.orbNormalAlpha=alpha;
            if(!self.orbFaded && !self.isOpen) self.orb.alpha=alpha;
        }
        return;
    }
    if(slider.tag!=12) return;
    ((UILabel *)[slider.superview viewWithTag:1012]).text=
        [self sliderValueText:12 value:slider.value];
    SetPref([@"appAlpha." stringByAppendingString:GuestID()],@(slider.value));
    [self refreshOrbPreview];
    CGFloat alpha=BoolPref([@"override." stringByAppendingString:GuestID()],NO)?
        FloatPref([@"appAlpha." stringByAppendingString:GuestID()],FloatPref(@"idleAlpha",.72)):
        FloatPref(@"idleAlpha",.72);
    self.orb.alpha=Clamp(alpha,.20,1);
    self.orbNormalAlpha=Clamp(alpha,.20,1);
}
- (void)appendResetStyleRow:(UIStackView *)stack {
    [self appendResetRow:stack title:@"恢复悬浮与多任务默认" action:@selector(resetStyle)];
}
- (void)appendResetRow:(UIStackView *)stack title:(NSString *)title action:(SEL)action {
    UIView *row=[UIView new];
    row.backgroundColor=FMThemeColor(FMColorSurface);
    row.layer.cornerRadius=14;
    UIControl *button=[UIControl new];
    button.translatesAutoresizingMaskIntoConstraints=NO;
    [row addSubview:button];
    
    UIView *badge=[UIView new];
    badge.translatesAutoresizingMaskIntoConstraints=NO;
    badge.layer.cornerRadius=8;
    badge.layer.masksToBounds=YES;
    badge.backgroundColor=[UIColor colorWithRed:255/255.0 green:59/255.0 blue:48/255.0 alpha:1.0];
    [button addSubview:badge];
    
    UIImageSymbolConfiguration *config=[UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
    UIImage *baseImg=[UIImage systemImageNamed:@"arrow.counterclockwise" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.counterclockwise"];
    UIImageView *symbol=[[UIImageView alloc] initWithImage:
        [baseImg imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];
    symbol.translatesAutoresizingMaskIntoConstraints=NO;
    symbol.tintColor=UIColor.whiteColor;
    symbol.contentMode=UIViewContentModeScaleAspectFit;
    [badge addSubview:symbol];
    
    UILabel *label=[self label:title size:15.5 weight:UIFontWeightSemibold];
    label.textColor=UIColor.systemRedColor;
    label.translatesAutoresizingMaskIntoConstraints=NO;
    [button addSubview:label];
    
    [NSLayoutConstraint activateConstraints:@[
        [button.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [button.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [button.topAnchor constraintEqualToAnchor:row.topAnchor],
        [button.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [badge.leadingAnchor constraintEqualToAnchor:button.leadingAnchor constant:14],
        [badge.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
        [badge.widthAnchor constraintEqualToConstant:32],
        [badge.heightAnchor constraintEqualToConstant:32],
        [symbol.centerXAnchor constraintEqualToAnchor:badge.centerXAnchor],
        [symbol.centerYAnchor constraintEqualToAnchor:badge.centerYAnchor],
        [symbol.widthAnchor constraintEqualToConstant:19],
        [symbol.heightAnchor constraintEqualToConstant:19],
        [label.leadingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:12],
        [label.centerYAnchor constraintEqualToAnchor:button.centerYAnchor]
    ]];
    button.accessibilityLabel=title;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self addRow:row height:60 to:stack];
}
- (void)resetStyle {
    UIViewController *top=self.settingsNavigation.topViewController?:self.settingsWindow.rootViewController;
    if(top.presentedViewController) return;
    LCATGlassAlertController *alert=[LCATGlassAlertController alertControllerWithTitle:@"恢复悬浮与多任务默认？"
        message:@"会恢复：悬浮球开关（打开）、悬浮球外观与位置、宠物形象、多任务与应用栏、屏幕与旋转、后台保活、悬浮球管理、自动检测更新、彩蛋主题。\n\n不会重置（保留）：收藏与排序、自动画中画、独立设置、应用兼容性（顶部安全区模式、Guest UIKit 诊断）、已跳过版本、已下载的宠物文件。"
        preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"取消" style:LCATGlassAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf=self;
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"恢复悬浮与多任务默认" style:LCATGlassAlertActionStyleDestructive handler:^(LCATGlassAlertAction *action) {
        [weakSelf performResetAllSettings];
    }]];
    if(top) {
        [top presentViewController:alert animated:YES completion:nil];
    } else {
        [self performResetAllSettings];
    }
}
- (void)performResetAllSettings {
    // Only features that still exist get their defaults written back:
    // touch ball (snap/fade/shape/position), multitask + Dock, gestures,
    // keep-alive, app switching and update checking.
    // 微珠模块默认打开，恢复默认也回到打开（与 isModuleEnabled 无存值
    // 时默认 YES 一致）；关着时经双指恢复进本页重置，顺带重新启用。
    [[LCOrbitCore sharedCore] setModule:@"FloatingMenu" enabled:YES];
    FMSetModuleOn(YES);
    [self resetDockSettings];
    SetPref(@"onLeft",@NO);SetPref(@"orbY",@(.5));
    self.left=NO;self.orbY=.5;
    // 多任务默认开启，恢复默认也回到开启。
    if(FMHostUI()) {
        NSError *multitaskError=nil;
        if(![LCOrbitMultitask setEnabled:YES error:&multitaskError])
            SetPref(@"fullscreenMultitask",@YES);
    } else SetPref(@"fullscreenMultitask",@YES);
    // No stored presentation = device default (with multitask on, single tap
    // iPhone layout and double tap toggles iPad), so clear the choice instead
    // of pinning one.
    [[LCOrbitStorage preferences] removeObjectForKey:@"LCFloatingMenu.taskSwitcherPresentation"];
    SetPref(@"fmShowDock",@YES);
    SetPref(@"unlockOrientation",@YES);
    SetPref(@"lockBanRightLandscape",@NO);
    SetPref(@"keepScreenAwake",@NO);
    SetPref(@"haptic",@YES);
    SetPref(@"fmLongPressDuration",@1);
    SetPref(@"fmLongPressDefaultRevision",@1);
    SetPref(@"fmHideInLandscape",@YES);
    SetPref(@"fmShakeToggle",@YES);
    SetPref(@"fmKeepAliveEnabled",@YES);
    SetPref(@"fmKeepAliveMinutes",@60);
    SetPref(@"fmKeepAlivePowerSave",@YES);
    SetPref(@"recentAppsFirst",@YES);
    SetPref(@"autoLaunchLastApp",@NO);
    SetPref(@"autoCheckUpdate",@YES);
    // 源页网格默认关闭，恢复默认也回到关闭。该开关存 standardUserDefaults
    // （与设置页 toggleSourceGrid 同键），不在微珠偏好里；写显式 NO 而非
    // 删键，网格协调器下一次 tick 读到即隐藏覆盖层，立即生效。
    [[NSUserDefaults standardUserDefaults] setBool:NO
                                            forKey:@"LCStrengthen.sourceGrid.enabled"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    SetPref(@"fmReturnAppTab",@NO); // 内部回家标志一并清掉，避免残留收坞
    // 宠物形态回微珠圆球，宠物参数/选择恢复默认（已下载的宠物文件保留）。
    SetPref(@"petInBead",@NO);
    SetPref(@"dockPetForm",@NO);
    [LCOrbitPetSettingsVC resetPetPreferencesOnly];
    // Removed features (handle/wheel, custom colors, appearance mode,
    // close-all, update red dot/breathing light, switcher modes): their old
    // keys are only cleaned up, never written back.
    for(NSString *key in @[@"appearanceMode",@"accentLight",@"accentDark",@"theme",@"preferDarkIcons",@"orbWidth",@"easterEggIOSTheme",@"redBreathingLight",@"blueBreathingLight",@"glowLine",@"orbGlowColor",@"taskSwitcherMode",@"systemMultitaskMenu",@"adaptiveActivePreviewOnly",@"adaptiveDockBottomGap",@"adaptiveDockIconSize",@"closeAllApps",@"showCloseAll",@"updateRedDot",@"redDot",@"breathingLight",@"confirm"]) {
        [HostDefaults() removeObjectForKey:Pref(key)];
    }
    [self syncScreenAwakeState];
    FMKeepAliveSync();
    FMShakeSync();
    [self syncAutomaticUpdateTimer];
    dispatch_async(dispatch_get_main_queue(), ^{
        UIUserInterfaceStyle skin=FMMenuOverride();
        self.overlayView.overrideUserInterfaceStyle=skin;
        if(self.settingsWindow) self.settingsWindow.overrideUserInterfaceStyle=skin;
        if(FMHostUI()) [LCOrbitMultitask refreshPresentation];
        [self refreshUI];
        [self draw];
    });
}
- (void)invalidatePendingLaunch {
    self.launchGeneration++;
    self.launchPending=NO;
}
- (void)launchApp:(NSDictionary *)app {
    UIWindowScene *scene=self.settingsWindow.windowScene?:self.window.windowScene;
    LCOrbitContext *context=self.orbitContext;
    if(self.launchPending || !context || !scene ||
       ![[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"] ||
       scene.activationState!=UISceneActivationStateForegroundActive ||
       UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) {
        return;
    }
    // Reserve before sharing.
    // A mode change must cancel this request rather than choose a new backend.
    NSUInteger generation=++self.launchGeneration;
    self.launchPending=YES;
    // 模式以用户开关为准：guest 里 isEnabled 恒假，旧版在 guest
    // 启动时把多任务误记成经典，模式变化也取消不了待启动请求。
    BOOL multitask=[LCOrbitMultitask isUserMultitaskEnabled];
    self.launchMultitaskMode=multitask;
    BOOL hostUI=FMHostUI();
    NSString *guestID=[GuestID() copy]?:@"";
    NSDictionary *target=[app copy];
    // Persist before launch: classic switching may destroy this Guest process.
    [self persistAppsScroll];
    // 点开效果按 LC 原生坞视频：不播图标放大；坞点应用一律窗口
    // 启动（单任务也走窗口、激活后关其他任务），目标窗从坞侧带
    // 圆角滑入展开，坞全程保留在上层、到位后再收。经典兼容
    // 应用仍经典直达，先收坞。
    if(![target[@"classicOnly"] boolValue] && self.isOpen && !self.settingsWindow) {
        self.dockHoldUntil=CACurrentMediaTime()+.55;
        __weak typeof(self) holdSelf=self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.55*NSEC_PER_SEC)),
                       dispatch_get_main_queue(),^{
            typeof(self) manager=holdSelf;
            if(manager && manager.isOpen && !manager.settingsWindow &&
               CACurrentMediaTime()>=manager.dockHoldUntil) {
                [manager closeDockImmediately];[manager draw];
            }
        });
    } else { [self closeDockImmediately];[self draw]; }
    FMLog(@"switch-request",FMAppKey(target));
    __weak typeof(self) weakSelf=self;
    FMSyncSharedTweaks(^{
        typeof(self) manager=weakSelf;
        if(!manager || manager.launchGeneration!=generation || !manager.launchPending) {
            return;
        }
        UIWindowScene *currentScene=manager.settingsWindow.windowScene?:manager.window.windowScene;
        if(manager.orbitContext!=context || currentScene!=scene ||
           scene.activationState!=UISceneActivationStateForegroundActive ||
           UIApplication.sharedApplication.applicationState!=UIApplicationStateActive ||
           ![[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"] ||
           [LCOrbitMultitask isUserMultitaskEnabled]!=multitask ||
           FMHostUI()!=hostUI || ![(GuestID()?:@"") isEqualToString:guestID]) {
            [manager invalidatePendingLaunch];
            FMLog(@"switch-cancelled",@"launch-context-changed");
            return;
        }
        NSError *error=nil;
        BOOL accepted=[LCOrbitGuestService launchGuest:target error:&error];
        if(manager.launchGeneration!=generation) {
            return;
        }
        manager.launchPending=NO;
        if(!accepted) {
            FMLog(@"switch-rejected",error.localizedDescription);
            [manager showMessage:@"暂不可切换" details:error.localizedDescription];
            return;
        }
        FMRememberOpenedApp(target);
        FMLog(@"switch-accepted",multitask?@"host-multitask":@"classic");
    });
}
- (void)showMultitaskMenuExpanded:(BOOL)expanded {
    FMBeginPreferenceSnapshot();
    @try {
    if(!expanded) {
        // 窗口激活/隐藏发来的收起通知必须真收坞：旧版只刷新内容，
        // 关 app 回列表后坞的列表还展开着。设置页打开时不打扰。
        // 坞点应用切换动画进行中（dockHoldUntil 内）先不收坞，
        // 到位后由 launchApp 的定时收起；回列表/关当前走
        // closeDockImmediately 直达，不受此保留影响。
        // 房子回家意图在时立即收坞，保留期不能拦（回列表坞还展开）。
        if(CACurrentMediaTime()<self.dockHoldUntil && !BoolPref(@"fmReturnAppTab",NO)) {
            // 目标窗已开始激活：坞保留到滑入到位（约 .5 秒）再收，
            // 冷开等 guest 出画面期间坞不提前消失。
            self.dockHoldUntil=CACurrentMediaTime()+.5;
            __weak typeof(self) holdSelf=self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.55*NSEC_PER_SEC)),
                           dispatch_get_main_queue(),^{
                typeof(self) manager=holdSelf;
                if(manager && manager.isOpen && !manager.settingsWindow &&
                   CACurrentMediaTime()>=manager.dockHoldUntil) {
                    [manager closeDockImmediately];[manager draw];
                }
            });
            return;
        }
        if(!self.settingsWindow) { [self closeDockImmediately];[self draw]; }
        return;
    }
    if(![LCOrbitMultitask isEnabled]) return;
    [self installIfPossible];
    if(!self.window || self.settingsWindow) return;
    self.apps=InstalledAppsCached();self.page=@"apps";
    [self rememberCurrentApp];
    if(expanded && [self usesAdaptiveDrawer]) { [self presentAdaptiveDrawer];return; }
    if(expanded && !self.isOpen) {
        [self loadAppsScroll];
        self.isOpen=YES;
        _dockSawActiveGuest=[LCOrbitMultitask hasVisibleTaskWindow];
    }
    if(self.isOpen && self.appsScroll && self.panel) [self requestAppsRefresh];
    else [self draw];
    } @finally { FMEndPreferenceSnapshot(); }
}
- (void)launchPath:(NSString *)path uuid:(NSString *)uuid {
    [self persistAppsScroll];
    FMLog(@"switch-request",[path isEqualToString:@"ui"]?@"return-home":@"new-guest");
    if([path isEqualToString:@"ui"]) {
        sHasAttemptedAutoLaunch=YES;
    }
    if(![path isEqualToString:@"ui"] &&
       ![LCOrbitGuestService isEligibleGuestPath:path uuid:uuid]) {
        FMLog(@"switch-rejected",@"guest-ineligible");
        [self showMessage:@"不可安全切换" details:@"目标 App 不存在、已锁定、需要 JIT，或补丁需要在 LC 中重新签名。请先返回 LC 启动。"];
        return;
    }
    NSError *error=nil;
    // The service revalidates eligibility before invoking LC's launcher.
    if(![LCOrbitGuestService launchGuestPath:path uuid:uuid error:&error]) {
        FMLog(@"switch-rejected",error.domain?:@"unknown");
        NSString *title=error.code==LCOrbitGuestErrorIneligible?@"不可安全切换":@"切换失败";
        [self showMessage:title details:error.localizedDescription?:@"启动失败"];
        return;
    }
    if(![path isEqualToString:@"ui"]) for(NSDictionary *app in self.apps) {
        if([app[@"path"] isEqualToString:path] && [app[@"uuid"] isEqualToString:uuid]) {
            FMRememberOpenedApp(app);break;
        }
    }
    FMLog(@"switch-accepted",@"LCOrbitGuestService");
}
- (void)checkAutoLaunchLastAppIfNeeded {
    // 仅在 LiveContainer 宿主前台界面有效，Guest App 内部不触发
    if(!FMHostUI()) return;
    // 检查用户是否开启了“启动自动打开上次应用”
    if(!BoolPref(@"autoLaunchLastApp",NO)) return;
    // 单次进程生命周期内只判定一次；但判定被临时状态挡下时不算数，
    // 下次 install/回前台还要重试（旧逻辑先置位再延迟，挡下即永久失效）。
    if(sHasAttemptedAutoLaunch || sAutoLaunchScheduled) return;
    if(self.launchPending || self.settingsWindow) return;

    NSString *lastAppKey=StringPref(@"lastActiveAppKey",nil);
    if(!lastAppKey.length || [lastAppKey isEqualToString:@"ui"] || [lastAppKey isEqualToString:@"builtin/SideStore"]) {
        sHasAttemptedAutoLaunch=YES;
        FMLog(@"auto-launch-skip",@"last-page-was-home");
        return;
    }

    sAutoLaunchScheduled=YES;
    __weak typeof(self) weakSelf=self;
    // 延迟 0.35 秒，等待 LiveContainer 宿主界面与 Scene 彻底完成前台就绪
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.35*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) manager=weakSelf;
        sAutoLaunchScheduled=NO;
        if(!manager) return;
        // 临时状态挡下：不置位，等下次 install/回前台重试
        if(!FMHostUI() || manager.launchPending || manager.settingsWindow) return;
        if(!BoolPref(@"autoLaunchLastApp",NO)) return;
        sHasAttemptedAutoLaunch=YES;

        NSArray<NSDictionary *> *allApps=InstalledAppsCached();
        NSDictionary *target=nil;
        for(NSDictionary *app in allApps) {
            if([FMAppKey(app) isEqualToString:lastAppKey] || [app[@"identity"] isEqualToString:lastAppKey]) {
                target=app;
                break;
            }
        }

        if(!target) {
            FMLog(@"auto-launch-skip",@"app-not-found-or-deleted");
            return;
        }

        // 安全检查：如果该 App 已被隐藏、锁定、不可启动或需要 JIT 等，则留在首页
        if(![target[@"launchable"] boolValue] || [target[@"locked"] boolValue] || [target[@"hidden"] boolValue]) {
            FMLog(@"auto-launch-blocked",target[@"status"]?:@"not-launchable");
            return;
        }

        [manager installIfPossible];
        FMLog(@"auto-launch-exec",FMAppKey(target));
        [manager launchApp:target];
    });
}

- (void)showMessage:(NSString *)title details:(NSString *)detail {
    FMLog(@"ui-warning",title);
    UIViewController *presenter=self.settingsNavigation.topViewController ?: self.window.rootViewController;
    if(!presenter.presentedViewController) {
        LCATGlassAlertController *alert=[LCATGlassAlertController alertControllerWithTitle:title message:detail preferredStyle:LCATGlassAlertStyleAlert];
        [alert addAction:[LCATGlassAlertAction actionWithTitle:@"知道了" style:LCATGlassAlertActionStyleDefault handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
    }
}
- (void)openBuiltinSideStore {
    [self persistAppsScroll];
    [self closeDockImmediately];[self draw];
    NSError *error=nil;
    if(![LCOrbitGuestService launchBuiltInSideStoreWithError:&error]) {
        FMLog(@"sidestore-failed",error.domain?:@"unknown");
        NSString *title=error.code==LCOrbitGuestErrorSideStoreMissing?@"SideStore 不可用":@"切换失败";
        [self showMessage:title details:error.localizedDescription?:@"SideStore 启动失败"];
        return;
    }
    FMLog(@"sidestore-launch",@"one-shot builtinSideStore selected token");
}
// 回列表/启动/关闭当前应用时立即收坞：不走展开动画、不等 draw，
/// 避免动画状态把面板留在新页面上。
- (void)closeDockImmediately {
    self.dockHoldUntil=0;
    self.isOpen=NO;
    _dockSawActiveGuest=NO;
    [self removePanel];
}
- (void)compactReturnHome {
    // 紧凑坞房子与列表坞房子同一条回家路径，不再各走一套判定。
    FMLog(@"compact-home",FMHostUI()?@"host":@"guest");
    [self goHome];
}
// 回到 LC APP 列表的统一落点（宿主进程）：先收坞只剩悬浮球，再隐藏
// 任务窗口（不看多任务开关）、清残留启动链接，最后落 APP 页签。
// 意图只在窗口确实不再盖着列表时才清，否则留给轮询继续落页签。
- (void)landOnAppList {
    SetPref(@"lastActiveAppKey",@"ui");
    SetPref(@"fmReturnAppTab",@YES);
    sHasAttemptedAutoLaunch=YES;
    [self closeDockImmediately];
    [LCOrbitMultitask showHome];
    if(FMSelectAppTab() && ![LCOrbitMultitask hasVisibleTaskWindow])
        SetPref(@"fmReturnAppTab",@NO);
    [self draw];
}
- (BOOL)usesAdaptiveDrawer {
    return !_classicDockForced && [LCOrbitMultitask isEnabled] && [LCOrbitMultitask usesAdaptiveSwitcher] && ![LCOrbitMultitask usesNativeTaskWindows];
}
- (BOOL)presentAdaptiveDrawer {
    if(![self usesAdaptiveDrawer] || self.settingsWindow || !self.window) return NO;
    UIWindowScene *scene=self.window.windowScene ?: [LCOrbitHost activeScene];
    [self persistAppsScroll];
    self.page=@"apps";self.isOpen=NO;
    [self removePanel];[self drawOrb];
    [self rememberCurrentApp];
    NSArray *apps=[self orderedAppsForMenu];
    BOOL compact=FMDockStyle();
    // Adaptive Dock is a different surface from the legacy drawer. Its icon
    // size follows the dedicated slider, regardless of compact/list mode.
    CGFloat iconSize=36;
    __weak typeof(self) weakSelf=self;
    NSError *error=nil;
    BOOL presented=[LCOrbitTaskSwitcher presentInScene:scene apps:apps dockIconSize:iconSize iconProvider:^UIView *(NSDictionary *app,CGFloat size,BOOL current) {
        UIView *tile=[[UIView alloc] initWithFrame:CGRectMake(0,0,size,size)];
        UIView *icon=tile;
        FMDrawAppIcon(icon,app,CGRectGetWidth(icon.bounds),current);
        if([app[@"shared"] boolValue]) {
            CGFloat side=MIN(14,floor(CGRectGetWidth(icon.bounds)*.42));
            UIImageSymbolConfiguration *configuration=[UIImageSymbolConfiguration configurationWithPointSize:side*.52 weight:UIImageSymbolWeightBold];
            UIImageView *badge=[[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrowshape.turn.up.left.fill" withConfiguration:configuration]];
            badge.frame=CGRectMake(0,0,side,side);
            badge.layer.cornerRadius=side/2;
            badge.backgroundColor=[UIColor colorNamed:@"BadgeColor"]?:UIColor.systemOrangeColor;
            badge.tintColor=UIColor.whiteColor;
            badge.contentMode=UIViewContentModeCenter;
            [icon addSubview:badge];
        }
        tile.accessibilityValue=FMAppStatus(app,current);
        return tile;
    } launchHandler:^(NSDictionary *app){
        [weakSelf switchToApp:app];
    } error:&error];
    if(!presented) {
        [self showMessage:@"无法打开任务切换" details:error.localizedDescription?:@"请稍后重试。"];
        return NO;
    }
    [self refreshInventoryInBackground];
    return YES;
}
- (void)goHome {
    [self persistAppsScroll];
    FMLog(@"home",FMHostUI()?@"host":@"guest");
    if(FMHostUI()) {
        // 宿主里回家不看开关：没开多任务时列表打开的窗口同样要隐藏。
        // 旧版没开多任务只切页签，窗口还盖着，房子点了没反应；开
        // 多任务的滑出效果旧版还被 !FMHostUI 死条件挡住从没播过。
        if([LCOrbitMultitask hasVisibleTaskWindow])
            [LCOrbitTaskSwitcher playWindowSwitchTransitionInScene:self.window.windowScene homeward:YES];
        [self landOnAppList];
        return;
    }
    // 经典单开 guest：记意图后切回 LC，宿主轮询落到 APP 页签；
    // launchPath:@"ui" 内部清残留启动链接，不会被带回原应用。
    SetPref(@"lastActiveAppKey",@"ui");
    SetPref(@"fmReturnAppTab",@YES);
    sHasAttemptedAutoLaunch=YES;
    [self closeDockImmediately];
    [self draw];
    [self launchPath:@"ui" uuid:nil];
}
- (void)closeApp:(NSDictionary *)app sender:(UIControl *)sender collapse:(BOOL)collapse {
    NSDictionary *target=[app copy];
    if(!target || ![LCOrbitMultitask isRunningGuest:target]) {
        FMLog(@"task-close-rejected",@"not-running-or-stale");
        [self showMessage:@"任务未运行" details:@"应用已退出或运行状态已变化，没有关闭其他任务。"];
        return;
    }
    [self persistAppsScroll];
    BOOL current=[LCOrbitGuestService isCurrentGuest:target] || [LCOrbitMultitask isCurrentGuest:target];
    if(current && !FMHostUI()) {
        // Classic single-task: closing the current guest is returning to
        // LC home, exactly like the drawer's Home action. Use that proven
        // path directly (no confirmation, drawer collapsed first) instead
        // of the generic closeGuest route, which left the drawer open and
        // never marked home as the last page.
        sender.enabled=NO;
        FMLog(@"task-close-requested",FMAppKey(target));
        SetPref(@"lastActiveAppKey",@"ui");
        // 关闭当前回列表也要记落 APP 页签意图（旧版只记 lastActive，
        // 回宿主可能停在源/模块/设置页）。
        SetPref(@"fmReturnAppTab",@YES);
        sHasAttemptedAutoLaunch=YES;
        [self closeDockImmediately];[self draw];
        [self launchPath:@"ui" uuid:nil];
        return;
    }
    BOOL hadVisibleWindow=FMHostUI() && [LCOrbitMultitask hasVisibleTaskWindow];
    NSError *error=nil;
    if(![LCOrbitMultitask closeGuest:target error:&error]) {
        // 关闭失败明确提示，不静默回列表（身份对不上时更不能假装
        // 关掉：同名另一份还在运行，用户要知道没关成）。
        FMLog(@"task-close-rejected",error.localizedDescription?:@"unknown");
        [self showMessage:@"关闭任务失败" details:error.localizedDescription?:@"请回 LC 列表确认后再关。"];
        return;
    }
    sender.enabled=NO;
    FMLog(@"task-close-requested",FMAppKey(target));
    if(current || (hadVisibleWindow && ![LCOrbitMultitask hasVisibleTaskWindow])) {
        // 关的是当前应用、或关完已回到列表：收坞只剩悬浮球并落
        // APP 页签。旧版红叉 collapse=NO 且当前判定对不上时坞还
        // 展开盖在列表上。已在列表里关后台任务（关前无可见窗口、
        // 非当前）则保留坞，可连续关多个。
        [self landOnAppList];
    } else if(collapse) { [self closeDockImmediately];[self draw]; }
}
- (void)closeTaskFromButton:(UIControl *)sender {
    NSDictionary *app=objc_getAssociatedObject(sender,@selector(closeTaskFromButton:));
    [self closeApp:app sender:sender collapse:NO];
}
- (void)closePictureInPicture {
    NSError *error=nil;
    if(![LCOrbitMultitask stopPiPIfActive:&error]) {
        FMLog(@"pip-close-rejected",error.localizedDescription?:@"not-active");
        [self showMessage:@"关闭画中画失败" details:error.localizedDescription?:@"画中画可能已经结束。"];
        return;
    }
    FMLog(@"pip-close-requested",nil);
    self.isOpen=NO;
    [self draw];
}
- (void)closeMultitaskGuest {
    // 原生窗口按真实任务判定，不按呈现方式：没开多任务时列表打开的
    // 原生窗口也要能关、关完回列表收坞。
    BOOL hasNativeTask=NO;
    for(NSDictionary *task in [LCOrbitMultitask runningTasks])
        if([task[@"native"] boolValue]) { hasNativeTask=YES;break; }
    if(hasNativeTask) {
        NSString *sceneIdentifier=self.window.windowScene.session.persistentIdentifier;
        for(NSDictionary *task in [LCOrbitMultitask runningTasks]) {
            if(![task[@"native"] boolValue]) continue;
            if(sceneIdentifier && task[@"sceneIdentifier"] &&
               ![task[@"sceneIdentifier"] isEqual:sceneIdentifier]) continue;
            NSError *error=nil;
            if([LCOrbitMultitask closeTask:task error:&error]) [self landOnAppList];
            else [self showMessage:@"关闭任务失败" details:error.localizedDescription];
            return;
        }
        [self showMessage:@"没有当前任务" details:@"当前窗口没有正在运行的 App。"];return;
    }
    for(NSDictionary *app in self.apps)
        if([LCOrbitGuestService isCurrentGuest:app] || [LCOrbitMultitask isCurrentGuest:app]) {
            [self closeApp:app sender:nil collapse:YES];return;
        }
    [self showMessage:@"没有当前任务" details:@"先从微珠打开或切回一个 App。"];
}
- (void)switchFromRow:(UIControl *)sender {
    NSDictionary *app=objc_getAssociatedObject(sender,@selector(switchFromRow:));
    [self switchToApp:app];
}
- (void)switchToApp:(NSDictionary *)app {
    if(!app)return;
    // 长按隐藏后界面重建，手指松开可能落在新行上误触切换，短暂忽略。
    if(CACurrentMediaTime()-_hideToggledAt<0.8) return;
    // 已隐藏应用坞内不显示（visibleApps 过滤），这里不再有点隐藏
    // 应用解除隐藏的路径；解除隐藏去 LC 列表/桌面长按菜单。
    if([app[@"hidden"] boolValue] && ![app[@"builtin"] boolValue]) {
        [self showMessage:@"应用已隐藏" details:@"已隐藏的应用不在坞内显示，请在 LC 列表解除隐藏。"];
        return;
    }
    if([LCOrbitGuestService isCurrentGuest:app]) {
        // 已是当前应用：只收坞，不重新启动（避免闪一下像重开）。
        // 点进当前任务才恢复切换器暂停的视频；窗口没重新激活，
        // 恢复信号要在这里补发（宿主侧且窗口在屏才生效）。
        [LCOrbitMultitask resumeActiveGuestVideo];
        self.isOpen=NO;[self draw];
        return;
    }
    if(![app[@"builtin"] boolValue] && ![app[@"launchable"] boolValue]) {
        NSString *detail=app[@"status"] ?: @"请从 LC 启动。";
        if([app[@"hidden"] boolValue]) {
            detail=@"App 已隐藏无法开启，请解除隐藏状态或去 LiveContainer 验证启用";
        } else if([app[@"locked"] boolValue]) {
            detail=@"App 已上锁，请在 LiveContainer 解除锁定状态";
        } else if([detail isEqualToString:@"需要 JIT"]) {
            detail=@"已开启 JIT，请在 LiveContainer 主页启用";
        }
        [self showMessage:@"暂不可切换" details:detail];
        return;
    }
    if([app[@"builtin"] boolValue]) [self openBuiltinSideStore];
    else [self launchApp:app];
}
@end

// Inset-grouped iOS settings home, separate from the in-Guest switcher.
@implementation FMSettingsRootController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=@"设置";
    self.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeAlways;
    self.view.backgroundColor=FMThemeColor(FMColorBackground);
    UIScrollView *scroll=[UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints=NO;
    scroll.backgroundColor=UIColor.clearColor;
    scroll.alwaysBounceVertical=YES;
    scroll.showsVerticalScrollIndicator=YES;
    [self.view addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    self.contentScroll=scroll;
    __weak typeof(self) weakSelf=self;
    self.updateReleaseObserver=[NSNotificationCenter.defaultCenter addObserverForName:FMUpdateReleaseAvailable
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            [weakSelf tryAutomaticUpdatePrompt];
        }];
    self.updateActivationObserver=[NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            [weakSelf tryAutomaticUpdatePrompt];
        }];
    [self rebuild];
}
- (UIControl *)navigationRow:(NSString *)name subtitle:(NSString *)subtitle
                     symbol:(NSString *)symbol badgeColor:(UIColor *)badgeColor action:(SEL)action {
    UIControl *row=FMSettingsNavigationRow(name,subtitle,symbol,badgeColor,self,action);
    return row;
}
// 宠物形态开关（上游 pickInterfaceForm）：选宠物自动开宠物形态，
// 这里可切回微珠圆球，宠物选择保留。
- (void)pickInterfaceForm {
    BOOL petMode=BoolPref(@"petInBead",NO);
    __weak typeof(self) weakSelf=self;
    [LCOrbitValuePickerSheet presentFrom:self
                                   title:@"侧边栏形态"
                                 options:LCOrbitInterfaceFormOptions()
                           selectedIndex:petMode?1:0
                                   theme:FMCurrentSettingsTheme()
                                onSelect:^(NSInteger index) {
        SetPref(@"petInBead",@(index==1));
        [[FMManager shared] refreshUI];
        [weakSelf rebuild];
    }];
}
- (void)openPetSettings {
    LCOrbitPetSettingsVC *pet=[[LCOrbitPetSettingsVC alloc] initWithTheme:FMCurrentSettingsTheme()];
    __weak typeof(self) weakSelf=self;
    pet.onPetSettingsChanged=^{
        // 滑杆/选宠一改就重画悬浮宠物与预览，合并成一次派发（上游同款）。
        FMManager *manager=[FMManager shared];
        if(!manager || manager.petSettingsRedrawScheduled) return;
        manager.petSettingsRedrawScheduled=YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.12*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            manager.petSettingsRedrawScheduled=NO;
            [manager drawOrb];
            [manager refreshOrbPreview];
            [LCOrbitPetRuntime.sharedRuntime notifyParametersChanged];
            [weakSelf rebuild];
        });
    };
    [self.navigationController pushViewController:pet animated:YES];
}
- (void)openCrashLog { [LCOrbitCrashLog breadcrumb:@"打开日志"]; [LCOrbitCrashLog presentViewerFrom:self]; }
- (void)openRepository {
    NSURL *url=[NSURL URLWithString:FMRepositoryURL];
    if(url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}
- (void)openNativeRepository {
    NSURL *url=[NSURL URLWithString:@"https://github.com/boshao1996/LC-iOSNative"];
    if(url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}
- (void)openWeChatContact {
    [UIPasteboard generalPasteboard].string=@"BoShao_Btc";
    NSURL *url=[NSURL URLWithString:@"weixin://"];
    BOOL canOpen=url && [UIApplication.sharedApplication canOpenURL:url];
    LCATGlassAlertController *alert=[LCATGlassAlertController alertControllerWithTitle:@"已复制"
        message:canOpen?@"BoShao_Btc，正在打开微信，添加朋友粘贴搜索":@"BoShao_Btc"
        preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
    if(canOpen) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.8*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            [alert dismissViewControllerAnimated:YES completion:^{
                [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
            }];
        });
    }
}
- (void)dealloc {
    if(self.updateReleaseObserver) [NSNotificationCenter.defaultCenter removeObserver:self.updateReleaseObserver];
    if(self.updateActivationObserver) [NSNotificationCenter.defaultCenter removeObserver:self.updateActivationObserver];
}
- (BOOL)isSettingsRootVisible {
    return self.isViewLoaded && self.view.window && !self.view.window.hidden &&
        self.navigationController.topViewController==self && !self.isBeingDismissed &&
        !self.navigationController.isBeingDismissed &&
        UIApplication.sharedApplication.applicationState==UIApplicationStateActive &&
        (!self.view.window.windowScene ||
         self.view.window.windowScene.activationState==UISceneActivationStateForegroundActive);
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self tryAutomaticUpdatePrompt];
    __weak typeof(self) weakSelf = self;
    LCUpdaterRefreshPreviousVersion(^{
        if ([weakSelf isSettingsRootVisible]) [weakSelf rebuild];
    });
}
- (void)versionRowTapped:(id)sender {
    NSTimeInterval now=[NSDate timeIntervalSinceReferenceDate];
    if(now - self.lastEasterEggTapTime > 1.2) {
        self.easterEggTapCount=0;
    }
    self.lastEasterEggTapTime=now;
    self.easterEggTapCount++;
    if(self.easterEggTapCount >= 5) {
        self.easterEggTapCount=0;
        [self toggleEasterEggIOSTheme];
    }
}
- (void)handleEasterEggPress:(UILongPressGestureRecognizer *)gesture {
    if(gesture.state == UIGestureRecognizerStateBegan) {
        self.easterEggTapCount=0;
        [self toggleEasterEggIOSTheme];
    }
}
- (void)toggleEasterEggIOSTheme {
    BOOL current=BoolPref(@"easterEggIOSTheme", NO);
    BOOL newState=!current;
    SetPref(@"easterEggIOSTheme", @(newState));
    
    if(HapticStrength()>0) {
        if(@available(iOS 10.0, *)) {
            UINotificationFeedbackGenerator *feedback=[UINotificationFeedbackGenerator new];
            [feedback prepare];
            [feedback notificationOccurred:UINotificationFeedbackTypeSuccess];
        }
    }
    
    [[FMManager shared] refreshUI];
    [[FMManager shared] updateEasterEggSnowEffect];
    [self rebuild];
    
    if(newState) {
        [[FMManager shared] triggerEasterEggConfetti];
    }
    
    NSString *msg=newState ? @"已启用 iOS 原生风格主题，并开启动态屏保。\n\n一缕烟花，赠君欢喜；\n一场飞雪，为君而来。" : @"已恢复默认主题配色！";
    [self presentAlertTitle:newState ? @"彩蛋已开启 🎉" : @"彩蛋已关闭" message:msg];
}
- (void)presentAlertTitle:(NSString *)title message:(NSString *)message {
    if(![self isSettingsRootVisible]) return;
    LCATGlassAlertController *alert=[LCATGlassAlertController alertControllerWithTitle:title
        message:message preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"确定" style:LCATGlassAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)presentUpdateResult:(NSString *)title message:(NSString *)message showRepository:(BOOL)showRepository {
    if(![self isSettingsRootVisible] || self.presentedViewController) return;
    LCATGlassAlertController *alert=[LCATGlassAlertController alertControllerWithTitle:title
        message:message preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"确定" style:LCATGlassAlertActionStyleCancel handler:nil]];
    if(showRepository) [alert addAction:[LCATGlassAlertAction actionWithTitle:@"查看 GitHub"
        style:LCATGlassAlertActionStyleDefault handler:^(LCATGlassAlertAction *action) {
            [self openRepository];
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)offerUpdateRelease:(NSDictionary *)release automatic:(BOOL)automatic {
    if(!FMHostUI() || ![self isSettingsRootVisible] || self.presentedViewController || self.checkingUpdate) return;
    if(automatic && !BoolPref(@"autoCheckUpdate",YES)) return;
    NSString *version=release[@"version"];
    if(automatic) {
        if(!self.automaticallyOfferedVersions) self.automaticallyOfferedVersions=[NSMutableSet set];
        if([self.automaticallyOfferedVersions containsObject:version]) return;
        [self.automaticallyOfferedVersions addObject:version];
    }
    id skipped=[HostDefaults() objectForKey:Pref(@"skippedUpdateVersion")] ?: [NSUserDefaults.standardUserDefaults stringForKey:@"LC-SanHeYi.skippedUpdateVersion"];
    if([skipped isKindOfClass:NSString.class] && [skipped isEqualToString:version]) return;
    // Unified with module settings: refresh through the shared checker so
    // latestInfo (notes/download/sha) is populated, then present the same
    // "发现插件更新" alert; 立即更新 installs online (backup + manual-sign
    // fallback) instead of the old bead-only download flow.
    Class cls=NSClassFromString(@"LCUpdaterSelfUpdate");
    id updater=cls?[cls performSelector:@selector(sharedUpdater)]:nil;
    if(!updater) { [self.automaticallyOfferedVersions removeObject:version]; return; }
    self.checkingUpdate=YES;
    __weak typeof(self) weakSelf=self;
    void (^done)(id,NSError *)=^(id info,NSError *error){
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self) owner=weakSelf;
            if(!owner) return;
            owner.checkingUpdate=NO;
            BOOL newer=info && [[info valueForKey:@"isNewer"] boolValue];
            if(!newer || !BoolPref(@"autoCheckUpdate",YES) ||
               ![owner isSettingsRootVisible] || owner.presentedViewController ||
               !LCUpdaterPresentPluginUpdateAlert(owner)) {
                // Not shown (check failed / settings closed / busy): allow a
                // later appearance to offer this version again.
                [owner.automaticallyOfferedVersions removeObject:version];
            }
        });
    };
    ((void (*)(id,SEL,BOOL,id))objc_msgSend)(updater,@selector(checkForUpdateForced:completion:),YES,done);
}
- (void)tryAutomaticUpdatePrompt {
    if(!BoolPref(@"autoCheckUpdate",YES)) return;
    if(!FMHostUI() || ![self isSettingsRootVisible] || self.presentedViewController || self.checkingUpdate) return;
    id skipped=[HostDefaults() objectForKey:Pref(@"skippedUpdateVersion")] ?: [NSUserDefaults.standardUserDefaults stringForKey:@"LC-SanHeYi.skippedUpdateVersion"];
    NSString *skippedVersion=[skipped isKindOfClass:NSString.class]?skipped:nil;
    NSDictionary *release=[LCOrbitUpdateRelease validatedRelease:
        [NSUserDefaults.standardUserDefaults objectForKey:FMUpdateCacheRelease] error:nil];
    if(release && [LCOrbitUpdateRelease shouldOfferRelease:release installedVersion:FM_MENU_VERSION
        skippedVersion:skippedVersion]) {
        [self offerUpdateRelease:release automatic:YES];
        return;
    }
    // No offerable cache: a stale cache (older/equal/skipped version)
    // must not end the check here. The old code returned whenever any
    // cache existed, so a release published after the cache was written
    // was never detected on this page. Fetch fresh instead.
    // requestedAutomaticUpdate is only an in-flight latch (viewDidAppear
    // + DidBecomeActive + cache notification can all fire together); it
    // is cleared on completion so a failed check retries next time
    // instead of latching off for the life of this controller.
    if(self.requestedAutomaticUpdate) return;
    self.requestedAutomaticUpdate=YES;
    self.checkingUpdate=YES;
    __weak typeof(self) weakSelf=self;
    FMFetchUpdateRelease(15,^(NSDictionary *fetched,NSError *error,NSUInteger sequence) {
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self) owner=weakSelf;
            if(!owner) return;
            // Cache even if Settings was closed; only a currently visible
            // root may offer it. Keep the checking guard during the cache
            // notification so it cannot re-enter and fetch again, then
            // evaluate the fetched release directly (no recursion: a
            // not-newer result must not trigger another fetch).
            if(fetched && BoolPref(@"autoCheckUpdate",YES)) FMCacheUpdateRelease(fetched,sequence);
            owner.checkingUpdate=NO;
            owner.requestedAutomaticUpdate=NO;
            if(!fetched || !BoolPref(@"autoCheckUpdate",YES)) return;
            if(!FMHostUI() || ![owner isSettingsRootVisible] || owner.presentedViewController) return;
            NSDictionary *valid=[LCOrbitUpdateRelease validatedRelease:fetched error:nil];
            if(valid && [LCOrbitUpdateRelease shouldOfferRelease:valid installedVersion:FM_MENU_VERSION
                skippedVersion:skippedVersion])
                [owner offerUpdateRelease:valid automatic:YES];
        });
    });
}
- (void)cancelSkippedVersion {
    // 与源页/更新弹窗共用同一跳过记录，两处一起清。
    [HostDefaults() removeObjectForKey:Pref(@"skippedUpdateVersion")];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"LC-SanHeYi.skippedUpdateVersion"];
    [self rebuild];
    [self presentUpdateResult:@"已取消跳过" message:@"下次自动检测更新时会再提示被跳过的版本。" showRepository:NO];
}
- (void)checkForUpdates {
    Class cls = NSClassFromString(@"LCUpdaterSelfUpdate");
    id updater = cls ? [cls performSelector:@selector(sharedUpdater)] : nil;
    if (!updater) { [self presentUpdateResult:@"检查更新失败" message:@"更新检查器未加载，请重启 LiveContainer 后再试。" showRepository:NO]; return; }
    __weak typeof(self) weakSelf = self;
    void (^done)(id, NSError *) = ^(id info, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!weakSelf) return;
            BOOL newer = info && [[info valueForKey:@"isNewer"] boolValue];
            if (newer) {
                // Same unified alert as module settings: 立即更新 installs
                // online right here instead of sending the user elsewhere.
                if (!LCUpdaterPresentPluginUpdateAlert(weakSelf)) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.6*NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        if ([weakSelf isSettingsRootVisible] && !weakSelf.presentedViewController)
                            LCUpdaterPresentPluginUpdateAlert(weakSelf);
                    });
                }
            } else if (error) {
                [weakSelf presentUpdateResult:@"检查更新失败" message:[NSString stringWithFormat:@"检查更新失败：\n%@", error.localizedDescription ?: @"网络错误"] showRepository:NO];
            } else {
                [weakSelf presentUpdateResult:@"已是最新版本" message:[NSString stringWithFormat:@"当前版本 %@\n仓库 boshao1996/LC-SanHeYi 没有更新的版本。", FM_MENU_VERSION] showRepository:NO];
            }
        });
    };
    ((void (*)(id, SEL, BOOL, id))objc_msgSend)(updater, @selector(checkForUpdateForced:completion:), YES, done);
}
- (void)restorePreviousVersion {
    LCUpdaterPresentRestorePreviousVersion(self);
}
- (void)openCompatibility {
    FMSettingsSectionController *detail=[[FMSettingsSectionController alloc] initWithSection:@"compatibility"];
    [self.navigationController pushViewController:detail animated:YES];
}
- (void)openApps {
    FMSettingsSectionController *detail=[[FMSettingsSectionController alloc] initWithSection:@"apps"];
    [self.navigationController pushViewController:detail animated:YES];
}
- (void)openSharedTweaks {
    if(!FMHostUI()) return;
    LCOrbitSharedTweaksViewController *manager=
        [[LCOrbitSharedTweaksViewController alloc]
            initWithBackground:FMThemeColor(FMColorBackground)
            surface:FMThemeColor(FMColorSurface)
            text:FMThemeColor(FMColorText)
            secondary:FMThemeColor(FMColorSecondary)
            accent:FMAccent()];
    [self.navigationController pushViewController:manager animated:YES];
}
- (void)rebuild {
    if(!self.isViewLoaded || !self.contentScroll) return;
    self.view.backgroundColor=FMThemeColor(FMColorBackground);
    UIScrollView *scroll=self.contentScroll;
    CGFloat oldOffset=scroll.contentOffset.y;
    for(UIView *view in [scroll.subviews copy])
        if([view isKindOfClass:UIStackView.class]) [view removeFromSuperview];
    UIStackView *stack=[UIStackView new];
    stack.axis=UILayoutConstraintAxisVertical;
    stack.alignment=UIStackViewAlignmentFill;
    stack.spacing=12;
    stack.translatesAutoresizingMaskIntoConstraints=NO;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-18],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:18],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-36],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-36]
    ]];
    FMManager *manager=[FMManager shared];
    // Interaction is inline on the root settings page. Less frequently
    // used management sections navigate.
    [manager populateSettingsCategory:@"behavior" stack:stack];
    UIView *secondGap=[UIView new];
    [secondGap.heightAnchor constraintEqualToConstant:12].active=YES;
    [stack addArrangedSubview:secondGap];
    // 宠物商店系统（上游移植）：形态切换 + 宠物形象/主题商店入口。
    [manager section:@"宠物" sub:nil in:stack];
    BOOL petMode=BoolPref(@"petInBead",NO);
    UIControl *formRow=[self navigationRow:@"侧边栏形态"
                                  subtitle:LCOrbitInterfaceFormLabel(petMode)
                                    symbol:@"sidebar.left"
                                badgeColor:[UIColor colorWithRed:94/255.0 green:92/255.0 blue:230/255.0 alpha:1]
                                    action:@selector(pickInterfaceForm)];
    [formRow.heightAnchor constraintEqualToConstant:60].active=YES;
    NSString *petName=StringPref(@"petSelectedName",@"");
    UIControl *petRow=[self navigationRow:@"宠物形象"
                                 subtitle:petName.length?petName:@"未选择，点开去主题商店下载"
                                   symbol:@"pawprint.fill"
                               badgeColor:[UIColor colorWithRed:1 green:149/255.0 blue:0 alpha:1]
                                   action:@selector(openPetSettings)];
    [petRow.heightAnchor constraintEqualToConstant:60].active=YES;
    UIView *petCard=FMCreateGroupedCard(@[formRow,petRow],58);
    if(petCard) [stack addArrangedSubview:petCard];
    UIView *petGap=[UIView new];
    [petGap.heightAnchor constraintEqualToConstant:12].active=YES;
    [stack addArrangedSubview:petGap];
    [manager section:@"插件管理中心" sub:nil in:stack];
    UIControl *apps=[self navigationRow:@"应用管理" subtitle:FMHostUI()?@"收藏、排序、自动画中画与独立设置":@"收藏、排序与独立设置"
                               symbol:@"square.stack.3d.up.fill"
                           badgeColor:[UIColor colorWithRed:0/255.0 green:122/255.0 blue:255/255.0 alpha:1.0]
                               action:@selector(openApps)];
    [apps.heightAnchor constraintEqualToConstant:60].active=YES;
    UIControl *compatibility=[self navigationRow:@"应用兼容性" subtitle:@"按 App 选择兼容性启动方式"
        symbol:@"checkmark.shield.fill"
        badgeColor:[UIColor colorWithRed:255/255.0 green:149/255.0 blue:0/255.0 alpha:1.0]
        action:@selector(openCompatibility)];
    [compatibility.heightAnchor constraintEqualToConstant:60].active=YES;
    UIControl *shared=nil;
    if(FMHostUI()) {
        shared=[self navigationRow:@"插件管理中心" subtitle:@"按 App 分配、启停和批量共享"
                                   symbol:@"puzzlepiece.extension.fill"
                               badgeColor:[UIColor colorWithRed:88/255.0 green:86/255.0 blue:214/255.0 alpha:1.0]
                                   action:@selector(openSharedTweaks)];
        [shared.heightAnchor constraintEqualToConstant:60].active=YES;
    }
    NSMutableArray<UIView *> *mgmtRows=[NSMutableArray array];
    if(apps) [mgmtRows addObject:apps];
    if(compatibility) [mgmtRows addObject:compatibility];
    if(shared) [mgmtRows addObject:shared];
    UIView *mgmtCard=FMCreateGroupedCard(mgmtRows,58);
    if(mgmtCard) [stack addArrangedSubview:mgmtCard];
    UIView *space=[UIView new];[space.heightAnchor constraintEqualToConstant:14].active=YES;
    [stack addArrangedSubview:space];
    [manager appendResetStyleRow:stack];
    // Keep About/Updates at the very bottom, below Reset as requested.
    UIView *aboutGap=[UIView new];
    [aboutGap.heightAnchor constraintEqualToConstant:14].active=YES;
    [stack addArrangedSubview:aboutGap];
    [manager section:@"配置与关于" sub:nil in:stack];
    NSString *version=[NSString stringWithFormat:@"v%@ · %@",FM_MENU_VERSION,FMCommitSummary()];
    UIControl *versionRow=[self navigationRow:@"当前版本" subtitle:version
        symbol:@"info.circle.fill"
        badgeColor:[UIColor colorWithRed:142/255.0 green:142/255.0 blue:147/255.0 alpha:1.0]
        action:NULL];
    versionRow.userInteractionEnabled=YES;
    [versionRow addTarget:self action:@selector(versionRowTapped:) forControlEvents:UIControlEventTouchUpInside];
    UILongPressGestureRecognizer *press=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleEasterEggPress:)];
    press.minimumPressDuration=0.55;
    [versionRow addGestureRecognizer:press];
    [versionRow.heightAnchor constraintEqualToConstant:60].active=YES;
    // 自动检测更新开关只在管理页保留（同键 autoCheckUpdate），
    // 微珠设置页不再重复一份，避免两处状态打架。
    UIControl *checkRow=[self navigationRow:@"检测更新"
        subtitle:self.checkingUpdate?@"正在检查最新发布版…":@"检查 LC三合一 最新发布版"
        symbol:@"arrow.triangle.2.circlepath.circle.fill"
        badgeColor:[UIColor colorWithRed:52/255.0 green:199/255.0 blue:89/255.0 alpha:1.0]
        action:@selector(checkForUpdates)];
    // 右边保持原来的箭头样式，整行点击检测更新
    [checkRow.heightAnchor constraintEqualToConstant:60].active=YES;
    id skippedRaw=[HostDefaults() objectForKey:Pref(@"skippedUpdateVersion")]
        ?: [NSUserDefaults.standardUserDefaults stringForKey:@"LC-SanHeYi.skippedUpdateVersion"];
    NSString *skippedVersion=[skippedRaw isKindOfClass:NSString.class]?skippedRaw:nil;
    UIControl *skippedRow=nil;
    if(skippedVersion.length) {
        skippedRow=[self navigationRow:[NSString stringWithFormat:@"已跳过版本 v%@",skippedVersion]
            subtitle:@"点击取消跳过，下次自动检测会再提示此版本"
            symbol:@"bell.slash.circle.fill"
            badgeColor:[UIColor colorWithRed:255/255.0 green:149/255.0 blue:0/255.0 alpha:1.0]
            action:@selector(cancelSkippedVersion)];
        [skippedRow.heightAnchor constraintEqualToConstant:60].active=YES;
    }
    UIControl *restoreRow=[self navigationRow:LCUpdaterRestorePreviousTitle()
        subtitle:@"回退到上一个正式版，当前版本自动备份"
        symbol:@"arrow.uturn.backward.circle.fill"
        badgeColor:[UIColor colorWithRed:255/255.0 green:149/255.0 blue:0/255.0 alpha:1.0]
        action:@selector(restorePreviousVersion)];
    [restoreRow.heightAnchor constraintEqualToConstant:60].active=YES;
    UIControl *repository=[self navigationRow:@"GitHub 仓库"
        subtitle:@"github.com/boshao1996/LC-SanHeYi"
        symbol:@"link.circle.fill"
        badgeColor:[UIColor colorWithRed:0/255.0 green:122/255.0 blue:255/255.0 alpha:1.0]
        action:@selector(openRepository)];
    [repository.heightAnchor constraintEqualToConstant:60].active=YES;
    UIControl *nativeRepository=[self navigationRow:@"LC-iOSNative 仓库"
        subtitle:@"iOS原生桌面插件 · github.com/boshao1996/LC-iOSNative"
        symbol:@"link.circle.fill"
        badgeColor:[UIColor colorWithRed:88/255.0 green:86/255.0 blue:214/255.0 alpha:1.0]
        action:@selector(openNativeRepository)];
    [nativeRepository.heightAnchor constraintEqualToConstant:60].active=YES;
    UIControl *logRow=[self navigationRow:@"日志"
        subtitle:[LCOrbitCrashLog hasPendingCrash]?@"有新的闪退日志，点开查看复制":@"闪退自动记录，可查看、复制、分享、清空"
        symbol:@"doc.text.fill"
        badgeColor:[UIColor colorWithRed:255/255.0 green:59/255.0 blue:48/255.0 alpha:1.0]
        action:@selector(openCrashLog)];
    [logRow.heightAnchor constraintEqualToConstant:60].active=YES;
    UIControl *copyright=[self navigationRow:@"反馈Bug联系VX:BoShao_Btc"
        subtitle:nil
        symbol:@"c.circle.fill"
        badgeColor:[UIColor colorWithRed:142/255.0 green:142/255.0 blue:147/255.0 alpha:1.0]
        action:@selector(openWeChatContact)];
    [copyright.heightAnchor constraintEqualToConstant:60].active=YES;
    UILabel *copyrightTitle=(UILabel *)[copyright viewWithTag:9236];
    if([copyrightTitle isKindOfClass:UILabel.class]) {
        NSMutableAttributedString *copyrightText=[[NSMutableAttributedString alloc] initWithString:@"反馈Bug联系VX:BoShao_Btc" attributes:@{NSFontAttributeName:[UIFont systemFontOfSize:15 weight:UIFontWeightMedium],NSForegroundColorAttributeName:FMThemeColor(FMColorText)}];
        [copyrightText addAttribute:NSForegroundColorAttributeName value:[UIColor colorWithRed:224/255.0 green:49/255.0 blue:49/255.0 alpha:1.0] range:NSMakeRange(@"反馈Bug联系VX:".length,@"BoShao_Btc".length)];
        copyrightTitle.attributedText=copyrightText;
    }
    NSMutableArray<UIView *> *configRows=[NSMutableArray array];
    if(versionRow) [configRows addObject:versionRow];
    if(checkRow) [configRows addObject:checkRow];
    if(skippedRow) [configRows addObject:skippedRow];
    if(restoreRow) [configRows addObject:restoreRow];
    if(repository) [configRows addObject:repository];
    if(nativeRepository) [configRows addObject:nativeRepository];
    if(logRow) [configRows addObject:logRow];
    if(copyright) [configRows addObject:copyright];
    UIView *configCard=FMCreateGroupedCard(configRows,58);
    if(configCard) [stack addArrangedSubview:configCard];
    [manager note:@"" in:stack];
    dispatch_async(dispatch_get_main_queue(), ^{
        if(self.contentScroll!=scroll || !scroll.window) return;
        [scroll layoutIfNeeded];
        CGFloat maxY=MAX(0,scroll.contentSize.height-scroll.bounds.size.height);
        [scroll setContentOffset:CGPointMake(0,MIN(oldOffset,maxY)) animated:NO];
    });
}
@end

@implementation FMSettingsSectionController
- (instancetype)initWithSection:(NSString *)key {
    if((self=[super initWithNibName:nil bundle:nil])) _sectionKey=[key copy];
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if(@available(iOS 11.0, *)) {
        self.navigationItem.largeTitleDisplayMode=UINavigationItemLargeTitleDisplayModeNever;
    }
    NSDictionary *titles=@{@"apps":@"应用管理",@"compatibility":@"应用兼容性"};
    self.title=titles[self.sectionKey]?:@"设置";
    self.view.backgroundColor=FMThemeColor(FMColorBackground);
    UIScrollView *scroll=[UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints=NO;
    scroll.backgroundColor=UIColor.clearColor;
    scroll.alwaysBounceVertical=YES;
    scroll.showsVerticalScrollIndicator=YES;
    [self.view addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    self.contentScroll=scroll;
    [self rebuild];
}
- (void)rebuild {
    if(!self.isViewLoaded || !self.contentScroll) return;
    self.view.backgroundColor=FMThemeColor(FMColorBackground);
    UIScrollView *scroll=self.contentScroll;
    CGFloat offset=scroll.contentOffset.y;
    for(UIView *child in [scroll.subviews copy])
        if([child isKindOfClass:UIStackView.class]) [child removeFromSuperview];
    UIStackView *stack=[UIStackView new];
    stack.axis=UILayoutConstraintAxisVertical;
    stack.alignment=UIStackViewAlignmentFill;
    stack.spacing=12;
    stack.translatesAutoresizingMaskIntoConstraints=NO;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-18],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-32],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-36]
    ]];
    [[FMManager shared] populateSettingsCategory:self.sectionKey stack:stack];
    dispatch_async(dispatch_get_main_queue(), ^{
        if(self.contentScroll!=scroll || !scroll.window) return;
        [scroll layoutIfNeeded];
        CGFloat maxY=MAX(0,scroll.contentSize.height-scroll.bounds.size.height);
        [scroll setContentOffset:CGPointMake(0,MIN(offset,maxY)) animated:NO];
    });
}
@end

// The old standalone entrypoint is now one Orbit module. Core owns lifecycle notifications.
@interface LCFloatingMenuModule : NSObject <LCOrbitModule>
@property(nonatomic,strong) id launchFailureObserver;
@property(nonatomic,strong) id taskMenuObserver;
@property(nonatomic,strong) id configurationObserver;
@property(nonatomic,strong) id configurationFailureObserver;
@end
@implementation LCFloatingMenuModule
- (NSString *)moduleIdentifier { return @"FloatingMenu"; }
- (void)orbitDidStartWithContext:(LCOrbitContext *)context {
    FMSetModuleOn(YES);
    FMShakeSync();
    [[FMManager shared] invalidatePendingLaunch];
    [FMManager shared].orbitContext=context;
    BOOL hostUI=FMHostUI();
    if(hostUI) {
        if([LCOrbitMultitask isEnabled]) {
            NSError *error=nil;
            if(![LCOrbitMultitask setEnabled:YES error:&error]) {
                [LCOrbitMultitask setEnabled:NO error:nil];
                FMLog(@"multitask-unavailable",error.localizedDescription);
            }
        }
        __weak FMManager *manager=[FMManager shared];
        self.launchFailureObserver=[NSNotificationCenter.defaultCenter addObserverForName:LCOrbitMultitaskLaunchFailedNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                NSError *error=note.userInfo[@"error"];
                FMLog(@"multitask-launch-failed",error.localizedDescription);
                [manager showMessage:@"多任务启动失败" details:error.localizedDescription?:@"请从 LC 检查应用。"];
            }];
        self.taskMenuObserver=[NSNotificationCenter.defaultCenter addObserverForName:LCOrbitMultitaskMenuRequestedNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                [manager showMultitaskMenuExpanded:[note.userInfo[@"expanded"] boolValue]];
            }];
        self.configurationObserver=[NSNotificationCenter.defaultCenter addObserverForName:LCOrbitMultitaskConfigurationChangedNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                if(manager.launchPending &&
                   (manager.launchMultitaskMode!=[LCOrbitMultitask isUserMultitaskEnabled] ||
                    ![[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"]))
                    [manager invalidatePendingLaunch];
                if(manager.isOpen && !manager.settingsWindow &&
                   [LCOrbitMultitask shouldShowFloatingMenu]) [manager requestAppsRefresh];
                else [manager refreshUI];
            }];
        self.configurationFailureObserver=[NSNotificationCenter.defaultCenter addObserverForName:@"LCOrbitConfigurationWriteFailed"
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                NSError *error=note.userInfo[@"error"];
                FMLog(@"configuration-save-failed",error.localizedDescription);
                [manager showMessage:@"配置未保存" details:error.localizedDescription?:@"请检查 LCOrbit/config.json。"];
            }];
        FMSyncSharedTweaks(nil);
    }
    FMLog(@"dylib-loaded",hostUI?@"orbit-module context=lc-host":@"orbit-module");
    if(hostUI) FMLog(@"host-ready",@"JSON configuration and logs in Documents/LCOrbit");
    // Let the rest of TweakLoader complete before auditing loaded images.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.0*NSEC_PER_SEC)),
                   dispatch_get_main_queue(),^{
        [LCOrbitTweakAudit captureSnapshot];
    });
    [[FMManager shared] installIfPossible];
    [[FMManager shared] checkOrbUpdateIfNeeded];
    if(hostUI) {
        [[FMManager shared] checkAutoLaunchLastAppIfNeeded];
    } else {
        [[FMManager shared] rememberCurrentApp];
    }
}
- (void)orbitDidReceiveLifecycleEvent:(NSString *)event scene:(UIWindowScene *)scene {
    FMManager *manager=[FMManager shared];
    if([event isEqualToString:UIApplicationDidEnterBackgroundNotification] ||
       [event isEqualToString:UIApplicationWillResignActiveNotification] ||
       [event isEqualToString:UISceneWillDeactivateNotification]) {
        UIApplication.sharedApplication.idleTimerDisabled=NO;
        if(!scene || scene==manager.window.windowScene || scene==manager.settingsWindow.windowScene) {
            [manager invalidatePendingLaunch];
            if(manager.appsScroll) [manager persistAppsScroll];
            [manager cancelAppearanceCheck];
            // 省电：退后台/失活停宿主 tab 轮询；回前台 DidBecomeActive
            // 走下方 installIfPossible 重启（模块关时门控挡住不复活）。
            [manager stopHostTabPolling];
        }
        return;
    }
    if([event isEqualToString:UISceneDidDisconnectNotification]) {
        if(scene && (scene==manager.window.windowScene || scene==manager.settingsWindow.windowScene))
            [manager detachFromScene];
        return;
    }
    if([event isEqualToString:UIApplicationDidReceiveMemoryWarningNotification]) return;
    if(FMHostUI() && ([event isEqualToString:UIApplicationDidBecomeActiveNotification] ||
                    [event isEqualToString:@"orbit.retry"])) {
        NSError *error=nil;
        if(![LCOrbitStorage reloadWithError:&error]) FMLog(@"configuration-invalid",error.localizedDescription);
        {
            NSError *hooksError=nil;
            if(![LCOrbitMultitask installHooksWithError:&hooksError]) FMLog(@"multitask-unavailable",hooksError.localizedDescription);
        }
        [LCOrbitMultitask refreshPresentation];
        [manager refreshUI];
        FMSyncSharedTweaks(nil);
    }
    [manager installIfPossible];
    if(FMHostUI()) {
        [manager checkOrbUpdateIfNeeded];
        [manager checkAutoLaunchLastAppIfNeeded];
    }
}
- (void)orbitWillStop {
    // 关悬浮球联动：摇一摇传感器、保活、常亮立即停；方向解锁经
    // FMModuleEnabled 门控失效。用户存值不动，重开模块自动恢复。
    FMSetModuleOn(NO);
    FMShakeSync();
    FMKeepAliveStop();
    UIApplication.sharedApplication.idleTimerDisabled=NO;
    if(self.configurationFailureObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:self.configurationFailureObserver];
        self.configurationFailureObserver=nil;
    }
    if(self.configurationObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:self.configurationObserver];
        self.configurationObserver=nil;
    }
    if(self.taskMenuObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:self.taskMenuObserver];
        self.taskMenuObserver=nil;
    }
    if(self.launchFailureObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:self.launchFailureObserver];
        self.launchFailureObserver=nil;
    }
    FMManager *manager=[FMManager shared];
    if(FMHostUI()) {
        // Core has already persisted module=off. Restore native presentation
        // without erasing the user's saved multitask/menu preferences.
        [LCOrbitMultitask refreshPresentation];
        [LCOrbitMultitask forgetWindow:nil];
    }
    [manager detachFromScene];
    manager.orbitContext=nil;
}
@end
void LCFloatingMenuRegisterWithOrbit(LCOrbitCore *core) {
    FMInstallOrientationHooks();
    [core registerModule:[LCFloatingMenuModule new]];
    [LCOrbitHostSettings installWithOpenSettings:^(UIWindowScene *scene) { [[FMManager shared] openSettingsInScene:scene]; }];
}
