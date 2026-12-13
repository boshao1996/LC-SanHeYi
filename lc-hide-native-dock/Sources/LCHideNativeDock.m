// LC-HideNativeDock — 独立插件：只屏蔽 LiveContainer 原生坞的贴边把手，
// 不动悬浮坞本身。
//
// 误伤教训（2026-12-14 真机）：大哥的 LC 是 fork 版，悬浮坞（宽度/
// 呼吸灯/侧滑速切那组设置）本身就由 MultitaskDockManager 驱动，
// showDock/toggleDockCollapse/showDockFromHidden 是这只坞自己的
// 显示/展开/边缘呼出入口。上一版把这些入口全拦 + 删边缘手势，
// 等于把整只坞关掉。微珠坞（LC-SanHeYi）虽不调用这些方法、
// 自有覆盖窗口，但 fork 原生悬浮坞与把手共用同一管理器，
// 不能在管理器入口层屏蔽。
//
// 二合一核对（2026-12-14 查 vaeann/LiveContainer 源码）：
// 大哥截图那组设置（LCDockWidth/LCBreathingLightColor/
// LCDockIconPopMode/LCSideSwipeQuickSwitch/
// LCQuickSwitchBlurStrength/LCShakeToHideHandle，App Group
// defaults）只在 vaeann fork 的 LCMultitaskSettingView 里，
// replycore 版没有后三项——二合一即 vaeann 版。它的坞就是
// MultitaskDockManager 增强坞，把手是 private final 类
// LCHiddenDockHandleView（运行时名
// LiveContainerSwiftUI.LCHiddenDockHandleView），点按/侧拉/
// 侧滑速切全挂在把手上，把手是唯一呼出入口；单任务时把手
// 由 LCSingleTaskHandleKeeper 放在自有窗口
// LCSingleTaskHandleWindow（windowLevel = alert-1）里。
// 三合一微珠接管靠管理器状态与 windowHostingView 活着，
// 且 vaeann 代码有 takeover guard（坞面被外部隐藏时不复活
// 把手），所以管理器入口/状态/注册表绝不能拦。
//
// 正确范围：只压把手视图（含单任务高层窗口里的那只），
// 外加安装/开启时已展开在屏的坞面（hostingController.view，
// KVC 取不到就跳过）；坞面已被微珠接管隐藏时不碰、恢复时
// 也不替它取消隐藏。展开/折叠、应用注册表全部放行；
// 把手视图强制 hidden + 不可交互，
// SwiftUI 重渲染改回时在 setHidden:/setAlpha:/layoutSubviews/
// didMoveToWindow 四处再压回去。关开关恢复把手原状。
// 白名单：类名带 FM/LCOrbit/LCAT/LCHND 前缀的视图（三合一微珠/
// 切换器/主题）永不触碰；覆盖层窗口（windowLevel 高于宿主）
// 内的视图永不触碰。
//
// 设置开关：LC「多任务」设置页是 SwiftUI List，无法塞行，改为
// 检测到该页时在底部挂玻璃开关条「关闭原生坞把手」，离页移除。
//
// 独立性：类名/偏好键全部 LCHND 前缀，不依赖 LC-SanHeYi；
// 只在存在 MultitaskDockManager 的宿主进程安装，guest 跳过。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdlib.h>
#import <mach-o/dyld.h>

// 变体（build.sh VARIANT=A/B/C 注入，默认 A）：
// A 把手类 hook 加强版；B 写 LCShakeHandleHidden 标志位；
// C keeper/manager 方法级拦截。三变体同批真机隔离。
#ifndef LCHND_VARIANT
#define LCHND_VARIANT 1
#endif

static NSString *const LCHNDEnabledKey = @"LCHNDHideNativeDockEnabledV2";

static BOOL LCHNDEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:LCHNDEnabledKey];
}

static Class LCHNDDockManagerClass(void) {
    return NSClassFromString(@"LiveContainerSwiftUI.MultitaskDockManager")
        ?: NSClassFromString(@"MultitaskDockManager");
}

static void LCHNDScanWindows(void);
static void LCHNDInstallHandleHooks(void);

