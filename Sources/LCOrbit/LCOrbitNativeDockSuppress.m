// LCOrbitNativeDockSuppress — 单 LC（官方版）原生坞与微珠重叠修复。
//
// 背景：官方 LiveContainer 没有独立把手类，右侧展开坞（含折叠态）
// 就是 MultitaskDockManager.hostingController.view 这张 SwiftUI 坞面；
// 虚拟窗口模式下 showDock 把它加到 keyWindow，微珠悬浮球同时在屏，
// 两只坞重叠。关掉插件多任务也一样（坞面由 LC 自己 showDock）。
//
// 范围（参考独立插件 LC-HideNativeDock 的 A 变体，但只针对官方版）：
// - 只压管理器 hostingController.view 这一张坞面本体（身份比对），
//   不拦 MultitaskDockManager 任何入口（showDock/hideDock/注册表
//   全部放行），不碰 windowHostingView（虚拟窗口容器）。
// - 二合一（vaeann 等增强 fork）有 LCHiddenDockHandleView 把手类，
//   其坞由微珠接管、真机本就不重叠：检测到该类直接不介入；
//   若晚加载才出现，恢复坞面原状后停手，绝不误伤二合一微珠。
// - 微珠模块关闭时按 LC 期望状态恢复坞面（防锁死：压制期间
//   LC 的显隐/透明度请求都被记下，关模块照期望恢复）。
// - 只在宿主进程跑，guest 不装；类名/偏好不新增设置项。
//
// 实现：UIView setHidden:/setAlpha:/didMoveToWindow 三处全局 hook，
// 仅当 self 是已跟踪坞面、或刚进 keyWindow 的官方坞面候选时才
// 改写，其余视图原样放行，不影响应用隐藏、单击/双击与微珠自身
// 视图。坞面一进窗口（showDock 首帧 alpha=0 时）就认领压掉，
// 不等 1 秒扫描，避免打开软件时原版坞闪现约 1 秒。坞面身份靠
// 管理器 KVC hostingController 取得；取不到时用 keyWindow 内窄条
// hosting 视图兜底识别（插件覆盖层在自有窗口、主题 hosting 是
// root 视图，均不在此列）。1 秒定时复查只作兜底。全局 hook
// 零磁盘读：开关/fork 状态静态缓存、仅复查刷新，hook 先做
// 便宜身份/几何判断再做候选字符串识别。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "LCOrbitCore.h"
#import "LCOrbitHost.h"

static __weak UIView *LCNDSurface;
static BOOL LCNDSuppressed;
// LC's intended state, tracked while suppressed. The dock is often
// adopted on showDock's first frame (hidden / alpha 0, animation to
// visible still pending); restoring only "was visible at adoption"
// left it hidden+alpha 0+interaction off forever once the module
// was turned off, because LC believed it was already shown.
static BOOL LCNDDesiredHidden = YES;
static CGFloat LCNDDesiredAlpha = 0;
static BOOL LCNDDesiredInteraction = YES;
static BOOL LCNDBailedForFork;

// 全局 UIView hook 零磁盘读：模块开关（读存储）与 fork 检测
// （类查找）只在安装时与 1 秒复查时刷新进静态缓存，hook 内
// 只读缓存。开关切换最迟 1 秒内由复查恢复/压制，与原定时
// 复查节奏一致。
static BOOL LCNDCachedModuleOn = YES;
static BOOL LCNDCachedFork;

static void LCNDRefreshCache(void) {
    LCNDCachedModuleOn =
        [[LCOrbitCore sharedCore] isModuleEnabled:@"FloatingMenu"];
    // 增强 fork（二合一）标志：官方版没有这个把手类。
    LCNDCachedFork =
        NSClassFromString(@"LiveContainerSwiftUI.LCHiddenDockHandleView") != nil ||
        NSClassFromString(@"LCHiddenDockHandleView") != nil;
}

static Class LCNDManagerClass(void) {
    return NSClassFromString(@"LiveContainerSwiftUI.MultitaskDockManager") ?:
           NSClassFromString(@"MultitaskDockManager");
}

static UIWindow *LCNDKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.windowLevel == UIWindowLevelNormal && window.rootViewController)
                return window;
        }
    }
    return nil;
}

