#import "LCOrbitMultitask.h"
#import "LCOrbitHost.h"
#import "LCOrbitStorage.h"
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>

NSString *const LCOrbitMultitaskLaunchFailedNotification=@"LCOrbitMultitaskLaunchFailed";
NSString *const LCOrbitMultitaskMenuRequestedNotification=@"LCOrbitMultitaskMenuRequested";
NSString *const LCOrbitMultitaskConfigurationChangedNotification=@"LCOrbitMultitaskConfigurationChanged";
NSString *const LCOrbitMultitaskDidShowHomeNotification=@"LCOrbitMultitaskDidShowHome";
static NSString *const EnabledKey=@"LCFloatingMenu.fullscreenMultitask";
static NSString *const SwitcherPresentationKey=@"LCFloatingMenu.taskSwitcherPresentation";
static NSString *const PreviousModeKey=@"LCFloatingMenu.previousMultitaskMode";
static NSString *const AutoPiPKey=@"LCFloatingMenu.autoPiPApps";

@interface LCOrbitTaskWindow : NSObject
@property(nonatomic,weak) id window;
@property(nonatomic,copy) NSString *bundle, *container;
@property(nonatomic,copy) NSString *folder;
@property(nonatomic,copy) NSString *token;
@property(nonatomic) BOOL closing;
@end
@implementation LCOrbitTaskWindow @end

static NSMutableArray<LCOrbitTaskWindow *> *TaskWindows;
static __weak id ActiveWindow;
static NSUUID *PendingLaunch;
static NSDictionary *PendingGuest;
static BOOL DockSingleWindowMode;

