// LC-HideNativeDock — 独立插件：屏蔽 LiveContainer 原生多任务悬浮坞。
//
// 设计（源头阻止，不事后藏视图）：
// LC 原生坞由 LiveContainerSwiftUI.MultitaskDockManager 管理（上游
// LiveContainer/LiveContainer，LiveContainerSwiftUI/MultitaskSupport/
// MultitaskDockView.swift）。坞面/把手是 SwiftUI 视图，事后 setHidden
// 会被重渲染取消（此前三合一内尝试失败的原因）。但它的显示入口是
// @objc public 方法：
//   - showDock              唯一把 hostingController.view 加进 keyWindow
//                           并设 isVisible=true 的入口（addRunningApp 首个
//                           应用时调用它）
//   - hideDock              收起（alpha 动画 + isVisible=false）
//   - toggleDockCollapse    展开/折叠把手
//   - toggleDockVisibility  贴边隐藏/呼出
//   - showDockFromHidden    边缘手势呼出
// 本插件 swizzle 上述入口：开关开启时 showDock/呼出类方法直接 no-op，
// 坞视图永远不进窗口层级，把手和坞面都不存在；应用注册表
// （addRunningApp/removeRunningApp）不拦，多任务窗口本身不受影响。
// 开关在开启瞬间若坞正显示，调用原 hideDock 收掉，并清掉 LC 加在
// keyWindow 上的边缘呼出手势；关闭开关时若有运行中应用则原 showDock 恢复。
//
// 设置开关：LC「多任务」设置页是 SwiftUI List（LCMultitaskSettingView，
// fork 变体含悬浮坞宽度/呼吸灯等组），无法往 List 里塞行。改为检测到
// 该页出现时，在页面底部（标签栏上方）挂一条玻璃开关条
// 「关闭 LC 原生坞」，随页面消失自动移除，不改 LC 原有布局。
//
// 独立性：类名/偏好键全部 LCHND 前缀，不依赖 LC-SanHeYi；只在存在
// MultitaskDockManager 的宿主进程安装，guest 进程直接跳过。

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const LCHNDEnabledKey = @"LCHNDHideNativeDockEnabled";

static BOOL LCHNDEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:LCHNDEnabledKey];
}

static Class LCHNDDockManagerClass(void) {
    return NSClassFromString(@"LiveContainerSwiftUI.MultitaskDockManager")
        ?: NSClassFromString(@"MultitaskDockManager");
}

static id LCHNDDockManager(void) {
    Class cls = LCHNDDockManagerClass();
    SEL shared = NSSelectorFromString(@"shared");
    if (!cls || ![cls respondsToSelector:shared]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, shared);
}

static void LCHNDCall(id target, NSString *selectorName) {
    SEL sel = NSSelectorFromString(selectorName);
    if (target && [target respondsToSelector:sel]) {
        ((void (*)(id, SEL))objc_msgSend)(target, sel);
    }
}

// 清掉 LC 加在 keyWindow 上的边缘呼出手势（setupEdgeGestureRecognizers
// 私有方法无法 hook，但手势的 target 是 dock manager，可按 target 识别）。
static void LCHNDRemoveEdgeGestures(void) {
    id manager = LCHNDDockManager();
    if (!manager) return;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            for (UIGestureRecognizer *gesture in [window.gestureRecognizers copy]) {
                if (![gesture isKindOfClass:UIScreenEdgePanGestureRecognizer.class]) continue;
                // UIGestureRecognizer 的 target/action 私有，用 KVC 读 _targets。
                @try {
                    NSArray *targets = [gesture valueForKey:@"_targets"];
                    for (id entry in targets) {
                        id target = [entry valueForKey:@"_target"];
                        if (target == manager) {
                            [window removeGestureRecognizer:gesture];
                            break;
                        }
                    }
                } @catch (__unused NSException *exception) {
                }
            }
        }
    }
}