// 取管理器坞面。管理器 init 会强解 keyWindow/rootViewController，
// 界面未就绪时绝不主动创建 shared，等 LC 自己建好后再取。
static UIView *LCNDManagerSurface(void) {
    Class cls = LCNDManagerClass();
    if (!cls || !LCNDKeyWindow()) return nil;
    SEL sharedSel = NSSelectorFromString(@"shared");
    if (![cls respondsToSelector:sharedSel]) return nil;
    id mgr = ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    if (!mgr) return nil;
    UIViewController *hosting = nil;
    @try { hosting = [mgr valueForKey:@"hostingController"]; }
    @catch (__unused NSException *e) {}
    if ([hosting isKindOfClass:UIViewController.class] && hosting.isViewLoaded)
        return hosting.view;
    return nil;
}

// KVC 取不到时的兜底：keyWindow 直属子视图里的窄条 hosting 视图。
// 官方坞面宽 50–120、贴左右边缘、高 >80；root 视图与虚拟窗口
// 容器（windowHostingView）明确排除。
static UIView *LCNDFallbackSurface(void) {
    UIWindow *window = LCNDKeyWindow();
    if (!window) return nil;
    Class cls = LCNDManagerClass();
    UIView *windowHosting = nil;
    SEL sharedSel = NSSelectorFromString(@"shared");
    if (cls && [cls respondsToSelector:sharedSel]) {
        id mgr = ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
        SEL hostingSel = NSSelectorFromString(@"windowHostingView");
        if ([mgr respondsToSelector:hostingSel])
            windowHosting = ((id (*)(id, SEL))objc_msgSend)(mgr, hostingSel);
    }
    CGFloat width = window.bounds.size.width;
    for (UIView *sub in window.subviews) {
        if (sub == window.rootViewController.view || sub == windowHosting) continue;
        NSString *name = NSStringFromClass(sub.class);
        if (![name containsString:@"HostingView"]) continue;
        CGRect f = sub.frame;
        BOOL narrow = f.size.width >= 40 && f.size.width <= 130 && f.size.height > 80;
        BOOL atEdge = f.origin.x <= 4 || CGRectGetMaxX(f) >= width - 4 ||
                      f.origin.x >= width - 130;
        if (narrow && atEdge) return sub;
    }
    return nil;
}

static BOOL LCNDActive(void) {
    return !LCNDBailedForFork && !LCNDCachedFork && LCNDCachedModuleOn;
}

#pragma mark - UIView hook（身份门控，其余视图放行）

typedef void (*LCNDSetHiddenIMP)(id, SEL, BOOL);
typedef void (*LCNDSetAlphaIMP)(id, SEL, CGFloat);
typedef void (*LCNDVoidIMP)(id, SEL);
static LCNDSetHiddenIMP LCNDOrigSetHidden;
static LCNDSetAlphaIMP LCNDOrigSetAlpha;
static LCNDSetHiddenIMP LCNDOrigSetInteraction;
static LCNDVoidIMP LCNDOrigDidMoveToWindow;
static BOOL LCNDApplying;

static BOOL LCNDIsSurface(id view) {
    return view != nil && view == LCNDSurface;
}

// 首帧认领：官方坞面被 showDock 加到 keyWindow 时 frame 可能还没
// 设好（先 addSubview 再设 frame/alpha 动画），故尺寸放宽到零，
// 只认 keyWindow 直属、非 root、非虚拟窗口容器的窄条 hosting。
static BOOL LCNDIsCandidate(UIView *view) {
    if (!view || !LCNDActive()) return NO;
    // 先便宜身份/几何判断（指针与 frame），绝大多数视图在此
    // 放行；字符串类名/标识识别只对几何像坞面的极少数视图做。
    UIWindow *window = view.window;
    if (!window || window.windowLevel != UIWindowLevelNormal ||
        view.superview != window || view == window.rootViewController.view)
        return NO;
    CGRect f = view.frame;
    CGFloat width = window.bounds.size.width;
    BOOL narrow = f.size.width <= 130;
    BOOL tall = f.size.height == 0 || f.size.height > 80;
    BOOL atEdge = f.size.width == 0 || f.origin.x <= 4 ||
                  CGRectGetMaxX(f) >= width - 4 || f.origin.x >= width - 130;
    if (!narrow || !tall || !atEdge) return NO;
    NSString *aid = view.accessibilityIdentifier ?: @"";
    if ([aid hasPrefix:@"orbit."] || [aid hasPrefix:@"LCOrbit"] ||
        [aid hasPrefix:@"FM"]) return NO;
    return [NSStringFromClass(view.class) containsString:@"HostingView"];
}
static void LCNDRestore(void);
static void LCNDApplySuppress(UIView *surface);
static BOOL LCNDAdoptIfCandidate(UIView *view) {
    if (LCNDIsSurface(view)) return YES;
    if (!LCNDIsCandidate(view)) return NO;
    // 不在这里取管理器 shared 对照：那会主动创建管理器；
    // 几何+官方版门控已足够，1 秒复查会用 KVC 纠正身份。
    if (LCNDSurface && LCNDSurface != view) LCNDRestore();
    LCNDSurface = view;
    LCNDDesiredHidden = view.hidden;
    LCNDDesiredAlpha = view.alpha;
    LCNDDesiredInteraction = view.userInteractionEnabled;
    return YES;
}

