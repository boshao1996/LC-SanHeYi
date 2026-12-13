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

static NSString *const LCHNDEnabledKey = @"LCHNDHideNativeDockEnabled";

static BOOL LCHNDEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:LCHNDEnabledKey];
}

static Class LCHNDDockManagerClass(void) {
    return NSClassFromString(@"LiveContainerSwiftUI.MultitaskDockManager")
        ?: NSClassFromString(@"MultitaskDockManager");
}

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

static void LCHNDSuppressHandle(UIView *view) {
    if (!LCHNDIsNativeHandleView(view)) return;
    [LCHNDSuppressedHandles() addObject:view];
    if (!view.hidden) view.hidden = YES;
    if (view.alpha != 0) view.alpha = 0;
    view.userInteractionEnabled = NO;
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
    if (!LCHNDEnabled()) return;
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
    if (LCHNDEnabled()) LCHNDSuppressHandle(self);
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

static BOOL LCHNDHookHandleClass(Class cls) {
    if (!cls) return NO;
    Method m;
    m = class_getInstanceMethod(cls, @selector(setHidden:));
    if (m) {
        LCHNDOrigSetHidden = (LCHNDSetHiddenIMP)method_getImplementation(m);
        // 只在把手类上加/换实现，不动 UIView 基类，避免误伤全 App。
        class_replaceMethod(cls, @selector(setHidden:),
                            (IMP)LCHNDHandleSetHidden, method_getTypeEncoding(m));
    }
    m = class_getInstanceMethod(cls, @selector(setAlpha:));
    if (m) {
        LCHNDOrigSetAlpha = (LCHNDSetAlphaIMP)method_getImplementation(m);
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

static void LCHNDInstallHandleHooks(void) {
    // 精确类名优先；fork 变体带模块前缀时枚举已加载类找把手类。
    Class exact = NSClassFromString(@"LiveContainerSwiftUI.LCHiddenDockHandleView")
        ?: NSClassFromString(@"LCHiddenDockHandleView");
    if (exact && LCHNDHookHandleClass(exact)) return;
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return;
    // ARC 禁止 void * 隐式转 Class *，必须显式转换（Build #5 编译错误）。
    Class *classes = (Class *)malloc(sizeof(Class) * count);
    if (!classes) return;
    count = objc_getClassList(classes, count);
    for (int i = 0; i < count; i++) {
        NSString *name = NSStringFromClass(classes[i]);
        if ([name containsString:@"HiddenDockHandle"] &&
            ([name hasPrefix:@"LiveContainer"] || [name hasPrefix:@"LC"]) &&
            [classes[i] isSubclassOfClass:UIView.class]) {
            LCHNDHookHandleClass(classes[i]);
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

__attribute__((constructor))
static void LCHNDInstall(void) {
    // 装了这个插件就是为了屏蔽把手，默认开启；设置页开关可恢复。
    // 注意：只屏蔽把手，悬浮坞本身永远放行。
    [NSUserDefaults.standardUserDefaults registerDefaults:@{LCHNDEnabledKey: @YES}];

    // 宿主有管理器；经典单开 guest 只有把手 keeper/把手类，
    // 三者任一存在就安装，纯 guest 应用进程三者皆无自动跳过。
    if (!LCHNDDockManagerClass() &&
        !NSClassFromString(@"LCSingleTaskHandleKeeper") &&
        !NSClassFromString(@"LiveContainerSwiftUI.LCHiddenDockHandleView")) return;

    LCHNDInstallHandleHooks();

    Method appear = class_getInstanceMethod(UIViewController.class, @selector(viewWillAppear:));
    if (appear) {
        LCHNDOrigViewWillAppear = (LCHNDViewWillAppearIMP)method_getImplementation(appear);
        method_setImplementation(appear, (IMP)LCHNDViewWillAppear);
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        LCHNDApplyState();
    });
}