// App Group suite 名不写死：进程内调 LCSharedUtils.appGroupID
// （vaeann LCSharedUtils.m 按 teamIdentifier 拼 group.com.SideStore
// .SideStore.<team> / AltStore 同理，兜底读 entitlement）。
// 类未加载（guest 早期）返回 nil，调用方重试。
static NSUserDefaults *LCHNDAppGroupDefaults(void) {
    Class cls = NSClassFromString(@"LCSharedUtils");
    if (!cls || ![cls respondsToSelector:@selector(appGroupID)]) return nil;
    id suiteObj = [cls performSelector:@selector(appGroupID)];
    if (![suiteObj isKindOfClass:NSString.class]) return nil;
    NSString *suite = suiteObj;
    if (!suite.length || [suite isEqualToString:@"Unknown"]) return nil;
    return [[NSUserDefaults alloc] initWithSuiteName:suite];
}

#if LCHND_VARIANT == 2
// 变体 B：写 vaeann 摇一摇隐藏标志。管理器 syncHiddenHandle 的
// guard 含 !shakeHandleHidden（与摇一摇开关无关，关着也 obey），
// keeper tryAttach/resume 同样读它。注意：已 attach 的 keeper
// 窗口不会因写标志自动消失，靠宿主进程先写、guest 启动时读到；
// 标志持久化，删插件后把手仍隐藏，关本插件开关会写回 NO。
static void LCHNDApplyShakeFlag(void) {
    NSUserDefaults *d = LCHNDAppGroupDefaults();
    if (!d) return;
    [d setBool:LCHNDEnabled() forKey:@"LCShakeHandleHidden"];
}
#endif

#if LCHND_VARIANT == 3
// 变体 C：方法级。keeper 的 @objc 入口 bootstrapSingleTaskHandle
// 开关开启时直接 no-op，单任务把手永不 attach（不掐多任务会话）；
// 管理器 @objc 入口原样执行后扫描摘除把手视图。
typedef void (*LCHNDClassVoidIMP)(id, SEL);
static LCHNDClassVoidIMP LCHNDOrigBootstrap;
static void LCHNDBootstrap(id self, SEL _cmd) {
    if (LCHNDEnabled()) return;
    if (LCHNDOrigBootstrap) LCHNDOrigBootstrap(self, _cmd);
}
static BOOL LCHNDKeeperHooked;
static void LCHNDInstallKeeperHook(void) {
    if (LCHNDKeeperHooked) return;
    Class keeper = NSClassFromString(@"LCSingleTaskHandleKeeper");
    if (!keeper) return;
    Method m = class_getClassMethod(keeper, @selector(bootstrapSingleTaskHandle));
    if (!m) return;
    LCHNDOrigBootstrap = (LCHNDClassVoidIMP)method_getImplementation(m);
    if (LCHNDOrigBootstrap == LCHNDBootstrap) { LCHNDKeeperHooked = YES; return; }
    // 只换 keeper 元类上的实现，不改可能继承来的 Method 本体。
    class_replaceMethod(object_getClass(keeper), @selector(bootstrapSingleTaskHandle),
                        (IMP)LCHNDBootstrap, method_getTypeEncoding(m));
    LCHNDKeeperHooked = YES;
}
#endif

#pragma mark - 把手视图判定

// 只认 LC 原生把手类：精确类名或含 DockHandle 的 LC 类；
// 三合一/微珠类名前缀一律白名单放行。
static BOOL LCHNDIsNativeHandleView(UIView *view) {
    if (!view) return NO;
    NSString *name = NSStringFromClass(view.class);
    if ([name hasPrefix:@"FM"] || [name hasPrefix:@"LCOrbit"] ||
        [name hasPrefix:@"LCAT"] || [name hasPrefix:@"LCHND"] ||
        [name hasPrefix:@"LCUpdater"]) return NO;
    // 精确类名即身份足够：单任务把手在 alert-1 高层窗口里，
    // 不能被下面的覆盖层白名单漏掉。
    if ([name isEqualToString:@"LCHiddenDockHandleView"] ||
        [name isEqualToString:@"LiveContainerSwiftUI.LCHiddenDockHandleView"] ||
        [name hasSuffix:@".LCHiddenDockHandleView"]) return YES;
    // 模糊匹配才受覆盖层白名单约束（微珠/切换器自有窗口不碰）。
    UIWindow *window = view.window;
    if (window && window.windowLevel >= UIWindowLevelNormal + 60) return NO;
    if ([name containsString:@"HiddenDockHandle"] &&
        ([name hasPrefix:@"LiveContainer"] || [name hasPrefix:@"LC"])) return YES;
    return NO;
}