static void LCHNDApplyState(void) {
    id manager = LCHNDDockManager();
    if (!manager) return;
    if (LCHNDEnabled()) {
        // 坞正显示时用 LC 自己的 hideDock 收掉（isVisible 状态同步正确，
        // 不留 alpha/frame 残留）；之后 showDock 被拦，永不回来。
        LCHNDCall(manager, @"hideDock");
        dispatch_async(dispatch_get_main_queue(), ^{
            LCHNDRemoveEdgeGestures();
        });
    } else {
        // 恢复：有运行中应用才呼出，避免空坞。apps 是 @Published 数组，
        // 非 @objc，KVC 读不到时退而直接 showDock（LC 自己有
        // isDockEnabled/isVisible 守卫，空坞风险低且可再关开关收掉）。
        BOOL hasApps = YES;
        @try {
            id apps = [manager valueForKey:@"apps"];
            if ([apps isKindOfClass:NSArray.class]) hasApps = ((NSArray *)apps).count > 0;
        } @catch (__unused NSException *exception) {
        }
        if (hasApps) LCHNDCall(manager, @"showDock");
    }
}

#pragma mark - Dock 入口 swizzle

typedef void (*LCHNDVoidIMP)(id, SEL);
static LCHNDVoidIMP LCHNDOrigShowDock;
static LCHNDVoidIMP LCHNDOrigToggleCollapse;
static LCHNDVoidIMP LCHNDOrigToggleVisibility;
static LCHNDVoidIMP LCHNDOrigShowFromHidden;

static void LCHNDShowDock(id self, SEL _cmd) {
    if (LCHNDEnabled()) return;
    if (LCHNDOrigShowDock) LCHNDOrigShowDock(self, _cmd);
}
static void LCHNDToggleCollapse(id self, SEL _cmd) {
    if (LCHNDEnabled()) return;
    if (LCHNDOrigToggleCollapse) LCHNDOrigToggleCollapse(self, _cmd);
}
static void LCHNDToggleVisibility(id self, SEL _cmd) {
    if (LCHNDEnabled()) return;
    if (LCHNDOrigToggleVisibility) LCHNDOrigToggleVisibility(self, _cmd);
}
static void LCHNDShowFromHidden(id self, SEL _cmd) {
    if (LCHNDEnabled()) return;
    if (LCHNDOrigShowFromHidden) LCHNDOrigShowFromHidden(self, _cmd);
}

static BOOL LCHNDSwizzle(Class cls, NSString *name, IMP replacement, LCHNDVoidIMP *original) {
    SEL sel = NSSelectorFromString(name);
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return NO;
    *original = (LCHNDVoidIMP)method_getImplementation(method);
    method_setImplementation(method, replacement);
    return YES;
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
    label.text = @"关闭 LC 原生坞";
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

// 多任务设置页判定：导航标题为「多任务」/Multitask，且层级里有滑杆
// （悬浮坞宽度）——避免误挂到其他同名页。fork 变体标题同为多任务。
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
    // SwiftUI 页面标题/滑杆可能稍晚就位，延一帧再判定。
    __weak UIViewController *weakVC = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakVC) LCHNDAttachBarIfNeeded(weakVC);
    });
}

#pragma mark - 安装

__attribute__((constructor))
static void LCHNDInstall(void) {
    // 装了这个插件就是为了屏蔽，默认开启；设置页开关可恢复。
    [NSUserDefaults.standardUserDefaults registerDefaults:@{LCHNDEnabledKey: @YES}];

    Class dockClass = LCHNDDockManagerClass();
    if (!dockClass) return; // guest 进程或非 LC 环境，不安装

    LCHNDSwizzle(dockClass, @"showDock", (IMP)LCHNDShowDock, &LCHNDOrigShowDock);
    LCHNDSwizzle(dockClass, @"toggleDockCollapse", (IMP)LCHNDToggleCollapse, &LCHNDOrigToggleCollapse);
    LCHNDSwizzle(dockClass, @"toggleDockVisibility", (IMP)LCHNDToggleVisibility, &LCHNDOrigToggleVisibility);
    LCHNDSwizzle(dockClass, @"showDockFromHidden", (IMP)LCHNDShowFromHidden, &LCHNDOrigShowFromHidden);

    Method appear = class_getInstanceMethod(UIViewController.class, @selector(viewWillAppear:));
    if (appear) {
        LCHNDOrigViewWillAppear = (LCHNDViewWillAppearIMP)method_getImplementation(appear);
        method_setImplementation(appear, (IMP)LCHNDViewWillAppear);
    }

    // 插件加载时坞可能已经显示（热注入/重载场景），按当前开关收一次。
    dispatch_async(dispatch_get_main_queue(), ^{
        if (LCHNDEnabled()) LCHNDApplyState();
    });
}