static void LCNDApplySuppress(UIView *surface) {
    if (!surface || LCNDApplying) return;
    LCNDApplying = YES;
    if (!LCNDSuppressed) {
        LCNDDesiredHidden = surface.hidden;
        LCNDDesiredAlpha = surface.alpha;
        LCNDDesiredInteraction = surface.userInteractionEnabled;
        LCNDSuppressed = YES;
    }
    if (LCNDOrigSetHidden) LCNDOrigSetHidden(surface, @selector(setHidden:), YES);
    if (LCNDOrigSetAlpha) LCNDOrigSetAlpha(surface, @selector(setAlpha:), 0);
    // 隐形坞面关触摸：不关会挡住下面应用的点击。
    if (LCNDOrigSetInteraction)
        LCNDOrigSetInteraction(surface, @selector(setUserInteractionEnabled:), NO);
    else surface.userInteractionEnabled = NO;
    LCNDApplying = NO;
}

static void LCNDRestore(void) {
    UIView *surface = LCNDSurface;
    if (!surface || !LCNDSuppressed) { LCNDSuppressed = NO; return; }
    LCNDApplying = YES;
    // Restore LC's intended state (including show/hide requests it
    // made while suppressed), never a stale adoption-time snapshot.
    if (LCNDOrigSetHidden) LCNDOrigSetHidden(surface, @selector(setHidden:), LCNDDesiredHidden);
    if (LCNDOrigSetAlpha) LCNDOrigSetAlpha(surface, @selector(setAlpha:), LCNDDesiredAlpha);
    if (LCNDOrigSetInteraction)
        LCNDOrigSetInteraction(surface, @selector(setUserInteractionEnabled:),
                               LCNDDesiredInteraction);
    else surface.userInteractionEnabled = LCNDDesiredInteraction;
    LCNDApplying = NO;
    LCNDSuppressed = NO;
}

static void LCNDHookSetHidden(id self, SEL _cmd, BOOL hidden) {
    if (!LCNDApplying && LCNDActive() && LCNDAdoptIfCandidate(self)) {
        LCNDDesiredHidden = hidden;
        if (!hidden) hidden = YES;
    }
    if (LCNDOrigSetHidden) LCNDOrigSetHidden(self, _cmd, hidden);
}
static void LCNDHookSetAlpha(id self, SEL _cmd, CGFloat alpha) {
    if (!LCNDApplying && LCNDActive() && LCNDAdoptIfCandidate(self)) {
        LCNDDesiredAlpha = alpha;
        if (alpha > 0) alpha = 0;
    }
    if (LCNDOrigSetAlpha) LCNDOrigSetAlpha(self, _cmd, alpha);
}
static void LCNDHookSetInteraction(id self, SEL _cmd, BOOL enabled) {
    if (!LCNDApplying && LCNDActive() && LCNDAdoptIfCandidate(self)) {
        LCNDDesiredInteraction = enabled;
        // 压制期间 LC 改回可交互也要挡住，隐形面不能吃触摸。
        if (enabled) enabled = NO;
    }
    if (LCNDOrigSetInteraction) LCNDOrigSetInteraction(self, _cmd, enabled);
}
static void LCNDHookDidMoveToWindow(id self, SEL _cmd) {
    if (LCNDOrigDidMoveToWindow) LCNDOrigDidMoveToWindow(self, _cmd);
    if (!LCNDApplying && LCNDActive() && LCNDAdoptIfCandidate(self))
        LCNDApplySuppress(self);
}