static id Call(id object,NSString *name) {
    SEL selector=NSSelectorFromString(name);
    return [object respondsToSelector:selector]?((id(*)(id,SEL))objc_msgSend)(object,selector):nil;
}
static NSUserDefaults *SharedDefaults(void) { return Call(NSUserDefaults.class,@"lcSharedDefaults"); }
static BOOL Fail(NSError **error,NSString *message) {
    if(error) *error=[NSError errorWithDomain:@"LCOrbitMultitask" code:1
        userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}
static Class NativeManager(void) {
    Class manager=NSClassFromString(@"MultitaskWindowManager") ?: NSClassFromString(@"LiveContainerSwiftUI.MultitaskWindowManager");
    if(manager)return manager;
    // Swift's Objective-C runtime name may differ from the module-qualified
    // spelling. Locate the host bridge by its published selector instead.
    unsigned int count=0;
    Class *classes=objc_copyClassList(&count);
    for(unsigned int i=0;i<count;i++) {
        Class candidate=classes[i];
        const char *name=class_getName(candidate);
        if(name&&strstr(name,"MultitaskWindowManager")&&class_getClassMethod(candidate,NSSelectorFromString(@"orbitSupportsNativeTaskWindows"))) {
            manager=candidate;break;
        }
    }
    free(classes);
    return manager;
}
static void DismissTaskOverview(void) {
    Class switcher=NSClassFromString(@"LCOrbitTaskSwitcher");SEL dismiss=NSSelectorFromString(@"dismiss");
    if([switcher respondsToSelector:dismiss]) ((void(*)(id,SEL))objc_msgSend)(switcher,dismiss);
}
static NSDictionary *NativeTask(NSDictionary *guest) {
    if(![guest isKindOfClass:NSDictionary.class] || ![guest[@"path"] isKindOfClass:NSString.class] ||
       ![guest[@"uuid"] isKindOfClass:NSString.class]) return nil;
    Class manager=NativeManager();SEL query=NSSelectorFromString(@"orbitTaskForBundleId:dataUUID:");
    id task=[manager respondsToSelector:query]?((id(*)(id,SEL,id,id))objc_msgSend)(manager,query,guest[@"path"],guest[@"uuid"]):nil;
    return [task isKindOfClass:NSDictionary.class]?task:nil;
}
static BOOL TaskPathComponent(id value) {
    return [value isKindOfClass:NSString.class] && [value length] &&
        ![value isEqualToString:@"."] && ![value isEqualToString:@".."] &&
        [value rangeOfString:@"/"].location==NSNotFound && [value rangeOfString:@"\\"].location==NSNotFound;
}
static NSString *CanonicalFolder(id path) {
    if(![path isKindOfClass:NSString.class] || ![path length]) return nil;
    return [[path stringByStandardizingPath] stringByResolvingSymlinksInPath];
}
static BOOL MatchingNativeTask(NSDictionary *guest,NSDictionary *task) {
    NSString *folder=CanonicalFolder(guest[@"folder"]);
    return folder.length && [task[@"running"] boolValue] && [task[@"bundle"] isEqual:guest[@"path"]] &&
        [task[@"container"] isEqual:guest[@"uuid"]] && [folder isEqual:CanonicalFolder(task[@"folder"])];
}
static NSString *AutomaticPiPIdentity(NSDictionary *guest) {
    if(![guest isKindOfClass:NSDictionary.class] || [guest[@"builtin"] boolValue]) return nil;
    id identity=guest[@"identity"];
    if(![identity isKindOfClass:NSString.class]) return nil;
    NSArray *parts=[identity componentsSeparatedByString:@"/"];
    if(parts.count!=2 || ![@[@"private",@"shared"] containsObject:parts[0]] ||
       !TaskPathComponent(parts[1]) || ![parts[1] isEqual:guest[@"path"]]) return nil;
    return identity;
}
static void RefreshAutomaticPiP(void) {
    Class automatic=NSClassFromString(@"LCOrbitAutomaticPiP");
    SEL refresh=NSSelectorFromString(@"refresh");
    if([automatic respondsToSelector:refresh]) ((void(*)(id,SEL))objc_msgSend)(automatic,refresh);
}
static void SetVisible(id window,BOOL visible) {
    id scene=Call(window,@"appSceneVC");
    SEL pip=NSSelectorFromString(@"shouldIgnoreSceneUpdates");
    if([scene respondsToSelector:pip] && ((BOOL(*)(id,SEL))objc_msgSend)(scene,pip)) return;
    SEL selector=NSSelectorFromString(@"orbit_setVisible:");
    if([window respondsToSelector:selector]) { ((void(*)(id,SEL,BOOL))objc_msgSend)(window,selector,visible); return; }
    // 钩子未装上时 orbit_setVisible: 不存在，旧逻辑直接无操作，
    // 从列表打开的窗口点房子就没反应。兜底直接隐藏/显示窗口视图。
    id view=Call(window,@"view");
    SEL setHidden=NSSelectorFromString(@"setHidden:");
    SEL setAlpha=NSSelectorFromString(@"setAlpha:");
    if([view respondsToSelector:setAlpha]) ((void(*)(id,SEL,double))objc_msgSend)(view,setAlpha,visible?1:0);
    if([view respondsToSelector:setHidden]) ((void(*)(id,SEL,BOOL))objc_msgSend)(view,setHidden,!visible);
}
static void FinishLaunch(NSUUID *token,NSNumber *pid,NSError *error) {
    if(PendingLaunch!=token) return;
    PendingLaunch=nil;
    PendingGuest=nil;
    if(!error && pid.intValue>0) { RefreshAutomaticPiP();return; }
    if(!error) Fail(&error,@"LC 未返回有效的多任务进程，请从 LC 检查应用。 ");
    [NSNotificationCenter.defaultCenter postNotificationName:LCOrbitMultitaskLaunchFailedNotification
        object:LCOrbitMultitask.class userInfo:@{@"error":error}];
}

// Guest video auto-pause: the players live in the Guest process, so the
// host only signals the exact bundle+container over Darwin notifications;
// LCOrbitGuestVideoAutoPause in that Guest pauses/resumes its own video.
static void SignalGuestVideo(NSString *action,NSString *bundle,NSString *container) {
    if(!TaskPathComponent(bundle) || !TaskPathComponent(container)) return;
    NSString *name=[NSString stringWithFormat:
        @"com.dompling.lcorbit.guest-video-%@.%@.%@",action,bundle,container];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)name,NULL,NULL,YES);
}
// PiP 任务身份：窗口场景 shouldIgnoreSceneUpdates，或 PiPManager
// displayingVC 正是该窗口的场景。只豁免这一份，其他任务照常信号。
static BOOL WindowIsPiPTask(id window) {
    if(!window || ![LCOrbitMultitask isPiPActive]) return NO;
    id scene=Call(window,@"appSceneVC");
    SEL ignore=NSSelectorFromString(@"shouldIgnoreSceneUpdates");
    if([scene respondsToSelector:ignore] &&
       ((BOOL(*)(id,SEL))objc_msgSend)(scene,ignore)) return YES;
    id manager=Call(NSClassFromString(@"PiPManager"),@"shared");
    id displaying=Call(manager,@"displayingVC");
    return displaying && scene && displaying==scene;
}
static NSString *PiPTaskKey(void) {
    for(LCOrbitTaskWindow *entry in [TaskWindows copy])
        if(entry.window && WindowIsPiPTask(entry.window))
            return [NSString stringWithFormat:@"%@/%@",entry.bundle,entry.container];
    return nil;
}
static void SignalWindowVideo(NSString *action,id window) {
    // PiP 任务不发暂停类信号；playing 照常（进入任务续播）。
    if(![action isEqualToString:@"playing"] && WindowIsPiPTask(window)) return;
    for(LCOrbitTaskWindow *entry in [TaskWindows copy])
        if(entry.window==window) {
            SignalGuestVideo(action,entry.bundle,entry.container);
            return;
        }
}
static void SignalAllGuestVideo(NSString *action) {
    // PiP 活跃只豁免 PiP 那一份任务，其他任务照常暂停/信号；
    // 旧版整体返回，其他任务视频在后台继续播。
    NSString *pipKey=[action isEqualToString:@"playing"]?nil:PiPTaskKey();
    NSMutableSet<NSString *> *sent=[NSMutableSet set];
    for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
        if(!entry.window) continue;
        NSString *key=[NSString stringWithFormat:@"%@/%@",entry.bundle,entry.container];
        if([key isEqualToString:pipKey] || [sent containsObject:key]) continue;
        [sent addObject:key];
        SignalGuestVideo(action,entry.bundle,entry.container);
    }
    id nativeTasks=Call(NativeManager(),@"orbitRunningTasks");
    if([nativeTasks isKindOfClass:NSArray.class])
        for(id task in nativeTasks) {
            if(![task isKindOfClass:NSDictionary.class] || ![task[@"running"] boolValue]) continue;
            NSString *key=[NSString stringWithFormat:@"%@/%@",task[@"bundle"],task[@"container"]];
            if([key isEqualToString:pipKey] || [sent containsObject:key]) continue;
            [sent addObject:key];
            SignalGuestVideo(action,task[@"bundle"],task[@"container"]);
        }
}
// 滑入动画未完成时暂缓 playing：didActivateWindow 先登记活动窗口，
// 动画完成/场景就绪后 finish 再发，避免视频在滑入途中提前续播。
static __weak id DeferredPlayingWindow;
static void SignalPlayingDelayed(NSString *bundle,NSString *container) {
    // 原生/轮询路径没有动画完成回调：延迟后复查仍是活动任务才发。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.5*NSEC_PER_SEC)),
                   dispatch_get_main_queue(),^{
        id nativeTasks=Call(NativeManager(),@"orbitRunningTasks");
        if([nativeTasks isKindOfClass:NSArray.class])
            for(id task in nativeTasks)
                if([task isKindOfClass:NSDictionary.class] &&
                   [task[@"active"] boolValue] &&
                   [task[@"bundle"] isEqual:bundle] &&
                   [task[@"container"] isEqual:container]) {
                    SignalGuestVideo(@"playing",bundle,container);
                    return;
                }
        for(LCOrbitTaskWindow *entry in [TaskWindows copy])
            if(entry.window && entry.window==ActiveWindow &&
               [entry.bundle isEqual:bundle] &&
               [entry.container isEqual:container]) {
                SignalGuestVideo(@"playing",bundle,container);
                return;
            }
    });
}
static void InstallAppLifecycleVideoSignals(void);
static void PauseAllGuestVideo(void) {
    InstallAppLifecycleVideoSignals();
    SignalAllGuestVideo(@"background");
}
// LC leaving to the home screen / another app, and coming back: the
// host reliably gets these notifications, the Guest process does not.
// Signal every Guest so its video stays paused on return instead of
// auto-resuming behind the app list.
// Opening a running task from the LC app list uses the native window
// path: no didActivateWindow, no launchGuest, so no "playing" signal
// and the video would not resume. Watch the native active-task
// identity; a transition into a task is a genuine entry.
static NSString *LastActiveNativeKey;
// 新布局（顶部小卡+中间大窗口+底部坞）切换选中时，中间大窗口
// 把选中任务的实时画面 alpha 置 1，下面的可见窗口轮询会把
// “预览画面变可见”误判成真正进入应用而发 playing 续播。切换器
// 打开期间只预览不进入：不发续播、也不更新基线，这样取消返回
// 原应用不续播；点中间大卡真正进入时，activateTask 的 native
// 路径 / orbit_activate 的 didActivateWindow 本来就会发 playing，
// 不靠这里补发。iPhone/iPad 布局与列表/悬浮球进入的 #244 行为
// 不受影响（presentation!=2 直接放行）。
static BOOL TopRowSwitcherPreviewing(void) {
    // 三种布局（新/iPhone/iPad）预览都保护：切换器打开期间只预览
    // 不进入，不发续播。真正进入走 activateTask/didActivateWindow。
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if(![scene isKindOfClass:UIWindowScene.class]) continue;
        for(UIWindow *window in ((UIWindowScene *)scene).windows)
            if(!window.hidden &&
               [window.accessibilityIdentifier
                   isEqualToString:@"orbit.task.overview"])
                return YES;
    }
    return NO;
}
static void CheckNativeActiveTransition(void) {
    if(![LCOrbitMultitask isUserMultitaskEnabled]) return;
    BOOL previewing=TopRowSwitcherPreviewing();
    NSString *key=nil;
    id nativeTasks=Call(NativeManager(),@"orbitRunningTasks");
    if([nativeTasks isKindOfClass:NSArray.class])
        for(id task in nativeTasks)
            if([task isKindOfClass:NSDictionary.class] &&
               [task[@"active"] boolValue]) {
                key=[NSString stringWithFormat:@"%@/%@",
                     task[@"bundle"],task[@"container"]];
                if(key && !previewing &&
                   ![key isEqualToString:LastActiveNativeKey])
                    SignalPlayingDelayed(task[@"bundle"],task[@"container"]);
                break;
            }
    if(!previewing) LastActiveNativeKey=key;
    // Same for plugin task windows: swipe-switching between tasks can
    // bring a window forward without didActivateWindow. A change in
    // which window is visible is a genuine entry; cancelling the
    // switcher keeps the same visible window, so no resume there.
    static NSString *lastVisibleKey;
    static BOOL visibleBaselineSet;
    NSString *visibleKey=nil;
    for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
        id view=Call(entry.window,@"view");
        SEL hidden=NSSelectorFromString(@"isHidden");
        SEL alpha=NSSelectorFromString(@"alpha");
        if(entry.window && view && [view respondsToSelector:hidden] &&
           !((BOOL(*)(id,SEL))objc_msgSend)(view,hidden) &&
           (![view respondsToSelector:alpha] ||
            ((double(*)(id,SEL))objc_msgSend)(view,alpha)>.01)) {
            visibleKey=[NSString stringWithFormat:@"%@/%@",
                        entry.bundle,entry.container];
            if(visibleBaselineSet && !previewing &&
               ![visibleKey isEqualToString:lastVisibleKey])
                SignalPlayingDelayed(entry.bundle,entry.container);
            break;
        }
    }
    if(!previewing) {
        visibleBaselineSet=YES;
        lastVisibleKey=visibleKey;
    }
}
static void InstallAppLifecycleVideoSignals(void) {
    static BOOL installed;
    if(installed || ![LCOrbitHost isHostUI]) return;
    installed=YES;
    CheckNativeActiveTransition();
    // 0.5 秒轮询只在前台跑：后台保活期间不停会持续唤醒发热。
    static NSTimer *pollTimer;
    void (^startPoll)(void)=^{
        if(pollTimer) return;
        pollTimer=[NSTimer timerWithTimeInterval:0.5 repeats:YES
            block:^(__unused NSTimer *t) { CheckNativeActiveTransition(); }];
        [NSRunLoop.mainRunLoop addTimer:pollTimer forMode:NSRunLoopCommonModes];
    };
    startPoll();
    NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
    // WillResignActive covers swipe-up-then-cancel and other brief
    // interruptions that never reach the background; the Guest may
    // still auto-resume its video when LC becomes active again.
    [center addObserverForName:UIApplicationWillResignActiveNotification
        object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(__unused NSNotification *note) {
            SignalAllGuestVideo(@"appbackground");
        }];
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification
        object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(__unused NSNotification *note) {
            [pollTimer invalidate]; pollTimer=nil;
            SignalAllGuestVideo(@"appbackground");
        }];
    [center addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(__unused NSNotification *note) {
            startPoll();
            SignalAllGuestVideo(@"appactive");
        }];
}
@implementation LCOrbitMultitask
+ (void)pauseActiveGuestVideoForTaskSwitcher {
    // 切换器打开暂停全部预览任务（不只当前）：预览会把后台任务
    // 窗口露出来，应用可能自启播放。PiP 那份豁免（SignalAll 内判）。
    // 取消切换器不续播，进入任务才发 playing。
    if(!NSThread.isMainThread || ![LCOrbitHost isHostUI]) return;
    SignalAllGuestVideo(@"background");
}
+ (void)deferGuestVideoPlayingForWindow:(id)window {
    DeferredPlayingWindow=window;
    // 兜底：动画完成回调丢失时超时自愈，仍是活动窗口才续播。
    __weak id weakWindow=window;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),
                   dispatch_get_main_queue(),^{
        [self finishDeferredGuestVideoPlayingForWindow:weakWindow];
    });
}
+ (void)finishDeferredGuestVideoPlayingForWindow:(id)window {
    if(DeferredPlayingWindow!=window) return;
    DeferredPlayingWindow=nil;
    // 动画完成时已不是活动窗口（中途回家/切走）就不续播。
    if(ActiveWindow==window) SignalWindowVideo(@"playing",window);
}
+ (void)resumeActiveGuestVideo {
    // Entering the already-current task from the dock: its window is
    // never re-activated, so didActivateWindow cannot resume for us.
    // Only when that window is actually on screen; a home-paused guest
    // must not start playing behind the app list.
    if(!NSThread.isMainThread || ![LCOrbitHost isHostUI] || !ActiveWindow) return;
    id view=Call(ActiveWindow,@"view");
    SEL hidden=NSSelectorFromString(@"isHidden"), alpha=NSSelectorFromString(@"alpha");
    if(!view || ([view respondsToSelector:hidden] &&
                 ((BOOL(*)(id,SEL))objc_msgSend)(view,hidden)) ||
       ([view respondsToSelector:alpha] &&
        ((double(*)(id,SEL))objc_msgSend)(view,alpha)<=.01)) return;
    SignalWindowVideo(@"playing",ActiveWindow);
}
+ (BOOL)isUserMultitaskEnabled {
    LCOrbitPreferences *defaults=[LCOrbitStorage preferences];
    id module=[defaults objectForKey:@"LCOrbit.module.FloatingMenu.enabled"];
    id enabled=[defaults objectForKey:EnabledKey];
    // 默认开启多任务：无存值即开启，宿主与 guest 同一口径；
    // 用户手动关闭后存值 NO 照旧生效。
    return (!module || [module boolValue]) && (!enabled || [enabled boolValue]);
}
+ (BOOL)isEnabled {
    return [LCOrbitHost isHostUI] && [self isUserMultitaskEnabled];
}
+ (BOOL)isDockWindowMode {
    if(![LCOrbitHost isHostUI]) return NO;
    if([self isUserMultitaskEnabled] || DockSingleWindowMode) return YES;
    // Guest dock tap stamps the shared config before handing off via
    // native link; pick it up here so the activation that follows
    // slides in even though no new window is created.
    static NSTimeInterval lastStampCheck=0;
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    if(now-lastStampCheck<1) return NO;
    lastStampCheck=now;
    id stamp=[[LCOrbitStorage preferences] objectForKey:@"LCFloatingMenu.fmDockSingleLaunchAt"];
    if([stamp isKindOfClass:NSNumber.class] && now-[stamp doubleValue]<15) {
        DockSingleWindowMode=YES;
        [[LCOrbitStorage preferences] removeObjectForKey:@"LCFloatingMenu.fmDockSingleLaunchAt"];
        return YES;
    }
    return NO;
}
+ (void)noteSingleWindowLaunch {
    if([LCOrbitHost isHostUI] && ![self isUserMultitaskEnabled]) DockSingleWindowMode=YES;
}
+ (BOOL)hasVisibleTaskWindow {
    // 任务窗口只存在于宿主进程；guest 里直接返回，避免每次重绘都
    // 全量扫描窗口与类表。
    if(!NSThread.isMainThread || ![LCOrbitHost isHostUI]) return NO;
    // 先看已登记窗口；一个可见的都没有时才扫一遍现有窗口
    // （列表原生启动的窗口可能没走插件登记）。
    for(int pass=0;pass<2;pass++) {
        for(id window in [self windows]) {
            id view=Call(window,@"view");
            SEL hidden=NSSelectorFromString(@"isHidden");
            SEL alpha=NSSelectorFromString(@"alpha");
            if(view && [view respondsToSelector:hidden] &&
               !((BOOL(*)(id,SEL))objc_msgSend)(view,hidden) &&
               (![view respondsToSelector:alpha] ||
                ((double(*)(id,SEL))objc_msgSend)(view,alpha)>.01))
                return YES;
        }
        if(pass==0 && [self respondsToSelector:@selector(recordExistingWindows)]) {
            // 扫描限频：已登记窗口的可见判定不受影响，未登记窗口
            // 最多晚 1 秒被认出，不拖慢每次重绘。
            static NSTimeInterval lastScan=0;
            NSTimeInterval now=NSDate.date.timeIntervalSince1970;
            if(now-lastScan>=1) { lastScan=now;[self recordExistingWindows]; }
        }
    }
    // 原生系统窗口只认 active：任务保留运行但已回列表时 running
    // 仍为真，认 running 会让回家意图永远不清、页签被锁死。
    id nativeTasks=Call(NativeManager(),@"orbitRunningTasks");
    if([nativeTasks isKindOfClass:NSArray.class])
        for(id task in nativeTasks)
            if([task isKindOfClass:NSDictionary.class] && [task[@"active"] boolValue])
                return YES;
    return NO;
}
+ (BOOL)isManagingWindows {
    return [self isDockWindowMode] && [self usesAdaptiveSwitcher] && SharedDefaults() &&
        ![self usesNativeTaskWindows];
}
+ (BOOL)usesAdaptiveSwitcher { return YES; }
+ (BOOL)usesNativeTaskWindows {
    // 呈现方式判定必须带开关：旧版不带，iPad 布局时没开多任务也恒为
    // 真，残留坞判定把 hasActiveGuest 永远当真、坞收不掉。
    if(![self isEnabled]||![self usesAdaptiveSwitcher]||[self taskSwitcherPresentation]!=1) return NO;
    Class manager=NativeManager();SEL capability=NSSelectorFromString(@"orbitSupportsNativeTaskWindows");
    return [manager respondsToSelector:capability]&&((BOOL(*)(id,SEL))objc_msgSend)(manager,capability);
}
+ (NSInteger)taskSwitcherPresentation {
    id presentation=[[LCOrbitStorage preferences] objectForKey:SwitcherPresentationKey];
    if(presentation) { NSInteger v=[presentation integerValue]; return (v==1||v==2)?v:0; }
    // 开启多任务时默认进新布局（顶部横排小卡+中间大窗口+底部坞）；
    // 单击切 iPhone 布局、双击切 iPad 布局的逻辑不变，选择后才存储。
    return 2;
}
+ (BOOL)setTaskSwitcherPresentation:(NSInteger)presentation error:(NSError **)error {
    if(presentation!=0&&presentation!=1&&presentation!=2) return Fail(error,@"未知的任务切换呈现方式。");
    if(!NSThread.isMainThread || ![LCOrbitHost isHostUI]) return Fail(error,@"请在 LC 主界面选择任务切换呈现方式。");
    [[LCOrbitStorage preferences] setInteger:presentation forKey:SwitcherPresentationKey];
    NSError *writeError=[LCOrbitStorage lastError];
    if(writeError) { if(error) *error=writeError;return NO; }
    DismissTaskOverview();
    if([self respondsToSelector:@selector(refreshPresentation)]) [self refreshPresentation];
    [NSNotificationCenter.defaultCenter postNotificationName:LCOrbitMultitaskConfigurationChangedNotification object:self];
    return YES;
}
+ (BOOL)shouldShowFloatingMenu {
    id module=[[LCOrbitStorage preferences] objectForKey:@"LCOrbit.module.FloatingMenu.enabled"];
    return !module || [module boolValue];
}
+ (BOOL)setEnabled:(BOOL)enabled error:(NSError **)error {
    if(!NSThread.isMainThread) return Fail(error,@"请在 LC 主界面调整全屏多任务。");
    if(![LCOrbitHost isHostUI]) {
        // guest 里改开关只写用户设置（与宿主同一份配置文件，跨进程
        // 一致）；窗口钩子等回宿主时由生命周期安装/刷新接管。旧版
        // 直接报错且开关被刷回假，guest 与宿主看到的状态对不上。
        [[LCOrbitStorage preferences] setBool:enabled forKey:EnabledKey];
        NSError *writeError=[LCOrbitStorage lastError];
        if(writeError) { if(error) *error=writeError;return NO; }
        [NSNotificationCenter.defaultCenter postNotificationName:LCOrbitMultitaskConfigurationChangedNotification object:self];
        return YES;
    }
    if(PendingLaunch) return Fail(error,@"应用正在启动，请稍后再调整多任务模式。");
    DismissTaskOverview();
    LCOrbitPreferences *defaults=[LCOrbitStorage preferences];
    if(enabled) {
        if(!SharedDefaults() || ![self respondsToSelector:@selector(installHooksWithError:)])
            return Fail(error,@"当前 LC 未提供可用的多任务接口。");
        if(![self installHooksWithError:error]) return NO;
        [defaults setBool:YES forKey:EnabledKey];
        NSError *writeError=[LCOrbitStorage lastError];
        if(writeError) { if(error) *error=writeError;return NO; }
    } else {
        [defaults setBool:NO forKey:EnabledKey];
        NSError *writeError=[LCOrbitStorage lastError];
        if(writeError) { if(error) *error=writeError;return NO; }
        // Restore window presentation without changing user-owned LC preferences.
        if([self respondsToSelector:@selector(refreshPresentation)]) [self refreshPresentation];
    }
    // Old releases forced LC's backend and saved a snapshot. Its provenance is
    // ambiguous after manual edits; never replay it over the user's current value.
    [[LCOrbitHost hostDefaults] removeObjectForKey:PreviousModeKey];
    if(enabled && [self respondsToSelector:@selector(refreshPresentation)]) [self refreshPresentation];
    [NSNotificationCenter.defaultCenter postNotificationName:LCOrbitMultitaskConfigurationChangedNotification object:self];
    RefreshAutomaticPiP();
    return YES;
}
+ (BOOL)automaticPiPEnabledForGuest:(NSDictionary *)guest {
    NSString *identity=AutomaticPiPIdentity(guest);
    id apps=[[LCOrbitStorage preferences] objectForKey:AutoPiPKey];
    return identity && [apps isKindOfClass:NSArray.class] && [apps containsObject:identity];
}
+ (BOOL)setAutomaticPiPEnabled:(BOOL)enabled forGuest:(NSDictionary *)guest error:(NSError **)error {
    if(!NSThread.isMainThread || ![LCOrbitHost isHostUI]) return Fail(error,@"请在 LC 应用管理中设置自动画中画。");
    NSString *identity=AutomaticPiPIdentity(guest);
    if(!identity) return Fail(error,@"该项目不是可设置的 App。");
    id stored=[[LCOrbitStorage preferences] objectForKey:AutoPiPKey];
    NSMutableArray *apps=[stored isKindOfClass:NSArray.class]?[stored mutableCopy]:[NSMutableArray array];
    [apps removeObject:identity];
    if(enabled) [apps addObject:identity];
    [[LCOrbitStorage preferences] setObject:apps forKey:AutoPiPKey];
    NSError *writeError=[LCOrbitStorage lastError];
    if(writeError) { if(error) *error=writeError;return NO; }
    RefreshAutomaticPiP();
    [NSNotificationCenter.defaultCenter postNotificationName:LCOrbitMultitaskConfigurationChangedNotification object:self];
    return YES;
}
+ (NSDictionary *)activeGuestForAutomaticPiP {
    if(!NSThread.isMainThread || ![self isEnabled]) return nil;
    id window=[self activeWindow],scene=Call(window,@"appSceneVC");
    SEL running=NSSelectorFromString(@"isAppRunning");
    if(![scene respondsToSelector:running] || !((BOOL(*)(id,SEL))objc_msgSend)(scene,running)) return nil;
    NSArray *inventory=Call(NSClassFromString(@"LCOrbitGuestService"),@"installedApps");
    for(LCOrbitTaskWindow *entry in TaskWindows) if(entry.window==window && entry.folder.length) {
        for(NSDictionary *guest in inventory) {
            if(AutomaticPiPIdentity(guest) && [entry.bundle isEqual:guest[@"path"]] &&
               [entry.folder isEqual:CanonicalFolder(guest[@"folder"])]) {
                // Settings belong to the App; the selected live window may use
                // a different container from the inventory's configured default.
                NSMutableDictionary *active=[guest mutableCopy];
                active[@"uuid"]=entry.container;
                return active;
            }
        }
    }
    return nil;
}
+ (NSArray *)windows {
    NSMutableArray *windows=[NSMutableArray array];
    for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
        id window=entry.window;
        if(window) [windows addObject:window]; else [TaskWindows removeObject:entry];
    }
    return windows;
}
+ (NSArray<NSDictionary *> *)runningTasks {
    if(!NSThread.isMainThread) return @[];
    NSArray *inventory=Call(NSClassFromString(@"LCOrbitGuestService"),@"installedApps");
    return [self runningTasksForApps:inventory?:@[]];
}
+ (NSArray<NSDictionary *> *)runningTasksForApps:(NSArray<NSDictionary *> *)inventory {
    if(!NSThread.isMainThread) return @[];
    NSMutableArray *tasks=[NSMutableArray array];
    for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
        id window=entry.window,scene=Call(window,@"appSceneVC");
        SEL running=NSSelectorFromString(@"isAppRunning");
        if(entry.closing || !window || ![scene respondsToSelector:running] || !((BOOL(*)(id,SEL))objc_msgSend)(scene,running)) continue;
        for(NSDictionary *guest in inventory) {
            if([guest[@"builtin"] boolValue] || ![entry.bundle isEqual:guest[@"path"]] ||
               ![entry.folder isEqual:CanonicalFolder(guest[@"folder"])]) continue;
            NSMutableDictionary *task=[guest mutableCopy];
            task[@"uuid"]=entry.container;task[@"window"]=window;task[@"token"]=entry.token;
            task[@"active"]=@(window==ActiveWindow);task[@"native"]=@NO;
            [tasks addObject:task];
            break;
        }
    }
    id nativeTasks=Call(NativeManager(),@"orbitRunningTasks");
    if([nativeTasks isKindOfClass:NSArray.class]) for(NSDictionary *native in nativeTasks) {
        if(![native isKindOfClass:NSDictionary.class] || ![native[@"token"] isKindOfClass:NSString.class]) continue;
        for(NSDictionary *guest in inventory) {
            NSMutableDictionary *task=[guest mutableCopy];
            if(!TaskPathComponent(native[@"container"])) continue;
            task[@"uuid"]=native[@"container"];
            if([guest[@"builtin"] boolValue] || !MatchingNativeTask(task,native)) continue;
            task[@"native"]=@YES;task[@"active"]=@([native[@"active"] boolValue]);task[@"token"]=native[@"token"];
            if([native[@"sceneIdentifier"] isKindOfClass:NSString.class]) task[@"sceneIdentifier"]=native[@"sceneIdentifier"];
            [tasks addObject:task];break;
        }
    }
    return tasks;
}
+ (NSDictionary *)currentTaskMatchingHandle:(NSDictionary *)handle {
    if(![handle isKindOfClass:NSDictionary.class] || ![handle[@"token"] isKindOfClass:NSString.class]) return nil;
    for(NSDictionary *task in [self runningTasks]) {
        if([task[@"token"] isEqual:handle[@"token"]] && [task[@"path"] isEqual:handle[@"path"]] &&
           [task[@"uuid"] isEqual:handle[@"uuid"]] && [CanonicalFolder(task[@"folder"]) isEqual:CanonicalFolder(handle[@"folder"])] &&
           [task[@"native"] isEqual:handle[@"native"]] && task[@"window"]==handle[@"window"]) return task;
    }
    return nil;
}
+ (BOOL)activateTask:(NSDictionary *)handle error:(NSError **)error {
    // 没开多任务绝不激活多任务窗口（关闭任务不受此限，仍可清理）。
    if(![self isEnabled]) return Fail(error,@"未开启多任务，不切换多任务窗口。");
    NSDictionary *task=[self currentTaskMatchingHandle:handle];
    if(!task) return Fail(error,@"这个任务已退出或重新启动，请重新打开任务切换。");
    DismissTaskOverview();
    if([task[@"native"] boolValue]) {
        Class manager=NativeManager();SEL activate=NSSelectorFromString(@"orbitActivateTaskWithBundleId:dataUUID:");
        if([manager respondsToSelector:activate] && ((BOOL(*)(id,SEL,id,id))objc_msgSend)(manager,activate,task[@"path"],task[@"uuid"])) {
            SignalPlayingDelayed(task[@"path"],task[@"uuid"]);
            return YES;
        }
    } else {
        id window=task[@"window"];SEL activate=NSSelectorFromString(@"orbit_activate");
        if([window respondsToSelector:activate]) { ((void(*)(id,SEL))objc_msgSend)(window,activate);return YES; }
    }
    return Fail(error,@"应用窗口暂不可激活，请稍后重试。");
}
+ (BOOL)closeTask:(NSDictionary *)handle error:(NSError **)error {
    NSDictionary *task=[self currentTaskMatchingHandle:handle];
    return task?[self closeGuest:task error:error]:Fail(error,@"这个任务已退出或重新启动，没有关闭其他任务。");
}
+ (BOOL)closeTaskFromOverview:(NSDictionary *)handle error:(NSError **)error {
    NSDictionary *task=[self currentTaskMatchingHandle:handle];
    if(!task || [task[@"native"] boolValue]) return Fail(error,@"这个任务已退出或发生变化。");
    return [self closeGuest:task dismissOverview:NO error:error];
}
+ (id)activeWindow {
    // 返回真实活动窗口，不带开关门控：没开多任务时列表打开的窗口
    // 同样是当前应用，关闭/回家判定要认它。滑入动画另有开关门控。
    return ActiveWindow;
}
+ (void)recordWindow:(id)window bundle:(NSString *)bundle container:(NSString *)container {
    if(!window || !TaskPathComponent(bundle) || !TaskPathComponent(container)) return;
    if(!TaskWindows) TaskWindows=[NSMutableArray array];
    for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
        if(!entry.window) [TaskWindows removeObject:entry];
        else if(entry.window==window) return;
    }
    LCOrbitTaskWindow *entry=[LCOrbitTaskWindow new];entry.window=window;[entry setToken:NSUUID.UUID.UUIDString];
    // Identity folder must match the inventory folder isRunningGuest:
    // compares against; findBundleWithBundleId: can resolve a different
    // root (private vs shared), which silently hid the red close button.
    NSArray *inventory=Call(NSClassFromString(@"LCOrbitGuestService"),@"installedApps");
    for(NSDictionary *guest in inventory) {
        if([guest[@"path"] isEqual:bundle] && [guest[@"uuid"] isEqual:container]) {
            entry.folder=CanonicalFolder(guest[@"folder"]);break;
        }
    }
    if(!entry.folder && [PendingGuest[@"path"] isEqual:bundle] && [PendingGuest[@"uuid"] isEqual:container])
        entry.folder=CanonicalFolder(PendingGuest[@"folder"]);
    if(!entry.folder) {
        Class utils=NSClassFromString(@"LCSharedUtils");
        SEL find=NSSelectorFromString(@"findBundleWithBundleId:isSharedAppOut:");
        if([utils respondsToSelector:find]) {
            bool shared=false;
            NSBundle *bundleInfo=((id(*)(id,SEL,id,bool*))objc_msgSend)(utils,find,bundle,&shared);
            entry.folder=CanonicalFolder(bundleInfo.bundlePath);
        }
    }
    entry.bundle=bundle;entry.container=container;[TaskWindows addObject:entry];
}
+ (void)forgetWindow:(id)window {
    BOOL changed=NO;
    for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
        if(!entry.window || entry.window==window) {
            [TaskWindows removeObject:entry];
            changed=YES;
        }
    }
    if(ActiveWindow==window) { ActiveWindow=nil;changed=YES; }
    // Module shutdown calls forgetWindow:nil even if no weak entry expired.
    // Reconcile the auto-PiP opt-in immediately in that case as well.
    RefreshAutomaticPiP();
    if(changed) {
        // Scene cleanup may still be running. Redraw after LC finishes it.
        dispatch_async(dispatch_get_main_queue(), ^{
            NSDictionary *info=window?@{@"exitedWindow":window}:nil;
            [NSNotificationCenter.defaultCenter postNotificationName:LCOrbitMultitaskConfigurationChangedNotification
                object:self userInfo:info];
        });
    }
}
+ (void)didActivateWindow:(id)window {
    // 活动窗口登记不带开关；隐藏其他窗口、通知收坞、单任务关
    // 其他任务在多任务或单任务窗口模式下做。
    InstallAppLifecycleVideoSignals();
    ActiveWindow=window;
    // Resume video we paused when this Guest went home, whatever mode
    // brought it back; a no-op in the Guest if nothing was auto-paused.
    // 滑入动画中暂缓，动画完成 finishDeferred 再发。
    if(DeferredPlayingWindow && DeferredPlayingWindow!=window)
        DeferredPlayingWindow=nil; // 新激活作废旧暂缓
    if(DeferredPlayingWindow!=window)
        SignalWindowVideo(@"playing",window);
    // Guest dock tap hands off via native link: it stamps the shared
    // config so the host knows this activation is a single-task dock
    // launch (slide in, close the previous task) even with switch off.
    if(!DockSingleWindowMode && ![self isUserMultitaskEnabled]) {
        id stamp=[[LCOrbitStorage preferences] objectForKey:@"LCFloatingMenu.fmDockSingleLaunchAt"];
        if([stamp isKindOfClass:NSNumber.class] &&
           NSDate.date.timeIntervalSince1970-[stamp doubleValue]<15) {
            DockSingleWindowMode=YES;
            [[LCOrbitStorage preferences] removeObjectForKey:@"LCFloatingMenu.fmDockSingleLaunchAt"];
        }
    }
    if(![self isDockWindowMode]) return;
    if([self isManagingWindows]) for(id other in [self windows]) if(other!=window) {
        SetVisible(other,NO);
        SignalWindowVideo(@"background",other); // PiP 那份在内豁免
    }
    if(DockSingleWindowMode && ![self isUserMultitaskEnabled]) {
        // Strict single-task: once the target is in, close every other
        // running task window. Delayed past the slide so the previous
        // window does not vanish mid-animation.
        __weak id weakTarget=window;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.6*NSEC_PER_SEC)),
                       dispatch_get_main_queue(),^{
            if(!DockSingleWindowMode || [self isUserMultitaskEnabled]) return;
            id target=weakTarget;
            // 执行时复查目标仍是活动窗口：期间已回家/切到别的任务
            // 就不关其他任务，避免误关刚切过去的任务。
            if(!target || ActiveWindow!=target) return;
            for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
                id other=entry.window;
                if(!other || other==target || entry.closing) continue;
                id scene=Call(other,@"appSceneVC");
                SEL running=NSSelectorFromString(@"isAppRunning");
                if([scene respondsToSelector:running] &&
                   ((BOOL(*)(id,SEL))objc_msgSend)(scene,running) &&
                   [other respondsToSelector:NSSelectorFromString(@"closeWindow")]) {
                    entry.closing=YES;
                    ((void(*)(id,SEL))objc_msgSend)(other,NSSelectorFromString(@"closeWindow"));
                }
            }
            id nativeTasks=Call(NativeManager(),@"orbitRunningTasks");
            if([nativeTasks isKindOfClass:NSArray.class])
                for(id task in nativeTasks) {
                    if(![task isKindOfClass:NSDictionary.class] ||
                       ![task[@"running"] boolValue] || [task[@"active"] boolValue]) continue;
                    Class manager=NativeManager();
                    SEL close=NSSelectorFromString(@"orbitCloseTaskWithBundleId:dataUUID:");
                    if([manager respondsToSelector:close] && TaskPathComponent(task[@"container"]))
                        ((BOOL(*)(id,SEL,id,id))objc_msgSend)(manager,close,task[@"bundle"],task[@"container"]);
                }
        });
    }
    RefreshAutomaticPiP();
    [NSNotificationCenter.defaultCenter postNotificationName:LCOrbitMultitaskMenuRequestedNotification
        object:self userInfo:@{@"expanded":@NO}];
}
+ (void)didHideWindow:(id)window {
    if(DeferredPlayingWindow==window) DeferredPlayingWindow=nil;
    if(ActiveWindow!=window) return;
    ActiveWindow=nil;
    SignalWindowVideo(@"background",window);
    RefreshAutomaticPiP();
    if([self isDockWindowMode]) [NSNotificationCenter.defaultCenter postNotificationName:LCOrbitMultitaskMenuRequestedNotification
        object:self userInfo:@{@"expanded":@NO}];
}
+ (BOOL)isCurrentGuest:(NSDictionary *)guest {
    // 身份严格匹配：同名另一份容器不认作当前，避免红叉关错容器。
    // 没开多任务时列表打开的窗口也是当前应用（活动窗口判定）。
    if([guest[@"builtin"] boolValue]) return NO;
    NSDictionary *native=NativeTask(guest);
    if(MatchingNativeTask(guest,native)) return [native[@"active"] boolValue];
    for(LCOrbitTaskWindow *entry in TaskWindows)
        if(entry.window && entry.window==ActiveWindow &&
           [entry.bundle isEqual:guest[@"path"]] &&
           [entry.container isEqual:guest[@"uuid"]] &&
           (!entry.folder || [entry.folder isEqual:CanonicalFolder(guest[@"folder"])])) return YES;
    return NO;
}
// Use LC's own PiPManager rather than creating another AVKit controller.
// Only explicit user taps request PiP; switching apps never starts it silently.
+ (BOOL)isPiPActive {
    if(!NSThread.isMainThread || ![LCOrbitHost isHostUI]) return NO;
    id manager=Call(NSClassFromString(@"PiPManager"),@"shared");
    SEL active=NSSelectorFromString(@"isPiP");
    return [manager respondsToSelector:active] &&
        ((BOOL(*)(id,SEL))objc_msgSend)(manager,active);
}
+ (BOOL)stopPiPIfActive:(NSError **)error {
    if(!NSThread.isMainThread || ![LCOrbitHost isHostUI])
        return Fail(error,@"请从 LC 主界面关闭画中画。");
    id manager=Call(NSClassFromString(@"PiPManager"),@"shared");
    SEL stop=NSSelectorFromString(@"stopPiP");
    if(!manager || ![manager respondsToSelector:stop])
        return Fail(error,@"当前 LC 未提供画中画关闭接口。");
    if(![self isPiPActive]) return Fail(error,@"画中画已经关闭。");
    ((void(*)(id,SEL))objc_msgSend)(manager,stop);
    return YES;
}
+ (void)showHome {
    // 回家不看开关：没开多任务时列表打开的窗口盖着列表，旧版在这里
    // 直接返回，房子点了毫无反应。只要有窗口就隐藏它回列表。
    // 回首页要落到 LC 的 App 列表，不是停在源/模块/设置页：
    // 记意图，微珠宿主轮询消费并选中 App 标签（经典房子按钮同口径）。
    [[LCOrbitStorage preferences] setBool:YES forKey:@"LCFloatingMenu.fmReturnAppTab"];
    // 清掉列表原生启动留下的残留启动链接，否则之后重启/回宿主会被
    // 它带回原应用，表现为点房子没回去列表。
    NSUserDefaults *host=[LCOrbitHost hostDefaults];
    [host removeObjectForKey:@"launchAppUrlScheme"];
    [host setBool:NO forKey:@"LCOpenSideStore"];
    [host synchronize];
    DismissTaskOverview();
    // 从 App 列表点软件与坞点不一样：窗口可能没走插件启动登记
    // （列表走 LC 原生启动），回家前先扫一遍现有窗口再隐藏，
    // 否则 windows 为空、点房子毫无反应。
    if([self respondsToSelector:@selector(recordExistingWindows)])
        [self recordExistingWindows];
    // 原生系统窗口同样：只要有原生任务在前台就走原生回家，
    // 不只在 iPad 布局（usesNativeTaskWindows）时才调用。
    Class manager=NativeManager();
    BOOL nativeActive=[self usesNativeTaskWindows];
    if(!nativeActive) {
        id nativeTasks=Call(manager,@"orbitRunningTasks");
        if([nativeTasks isKindOfClass:NSArray.class])
            for(id task in nativeTasks)
                if([task isKindOfClass:NSDictionary.class] &&
                   ([task[@"active"] boolValue] || [task[@"running"] boolValue])) { nativeActive=YES; break; }
    }
    if(nativeActive) {
        SEL home=NSSelectorFromString(@"orbitShowHome");
        if([manager respondsToSelector:home]) ((BOOL(*)(id,SEL))objc_msgSend)(manager,home);
    }
    DeferredPlayingWindow=nil;
    PauseAllGuestVideo();
    for(id window in [self windows]) SetVisible(window,NO);
    ActiveWindow=nil;
    DockSingleWindowMode=NO;
    RefreshAutomaticPiP();
    // 已回列表：通知主题模块立刻恢复自定义背景。只靠主题那边轮询
    // 「guest 是否在屏」判定，容器视图残留时会误判 guest 还在，
    // 背景就一直不回来（点空白/坞房子回去背景没了）。
    [NSNotificationCenter.defaultCenter postNotificationName:LCOrbitMultitaskDidShowHomeNotification object:self];
}
+ (BOOL)isRunningGuest:(NSDictionary *)guest {
    if(!NSThread.isMainThread || ![guest isKindOfClass:NSDictionary.class] ||
       !TaskPathComponent(guest[@"path"]) || !TaskPathComponent(guest[@"uuid"])) return NO;
    NSString *folder=CanonicalFolder(guest[@"folder"]);
    if(!folder.length) return NO;
    if(MatchingNativeTask(guest,NativeTask(guest))) return YES;
    for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
        id window=entry.window;
        if(!window || ![entry.bundle isEqual:guest[@"path"]] ||
           ![entry.container isEqual:guest[@"uuid"]] ||
           (entry.folder && ![entry.folder isEqual:folder])) continue;
        id scene=Call(window,@"appSceneVC");
        SEL isRunning=NSSelectorFromString(@"isAppRunning");
        if([scene respondsToSelector:isRunning] &&
           ((BOOL(*)(id,SEL))objc_msgSend)(scene,isRunning) &&
           [window respondsToSelector:NSSelectorFromString(@"closeWindow")]) return YES;
    }
    // Classic single-task: the current guest has no Decorated window, and
    // guests running in another LC/task have no window in this process.
    // The current guest is running by definition (same identity check the
    // drawer's green light uses); other containers use LC's own occupancy
    // check, the one launchGuest: already trusts.
    Class service=NSClassFromString(@"LCOrbitGuestService");
    SEL current=NSSelectorFromString(@"isCurrentGuest:");
    if([service respondsToSelector:current] &&
       ((BOOL(*)(id,SEL,id))objc_msgSend)(service,current,guest)) return YES;
    Class sharedUtils=NSClassFromString(@"LCSharedUtils");
    SEL owner=NSSelectorFromString(@"getContainerUsingLCSchemeWithFolderName:");
    // Host UI has the authoritative window scan above; occupancy is the
    // guest-side fallback only, so a stale container lock cannot paint
    // red close buttons all over the host drawer.
    if(![LCOrbitHost isHostUI] && [sharedUtils respondsToSelector:owner] &&
       [((id(*)(id,SEL,id))objc_msgSend)(sharedUtils,owner,guest[@"uuid"]) length]) return YES;
    return NO;
}
+ (BOOL)closeGuest:(NSDictionary *)guest error:(NSError **)error {
    return [self closeGuest:guest dismissOverview:YES error:error];
}
+ (BOOL)closeGuest:(NSDictionary *)guest dismissOverview:(BOOL)dismissOverview error:(NSError **)error {
    // 列表原生启动的窗口可能没登记，先扫再判运行，避免红叉误报。
    if([self respondsToSelector:@selector(recordExistingWindows)])
        [self recordExistingWindows];
    if(![self isRunningGuest:guest]) return Fail(error,@"目标任务未运行或身份已变化，未关闭其他任务。");
    if(dismissOverview) DismissTaskOverview();
    if(MatchingNativeTask(guest,NativeTask(guest))) {
        Class manager=NativeManager();SEL close=NSSelectorFromString(@"orbitCloseTaskWithBundleId:dataUUID:");
        if([manager respondsToSelector:close] && ((BOOL(*)(id,SEL,id,id))objc_msgSend)(manager,close,guest[@"path"],guest[@"uuid"])) return YES;
        // 原生接口关不掉时继续走窗口路径，不直接报失败。
    }
    NSString *folder=CanonicalFolder(guest[@"folder"]);
    // 先扫现有窗口（列表原生启动的窗口可能没登记）。只关身份精确
    // 对得上的窗口（包名+容器，作用域已知时也要对上）；同名另一份
    // 容器绝不兜底关，身份对不上走下面报错提示。
    if([self respondsToSelector:@selector(recordExistingWindows)])
        [self recordExistingWindows];
    for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
        id window=entry.window;
        if(!window) { [TaskWindows removeObject:entry]; continue; }
        if(![entry.bundle isEqual:guest[@"path"]] ||
           ![entry.container isEqual:guest[@"uuid"]] ||
           (entry.folder && ![entry.folder isEqual:folder])) continue;
        id scene=Call(window,@"appSceneVC");
        SEL isRunning=NSSelectorFromString(@"isAppRunning");
        if(![scene respondsToSelector:isRunning] ||
           !((BOOL(*)(id,SEL))objc_msgSend)(scene,isRunning) ||
           ![window respondsToSelector:NSSelectorFromString(@"closeWindow")]) continue;
        if(entry.closing) return Fail(error,@"应用正在关闭，请稍后重试。");
        entry.closing=YES;
        ((void(*)(id,SEL))objc_msgSend)(window,NSSelectorFromString(@"closeWindow"));
        return YES;
    }
    // No window in this process: closing the classic single-task current
    // guest is LC's original return-home path. A guest only detected via
    // container occupancy runs in another LC/task and cannot be closed
    // from here; say so instead of touching another task.
    Class service=NSClassFromString(@"LCOrbitGuestService");
    SEL current=NSSelectorFromString(@"isCurrentGuest:");
    SEL home=NSSelectorFromString(@"launchGuestPath:uuid:error:");
    if([service respondsToSelector:current] && [service respondsToSelector:home] &&
       ((BOOL(*)(id,SEL,id))objc_msgSend)(service,current,guest))
        return ((BOOL(*)(id,SEL,id,id,NSError**))objc_msgSend)(service,home,@"ui",nil,error);
    return Fail(error,@"身份对不上，未关闭同名其他任务。请回 LC 列表确认后再关。");
}
+ (BOOL)launchGuest:(NSDictionary *)guest error:(NSError **)error {
    if(!NSThread.isMainThread || ![self isDockWindowMode]) return Fail(error,@"全屏多任务仅在已启用的 LC 宿主中可用。");
    if(![guest isKindOfClass:NSDictionary.class] || !TaskPathComponent(guest[@"path"]) ||
       !TaskPathComponent(guest[@"uuid"]) || !CanonicalFolder(guest[@"folder"]) ||
       ![guest[@"launchable"] boolValue] || [guest[@"builtin"] boolValue])
        return Fail(error,@"应用暂不可多任务启动，请先从 LC 启动。");
    if(PendingLaunch) return Fail(error,@"另一个应用正在启动，请稍后再试。");
    DismissTaskOverview();
    NSDictionary *native=NativeTask(guest);
    if(native) {
        if(!MatchingNativeTask(guest,native)) return Fail(error,@"系统任务尚未就绪或应用作用域已变化，请稍后重试。");
        Class manager=NativeManager();SEL activate=NSSelectorFromString(@"orbitActivateTaskWithBundleId:dataUUID:");
        if([manager respondsToSelector:activate] && ((BOOL(*)(id,SEL,id,id))objc_msgSend)(manager,activate,guest[@"path"],guest[@"uuid"])) {
            // Entering the task resumes video the switcher/home paused;
            // the native path has no didActivateWindow to do it. Delayed
            // + rechecked so the slide-in finishes first.
            SignalPlayingDelayed(guest[@"path"],guest[@"uuid"]);
            return YES;
        }
        return Fail(error,@"系统窗口暂不可激活，请从系统多任务切回。");
    }
    for(LCOrbitTaskWindow *entry in [TaskWindows copy]) {
        if(!entry.window || ![entry.bundle isEqual:guest[@"path"]] || ![entry.container isEqual:guest[@"uuid"]]) continue;
        if(![entry.folder isEqual:CanonicalFolder(guest[@"folder"])])
            return Fail(error,@"同名容器已有其他作用域的任务，请从 LC 原入口处理。");
        if(entry.closing) return Fail(error,@"应用正在关闭，请稍后重试。");
        id scene=Call(entry.window,@"appSceneVC");
        SEL running=NSSelectorFromString(@"isAppRunning"), activate=NSSelectorFromString(@"orbit_activate");
        if(![scene respondsToSelector:running] || !((BOOL(*)(id,SEL))objc_msgSend)(scene,running) ||
           ![entry.window respondsToSelector:activate]) return Fail(error,@"应用窗口尚未就绪，请稍后再试。");
        ((void(*)(id,SEL))objc_msgSend)(entry.window,activate);
        return YES;
    }
    Class sharedUtils=NSClassFromString(@"LCSharedUtils");
    SEL owner=NSSelectorFromString(@"getContainerUsingLCSchemeWithFolderName:");
    if(![sharedUtils respondsToSelector:owner]) return Fail(error,@"当前 LC 无法检查容器占用状态，请使用 LC 原入口启动。");
    if([((id(*)(id,SEL,id))objc_msgSend)(sharedUtils,owner,guest[@"uuid"]) length])
        return Fail(error,@"此容器已在其他 LC 或任务中运行，请从 LC 原入口切回。");
    Class utils=NSClassFromString(@"LCUtils");
    SEL launch=NSSelectorFromString(@"launchMultitaskGuestApp:completionHandler:");
    if(![utils respondsToSelector:launch] || ![Call(utils,@"liveProcessBundleIdentifier") length])
        return Fail(error,@"未找到 LC 多任务启动接口或 LiveProcess 扩展，请检查 LC 安装。");
    if([self usesNativeTaskWindows]) {
        Class manager=NativeManager();SEL open=NSSelectorFromString(@"orbitOpenAppWindowWithDisplayName:bundleId:dataUUID:completionHandler:");
        if(![manager respondsToSelector:open]) return Fail(error,@"请更新 LC 宿主以使用系统任务窗口。");
        SEL resolve=NSSelectorFromString(@"findBundleWithBundleId:isSharedAppOut:");
        bool shared=false;
        id resolved=[sharedUtils respondsToSelector:resolve]?
            ((id(*)(id,SEL,id,bool*))objc_msgSend)(sharedUtils,resolve,guest[@"path"],&shared):nil;
        if(![CanonicalFolder(Call(resolved,@"bundlePath")) isEqual:CanonicalFolder(guest[@"folder"])])
            return Fail(error,@"目标 App 的作用域与 LC 解析结果不一致，未启动其他同名应用。");
        NSUUID *token=NSUUID.UUID;PendingLaunch=token;PendingGuest=[guest copy];
        void (^completion)(NSNumber *,NSError *)=^(NSNumber *pid,NSError *failure) {
            if(NSThread.isMainThread) FinishLaunch(token,pid,failure);
            else dispatch_async(dispatch_get_main_queue(),^{FinishLaunch(token,pid,failure);});
        };
        ((void(*)(id,SEL,id,id,id,id))objc_msgSend)(manager,open,guest[@"title"]?:guest[@"path"],guest[@"path"],guest[@"uuid"],completion);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),dispatch_get_main_queue(),^{
            if(PendingLaunch==token) { NSError *timeout=nil;Fail(&timeout,@"系统窗口启动超时，请从 LC 检查应用状态。");FinishLaunch(token,nil,timeout); }
        });
        return YES;
    }
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    if([defaults objectForKey:@"selected"] || [defaults objectForKey:@"selectedContainer"])
        return Fail(error,@"LC 中已有待处理的启动请求，请稍后再试。");
    [defaults setBool:NO forKey:@"LCOpenSideStore"];
    [defaults removeObjectForKey:@"launchAppUrlScheme"];
    [defaults setObject:guest[@"path"] forKey:@"selected"];
    [defaults setObject:guest[@"uuid"] forKey:@"selectedContainer"];
    NSUUID *token=NSUUID.UUID;PendingLaunch=token;PendingGuest=[guest copy];
    void (^completion)(NSNumber *,NSError *)=^(NSNumber *pid,NSError *failure) {
        if(NSThread.isMainThread) FinishLaunch(token,pid,failure);
        else dispatch_async(dispatch_get_main_queue(),^{FinishLaunch(token,pid,failure);});
    };
    ((void(*)(id,SEL,id,id))objc_msgSend)(utils,launch,guest[@"title"]?:guest[@"path"],completion);
    // LCUtils consumes both keys synchronously. Do not leave restart selections on error.
    if([[defaults stringForKey:@"selected"] isEqual:guest[@"path"]] &&
       [[defaults stringForKey:@"selectedContainer"] isEqual:guest[@"uuid"]]) {
        [defaults removeObjectForKey:@"selected"];[defaults removeObjectForKey:@"selectedContainer"];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if(PendingLaunch==token) {
            NSError *timeout=nil;Fail(&timeout,@"多任务启动超时，请从 LC 检查应用状态。");
            FinishLaunch(token,nil,timeout);
        }
    });
    return YES;
}
+ (BOOL)launchGuestFromDock:(NSDictionary *)guest error:(NSError **)error {
    if(!NSThread.isMainThread || ![LCOrbitHost isHostUI])
        return Fail(error,@"坞启动仅在 LC 宿主中可用。");
    BOOL wasDockMode=DockSingleWindowMode;
    [self noteSingleWindowLaunch];
    if([self respondsToSelector:@selector(installHooksWithError:)]) {
        NSError *hookError=nil;
        if(![self installHooksWithError:&hookError]) {
            DockSingleWindowMode=wasDockMode;
            if(error) *error=hookError;
            return NO;
        }
    }
    BOOL ok=[self launchGuest:guest error:error];
    if(!ok) DockSingleWindowMode=wasDockMode;
    return ok;
}
@end