// 被压过的把手弱引用集，关开关时逐个恢复。
static NSHashTable<UIView *> *LCHNDSuppressedHandles(void) {
    static NSHashTable *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ table = [NSHashTable weakObjectsHashTable]; });
    return table;
}

typedef void (*LCHNDSetHiddenIMP2)(id, SEL, BOOL);
typedef void (*LCHNDSetAlphaIMP2)(id, SEL, CGFloat);
static LCHNDSetHiddenIMP2 LCHNDOrigSetHiddenFwd;
static LCHNDSetAlphaIMP2 LCHNDOrigSetAlphaFwd;
static BOOL LCHNDSuppressing;
static void LCHNDSuppressHandle(UIView *view) {
    if (LCHNDSuppressing || !LCHNDIsNativeHandleView(view)) return;
    LCHNDSuppressing = YES;
    [LCHNDSuppressedHandles() addObject:view];
    // 直调原始 IMP 绕开自家 hook，避免 setHidden->Suppress 递归链。
    if (!view.hidden) {
        if (LCHNDOrigSetHiddenFwd) LCHNDOrigSetHiddenFwd(view, @selector(setHidden:), YES);
        else view.hidden = YES;
    }
    if (view.alpha != 0) {
        if (LCHNDOrigSetAlphaFwd) LCHNDOrigSetAlphaFwd(view, @selector(setAlpha:), 0);
        else view.alpha = 0;
    }
    view.userInteractionEnabled = NO;
    LCHNDSuppressing = NO;
}

static void LCHNDRestoreHandles(void) {
    for (UIView *view in [LCHNDSuppressedHandles() allObjects]) {
        view.hidden = NO;
        view.alpha = 1;
        view.userInteractionEnabled = YES;
    }
    [LCHNDSuppressedHandles() removeAllObjects];
}

// 扫描现有窗口层级压把手（插件加载时把手可能已在屏上）。
static void LCHNDScanView(UIView *view, NSInteger depth) {
    if (!view || depth > 16) return;
    if (LCHNDIsNativeHandleView(view)) { LCHNDSuppressHandle(view); return; }
    for (UIView *sub in view.subviews) LCHNDScanView(sub, depth + 1);
}

// 已展开在屏的坞面：经管理器 KVC 取 hostingController.view。
// 只压当前可见且与屏幕相交的坞面；已被微珠接管隐藏的坞面
// （isHidden）不碰，关开关恢复时也不替接管取消隐藏。
static UIView *LCHNDSuppressedSurface;
static void LCHNDSuppressExpandedSurface(void) {
    Class mgrClass = LCHNDDockManagerClass();
    id mgr = [mgrClass respondsToSelector:@selector(shared)]
        ? [mgrClass performSelector:@selector(shared)] : nil;
    UIViewController *hosting = nil;
    @try { hosting = [mgr valueForKey:@"hostingController"]; } @catch (__unused NSException *e) {}
    if (![hosting isKindOfClass:UIViewController.class] || !hosting.isViewLoaded) return;
    UIView *surface = hosting.view;
    if (!surface || surface.hidden || surface.alpha < 0.5 || !surface.window) return;
    if (!CGRectIntersectsRect(surface.frame, surface.window.bounds)) return;
    LCHNDSuppressedSurface = surface;
    surface.hidden = YES;
    surface.alpha = 0;
    surface.userInteractionEnabled = NO;
}
static void LCHNDRestoreSurface(void) {
    if (!LCHNDSuppressedSurface) return;
    LCHNDSuppressedSurface.hidden = NO;
    LCHNDSuppressedSurface.alpha = 1;
    LCHNDSuppressedSurface.userInteractionEnabled = YES;
    LCHNDSuppressedSurface = nil;
}

static void LCHNDScanWindows(void) {
    if (!NSThread.isMainThread || !LCHNDEnabled()) return;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            // 高层窗口也扫：单任务把手窗口 alert-1 在其中，
            // 精确类名判定保证只压把手、不碰微珠覆盖层。
            LCHNDScanView(window, 0);
        }
    }
    LCHNDSuppressExpandedSurface();
}