static BOOL LCNDHooksInstalled;
static void LCNDInstallHooks(void) {
    if (LCNDHooksInstalled) return;
    LCNDHooksInstalled = YES;
    Method m;
    m = class_getInstanceMethod(UIView.class, @selector(setHidden:));
    if (m) {
        LCNDOrigSetHidden = (LCNDSetHiddenIMP)method_getImplementation(m);
        if ((IMP)LCNDOrigSetHidden != (IMP)LCNDHookSetHidden)
            method_setImplementation(m, (IMP)LCNDHookSetHidden);
    }
    m = class_getInstanceMethod(UIView.class, @selector(setAlpha:));
    if (m) {
        LCNDOrigSetAlpha = (LCNDSetAlphaIMP)method_getImplementation(m);
        if ((IMP)LCNDOrigSetAlpha != (IMP)LCNDHookSetAlpha)
            method_setImplementation(m, (IMP)LCNDHookSetAlpha);
    }
    m = class_getInstanceMethod(UIView.class, @selector(setUserInteractionEnabled:));
    if (m) {
        LCNDOrigSetInteraction = (LCNDSetHiddenIMP)method_getImplementation(m);
        if ((IMP)LCNDOrigSetInteraction != (IMP)LCNDHookSetInteraction)
            method_setImplementation(m, (IMP)LCNDHookSetInteraction);
    }
    m = class_getInstanceMethod(UIView.class, @selector(didMoveToWindow));
    if (m) {
        LCNDOrigDidMoveToWindow = (LCNDVoidIMP)method_getImplementation(m);
        if ((IMP)LCNDOrigDidMoveToWindow != (IMP)LCNDHookDidMoveToWindow)
            method_setImplementation(m, (IMP)LCNDHookDidMoveToWindow);
    }
}

#pragma mark - 复查

// 省电：1 秒复查定时器只在前台跑。进后台（保活时进程仍在跑）
// 停表，回前台激活后重启并立刻复查一次（顺带刷新开关/fork 缓存）。
static NSTimer *LCNDTimer;
static void LCNDStopTimer(void) {
    [LCNDTimer invalidate];
    LCNDTimer = nil;
}
static void LCNDCheck(BOOL refreshCache);
static void LCNDStartTimer(void) {
    if (LCNDTimer || LCNDBailedForFork ||
        UIApplication.sharedApplication.applicationState ==
            UIApplicationStateBackground)
        return;
    LCNDTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES
                                                  block:^(__unused NSTimer *timer) {
        LCNDCheck(YES);
    }];
}

static void LCNDCheck(BOOL refreshCache) {
    if (!NSThread.isMainThread) return;
    if (LCNDBailedForFork) return;
    if (refreshCache) LCNDRefreshCache();
    if (LCNDCachedFork) {
        // 二合一：恢复后永久停手，微珠接管照旧；复查定时器一并停。
        LCNDRestore();
        LCNDSurface = nil;
        LCNDBailedForFork = YES;
        LCNDStopTimer();
        return;
    }
    if (!LCNDCachedModuleOn) {
        LCNDRestore();
        return;
    }
    UIView *surface = LCNDManagerSurface() ?: LCNDFallbackSurface();
    if (!surface) return;
    if (surface != LCNDSurface) {
        LCNDRestore();
        LCNDSurface = surface;
        LCNDDesiredHidden = surface.hidden;
        LCNDDesiredAlpha = surface.alpha;
        LCNDDesiredInteraction = surface.userInteractionEnabled;
    }
    LCNDApplySuppress(surface);
}

extern BOOL LCStrengthenConflictDetected(void);
__attribute__((constructor))
static void LCNDInstall(void) {
    if (LCStrengthenConflictDetected()) return;
    // 构造器期只排主队列；宿主判定与 hook 安装都等界面起来后。
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![LCOrbitHost isHostUI]) return;
        LCNDRefreshCache();
        LCNDInstallHooks();
        LCNDCheck(NO);
        LCNDStartTimer();
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidEnterBackgroundNotification
                        object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
            LCNDStopTimer();
        }];
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) {
            if (LCNDTimer) return;
            LCNDCheck(YES);
            LCNDStartTimer();
        }];
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIWindowDidBecomeKeyNotification object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(__unused NSNotification *note) { LCNDCheck(NO); }];
        // 冷启动/首开软件的头一秒加密复查，候选认领之外的兜底。
        for (NSNumber *delay in @[@0.1, @0.3, @0.6]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{ LCNDCheck(NO); });
        }
    });
}