static void LCHNDApplyState(void) {
#if LCHND_VARIANT == 2
    LCHNDApplyShakeFlag();
#endif
    if (LCHNDEnabled()) LCHNDScanWindows();
    else { LCHNDRestoreHandles(); LCHNDRestoreSurface(); }
}

#pragma mark - 把手类 hook（只 hook 把手类本身，不碰管理器入口）

typedef void (*LCHNDSetHiddenIMP)(id, SEL, BOOL);
typedef void (*LCHNDSetAlphaIMP)(id, SEL, CGFloat);
typedef void (*LCHNDVoidIMP)(id, SEL);
static LCHNDSetHiddenIMP LCHNDOrigSetHidden;
static LCHNDSetAlphaIMP LCHNDOrigSetAlpha;
static LCHNDVoidIMP LCHNDOrigLayoutSubviews;
static LCHNDVoidIMP LCHNDOrigDidMoveToWindow;

static void LCHNDHandleSetHidden(id self, SEL _cmd, BOOL hidden) {
    // 开关开启时把手永远隐藏，SwiftUI 重渲染改回也压回去。
    if (LCHNDEnabled()) hidden = YES;
    if (LCHNDOrigSetHidden) LCHNDOrigSetHidden(self, _cmd, hidden);
}
static void LCHNDHandleSetAlpha(id self, SEL _cmd, CGFloat alpha) {
    if (LCHNDEnabled()) alpha = 0;
    if (LCHNDOrigSetAlpha) LCHNDOrigSetAlpha(self, _cmd, alpha);
}
static void LCHNDHandleLayoutSubviews(id self, SEL _cmd) {
    if (LCHNDOrigLayoutSubviews) LCHNDOrigLayoutSubviews(self, _cmd);
    if (LCHNDEnabled()) LCHNDSuppressHandle(self);
}
static void LCHNDHandleDidMoveToWindow(id self, SEL _cmd) {
    if (LCHNDOrigDidMoveToWindow) LCHNDOrigDidMoveToWindow(self, _cmd);
    if (LCHNDEnabled()) LCHNDSuppressHandle(self);
}

static Class LCHNDHookedClass;
static BOOL LCHNDHookHandleClass(Class cls) {
    if (!cls || cls == LCHNDHookedClass) return cls != nil;
    LCHNDHookedClass = cls;
    Method m;
    m = class_getInstanceMethod(cls, @selector(setHidden:));
    if (m) {
        LCHNDOrigSetHidden = (LCHNDSetHiddenIMP)method_getImplementation(m);
        if ((IMP)LCHNDOrigSetHidden == (IMP)LCHNDHandleSetHidden) return YES;
        LCHNDOrigSetHiddenFwd = (LCHNDSetHiddenIMP2)LCHNDOrigSetHidden;
        // 只在把手类上加/换实现，不动 UIView 基类，避免误伤全 App。
        class_replaceMethod(cls, @selector(setHidden:),
                            (IMP)LCHNDHandleSetHidden, method_getTypeEncoding(m));
    }
    m = class_getInstanceMethod(cls, @selector(setAlpha:));
    if (m) {
        LCHNDOrigSetAlpha = (LCHNDSetAlphaIMP)method_getImplementation(m);
        LCHNDOrigSetAlphaFwd = (LCHNDSetAlphaIMP2)LCHNDOrigSetAlpha;
        class_replaceMethod(cls, @selector(setAlpha:),
                            (IMP)LCHNDHandleSetAlpha, method_getTypeEncoding(m));
    }
    m = class_getInstanceMethod(cls, @selector(layoutSubviews));
    if (m) {
        LCHNDOrigLayoutSubviews = (LCHNDVoidIMP)method_getImplementation(m);
        class_replaceMethod(cls, @selector(layoutSubviews),
                            (IMP)LCHNDHandleLayoutSubviews, method_getTypeEncoding(m));
    }
    m = class_getInstanceMethod(cls, @selector(didMoveToWindow));
    if (m) {
        LCHNDOrigDidMoveToWindow = (LCHNDVoidIMP)method_getImplementation(m);
        class_replaceMethod(cls, @selector(didMoveToWindow),
                            (IMP)LCHNDHandleDidMoveToWindow, method_getTypeEncoding(m));
    }
    return YES;
}

static BOOL LCHNDHandleHooked;
static void LCHNDInstallHandleHooks(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LCHNDInstallHandleHooks(); });
        return;
    }
#if LCHND_VARIANT == 3
    LCHNDInstallKeeperHook();
#endif
    if (LCHNDHandleHooked) return;
    // 精确类名优先；fork 变体带模块前缀时枚举已加载类找把手类。
    Class exact = NSClassFromString(@"LiveContainerSwiftUI.LCHiddenDockHandleView")
        ?: NSClassFromString(@"LCHiddenDockHandleView");
    if (exact && LCHNDHookHandleClass(exact)) { LCHNDHandleHooked = YES; return; }
    int capacity = objc_getClassList(NULL, 0);
    if (capacity <= 0) return;
    capacity += 256; // 注册竞态下新类涌入的余量
    Class *classes = (Class *)malloc(sizeof(Class) * capacity);
    if (!classes) return;
    int total = objc_getClassList(classes, capacity);
    // 返回值是类总数，可能大于缓冲区容量；只遍历实际写入数，
    // 旧代码按总数遍历会越界读（启动期类注册最密时闪退）。
    int count = total < capacity ? total : capacity;
    for (int i = 0; i < count; i++) {
        if (!classes[i]) continue;
        NSString *name = NSStringFromClass(classes[i]);
        BOOL isView = NO;
        for (Class c = classes[i]; c; c = class_getSuperclass(c)) {
            if (c == UIView.class) { isView = YES; break; }
        }
        if ([name containsString:@"HiddenDockHandle"] &&
            ([name hasPrefix:@"LiveContainer"] || [name hasPrefix:@"LC"]) && isView) {
            if (LCHNDHookHandleClass(classes[i])) LCHNDHandleHooked = YES;
            break;
        }
    }
    free(classes);
}

#pragma mark - 设置页开关条

@interface LCHNDSettingsBar : UIView
@property (nonatomic, strong) UISwitch *toggle;
@end

@implementation LCHNDSettingsBar

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = [UIColor secondarySystemBackgroundColor];
    self.layer.cornerRadius = 16;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.shadowColor = UIColor.blackColor.CGColor;
    self.layer.shadowOpacity = 0.12;
    self.layer.shadowRadius = 12;
    self.layer.shadowOffset = CGSizeMake(0, 4);

    UILabel *label = [[UILabel alloc] init];
    label.text = @"关闭原生坞把手";
    label.font = [UIFont systemFontOfSize:16];
    label.textColor = UIColor.labelColor;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:label];

    _toggle = [[UISwitch alloc] init];
    _toggle.on = LCHNDEnabled();
    _toggle.translatesAutoresizingMaskIntoConstraints = NO;
    [_toggle addTarget:self action:@selector(lchndToggleChanged:) forControlEvents:UIControlEventValueChanged];
    [self addSubview:_toggle];

    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:16],
        [label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_toggle.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-16],
        [_toggle.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [label.trailingAnchor constraintLessThanOrEqualToAnchor:_toggle.leadingAnchor constant:-12],
    ]];
    return self;
}

- (void)lchndToggleChanged:(UISwitch *)sender {
    [NSUserDefaults.standardUserDefaults setBool:sender.on forKey:LCHNDEnabledKey];
    LCHNDApplyState();
}

@end

static char LCHNDBarKey;

static BOOL LCHNDViewContainsSlider(UIView *view, NSInteger depth) {
    if (depth > 12) return NO;
    if ([view isKindOfClass:UISlider.class]) return YES;
    for (UIView *sub in view.subviews) {
        if (LCHNDViewContainsSlider(sub, depth + 1)) return YES;
    }
    return NO;
}

static BOOL LCHNDIsMultitaskSettingsPage(UIViewController *vc) {
    NSString *title = vc.navigationItem.title ?: vc.title;
    if (!title.length) return NO;
    BOOL titleMatches = [title containsString:@"多任务"]
        || [title.lowercaseString containsString:@"multitask"];
    return titleMatches && LCHNDViewContainsSlider(vc.view, 0);
}

static void LCHNDAttachBarIfNeeded(UIViewController *vc) {
    if (!vc.isViewLoaded || !vc.view.window) return;
    LCHNDSettingsBar *bar = objc_getAssociatedObject(vc, &LCHNDBarKey);
    if (!LCHNDIsMultitaskSettingsPage(vc)) {
        [bar removeFromSuperview];
        objc_setAssociatedObject(vc, &LCHNDBarKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (bar) {
        bar.toggle.on = LCHNDEnabled();
        [vc.view bringSubviewToFront:bar];
        return;
    }
    bar = [[LCHNDSettingsBar alloc] initWithFrame:CGRectZero];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view addSubview:bar];
    UILayoutGuide *safe = vc.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [bar.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [bar.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12],
        [bar.heightAnchor constraintEqualToConstant:56],
    ]];
    objc_setAssociatedObject(vc, &LCHNDBarKey, bar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

typedef void (*LCHNDViewWillAppearIMP)(id, SEL, BOOL);
static LCHNDViewWillAppearIMP LCHNDOrigViewWillAppear;
static void LCHNDViewWillAppear(id self, SEL _cmd, BOOL animated) {
    if (LCHNDOrigViewWillAppear) LCHNDOrigViewWillAppear(self, _cmd, animated);
    __weak UIViewController *weakVC = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakVC) LCHNDAttachBarIfNeeded(weakVC);
        // 回到宿主界面时顺手压一次已出现的把手，不等它自己 layout。
        LCHNDScanWindows();
    });
}

#pragma mark - 安装

// guest 经典进程里 TweakLoader 先于 LiveContainerSwiftUI.framework
// 加载（LCBootstrap 后段才 dlopen 它给 keeper 用），构造器跑时
// 管理器/keeper/把手类全不存在——上一版在此 early-return，
// 单任务把手永远压不到（run7 真机无用头号根源）。现在不 return：
// dyld 新镜像回调 + 定时重试，类一出现就装 hook 并扫描。
static volatile int32_t LCHNDImageDirty;
static void LCHNDRetryInstall(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LCHNDRetryInstall(); });
        return;
    }
    LCHNDImageDirty = 0;
    LCHNDInstallHandleHooks();
#if LCHND_VARIANT == 2
    LCHNDApplyShakeFlag();
#endif
    LCHNDApplyState();
}
static void LCHNDImageAdded(const struct mach_header *mh, intptr_t slide) {
    // dyld 回调在镜像加载锁内、且注册时对已有镜像同步逐个调用：
    // 只置标志，绝不在此做 ObjC/UI/GCD 操作。重试定时器与
    // key window / viewWillAppear 在主队列消费该标志。
    (void)mh; (void)slide;
    LCHNDImageDirty = 1;
}

__attribute__((constructor))
static void LCHNDInstall(void) {
    // 构造器在 dlopen/镜像加载期执行：只登记默认值与 dyld 标志回调，
    // hook 安装/枚举类/扫描窗口全部延迟到主队列（run7 不闪退版
    // 构造器在类不存在时直接 return，从不在此期枚举/扫描）。
    [NSUserDefaults.standardUserDefaults registerDefaults:@{LCHNDEnabledKey: @YES}];
    _dyld_register_func_for_add_image(LCHNDImageAdded);
    dispatch_async(dispatch_get_main_queue(), ^{
        LCHNDInstallHandleHooks();
        Method appear = class_getInstanceMethod(UIViewController.class, @selector(viewWillAppear:));
        if (appear && (IMP)LCHNDOrigViewWillAppear != (IMP)LCHNDViewWillAppear) {
            LCHNDOrigViewWillAppear = (LCHNDViewWillAppearIMP)method_getImplementation(appear);
            if ((IMP)LCHNDOrigViewWillAppear != (IMP)LCHNDViewWillAppear)
                method_setImplementation(appear, (IMP)LCHNDViewWillAppear);
        }
        [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeKeyNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *note) { LCHNDRetryInstall(); }];
        LCHNDRetryInstall();
        for (int i = 1; i <= 40; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * i * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ LCHNDRetryInstall(); });
        }
        // 框架晚加载兜底：之后每 2 秒查一次标志/类，共约 1 分钟。
        for (int i = 1; i <= 30; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((12 + 2 * i) * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                               if (LCHNDImageDirty || !LCHNDHandleHooked) LCHNDRetryInstall();
                           });
        }
    });
}
