#import "LCOrbitMultitask.h"
#import "LCOrbitHost.h"
#import "LCOrbitLog.h"
#import "LCOrbitGuestUIKitDiagnostics.h"
#import "LCOrbitStorage.h"
#import "LCOrbitTaskSwitcher.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <string.h>
#import <math.h>

BOOL OrbitMethodMatches(Class cls, NSString *name, const char *result, NSArray<NSString *> *arguments) {
    Method method=cls?class_getInstanceMethod(cls,NSSelectorFromString(name)):NULL;
    if(!method || method_getNumberOfArguments(method)!=arguments.count+2) return NO;
    char *type=method_copyReturnType(method);
    BOOL matches=type && strcmp(type,result)==0;
    free(type);
    if(!matches) return NO;
    for(NSUInteger index=0;index<arguments.count;index++) {
        type=method_copyArgumentType(method,(unsigned int)index+2);
        matches=type && strcmp(type,arguments[index].UTF8String)==0;
        free(type);
        if(!matches) return NO;
    }
    return YES;
}
// End of Foundation-only ABI guard.

// These declarations describe existing selectors only. No LC classes or Swift
// symbols are linked into the tweak; all entry points are checked at runtime.
@interface NSObject (OrbitWindowSelectors)
- (UIViewController *)appSceneVC;
- (id)delegate;
- (id)presenter;
- (id)scene;
- (NSString *)bundleId;
- (NSString *)dataUUID;
- (UINavigationBar *)navigationBar;
- (UIView *)resizeHandle;
- (UIView *)contentView;
- (NSArray<NSLayoutConstraint *> *)activatedVerticalConstraints;
- (void)setActivatedVerticalConstraints:(NSArray<NSLayoutConstraint *> *)constraints;
- (BOOL)isMaximized;
- (void)setIsMaximized:(BOOL)maximized;
- (CGFloat)scaleRatio;
- (void)setScaleRatio:(CGFloat)scale;
- (void)updateOriginalFrame;
- (void)appSceneVCWillActivateScene:(id)scene;
- (BOOL)isAppRunning;
- (void)updateSettingsWithBlock:(void (^)(id settings))block;
- (void (^)(NSNumber *,NSError *))pidAvailableHandler;
- (UIInterfaceOrientation)interfaceOrientation;
- (NSInteger)deviceOrientation;
- (NSInteger)userInterfaceStyle;
- (void)setInterfaceOrientation:(UIInterfaceOrientation)orientation;
- (void)setDeviceOrientation:(NSInteger)orientation;
- (void)setUserInterfaceStyle:(NSInteger)style;
- (void)setForeground:(BOOL)foreground;
- (void)setFrame:(CGRect)frame;
- (void)setPeripheryInsets:(UIEdgeInsets)insets;
- (void)setSafeAreaInsetsPortrait:(UIEdgeInsets)insets;
- (void)setSafeAreaEdgeInsets:(UIEdgeInsets)insets;
- (CGRect)frame;
- (UIEdgeInsets)peripheryInsets;
- (UIEdgeInsets)safeAreaInsetsPortrait;
- (UIEdgeInsets)safeAreaEdgeInsets;
- (BOOL)statusBarDisabled;
- (void)setStatusBarDisabled:(BOOL)disabled;
- (double)statusBarHeight;
- (void)setStatusBarHeight:(double)height;
- (void)setStatusBarAvoidanceFrame:(CGRect)frame;
- (CGRect)statusBarAvoidanceFrame;
@end

static char SnapshotKey, ConstraintsKey, HostingPlacementKey, GeometryLogKey, ViewportReadyKey;
static char BarArrangedIndexKey, BarRecomputePendingKey;
static char UIKitSyncSignatureKey, UIKitSyncPendingKey;
static char LayoutSignatureKey, ApplySignatureKey;
static char DockSwitchKey;
static char DockSwitchDimKey;
static NSUInteger DockSwitchGeneration;
static BOOL DockSwitchBringingToFront;
static NSString *DockSwitchSuppressedBundle,*DockSwitchSuppressedContainer;
static NSTimeInterval DockSwitchSuppressedUntil;
static Class WindowClass, DockClass;
static IMP OriginalInit, OriginalSetup, OriginalVertical, OriginalFrame;
static IMP OriginalSafeArea, OriginalSettings, OriginalExit, OriginalInitialized;
static IMP OriginalLayout;
static IMP OriginalBringToFront;
static IMP OriginalMinimize;
static IMP OriginalPiPStopped;
static IMP OriginalPiPStarting;
static IMP OriginalSceneSettings, OriginalPresenter;
static IMP OriginalFinalSettings;
static IMP OriginalInitialSettings;
static UIViewController *InitialSceneWindow;
static void InstallFinalSceneHook(void);
typedef id (*OrbitInitializer)(id __attribute__((ns_consumed)),SEL,id,id,id,id) __attribute__((ns_returns_retained));

static Class HostClass(NSString *name) {
    return NSClassFromString(name) ?: NSClassFromString([@"LiveContainerSwiftUI." stringByAppendingString:name]);
}
static BOOL Fullscreen(void) { return [LCOrbitMultitask isManagingWindows]; }
static UIViewController *SceneController(UIViewController *window) { return [(id)window appSceneVC]; }
// PiP and the task overview temporarily own the live Guest surface. Do not
// change its decorated window or scene geometry until the owner restores it.
static BOOL OrbitPiPProtectedWindow(UIViewController *window) {
    if([LCOrbitTaskSwitcher isPresentingWindow:window]) return YES;
    id scene=window?SceneController(window):nil;
    SEL state=NSSelectorFromString(@"shouldIgnoreSceneUpdates");
    return [scene respondsToSelector:state] &&
        ((BOOL(*)(id,SEL))objc_msgSend)(scene,state);
}
static id Dock(void) {
    SEL selector=NSSelectorFromString(@"shared");
    return [DockClass respondsToSelector:selector]?((id(*)(id,SEL))objc_msgSend)(DockClass,selector):nil;
}
static UIViewController *HostingParentController(UIViewController *requested) {
    id dock=Dock();SEL hosting=NSSelectorFromString(@"windowHostingView");
    if([dock respondsToSelector:hosting]) {
        UIResponder *responder=((id(*)(id,SEL))objc_msgSend)(dock,hosting);
        while(responder) {
            if([responder isKindOfClass:UIViewController.class]) return (UIViewController *)responder;
            responder=responder.nextResponder;
        }
    }
    // Fallback: LC passes keyWindow.rootViewController, which is our
    // settings navigation controller (or an alert window) whenever a
    // launch slips through while settings are open. The decorated
    // window's view already lives in LC's hosting container, so its
    // parent must be LC's SwiftUI hosting controller; returning the
    // requested nav/alert controller crashes on containment. Scan the
    // scene windows for the real hosting controller instead.
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if(![scene isKindOfClass:UIWindowScene.class]) continue;
        for(UIWindow *window in ((UIWindowScene *)scene).windows) {
            UIViewController *root=window.rootViewController;
            if(root && root!=requested &&
               [NSStringFromClass(root.class) containsString:@"UIHostingController"])
                return root;
        }
    }
    return requested;
}

@interface LCOrbitHostingPlacement : NSObject
@property(nonatomic,weak) UIView *parent;
@property(nonatomic) NSUInteger index;
@property(nonatomic) CGRect frame;
@property(nonatomic) UIViewAutoresizing autoresizing;
@end
@implementation LCOrbitHostingPlacement @end

// The Guest scene uses complete window dimensions. Its physical viewport must
// cover that same window even when SwiftUI gives the parent a safe-area-sized
// or offset view. A parent's bounds are not window coordinates.
static CGRect FullscreenHostingFrame(UIView *root,UIWindow *host) {
    if(!host || root.window!=host) return CGRectNull;
    return [root convertRect:host.bounds fromView:host];
}

// LC normally attaches this container inside the first SwiftUI subview.
// Mount it above the root content so fullscreen Guests also cover LC's tab bar.
static void PositionHostingView(UIViewController *window,BOOL fullscreen) {
    UIView *hosting=window.view.superview;
    if(![hosting isKindOfClass:HostClass(@"VirtualWindowsHostView")]) return;
    LCOrbitHostingPlacement *placement=objc_getAssociatedObject(hosting,&HostingPlacementKey);
    if(fullscreen) {
        UIView *root=window.parentViewController.view;
        if(!root || root==hosting || [root isDescendantOfView:hosting]) return;
        CGRect bounds=FullscreenHostingFrame(root,root.window);
        if(!isfinite(bounds.size.width) || !isfinite(bounds.size.height) || bounds.size.width<=0 || bounds.size.height<=0) return;
        if(!placement) {
            placement=[LCOrbitHostingPlacement new];placement.parent=hosting.superview;
            placement.index=[hosting.superview.subviews indexOfObjectIdenticalTo:hosting];
            placement.frame=hosting.frame;placement.autoresizing=hosting.autoresizingMask;
            objc_setAssociatedObject(hosting,&HostingPlacementKey,placement,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if(hosting.superview!=root) [root addSubview:hosting];
        [root bringSubviewToFront:hosting];
        hosting.frame=bounds;
        hosting.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    } else if(placement) {
        UIView *parent=placement.parent;
        if(parent) {
            [parent insertSubview:hosting atIndex:MIN(placement.index,parent.subviews.count)];
            hosting.frame=placement.frame;hosting.autoresizingMask=placement.autoresizing;
        }
        objc_setAssociatedObject(hosting,&HostingPlacementKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void RememberAppearance(UIViewController *window) {
    if(objc_getAssociatedObject(window,&SnapshotKey)) return;
    UIView *view=window.view;
    UINavigationBar *bar=[(id)window navigationBar];
    UIView *handle=[(id)window resizeHandle];
    UIView *content=[(id)SceneController(window) contentView];
    NSDictionary *snapshot=@{@"frame":[NSValue valueWithCGRect:view.frame],
        @"maximized":@([(id)window isMaximized]),@"scale":@([(id)window scaleRatio]),
        @"radius":@(view.layer.cornerRadius),@"border":@(view.layer.borderWidth),
        @"autoresizing":@(view.autoresizingMask),@"hidden":@(view.hidden),
        @"barHidden":@(bar.hidden),@"barAlpha":@(bar.alpha),
        @"barArrangedIndex":@([view isKindOfClass:UIStackView.class]?
            [((UIStackView *)view).arrangedSubviews indexOfObject:bar]:NSNotFound),
        @"handleHidden":@(handle.hidden),@"handleAlpha":@(handle.alpha),
        @"contentTransform":[NSValue valueWithCGAffineTransform:content?content.transform:CGAffineTransformIdentity],
        @"contentSublayer":[NSValue valueWithCATransform3D:content?content.layer.sublayerTransform:CATransform3DIdentity]};
    objc_setAssociatedObject(window,&SnapshotKey,snapshot,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL OrbitValidFrame(CGRect frame) {
    return isfinite(frame.origin.x) && isfinite(frame.origin.y) &&
        isfinite(frame.size.width) && isfinite(frame.size.height) && frame.size.width>0 && frame.size.height>0;
}
// Legacy storage key and UI API retain the raw switch value. Product policy:
// ON = default physical avoidance (v5); OFF = Guest-owned top safe area (v6).
static BOOL PhysicalTopAvoidanceEnabled(NSString *bundle) {
    if(!bundle.length) return NO;
    id value=[LCOrbitStorage objectForKey:[@"guestOwnTopInset." stringByAppendingString:bundle]
                                 module:@"LCFloatingMenu"];
    return [value isKindOfClass:NSNumber.class] && [value boolValue];
}
// Top-blank isolation variants (2026-12-12 device: blank strip on top,
// bottom menu pushed off; B was device-tested ineffective -- and note the
// B package never actually contained B: build.sh defaulted TOP_VARIANT=A
// and passed -DLC_TOP_VARIANT=0, overriding the source #define. The
// default below and in build.sh must stay in sync).
// Build with -DLC_TOP_VARIANT=0/1/2 (scripts/build.sh TOP_VARIANT=A/B/C):
//   A (0): original LCFloatingMenu geometry, per-App mode respected.
//   B (1): top delivered ONLY via status-bar height/avoidance; periphery/
//      safe-area top forced 0. Device: no effect (see build note above).
//   C (2, current): the white block is LC's decorated window bar
//      (44pt UINavigationBar in the UIStackView, traffic-light buttons).
//      Upstream only hides it when the Dock is collapsed
//      (hideWindowBar = isCollapsed && isMaximized), and its height
//      constraint + stack slot keep occupying space at fullscreen, so
//      the Guest surface starts below it and its bottom is clipped.
//      C removes the bar from the stack, zeroes its height, pins the
//      scene/content to the full decorated view, re-asserts this on
//      every layout (LC reactivates its own 44pt constraints), and
//      hides it before LC computes maximized geometry even on the
//      native (non-plugin-managed) path, where upstream
//      updateMaximizedSafeAreaWithSettings: already branches on
//      navigationBar.hidden to give the Guest the full safe area.
//      Guest geometry itself stays the normal fullscreen one: full
//      frame + host safe-area top + status-bar metrics.
#ifndef LC_TOP_VARIANT
#define LC_TOP_VARIANT 2
#endif
static BOOL GuestOwnsTopInset(NSString *bundle) {
    if(LC_TOP_VARIANT==1) return YES;
    // C 方案（去窗口栏）与物理档不冲突：物理档把装饰窗口整体缩进到
    // 顶部安全区以下（GuestViewport），C 只负责栏不占位、内容贴满
    // 缩进后的窗口。默认/UIKit 档完整窗口由 App 自行避让。
    return !PhysicalTopAvoidanceEnabled(bundle);
}
// An opt-in alternative to physical viewport shrinkage. The preference is
// scoped to LC's relative Guest installation path, not CFBundleIdentifier.
static BOOL UIKitTopInsetEnhanced(NSString *bundle) {
    // UIKit 档在 C 方案下同样生效：完整窗口 + 同步宿主安全区（含状态栏
    // 兜底与宿主变化重同步），不压缩画面。此前被 variant 门控写死失效，
    // 连带 topInsetModeForBundle 回读跳默认。
    if(!bundle.length || PhysicalTopAvoidanceEnabled(bundle)) return NO;
    id value=[LCOrbitStorage objectForKey:[@"uikitTopInset." stringByAppendingString:bundle]
                                 module:@"LCFloatingMenu"];
    return [value isKindOfClass:NSNumber.class] && [value boolValue];
}
// Keep launch dimensions intact; physical avoidance begins after mounting.
static CGRect GuestViewport(CGRect bounds,UIEdgeInsets safe,BOOL ready) {
    if(!OrbitValidFrame(bounds) || !isfinite(safe.top) || !isfinite(safe.left) ||
       !isfinite(safe.bottom) || !isfinite(safe.right) || safe.top<0 || safe.left<0 ||
       safe.bottom<0 || safe.right<0 || safe.top+safe.bottom>=bounds.size.height ||
       safe.left+safe.right>=bounds.size.width) return CGRectNull;
    if(!ready) return bounds;
    CGRect viewport=CGRectMake(bounds.origin.x+safe.left,bounds.origin.y+safe.top,
        bounds.size.width-safe.left-safe.right,bounds.size.height-safe.top);
    return OrbitValidFrame(viewport)?viewport:CGRectNull;
}
static UIEdgeInsets PortraitInsets(UIEdgeInsets insets, UIInterfaceOrientation orientation) {
    switch(orientation) {
        case UIInterfaceOrientationLandscapeLeft:
            return UIEdgeInsetsMake(insets.left, 0, insets.right > 0 ? insets.right : insets.bottom, 0);
        case UIInterfaceOrientationLandscapeRight:
            return UIEdgeInsetsMake(insets.right, 0, insets.left > 0 ? insets.left : insets.bottom, 0);
        default: return insets;
    }
}
static BOOL OrbitInsetsInViewport(CGRect safeRect,CGRect viewport,UIEdgeInsets *insets) {
    if(!insets || !OrbitValidFrame(viewport) || !OrbitValidFrame(safeRect)) return NO;
    if(!isfinite(CGRectGetMaxX(viewport)) || !isfinite(CGRectGetMaxY(viewport)) ||
       !isfinite(CGRectGetMaxX(safeRect)) || !isfinite(CGRectGetMaxY(safeRect))) return NO;
    CGRect visible=CGRectIntersection(viewport,safeRect);
    if(CGRectIsNull(visible) || CGRectIsEmpty(visible)) return NO;
    *insets=UIEdgeInsetsMake(CGRectGetMinY(visible)-CGRectGetMinY(viewport),
        CGRectGetMinX(visible)-CGRectGetMinX(viewport),
        CGRectGetMaxY(viewport)-CGRectGetMaxY(visible),
        CGRectGetMaxX(viewport)-CGRectGetMaxX(visible));
    return YES;
}
// UIKit can report a transient zero safeAreaInsets while its UIWindow layout
// guide / status bar have already resolved. Only the opt-in UIKit policy uses
// this fallback; the default and old physical mode stay byte-for-byte alike.
static UIEdgeInsets HostUIKitSafeInsets(UIWindow *host) {
    if(!host) return UIEdgeInsetsMake(0,0,0,0);
    UIEdgeInsets safe=host.safeAreaInsets;
    CGRect bounds=host.bounds;
    if(!OrbitValidFrame(bounds)) return safe;
    CGRect guide=host.safeAreaLayoutGuide.layoutFrame;
    if(OrbitValidFrame(guide) && CGRectContainsRect(bounds,guide)) {
        safe.top=MAX(safe.top,CGRectGetMinY(guide)-CGRectGetMinY(bounds));
        safe.left=MAX(safe.left,CGRectGetMinX(guide)-CGRectGetMinX(bounds));
        safe.bottom=MAX(safe.bottom,CGRectGetMaxY(bounds)-CGRectGetMaxY(guide));
        safe.right=MAX(safe.right,CGRectGetMaxX(bounds)-CGRectGetMaxX(guide));
    }
    UIWindowScene *scene=host.windowScene;
    UIStatusBarManager *manager=scene.statusBarManager;
    UIInterfaceOrientation direction=scene.interfaceOrientation;
    // The portrait status bar is a fallback, not an extra additive inset.
    // Do not create a spurious 54pt strip in landscape or immersive UI.
    if(manager && !manager.statusBarHidden &&
       (direction==UIInterfaceOrientationPortrait ||
        direction==UIInterfaceOrientationPortraitUpsideDown)) {
        CGRect bar=[host convertRect:manager.statusBarFrame fromCoordinateSpace:scene.coordinateSpace];
        if(OrbitValidFrame(bar) && CGRectGetMinY(bar)<=CGRectGetMinY(bounds)+1) {
            bar=CGRectIntersection(bar,bounds);
            if(OrbitValidFrame(bar)) safe.top=MAX(safe.top,CGRectGetMaxY(bar)-CGRectGetMinY(bounds));
        }
    }
    return safe;
}
static BOOL HostedSafeArea(UIViewController *window,CGRect frame,
                          UIInterfaceOrientation orientation,UIEdgeInsets *insets) {
    if(!NSThread.isMainThread) return NO;
    UIView *hosting=[(id)SceneController(window) contentView];
    if(![hosting isKindOfClass:UIView.class]) return NO;
    UIView *parent=hosting.superview;
    UIWindow *host=window.view.window ?: window.parentViewController.view.window;
    if(!host || !parent || host.hidden || hosting.hidden || parent.hidden || window.view.hidden ||
       hosting.window!=host || parent.window!=host ||
       host.windowScene.interfaceOrientation!=orientation ||
       !CGAffineTransformIsIdentity(hosting.transform)) return NO;
    CGRect windowSafe=host.safeAreaLayoutGuide.layoutFrame;
    if(!OrbitValidFrame(parent.bounds) || !OrbitValidFrame(windowSafe)) return NO;
    CGRect viewport=hosting.bounds;
    if(!OrbitValidFrame(viewport)) return NO;
    CGSize logical=UIInterfaceOrientationIsLandscape(orientation)?
        CGSizeMake(viewport.size.height,viewport.size.width):viewport.size;
    // Early/native resize passes may still have LC's small viewport. Keep the
    // full-size startup guard until the actual hosting bounds agree with it.
    if(fabs(logical.width-frame.size.width)>.5 ||
       fabs(logical.height-frame.size.height)>.5) return NO;
    // Parent safe areas include host UI/keyboard transitions. Those are not
    // physical screen occlusion for a full-window Guest; use only the window's
    // safe rectangle, converted to the actual hosting viewport coordinates.
    CGRect physicalSafe=[hosting convertRect:windowSafe fromView:host];
    return OrbitInsetsInViewport(physicalSafe,viewport,insets);
}
static BOOL FullscreenGeometryEx(UIViewController *window,CGRect *frame,UIInterfaceOrientation *orientation,UIEdgeInsets *insets,CGRect *viewportOut) {
    if(!NSThread.isMainThread) return NO;
    UIWindow *host=window.view.window ?: window.parentViewController.view.window;
    UIWindowScene *scene=host.windowScene;
    CGRect bounds=host.bounds;
    UIInterfaceOrientation direction=scene.interfaceOrientation;
    if(!host || !scene || !OrbitValidFrame(bounds) || direction<UIInterfaceOrientationPortrait ||
       direction>UIInterfaceOrientationLandscapeRight) return NO;
    NSString *bundle=[(id)SceneController(window) bundleId];
    BOOL enhanced=UIKitTopInsetEnhanced(bundle);
    UIEdgeInsets safe=enhanced?HostUIKitSafeInsets(host):host.safeAreaInsets;
    if(!isfinite(safe.top) || !isfinite(safe.left) || !isfinite(safe.bottom) || !isfinite(safe.right) ||
       safe.top<0 || safe.left<0 || safe.bottom<0 || safe.right<0 ||
       safe.top+safe.bottom>bounds.size.height || safe.left+safe.right>bounds.size.width) return NO;
    BOOL ready=InitialSceneWindow!=window && [objc_getAssociatedObject(window,&ViewportReadyKey) boolValue];
    CGRect viewport=GuestViewport(bounds,safe,ready && !GuestOwnsTopInset(bundle));
    if(!OrbitValidFrame(viewport)) return NO;
    *frame=(CGRect){CGPointZero,viewport.size};
    if(UIInterfaceOrientationIsLandscape(direction)) frame->size=CGSizeMake(viewport.size.height,viewport.size.width);
    if(ready) {
        CGRect physicalSafe=CGRectMake(bounds.origin.x+safe.left,bounds.origin.y+safe.top,
            bounds.size.width-safe.left-safe.right,bounds.size.height-safe.top-safe.bottom);
        if(!OrbitInsetsInViewport(physicalSafe,viewport,&safe)) return NO;
    } else if(!enhanced) {
        // UIKit mode prefers the physical UIWindow inset at startup. A stale
        // hosted parent must not erase its top inset before the Guest lays out.
        HostedSafeArea(window,*frame,direction,&safe);
    }
    if(LC_TOP_VARIANT==1) safe.top=0;
    *orientation=direction;*insets=safe;
    if(viewportOut) *viewportOut=viewport;
    return YES;
}
static BOOL FullscreenGeometry(UIViewController *window,CGRect *frame,UIInterfaceOrientation *orientation,UIEdgeInsets *insets) {
    return FullscreenGeometryEx(window,frame,orientation,insets,NULL);
}
static void RecordGeometry(NSString *stage,UIViewController *window,id settings) {
    if(!NSThread.isMainThread || !window) return;
    NSMutableDictionary *counts=objc_getAssociatedObject(window,&GeometryLogKey);
    if(!counts) {
        counts=[NSMutableDictionary dictionary];
        objc_setAssociatedObject(window,&GeometryLogKey,counts,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSUInteger count=[counts[stage] unsignedIntegerValue];
    if(count>=4) return;
    counts[stage]=@(count+1);
    UIViewController *scene=SceneController(window);
    UIView *hosting=[(id)scene contentView];
    UIView *parent=hosting.superview;
    UIWindow *host=window.view.window ?: window.parentViewController.view.window;
    NSMutableDictionary *details=[@{@"stage":stage,@"sample":@(count+1),
        @"geometryPolicy":@"per-app-viewport-v6",
        @"uikitSafeAreaExperiment":@(UIKitTopInsetEnhanced([(id)scene bundleId])),
        @"effectiveHostInsets":NSStringFromUIEdgeInsets(
            UIKitTopInsetEnhanced([(id)scene bundleId]) && host?
            HostUIKitSafeInsets(host):host?host.safeAreaInsets:UIEdgeInsetsZero),
        @"viewportReady":@([objc_getAssociatedObject(window,&ViewportReadyKey) boolValue]),
        @"appOwnsTopInset":@(GuestOwnsTopInset([(id)scene bundleId])),
        @"decoratedFrame":NSStringFromCGRect(window.view.frame),
        @"topVariant":@(LC_TOP_VARIANT),
        @"windowBarHidden":@([(id)window navigationBar].hidden),
        @"windowBarFrame":NSStringFromCGRect([(id)window navigationBar].frame),
        @"sceneViewFrame":NSStringFromCGRect(scene.view.frame),
        @"guestBundle":[(id)scene bundleId]?:@"unknown",
        @"guestContainer":[(id)scene dataUUID]?:@"unknown",
        @"window":[NSString stringWithFormat:@"%p",window],
        @"hostBounds":NSStringFromCGRect(host?host.bounds:CGRectZero),
        @"hostInsets":NSStringFromUIEdgeInsets(host?host.safeAreaInsets:UIEdgeInsetsZero),
        @"hostingBounds":NSStringFromCGRect(hosting?hosting.bounds:CGRectZero),
        @"hostingFrame":NSStringFromCGRect(hosting?hosting.frame:CGRectZero),
        @"parentSafeRect":NSStringFromCGRect(parent?parent.safeAreaLayoutGuide.layoutFrame:CGRectZero),
        @"attached":@(host && hosting.window==host),
        @"hostStatusBarFrame":NSStringFromCGRect(host.windowScene.statusBarManager.statusBarFrame),
        @"orientation":@(host.windowScene.interfaceOrientation)} mutableCopy];
    CGRect frame;UIInterfaceOrientation orientation;UIEdgeInsets insets;
    if(FullscreenGeometry(window,&frame,&orientation,&insets)) {
        details[@"insetSource"]=UIKitTopInsetEnhanced([(id)scene bundleId])?@"uikit-window":
            (HostedSafeArea(window,frame,orientation,&insets)?@"hosting-viewport":@"host-fallback");
        details[@"resolvedInsets"]=NSStringFromUIEdgeInsets(insets);
    }
    if(hosting && parent && host && hosting.window==host && parent.window==host)
        details[@"safeRectInHosting"]=NSStringFromCGRect(
            [hosting convertRect:parent.safeAreaLayoutGuide.layoutFrame fromView:parent]);
    if(hosting) details[@"nativeGeometryAPI"]=@(OrbitMethodMatches(object_getClass(hosting),
        @"applyViewGeometryToSettings:",@encode(void),@[@"@"]));
    if(hosting) details[@"hostingTransform"]=NSStringFromCGAffineTransform(hosting.transform);
    Class cls=object_getClass(settings);
    if(OrbitMethodMatches(cls,@"frame",@encode(CGRect),@[]))
        details[@"settingsFrame"]=NSStringFromCGRect([(id)settings frame]);
    for(NSString *name in @[@"peripheryInsets",@"safeAreaInsetsPortrait",@"safeAreaEdgeInsets"])
        if(OrbitMethodMatches(cls,name,@encode(UIEdgeInsets),@[]))
            details[name]=NSStringFromUIEdgeInsets(((UIEdgeInsets(*)(id,SEL))objc_msgSend)(settings,NSSelectorFromString(name)));
    for(NSString *name in @[@"interfaceOrientation",@"deviceOrientation"])
        if(OrbitMethodMatches(cls,name,@encode(NSInteger),@[]))
            details[name]=@(((NSInteger(*)(id,SEL))objc_msgSend)(settings,NSSelectorFromString(name)));
    if(OrbitMethodMatches(cls,@"statusBarDisabled",@encode(BOOL),@[]))
        details[@"statusBarDisabled"]=@([(id)settings statusBarDisabled]);
    if(OrbitMethodMatches(cls,@"statusBarHeight",@encode(double),@[]))
        details[@"statusBarHeight"]=@([(id)settings statusBarHeight]);
    if(OrbitMethodMatches(cls,@"statusBarAvoidanceFrame",@encode(CGRect),@[]))
        details[@"statusBarAvoidanceFrame"]=NSStringFromCGRect([(id)settings statusBarAvoidanceFrame]);
    // Compare the desired mutable transaction with the FBScene's last exposed
    // settings. On the iOS 18+ hosting path these are not necessarily the same.
    id presenter=[(id)scene presenter];
    id remote=[presenter respondsToSelector:@selector(scene)]?[presenter scene]:nil;
    id committed=[remote respondsToSelector:NSSelectorFromString(@"settings")]?
        ((id(*)(id,SEL))objc_msgSend)(remote,NSSelectorFromString(@"settings")):nil;
    Class committedClass=object_getClass(committed);
    if(committed) {
        details[@"remoteSettingsClass"]=NSStringFromClass(committedClass);
        if(OrbitMethodMatches(committedClass,@"frame",@encode(CGRect),@[]))
            details[@"remoteFrame"]=NSStringFromCGRect([(id)committed frame]);
        for(NSString *name in @[@"peripheryInsets",@"safeAreaInsetsPortrait",@"safeAreaEdgeInsets"])
            if(OrbitMethodMatches(committedClass,name,@encode(UIEdgeInsets),@[]))
                details[ [@"remote." stringByAppendingString:name] ]=
                    NSStringFromUIEdgeInsets(((UIEdgeInsets(*)(id,SEL))objc_msgSend)(committed,NSSelectorFromString(name)));
    }
    [LCOrbitLog appendEvent:@"multitask-geometry-v2" details:details kind:@"runtime"];
}
static void ApplyGeometry(UIViewController *window,id settings,CGRect frame,UIInterfaceOrientation orientation,UIEdgeInsets insets) {
    BOOL landscape=UIInterfaceOrientationIsLandscape(orientation);
    NSInteger dev=UIDevice.currentDevice.orientation;
    if(dev==0) {
        if(orientation==UIInterfaceOrientationLandscapeLeft) dev=4;
        else if(orientation==UIInterfaceOrientationLandscapeRight) dev=3;
        else if(orientation==UIInterfaceOrientationPortraitUpsideDown) dev=2;
        else dev=1;
    }
    UIWindow *host=window.view.window ?: window.parentViewController.view.window;
    UIStatusBarManager *manager=host.windowScene.statusBarManager;
    CGRect avoidance=CGRectZero;
    BOOL hasManager=manager!=nil;
    if(manager) {
        CGRect bar=manager.statusBarFrame;
        if(!manager.statusBarHidden && !landscape && OrbitValidFrame(bar)) {
            avoidance=[host convertRect:bar fromCoordinateSpace:host.windowScene.coordinateSpace];
            UIView *hosting=[(id)SceneController(window) contentView];
            if(hosting.window==host && OrbitValidFrame(hosting.bounds) && CGAffineTransformIsIdentity(hosting.transform))
                avoidance=[hosting convertRect:avoidance fromView:host];
            CGRect viewport=UIInterfaceOrientationIsLandscape(orientation)?
                CGRectMake(0,0,frame.size.height,frame.size.width):frame;
            avoidance=CGRectIntersection(avoidance,viewport);
            if(!OrbitValidFrame(avoidance)) avoidance=CGRectZero;
        }
    }
    // 签名去重（按 settings 事务对象）：同一事务内 ConfigureSafeArea/
    // SceneSettings/Final 等多路重复写同一几何只写一次，重复强写
    // 是横屏闪烁来源之一。新事务对象无签名，必然完整写，不留黑边。
    NSString *signature=[NSString stringWithFormat:@"%@|%ld|%@|%ld|%@|%d",
        NSStringFromCGRect(frame),(long)orientation,NSStringFromUIEdgeInsets(insets),
        (long)dev,NSStringFromCGRect(avoidance),hasManager];
    if([objc_getAssociatedObject(settings,&ApplySignatureKey) isEqualToString:signature])
        return;
    [settings setInterfaceOrientation:orientation];
    if([settings respondsToSelector:@selector(setDeviceOrientation:)])
        [settings setDeviceOrientation:dev];
    // Decorated LC windows disable the Guest status bar. Fullscreen Guests
    // need normal status-bar layout as well as safe-area insets and host metrics.
    // Landscape is the exception: iOS draws no status bar there, so a portrait-
    // shaped bar copied from the host would land on the right edge as stray
    // battery/signal/time glyphs inside the Guest window.
    if([settings respondsToSelector:@selector(setStatusBarDisabled:)]) [settings setStatusBarDisabled:landscape];
    if(landscape) {
        if([settings respondsToSelector:@selector(setStatusBarHeight:)]) [settings setStatusBarHeight:0];
        if([settings respondsToSelector:@selector(setStatusBarAvoidanceFrame:)]) [settings setStatusBarAvoidanceFrame:CGRectZero];
    }
    if(manager) {
        // Enabling the flag alone leaves LC's zero statusbar geometry intact.
        // Copy real host metrics at the same final boundary as safe-area data.
        if([settings respondsToSelector:@selector(setStatusBarHeight:)]) [settings setStatusBarHeight:CGRectGetHeight(avoidance)];
        if([settings respondsToSelector:@selector(setStatusBarAvoidanceFrame:)]) [settings setStatusBarAvoidanceFrame:avoidance];
    }
    [settings setFrame:frame];
    [settings setPeripheryInsets:insets];
    [settings setSafeAreaInsetsPortrait:PortraitInsets(insets,orientation)];
    if([settings respondsToSelector:@selector(setSafeAreaEdgeInsets:)]) [settings setSafeAreaEdgeInsets:insets];
    objc_setAssociatedObject(settings,&ApplySignatureKey,signature,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
}
static void ConfigureSafeArea(UIViewController *window,id settings) {
    CGRect frame;UIInterfaceOrientation orientation;UIEdgeInsets insets;
    if(FullscreenGeometry(window,&frame,&orientation,&insets)) ApplyGeometry(window,settings,frame,orientation,insets);
}

// LC's native window resize handle is the long pill with blue dashes on the
// right edge, just above the floating bead. It is not part of the bead and
// the user does not want it: keep it hidden in every mode, not only while
// fullscreen layout is managing the window.
static void HideResizeHandle(UIViewController *window) {
    if(!window || ![window respondsToSelector:@selector(resizeHandle)]) return;
    UIView *handle=[(id)window resizeHandle];
    handle.hidden=YES;handle.alpha=0;handle.userInteractionEnabled=NO;
}


// C: take LC's decorated window bar completely out of the layout. Hiding
// alone is not enough: it is an arranged subview of the decorated
// UIStackView with an LC-owned 44pt height constraint, and LC reactivates
// those constraints (updateVerticalConstraints) after our one-shot setup,
// which is how the white block kept its slot at fullscreen.
static BOOL WindowBarVariantC(void) { return LC_TOP_VARIANT==2; }
static void HideWindowBar(UIViewController *window) {
    if(!WindowBarVariantC() || !window.isViewLoaded) return;
    UINavigationBar *bar=[(id)window navigationBar];
    if(!bar) return;
    UIView *view=window.view;
    if([view isKindOfClass:UIStackView.class]) {
        UIStackView *stack=(UIStackView *)view;
        NSUInteger index=[stack.arrangedSubviews indexOfObject:bar];
        if(index!=NSNotFound) {
            if(!objc_getAssociatedObject(window,&BarArrangedIndexKey))
                objc_setAssociatedObject(window,&BarArrangedIndexKey,@(index),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [stack removeArrangedSubview:bar];
        }
    }
    bar.hidden=YES;bar.alpha=0;bar.userInteractionEnabled=NO;
    // Zero height even if something re-adds it to the stack.
    BOOL hasZeroHeight=NO;
    for(NSLayoutConstraint *constraint in bar.constraints)
        if(constraint.firstAttribute==NSLayoutAttributeHeight &&
           constraint.secondItem==nil) {
            constraint.constant=0;hasZeroHeight=YES;
        }
    if(!hasZeroHeight) [bar.heightAnchor constraintEqualToConstant:0].active=YES;
}
// Pin scene + hosting content to the whole decorated view so no stack
// slot (bar or wrapper) can offset/clip the Guest surface.
static void PinGuestContent(UIViewController *window) {
    UIView *view=window.view;
    UIViewController *scene=SceneController(window);
    if(scene.view.superview==view) scene.view.frame=view.bounds;
    UIView *content=[(id)scene contentView];
    UIView *wrapper=content.superview;
    if(wrapper && wrapper!=view && [wrapper isDescendantOfView:view]) {
        wrapper.frame=view.bounds;
        wrapper.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    }
    if(content && wrapper) {
        content.frame=wrapper.bounds;
        content.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    }
}
// Undo HideWindowBar when the window leaves maximized/fullscreen, so
// windowed mode gets its traffic-light bar back.
static void RestoreWindowBar(UIViewController *window) {
    if(!WindowBarVariantC() || !window.isViewLoaded) return;
    NSNumber *saved=objc_getAssociatedObject(window,&BarArrangedIndexKey);
    if(!saved) return;
    UINavigationBar *bar=[(id)window navigationBar];
    if(bar && [window.view isKindOfClass:UIStackView.class]) {
        UIStackView *stack=(UIStackView *)window.view;
        if(![stack.arrangedSubviews containsObject:bar]) {
            NSUInteger index=MIN(saved.unsignedIntegerValue,
                                 stack.arrangedSubviews.count);
            [stack insertArrangedSubview:bar atIndex:index];
        }
        bar.hidden=NO;bar.alpha=1;bar.userInteractionEnabled=YES;
    }
    objc_setAssociatedObject(window,&BarArrangedIndexKey,nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static BOOL NativeMaximizedWindow(UIViewController *window) {
    return WindowBarVariantC() && !Fullscreen() && window.isViewLoaded &&
        [(id)window isMaximized] && !OrbitPiPProtectedWindow(window);
}

static void LayoutFullscreen(UIViewController *window) {
    if(!NSThread.isMainThread || OrbitPiPProtectedWindow(window)) return;
    // 坞展开动画期间不重排：transform 非恒等时写 frame/圆角会跳变，
    // 动画结束清标记后再排版恢复全屏。
    if(objc_getAssociatedObject(window,&DockSwitchKey)) return;
    UIViewController *scene=SceneController(window);
    if(!window.isViewLoaded || !scene || ![(id)window navigationBar]) return;
    // 单次权威几何：frame/insets/viewport 同一次 FullscreenGeometry
    // 算出，不再用另一套 insets 重算 viewport，两套几何打架闪烁。
    CGRect frame,viewport;UIInterfaceOrientation orientation;UIEdgeInsets insets;
    if(!FullscreenGeometryEx(window,&frame,&orientation,&insets,&viewport)) return;
    UIView *view=window.view;
    UIWindow *host=view.window ?: window.parentViewController.view.window;
    // 签名去重：几何+宿主+挂载位置全同且不变量（栏/把手隐藏、
    // 约束仍是我们那套、内容无变换）都成立时，重复 layout 触发
    // 直接放行，不再重复强写 frame/约束。任一被外部改动即重排。
    NSString *layoutSignature=[NSString stringWithFormat:@"%@|%ld|%@|%@|%p:%@|%p",
        NSStringFromCGRect(frame),(long)orientation,NSStringFromUIEdgeInsets(insets),
        NSStringFromCGRect(viewport),view.superview,NSStringFromCGRect(view.frame),host];
    NSArray *storedConstraints=objc_getAssociatedObject(window,&ConstraintsKey);
    UIView *contentCheck=[(id)scene contentView];
    if([objc_getAssociatedObject(window,&LayoutSignatureKey) isEqualToString:layoutSignature] &&
       storedConstraints &&
       [(id)window activatedVerticalConstraints]==storedConstraints &&
       [(id)window navigationBar].hidden && [(id)window resizeHandle].hidden &&
       CGAffineTransformIsIdentity(contentCheck.transform) &&
       view.layer.cornerRadius==0 && view.layer.borderWidth==0)
        return;
    RememberAppearance(window);
    PositionHostingView(window,YES);
    UIView *mounted=[(id)scene contentView];
    if(mounted.window==host && host && InitialSceneWindow!=window)
        objc_setAssociatedObject(window,&ViewportReadyKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if(!OrbitValidFrame(viewport)) return;
    if(view.superview) {
        CGRect physical=[view.superview convertRect:viewport fromView:host];
        if(!OrbitValidFrame(physical)) return;
        if(!CGRectEqualToRect(view.frame,physical)) view.frame=physical;
    }
    view.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    view.layer.cornerRadius=0;
    view.layer.borderWidth=0;
    [(id)window setIsMaximized:YES];
    [(id)window setScaleRatio:1];
    [(id)scene setScaleRatio:1];
    UIView *content=[(id)scene contentView];
    content.transform=CGAffineTransformIdentity;
    content.layer.sublayerTransform=CATransform3DIdentity;
    UINavigationBar *bar=[(id)window navigationBar];
    bar.hidden=YES;bar.alpha=0;
    HideWindowBar(window);
    UIView *handle=[(id)window resizeHandle];
    handle.hidden=YES;handle.alpha=0;
    // Re-assert on every layout, not once: LC can reactivate its own
    // vertical constraints (44pt bar height) after our setup, and the
    // old one-shot guard then never took them down again.
    NSArray *constraints=objc_getAssociatedObject(window,&ConstraintsKey);
    if(!constraints) {
        constraints=@[
            [scene.view.topAnchor constraintEqualToAnchor:view.topAnchor],
            [scene.view.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],
            [bar.heightAnchor constraintEqualToConstant:0]];
        objc_setAssociatedObject(window,&ConstraintsKey,constraints,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray *activated=[(id)window activatedVerticalConstraints]?:@[];
    if(activated!=constraints)
        [NSLayoutConstraint deactivateConstraints:activated];
    [(id)window setActivatedVerticalConstraints:constraints];
    [NSLayoutConstraint activateConstraints:constraints];
    if(WindowBarVariantC()) PinGuestContent(window);
    // 记录写后签名（view.frame/superview 可能已被本次排版改动）。
    NSString *writtenSignature=[NSString stringWithFormat:@"%@|%ld|%@|%@|%p:%@|%p",
        NSStringFromCGRect(frame),(long)orientation,NSStringFromUIEdgeInsets(insets),
        NSStringFromCGRect(viewport),view.superview,NSStringFromCGRect(view.frame),host];
    objc_setAssociatedObject(window,&LayoutSignatureKey,writtenSignature,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
}
static NSString *UIKitGeometrySignature(UIViewController *window) {
    if(!NSThread.isMainThread || !Fullscreen() || OrbitPiPProtectedWindow(window)) return nil;
    UIViewController *scene=SceneController(window);
    if(!UIKitTopInsetEnhanced([(id)scene bundleId]) ||
       ![objc_getAssociatedObject(window,&ViewportReadyKey) boolValue]) return nil;
    UIWindow *host=window.view.window ?: window.parentViewController.view.window;
    if(!host || window.view.hidden || !window.view.window) return nil;
    CGRect frame;UIInterfaceOrientation orientation;UIEdgeInsets insets;
    if(!FullscreenGeometry(window,&frame,&orientation,&insets)) return nil;
    UIStatusBarManager *bar=host.windowScene.statusBarManager;
    // Include status-bar geometry because UIKit may resolve it independently
    // from the ordinary safeAreaInsets callback.
    return [NSString stringWithFormat:@"host=%p frame=%@ orientation=%ld insets=%@ status=%@ hidden=%d",
        host,NSStringFromCGRect(frame),(long)orientation,NSStringFromUIEdgeInsets(insets),
        NSStringFromCGRect(bar?bar.statusBarFrame:CGRectZero),bar?bar.statusBarHidden:YES];
}
static void UpdateScene(UIViewController *window,id baseSettings) {
    if(!NSThread.isMainThread || OrbitPiPProtectedWindow(window)) return;
    LayoutFullscreen(window);
    [window.view layoutIfNeeded];
    CGRect frame;UIInterfaceOrientation orientation;UIEdgeInsets insets;
    if(!FullscreenGeometry(window,&frame,&orientation,&insets)) return;
    RecordGeometry(@"layout",window,nil);
    UIViewController *scene=SceneController(window);
    if(!scene) return;
    // Remember only the resolved UIKit experiment geometry. A later host safe
    // area change can then be resent once without spinning on layout callbacks.
    if(UIKitTopInsetEnhanced([(id)scene bundleId]) &&
       [objc_getAssociatedObject(window,&ViewportReadyKey) boolValue])
        objc_setAssociatedObject(window,&UIKitSyncSignatureKey,
            UIKitGeometrySignature(window),OBJC_ASSOCIATION_COPY_NONATOMIC);
    __weak UIViewController *weakWindow=window;
    [(id)scene updateSettingsWithBlock:^(id settings) {
        UIViewController *strongWindow=weakWindow;
        if(!strongWindow) return;
        if(baseSettings) {
            [settings setUserInterfaceStyle:[baseSettings userInterfaceStyle]];
            [settings setDeviceOrientation:[baseSettings deviceOrientation]];
            // Follow the host scene even when a guest requests another size.
        } else {
            [settings setDeviceOrientation:UIDevice.currentDevice.orientation];
        }
        [settings setForeground:YES];
        ApplyGeometry(strongWindow,settings,frame,orientation,insets);
    }];
}
// A one-way, per-App experiment: only resend after the resolved host geometry
// actually changes. Never move the physical Guest window or synthesize insets.
static void UIKitResyncIfChanged(UIViewController *window,NSString *trigger) {
    NSString *signature=UIKitGeometrySignature(window);
    if(!signature) return;
    NSString *previous=objc_getAssociatedObject(window,&UIKitSyncSignatureKey);
    if([previous isEqualToString:signature]) return;
    UIViewController *scene=SceneController(window);
    [LCOrbitLog appendEvent:@"uikit-host-safe-area-change"
        details:@{@"guestBundle":[(id)scene bundleId]?:@"unknown",
                  @"trigger":trigger?:@"unknown",@"previous":previous?:@"none",
                  @"resolved":signature} kind:@"runtime"];
    RecordGeometry(@"uikit-before-resync",window,nil);
    // UpdateScene caches the new signature before touching the FBScene. If the
    // remote update itself causes another UIKit layout pass it cannot loop.
    UpdateScene(window,nil);
    RecordGeometry(@"uikit-after-resync",window,nil);
}
static void UIKitScheduleGeometryProbe(UIViewController *window,NSTimeInterval delay,NSString *trigger) {
    if(!NSThread.isMainThread || !Fullscreen() || OrbitPiPProtectedWindow(window) ||
       !UIKitTopInsetEnhanced([(id)SceneController(window) bundleId])) return;
    if(delay<=0 && objc_getAssociatedObject(window,&UIKitSyncPendingKey)) return;
    if(delay<=0) objc_setAssociatedObject(window,&UIKitSyncPendingKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIViewController *weakWindow=window;
    void (^probe)(void)=^{
        UIViewController *strongWindow=weakWindow;
        if(!strongWindow) return;
        if(delay<=0) objc_setAssociatedObject(strongWindow,&UIKitSyncPendingKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIKitResyncIfChanged(strongWindow,trigger);
    };
    if(delay<=0) dispatch_async(dispatch_get_main_queue(),probe);
    else dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay*NSEC_PER_SEC)),
                        dispatch_get_main_queue(),probe);
}
static void SceneSettings(id scene,SEL selector,void (^block)(id)) {
    UIViewController *window=[scene delegate];
    if(!NSThread.isMainThread || !Fullscreen() || ![window isKindOfClass:WindowClass] || OrbitPiPProtectedWindow(window)) {
        ((void(*)(id,SEL,id))OriginalSceneSettings)(scene,selector,block);return;
    }
    // LC's queued resize blocks bypass the decorated-controller delegate.
    // Preserve the caller even while UIKit is changing/attaching the window.
    ((void(*)(id,SEL,id))OriginalSceneSettings)(scene,selector,^(id settings) {
        if(block) block(settings);
        CGRect frame;UIInterfaceOrientation orientation;UIEdgeInsets insets;
        if(FullscreenGeometry(window,&frame,&orientation,&insets))
            ApplyGeometry(window,settings,frame,orientation,insets);
    });
}
static void FinalSceneSettings(id remote,SEL selector,void (^block)(id,id)) {
    if(!NSThread.isMainThread) {
        ((void(*)(id,SEL,id))OriginalFinalSettings)(remote,selector,block);return;
    }
    UIViewController *window=nil;
    if(Fullscreen()) for(UIViewController *candidate in [LCOrbitMultitask windows]) {
        id presenter=[(id)SceneController(candidate) presenter];
        if([presenter scene]==remote) {window=candidate;break;}
    }
    if(!window || OrbitPiPProtectedWindow(window)) {
        ((void(*)(id,SEL,id))OriginalFinalSettings)(remote,selector,block);return;
    }
    // The native block can update the actual hosted view. Measure after it,
    // without forcing a recursive UIKit layout inside the remote transaction.
    ((void(*)(id,SEL,id))OriginalFinalSettings)(remote,selector,^(id settings,id context) {
        if(block) block(settings,context);
        RecordGeometry(@"native-final",window,settings);
        CGRect frame;UIInterfaceOrientation orientation;UIEdgeInsets insets;
        if(FullscreenGeometry(window,&frame,&orientation,&insets))
            ApplyGeometry(window,settings,frame,orientation,insets);
        RecordGeometry(@"plugin-final",window,settings);
    });
}
static void InitialSceneSettings(id parameters,SEL selector,void (^block)(id)) {
    UIViewController *window=NSThread.isMainThread && Fullscreen()?InitialSceneWindow:nil;
    if(!window || OrbitPiPProtectedWindow(window)) {
        ((void(*)(id,SEL,id))OriginalInitialSettings)(parameters,selector,block);return;
    }
    // Correct configuration before this settings block returns. The modern
    // hosting constructor may already have created a remote scene at this point.
    ((void(*)(id,SEL,id))OriginalInitialSettings)(parameters,selector,^(id settings) {
        if(block) block(settings);
        RecordGeometry(@"initial-native",window,settings);
        CGRect frame;UIInterfaceOrientation orientation;UIEdgeInsets insets;
        if(FullscreenGeometry(window,&frame,&orientation,&insets))
            ApplyGeometry(window,settings,frame,orientation,insets);
        RecordGeometry(@"initial-plugin",window,settings);
    });
}
static void PresenterReady(id scene,SEL selector) {
    if(!NSThread.isMainThread) {
        ((void(*)(id,SEL))OriginalPresenter)(scene,selector);return;
    }
    InstallFinalSceneHook();
    UIViewController *window=[scene delegate];
    BOOL managed=Fullscreen() && [window isKindOfClass:WindowClass] &&
        !OrbitPiPProtectedWindow(window);
    UIViewController *previous=InitialSceneWindow;
    if(managed) {
        objc_setAssociatedObject(window,&ViewportReadyKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        LayoutFullscreen(window);
        [window.view layoutIfNeeded];
        RecordGeometry(@"presenter-before",window,nil);
    }
    InitialSceneWindow=managed?window:nil;
    @try {
        ((void(*)(id,SEL))OriginalPresenter)(scene,selector);
    } @finally {
        InitialSceneWindow=previous;
    }
    if(managed) {
        objc_setAssociatedObject(window,&ViewportReadyKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        RecordGeometry(@"presenter-mounted",window,nil);
        [window.view layoutIfNeeded];
        UpdateScene(window,nil);
        // On iOS 27 the host UIWindow may resolve its Dynamic Island safe
        // area after FBScene's first configure/activation transaction. Only
        // the explicit per-App UIKit experiment runs these bounded checks.
        UIKitScheduleGeometryProbe(window,.2,@"presenter+0.2s");
        UIKitScheduleGeometryProbe(window,.8,@"presenter+0.8s");
        UIKitScheduleGeometryProbe(window,2.0,@"presenter+2.0s");
    }
    Class automatic=NSClassFromString(@"LCOrbitAutomaticPiP");
    SEL refresh=NSSelectorFromString(@"refresh");
    if([automatic respondsToSelector:refresh]) ((void(*)(id,SEL))objc_msgSend)(automatic,refresh);
}

static void RestoreAppearance(UIViewController *window) {
    if(OrbitPiPProtectedWindow(window)) return;
    NSDictionary *snapshot=objc_getAssociatedObject(window,&SnapshotKey);
    if(!snapshot) return;
    objc_setAssociatedObject(window,&ViewportReadyKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(window,&UIKitSyncSignatureKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(window,&UIKitSyncPendingKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(window,&LayoutSignatureKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    PositionHostingView(window,NO);
    [NSLayoutConstraint deactivateConstraints:[(id)window activatedVerticalConstraints]?:@[]];
    [(id)window setActivatedVerticalConstraints:@[]];
    objc_setAssociatedObject(window,&ConstraintsKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(window,&BarRecomputePendingKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    window.view.frame=[snapshot[@"frame"] CGRectValue];
    window.view.autoresizingMask=[snapshot[@"autoresizing"] unsignedIntegerValue];
    window.view.layer.cornerRadius=[snapshot[@"radius"] doubleValue];
    window.view.layer.borderWidth=[snapshot[@"border"] doubleValue];
    window.view.hidden=[snapshot[@"hidden"] boolValue];window.view.alpha=1;
    [(id)window setIsMaximized:[snapshot[@"maximized"] boolValue]];
    CGFloat scale=[snapshot[@"scale"] doubleValue];
    [(id)window setScaleRatio:scale];
    [(id)SceneController(window) setScaleRatio:scale];
    UIView *content=[(id)SceneController(window) contentView];
    content.transform=[snapshot[@"contentTransform"] CGAffineTransformValue];
    content.layer.sublayerTransform=[snapshot[@"contentSublayer"] CATransform3DValue];
    UINavigationBar *bar=[(id)window navigationBar];
    // C removed the bar from the stack; put it back where LC had it
    // before LC rebuilds its vertical constraints below.
    if(WindowBarVariantC() && [window.view isKindOfClass:UIStackView.class]) {
        UIStackView *stack=(UIStackView *)window.view;
        if(![stack.arrangedSubviews containsObject:bar]) {
            NSNumber *saved=objc_getAssociatedObject(window,&BarArrangedIndexKey);
            NSUInteger index=saved?saved.unsignedIntegerValue:
                [snapshot[@"barArrangedIndex"] unsignedIntegerValue];
            if(index==NSNotFound || index>stack.arrangedSubviews.count)
                index=stack.arrangedSubviews.count;
            [stack insertArrangedSubview:bar atIndex:index];
        }
        objc_setAssociatedObject(window,&BarArrangedIndexKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    bar.hidden=[snapshot[@"barHidden"] boolValue];bar.alpha=[snapshot[@"barAlpha"] doubleValue];
    bar.userInteractionEnabled=YES;
    HideResizeHandle(window); // never restore the native resize pill
    objc_setAssociatedObject(window,&SnapshotKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // Fullscreen setup made LC skip its non-maximized geometry snapshot.
    // Rebuild it before native resizing/rotation can use the saved frame.
    [(id)window updateOriginalFrame];
    ((void(*)(id,SEL))OriginalVertical)(window,NSSelectorFromString(@"updateVerticalConstraints"));
    [window.view layoutIfNeeded];
    // This controller returns to LC's decorated (non-native-window) path,
    // whose original AppScene initialization disables the Guest status bar.
    [(id)SceneController(window) updateSettingsWithBlock:^(id settings) {
        if([settings respondsToSelector:@selector(setStatusBarDisabled:)]) [settings setStatusBarDisabled:YES];
        if([settings respondsToSelector:@selector(setStatusBarHeight:)]) [settings setStatusBarHeight:0];
        if([settings respondsToSelector:@selector(setStatusBarAvoidanceFrame:)]) [settings setStatusBarAvoidanceFrame:CGRectZero];
    }];
    [(id)window appSceneVCWillActivateScene:SceneController(window)];
}

static void SetVisible(UIViewController *window,SEL selector,BOOL visible) {
    if(OrbitPiPProtectedWindow(window)) return;
    BOOL wasDockSwitching=objc_getAssociatedObject(window,&DockSwitchKey)!=nil;
    objc_setAssociatedObject(window,&DockSwitchKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [window.view.layer removeAllAnimations];
    window.view.transform=CGAffineTransformIdentity;
    if(wasDockSwitching) window.view.clipsToBounds=NO;
    window.view.alpha=visible?1:0;
    window.view.hidden=!visible;
}
static void NotifyReactivatedGuest(UIViewController *window) {
    if(!Fullscreen() || !window || OrbitPiPProtectedWindow(window)) return;
    id scene=SceneController(window);
    NSString *bundle=[scene bundleId];
    NSString *container=[scene dataUUID];
    // 宿主唤醒修复对所有选了 UIKit 档的 App 生效，不再写死单个 bundle。
    if(!bundle.length || !UIKitTopInsetEnhanced(bundle) || !container.length) return;
    // Activation changes the host's remote scene, not necessarily the Guest's
    // UIApplication state. Wake the correct LiveProcess after that transaction.
    [LCOrbitGuestUIKitDiagnostics notifyGuestActivatedBundle:bundle container:container];
    [LCOrbitLog appendEvent:@"guest-uikit-activation-sent" details:@{
        @"guestBundle":bundle,@"guestContainer":container,
        @"trigger":@"host-task-activation"} kind:@"runtime"];
}
// 坞里点应用的切换效果（按 LC 原生坞视频逐帧）：旧窗口直接让位、
// 后面露出 LC 列表并压暗，目标应用自己的窗口带圆角（约 94%）
// 从坞侧滑入、弹簧展开到全屏、圆角收平，变暗随到位褪掉；
// 坞面由 FloatingMenu 保留到到位后再收。
// 不是图标放大，也不盖过渡层。
// 坞/列表窗口启动都播（冷开无旧窗口也滑入，背后列表压暗）；
// 点当前应用、减弱动态效果时直接打开；切换器卡片已展开
// 全屏的那次激活由 suppressDockSwitchAnimation 挡掉，不叠两层。
static BOOL DockOnLeft(void) {
    id value=[LCOrbitStorage objectForKey:@"onLeft" module:@"LCFloatingMenu"];
    return value?[value boolValue]:NO;
}
static void Activate(UIViewController *window,SEL selector) {
    if(![LCOrbitMultitask isDockWindowMode] || OrbitPiPProtectedWindow(window)) return;
    // 新一次激活作废上一次未播完的展开，先把所有窗口视觉复位，
    // 避免连点坞时旧动画把窗口留在半透明/偏移状态。
    NSUInteger generation=++DockSwitchGeneration;
    for(UIViewController *other in [LCOrbitMultitask windows]) {
        if(objc_getAssociatedObject(other,&DockSwitchKey)) {
            objc_setAssociatedObject(other,&DockSwitchKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [other.view.layer removeAllAnimations];
            UIView *staleDim=objc_getAssociatedObject(other,&DockSwitchDimKey);
            if(staleDim) { [staleDim removeFromSuperview];
                objc_setAssociatedObject(other,&DockSwitchDimKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            other.view.transform=CGAffineTransformIdentity;
            other.view.clipsToBounds=NO;
            other.view.layer.cornerRadius=0;
            if(other!=window && !other.view.hidden) other.view.alpha=1;
        }
    }
    // 先排版再显示：旧顺序先可见、后 UpdateScene，画面先右偏/裁切，
    // 过一会儿才跳回全屏（视频点开错位）。
    if(Fullscreen()) { LayoutFullscreen(window); [window.view layoutIfNeeded]; }
    UIViewController *previous=nil;
    BOOL suppressed=NO;
    if(DockSwitchSuppressedUntil>CACurrentMediaTime()) {
        id scene=SceneController(window);
        suppressed=[[(id)scene bundleId] isEqual:DockSwitchSuppressedBundle] &&
            (!DockSwitchSuppressedContainer.length ||
             [[(id)scene dataUUID] isEqual:DockSwitchSuppressedContainer]);
    }
    if(suppressed) {
        DockSwitchSuppressedBundle=nil;DockSwitchSuppressedContainer=nil;
        DockSwitchSuppressedUntil=0;
    }
    if(!suppressed && Fullscreen() && NSThread.isMainThread &&
       !UIAccessibilityIsReduceMotionEnabled() &&
       [LCOrbitMultitask activeWindow]!=window) {
        for(UIViewController *other in [LCOrbitMultitask windows]) {
            if(other==window || OrbitPiPProtectedWindow(other)) continue;
            if(!other.view.hidden && other.view.alpha>.01 &&
               other.view.superview==window.view.superview) previous=other;
        }
    }
    CGFloat width=CGRectGetWidth(window.view.bounds);
    // 冷开（列表/坞点未运行应用）没有旧窗口也要滑入：旧版只在
    // 窗口间切换播，冷开直接整屏白 hosting 露出来（视频白屏）。
    BOOL slide=!suppressed && Fullscreen() && NSThread.isMainThread &&
        !UIAccessibilityIsReduceMotionEnabled() &&
        [LCOrbitMultitask activeWindow]!=window && width>0 && window.view.superview;
    if(!slide) {
        if(Fullscreen()) for(UIViewController *other in [LCOrbitMultitask windows])
            SetVisible(other,selector,other==window);
        SetVisible(window,selector,YES);
        if(Fullscreen()) { LayoutFullscreen(window); [window.view layoutIfNeeded]; }
        DockSwitchBringingToFront=YES;
        [window.view.superview bringSubviewToFront:window.view];
        DockSwitchBringingToFront=NO;
        [LCOrbitMultitask didActivateWindow:window];
        if(Fullscreen()) {
            UpdateScene(window,nil);
            NotifyReactivatedGuest(window);
        }
        return;
    }
    // 视频里旧窗口直接让位、后面露出 LC 列表，目标窗以缩小卡片展开；
    // 先摆好卡片姿态再显示，避免先闪一帧全屏。
    CGFloat sign=DockOnLeft()?-1:1;
    for(UIViewController *other in [LCOrbitMultitask windows])
        if(other!=window) SetVisible(other,selector,NO);
    objc_setAssociatedObject(window,&DockSwitchKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // vaeann 效果：窗口从坞图标方框长出来（0.45s 弹簧阻尼 .85，
    // 起点圆角图标高*0.22），无变暗层。无图标坐标时以坞侧中部
    // 56pt 方框为起点（dockHomeRect 兜底同理）。
    UIView *dim=[[UIView alloc] initWithFrame:window.view.superview.bounds];
    dim.backgroundColor=UIColor.clearColor;
    dim.userInteractionEnabled=NO;
    [window.view.superview insertSubview:dim belowSubview:window.view];
    objc_setAssociatedObject(window,&DockSwitchDimKey,dim,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    window.view.clipsToBounds=YES;
    window.view.layer.cornerRadius=56*.22;
    window.view.layer.cornerCurve=kCACornerCurveContinuous;
    CGFloat zoom=56./MAX(width,1);
    window.view.transform=CGAffineTransformMake(zoom,0,0,zoom,sign*(width/2-40),0);
    id scene=SceneController(window);
    SEL runningSel=NSSelectorFromString(@"isAppRunning");
    BOOL sceneReady=[scene respondsToSelector:runningSel] &&
        ((BOOL(*)(id,SEL))objc_msgSend)(scene,runningSel);
    window.view.hidden=NO;window.view.alpha=sceneReady?1:0;
    DockSwitchBringingToFront=YES;
    [window.view.superview bringSubviewToFront:window.view];
    DockSwitchBringingToFront=NO;
    [LCOrbitMultitask didActivateWindow:window];
    UpdateScene(window,nil);
    NotifyReactivatedGuest(window);
    if(generation!=DockSwitchGeneration) return;
    __weak UIViewController *weakWindow=window;
    __block void (^playSlide)(void)=^{
    CABasicAnimation *corner=[CABasicAnimation animationWithKeyPath:@"cornerRadius"];
    corner.fromValue=@(56*.22);corner.toValue=@0;corner.duration=.45;
    corner.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [window.view.layer addAnimation:corner forKey:@"dockSwitchCorner"];
    [UIView animateWithDuration:.45 delay:0
        usingSpringWithDamping:.85 initialSpringVelocity:0
        options:UIViewAnimationOptionCurveEaseOut|UIViewAnimationOptionAllowUserInteraction
        animations:^{
            window.view.transform=CGAffineTransformIdentity;
            window.view.layer.cornerRadius=0;
            dim.alpha=0;
        } completion:^(BOOL finished){
            [dim removeFromSuperview];
            if(weakWindow) objc_setAssociatedObject(weakWindow,&DockSwitchDimKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if(generation!=DockSwitchGeneration) return;
            UIViewController *target=weakWindow;
            if(target) {
                objc_setAssociatedObject(target,&DockSwitchKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                target.view.transform=CGAffineTransformIdentity;
                target.view.clipsToBounds=NO;
                target.view.layer.cornerRadius=0;
                target.view.alpha=1;target.view.hidden=NO;
                if(Fullscreen()) { LayoutFullscreen(target); [target.view layoutIfNeeded]; }
            }
            for(UIViewController *other in [LCOrbitMultitask windows])
                if(other!=target) SetVisible(other,selector,NO);
        }];
    };
    if(sceneReady) { playSlide(); return; }
    __block NSTimeInterval waited=0;
    __block void (^poll)(void)=^{
        if(generation!=DockSwitchGeneration) return;
        UIViewController *target=weakWindow;
        if(!target) { [dim removeFromSuperview]; return; }
        id targetScene=SceneController(target);
        BOOL ready=[targetScene respondsToSelector:runningSel] &&
            ((BOOL(*)(id,SEL))objc_msgSend)(targetScene,runningSel);
        waited+=.05;
        if(ready || waited>=4) {
            target.view.alpha=1;
            playSlide();
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.05*NSEC_PER_SEC)),
                       dispatch_get_main_queue(),poll);
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.05*NSEC_PER_SEC)),
                   dispatch_get_main_queue(),poll);
}
static id InitWindow(id __attribute__((ns_consumed)) self,SEL selector,NSString *name,NSString *bundle,NSString *container,UIViewController *root) __attribute__((ns_returns_retained));
static id InitWindow(id __attribute__((ns_consumed)) self,SEL selector,NSString *name,NSString *bundle,NSString *container,UIViewController *root) {
    // LCUtils reads keyWindow, which can temporarily be the floating menu's
    // alert/settings window. LC adds the child view to its existing hosting
    // container first, so containment must use that container's actual owner.
    root=HostingParentController(root);
    UIViewController *window=((OrbitInitializer)OriginalInit)(self,selector,name,bundle,container,root);
    if(window) {
        InstallFinalSceneHook();
        [LCOrbitMultitask recordWindow:window bundle:bundle container:container];
        // 列表/原生坞冷开的窗口同样进单任务窗口模式：滑入、白屏
        // 门控、激活后关其他任务，与坞点应用同一效果。
        if(!OrbitPiPProtectedWindow(window)) [LCOrbitMultitask noteSingleWindowLaunch];
        if(Fullscreen()) {
            Activate(window,NSSelectorFromString(@"orbit_activate"));
            __weak UIViewController *weakWindow=window;
            dispatch_async(dispatch_get_main_queue(),^{
                UIViewController *strongWindow=weakWindow;
                if(!strongWindow || !Fullscreen() || OrbitPiPProtectedWindow(strongWindow)) return;
                if([LCOrbitMultitask activeWindow]!=strongWindow) return;
                // 坞展开进行中不要清动画/变换，播完完成回调会恢复全屏。
                if(objc_getAssociatedObject(strongWindow,&DockSwitchKey)) return;
                [strongWindow.view.layer removeAllAnimations];
                strongWindow.view.transform=CGAffineTransformIdentity;
                LayoutFullscreen(strongWindow);
                [strongWindow.view layoutIfNeeded];
                UpdateScene(strongWindow,nil);
            });
        }
        // 没开多任务也登记活动窗口（当前应用判定要用），但不激活
        // 滑入：didActivateWindow 内部按开关门控隐藏与通知。
        else [LCOrbitMultitask didActivateWindow:window];
    }
    return window;
}
// Native maximized path (plugin not managing windows): LC only hides the
// window bar when its Dock is collapsed, so at fullscreen the 44pt bar
// keeps its stack slot. Hide/remove it, then let LC recompute once --
// upstream updateMaximizedSafeAreaWithSettings: branches on
// navigationBar.hidden and then gives the Guest the full safe area and
// a full-screen frame. Deferred: never inside a layout pass.
static void ScheduleNativeBarRecompute(UIViewController *window) {
    if(!NativeMaximizedWindow(window) ||
       objc_getAssociatedObject(window,&BarRecomputePendingKey)) return;
    objc_setAssociatedObject(window,&BarRecomputePendingKey,@YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIViewController *weakWindow=window;
    dispatch_async(dispatch_get_main_queue(),^{
        UIViewController *strongWindow=weakWindow;
        if(!strongWindow) return;
        objc_setAssociatedObject(strongWindow,&BarRecomputePendingKey,nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if(!NativeMaximizedWindow(strongWindow)) return;
        HideWindowBar(strongWindow);
        ((void(*)(id,SEL))OriginalVertical)(strongWindow,
            NSSelectorFromString(@"updateVerticalConstraints"));
        HideWindowBar(strongWindow);
        PinGuestContent(strongWindow);
        [strongWindow.view layoutIfNeeded];
        HideWindowBar(strongWindow);
        PinGuestContent(strongWindow);
    });
}
static void Setup(UIViewController *window,SEL selector) {
    ((void(*)(id,SEL))OriginalSetup)(window,selector);
    HideResizeHandle(window);
    if(Fullscreen()) LayoutFullscreen(window);
    else if(NativeMaximizedWindow(window)) {
        HideWindowBar(window);PinGuestContent(window);
        ScheduleNativeBarRecompute(window);
    }
}
static void Vertical(UIViewController *window,SEL selector) {
    if(NSThread.isMainThread && NativeMaximizedWindow(window)) {
        // Hide before LC computes: its maximized safe-area/frame math
        // keys off navigationBar.hidden. Re-hide after: LC reactivates
        // its 44pt bar-height constraints inside the original.
        HideWindowBar(window);
        ((void(*)(id,SEL))OriginalVertical)(window,selector);
        HideWindowBar(window);PinGuestContent(window);
        return;
    }
    if(!NSThread.isMainThread || !Fullscreen()) { ((void(*)(id,SEL))OriginalVertical)(window,selector);return; }
    LayoutFullscreen(window);
    UpdateScene(window,nil);
}
static void Frame(UIViewController *window,SEL selector,id settings) {
    if(NSThread.isMainThread && NativeMaximizedWindow(window)) HideWindowBar(window);
    if(!NSThread.isMainThread || !Fullscreen() || OrbitPiPProtectedWindow(window)) { ((void(*)(id,SEL,id))OriginalFrame)(window,selector,settings);return; }
    LayoutFullscreen(window);ConfigureSafeArea(window,settings);
}
static UIEdgeInsets SafeArea(UIViewController *window,SEL selector,id settings) {
    if(NSThread.isMainThread && NativeMaximizedWindow(window)) HideWindowBar(window);
    if(!NSThread.isMainThread || !Fullscreen() || OrbitPiPProtectedWindow(window)) return ((UIEdgeInsets(*)(id,SEL,id))OriginalSafeArea)(window,selector,settings);
    ConfigureSafeArea(window,settings);
    return UIEdgeInsetsZero;
}
static void Settings(UIViewController *window,SEL selector,id scene,id settings,id context,uint32_t actionType) {
    if(NSThread.isMainThread && NativeMaximizedWindow(window)) HideWindowBar(window);
    if(!NSThread.isMainThread || !Fullscreen()) {
        ((void(*)(id,SEL,id,id,id,uint32_t))OriginalSettings)(window,selector,scene,settings,context,actionType);
        if(NSThread.isMainThread && NativeMaximizedWindow(window)) {
            HideWindowBar(window);PinGuestContent(window);
        }
        return;
    }
    UpdateScene(window,settings);
}
static void Layout(UIViewController *window,SEL selector) {
    ((void(*)(id,SEL))OriginalLayout)(window,selector);
    HideResizeHandle(window); // LC re-shows it on layout; keep it gone
    if(Fullscreen()) {
        LayoutFullscreen(window);
        // Never push FBScene settings synchronously from UIKit's layout pass.
        UIKitScheduleGeometryProbe(window,0,@"host-layout");
    } else if(NativeMaximizedWindow(window)) {
        // LC's own layout may re-show the bar (Dock not collapsed);
        // take it back out and recompute geometry outside layout.
        BOOL wasVisible=![(id)window navigationBar].hidden;
        HideWindowBar(window);PinGuestContent(window);
        if(wasVisible) ScheduleNativeBarRecompute(window);
    } else if(WindowBarVariantC() && window.isViewLoaded &&
              ![(id)window isMaximized] &&
              objc_getAssociatedObject(window,&BarArrangedIndexKey)) {
        RestoreWindowBar(window);
        if(!objc_getAssociatedObject(window,&BarRecomputePendingKey)) {
            objc_setAssociatedObject(window,&BarRecomputePendingKey,@YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            __weak UIViewController *weakWindow=window;
            dispatch_async(dispatch_get_main_queue(),^{
                UIViewController *strongWindow=weakWindow;
                if(!strongWindow) return;
                objc_setAssociatedObject(strongWindow,&BarRecomputePendingKey,nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                if(![(id)strongWindow isMaximized])
                    ((void(*)(id,SEL))OriginalVertical)(strongWindow,
                        NSSelectorFromString(@"updateVerticalConstraints"));
            });
        }
    }
}
static void Exited(UIViewController *window,SEL selector,id scene) {
    if([LCOrbitTaskSwitcher isPresentingWindow:window]) [LCOrbitTaskSwitcher dismiss];
    BOOL managed=Fullscreen();
    ((void(*)(id,SEL,id))OriginalExit)(window,selector,scene);
    if(![(id)scene isAppRunning]) {
        [LCOrbitMultitask forgetWindow:window];
        if(managed) {
            SetVisible(window,selector,NO);
            NSString *container=[(id)scene dataUUID];
            SEL remove=NSSelectorFromString(@"removeRunningApp:");
            id dock=Dock();
            if(container.length && [dock respondsToSelector:remove])
                ((void(*)(id,SEL,id))objc_msgSend)(dock,remove,container);
            [window.view removeFromSuperview];
            [window willMoveToParentViewController:nil];
            [window removeFromParentViewController];
        }
    }
}
static void Initialized(UIViewController *window,SEL selector,id scene,NSError *error) {
    ((void(*)(id,SEL,id,id))OriginalInitialized)(window,selector,scene,error);
    if(error && Fullscreen()) {
        // LC forwards successful PIDs but not failures. Defer until LCUtils has
        // assigned its completion block after the decorated initializer returns.
        dispatch_async(dispatch_get_main_queue(),^{
            void (^completion)(NSNumber *,NSError *)=[(id)window pidAvailableHandler];
            if(completion) completion(nil,error);
        });
    }
}
static void HostingBringToFront(UIView *hosting,SEL selector,UIView *view) {
    ((void(*)(id,SEL,id))OriginalBringToFront)(hosting,selector,view);
    if(DockSwitchBringingToFront) return;
    // 没开多任务不播卡片展开，只登记活动窗口（见下方 didActivate）。
    // LC's Swift Dock reorders the task view directly, bypassing orbit_activate.
    for(UIViewController *window in [LCOrbitMultitask windows]) {
        if(window.view!=view) continue;
        if(OrbitPiPProtectedWindow(window)) break;
        // LC 原生坞点应用走这里重排窗口：与微珠坞同一套卡片展开效果，
        // 不再瞬间把旧窗口藏掉硬切。
        if(Fullscreen()) { Activate(window,selector);break; }
        [LCOrbitMultitask didActivateWindow:window];
        break;
    }
}
static void Minimize(UIViewController *window,SEL selector) {
    ((void(*)(id,SEL))OriginalMinimize)(window,selector);
    // 活动窗口清理不带开关；通知收坞在 didHideWindow 内按开关门控。
    [LCOrbitMultitask didHideWindow:window];
}

static void Replace(Class cls,NSString *name,IMP replacement,IMP *original) {
    SEL selector=NSSelectorFromString(name);
    Method method=class_getInstanceMethod(cls,selector);
    *original=method_getImplementation(method);
    class_replaceMethod(cls,selector,replacement,method_getTypeEncoding(method));
}
static void InstallFinalSceneHook(void) {
    if(OriginalFinalSettings) return;
    Class cls=HostClass(@"FBScene");
    // UIKitFixesInit swaps these methods when the first AppScene is created.
    // Installing on LC's original-method alias afterwards keeps our geometry
    // last in the chain, irrespective of when fullscreen mode was enabled.
    NSString *name=class_getInstanceMethod(cls,NSSelectorFromString(@"hook__performUpdateWithoutActivation:"))?
        @"hook__performUpdateWithoutActivation:":@"_performUpdateWithoutActivation:";
    if(OrbitMethodMatches(cls,name,@encode(void),@[@"@?"]) || OrbitMethodMatches(cls,name,@encode(void),@[@"@"]))
        Replace(cls,name,(IMP)FinalSceneSettings,&OriginalFinalSettings);
}
static void FindWindows(UIViewController *controller,NSMutableSet *found);
static void FindWindowsInView(UIView *view,NSMutableSet *found) {
    if(!view) return;
    // Decorated task windows live in VirtualWindowsHostView; they are not
    // always child view controllers of the root, so walk the view tree too.
    UIResponder *responder=view.nextResponder;
    if([responder isKindOfClass:UIViewController.class])
        FindWindows((UIViewController *)responder,found);
    for(UIView *subview in view.subviews) FindWindowsInView(subview,found);
}
static void FindWindows(UIViewController *controller,NSMutableSet *found) {
    if(!controller || [found containsObject:controller]) return;
    if([controller isKindOfClass:WindowClass]) {
        [found addObject:controller];
        id scene=SceneController(controller);
        NSString *bundle=[scene bundleId],*container=[scene dataUUID];
        if(bundle.length && container.length)
            [LCOrbitMultitask recordWindow:controller bundle:bundle container:container];
    }
    for(UIViewController *child in controller.childViewControllers) FindWindows(child,found);
    FindWindows(controller.presentedViewController,found);
}

static void PiPStopped(id manager,SEL selector,id controller) {
    ((void(*)(id,SEL,id))OriginalPiPStopped)(manager,selector,controller);
    // LC first puts content back and clears shouldIgnoreSceneUpdates. This
    // also finishes a snapshot restoration deferred for LC's manual PiP.
    dispatch_async(dispatch_get_main_queue(),^{[LCOrbitMultitask refreshPresentation];});
}

static void PiPStarting(id manager,SEL selector,id controller) {
    [LCOrbitTaskSwitcher dismiss];
    ((void(*)(id,SEL,id))OriginalPiPStarting)(manager,selector,controller);
}

@implementation LCOrbitMultitask (Presentation)
+ (void)suppressDockSwitchAnimationForBundle:(NSString *)bundle container:(NSString *)container {
    if(!NSThread.isMainThread || !bundle.length) return;
    DockSwitchSuppressedBundle=[bundle copy];
    DockSwitchSuppressedContainer=[container copy];
    DockSwitchSuppressedUntil=CACurrentMediaTime()+2;
}
+ (NSInteger)topInsetModeForBundle:(NSString *)bundle {
    if(PhysicalTopAvoidanceEnabled(bundle)) return 2;
    return UIKitTopInsetEnhanced(bundle)?1:0;
}
+ (void)setTopInsetMode:(NSInteger)mode forBundle:(NSString *)bundle {
    if(!bundle.length || mode<0 || mode>2) return;
    // Mutually exclusive modes: default, full-window UIKit recovery, legacy
    // physical avoidance. Never change settings for unrelated installations.
    [LCOrbitStorage setObject:@(mode==2)
                      forKey:[@"guestOwnTopInset." stringByAppendingString:bundle]
                      module:@"LCFloatingMenu"];
    [LCOrbitStorage setObject:@(mode==1)
                      forKey:[@"uikitTopInset." stringByAppendingString:bundle]
                      module:@"LCFloatingMenu"];
    for(UIViewController *window in [self windows])
        if([[(id)SceneController(window) bundleId] isEqual:bundle]) {
            objc_setAssociatedObject(window,&GeometryLogKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(window,&UIKitSyncSignatureKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    [LCOrbitGuestUIKitDiagnostics synchronizeUIKitModesToGuests];
    [LCOrbitLog appendEvent:@"guest-top-inset-mode"
                   details:@{@"guestBundle":bundle,@"mode":@(mode),
                       @"physicalTopAvoidanceEnabled":@(mode==2),
                       @"uikitSafeAreaExperiment":@(mode==1),
                       @"appOwnsTopInset":@(mode!=2)} kind:@"runtime"];
    [self refreshPresentation];
}
+ (BOOL)installHooksWithError:(NSError **)error {
    static BOOL installed=NO;
    if(installed) return YES;
    WindowClass=HostClass(@"DecoratedAppSceneViewController");
    DockClass=HostClass(@"MultitaskDockManager");
    Class sceneClass=HostClass(@"AppSceneViewController");
    NSArray *methods=@[
        @[@"initWindowName:bundleId:dataUUID:rootVC:",@"@",@[@"@",@"@",@"@",@"@"]],
        @[@"setupDecoratedView",@"v",@[]],@[@"updateVerticalConstraints",@"v",@[]],
        @[@"minimizeWindow",@"v",@[]],
        @[@"updateOriginalFrame",@"v",@[]],@[@"appSceneVCWillActivateScene:",@"v",@[@"@"]],
        @[@"updateMaximizedFrameWithSettings:",@"v",@[@"@"]],
        @[@"updateMaximizedSafeAreaWithSettings:",@(@encode(UIEdgeInsets)),@[@"@"]],
        @[@"appSceneVC:didUpdateFromSettings:transitionContext:lifecycleActionType:",@"v",@[@"@",@"@",@"@",@(@encode(uint32_t))]],
        @[@"appSceneVCAppDidExit:",@"v",@[@"@"]],
        @[@"appSceneVC:didInitializeWithError:",@"v",@[@"@",@"@"]],
        @[@"viewDidLayoutSubviews",@"v",@[]],
        @[@"appSceneVC",@"@",@[]],@[@"navigationBar",@"@",@[]],
        @[@"resizeHandle",@"@",@[]],@[@"activatedVerticalConstraints",@"@",@[]],
        @[@"setActivatedVerticalConstraints:",@"v",@[@"@"]],
        @[@"isMaximized",@(@encode(BOOL)),@[]],
        @[@"setIsMaximized:",@"v",@[@(@encode(BOOL))]],
        @[@"scaleRatio",@(@encode(CGFloat)),@[]],
        @[@"setScaleRatio:",@"v",@[@(@encode(CGFloat))]],
        @[@"pidAvailableHandler",@"@?",@[]]];
    Class hostingClass=HostClass(@"VirtualWindowsHostView");
    BOOL compatible=[WindowClass isSubclassOfClass:UIViewController.class] && sceneClass && DockClass &&
        [hostingClass isSubclassOfClass:UIView.class] && OrbitMethodMatches(hostingClass,@"bringSubviewToFront:",@encode(void),@[@"@"]);
    for(NSArray *method in methods)
        compatible=compatible && OrbitMethodMatches(WindowClass,method[0],[method[1] UTF8String],method[2]);
    compatible=compatible && OrbitMethodMatches(sceneClass,@"updateSettingsWithBlock:",@encode(void),@[@"@?"])
        && OrbitMethodMatches(sceneClass,@"setUpAppPresenter",@encode(void),@[])
        && OrbitMethodMatches(sceneClass,@"delegate",@encode(id),@[])
        && OrbitMethodMatches(sceneClass,@"setScaleRatio:",@encode(void),@[@(@encode(CGFloat))])
        && OrbitMethodMatches(sceneClass,@"contentView",@encode(id),@[])
        && OrbitMethodMatches(sceneClass,@"presenter",@encode(id),@[])
        && OrbitMethodMatches(sceneClass,@"isAppRunning",@encode(BOOL),@[]);
    Class remoteClass=HostClass(@"FBScene");
    compatible=compatible && (OrbitMethodMatches(remoteClass,@"_performUpdateWithoutActivation:",@encode(void),@[@"@?"]) ||
        OrbitMethodMatches(remoteClass,@"_performUpdateWithoutActivation:",@encode(void),@[@"@"]));
    Class parametersClass=HostClass(@"FBSMutableSceneParameters");
    compatible=compatible && (OrbitMethodMatches(parametersClass,@"updateSettingsWithBlock:",@encode(void),@[@"@?"]) ||
        OrbitMethodMatches(parametersClass,@"updateSettingsWithBlock:",@encode(void),@[@"@"]));
    if(!compatible || class_getInstanceMethod(WindowClass,NSSelectorFromString(@"orbit_activate")) ||
       class_getInstanceMethod(WindowClass,NSSelectorFromString(@"orbit_setVisible:"))) {
        if(error) *error=[NSError errorWithDomain:@"LCOrbitMultitask" code:1 userInfo:
            @{NSLocalizedDescriptionKey:@"当前 LC 的多任务窗口接口不兼容，未启用全屏接管。"}];
        return NO;
    }
    class_addMethod(WindowClass,NSSelectorFromString(@"orbit_setVisible:"),(IMP)SetVisible,"v@:B");
    class_addMethod(WindowClass,NSSelectorFromString(@"orbit_activate"),(IMP)Activate,"v@:");
    Replace(WindowClass,@"initWindowName:bundleId:dataUUID:rootVC:",(IMP)InitWindow,&OriginalInit);
    Replace(WindowClass,@"setupDecoratedView",(IMP)Setup,&OriginalSetup);
    Replace(WindowClass,@"updateVerticalConstraints",(IMP)Vertical,&OriginalVertical);
    Replace(WindowClass,@"updateMaximizedFrameWithSettings:",(IMP)Frame,&OriginalFrame);
    Replace(WindowClass,@"updateMaximizedSafeAreaWithSettings:",(IMP)SafeArea,&OriginalSafeArea);
    Replace(WindowClass,@"appSceneVC:didUpdateFromSettings:transitionContext:lifecycleActionType:",(IMP)Settings,&OriginalSettings);
    Replace(WindowClass,@"appSceneVCAppDidExit:",(IMP)Exited,&OriginalExit);
    Replace(WindowClass,@"appSceneVC:didInitializeWithError:",(IMP)Initialized,&OriginalInitialized);
    Replace(WindowClass,@"viewDidLayoutSubviews",(IMP)Layout,&OriginalLayout);
    Replace(WindowClass,@"minimizeWindow",(IMP)Minimize,&OriginalMinimize);
    // LC's native dock is left entirely to LC: no show/hide/toggle hooks,
    // no surface/handle suppression. The plugin dock coexists with it.
    Replace(hostingClass,@"bringSubviewToFront:",(IMP)HostingBringToFront,&OriginalBringToFront);
    Replace(sceneClass,@"updateSettingsWithBlock:",(IMP)SceneSettings,&OriginalSceneSettings);
    Replace(parametersClass,@"updateSettingsWithBlock:",(IMP)InitialSceneSettings,&OriginalInitialSettings);
    Replace(sceneClass,@"setUpAppPresenter",(IMP)PresenterReady,&OriginalPresenter);
    Class pipClass=HostClass(@"PiPManager");
    if(OrbitMethodMatches(pipClass,@"pictureInPictureControllerWillStartPictureInPicture:",@encode(void),@[@"@"]))
        Replace(pipClass,@"pictureInPictureControllerWillStartPictureInPicture:",(IMP)PiPStarting,&OriginalPiPStarting);
    if(OrbitMethodMatches(pipClass,@"pictureInPictureControllerDidStopPictureInPicture:",@encode(void),@[@"@"]))
        Replace(pipClass,@"pictureInPictureControllerDidStopPictureInPicture:",(IMP)PiPStopped,&OriginalPiPStopped);
    installed=YES;
    return YES;
}
+ (void)recordExistingWindows {
    if(!NSThread.isMainThread) return;
    if(!WindowClass) WindowClass=HostClass(@"DecoratedAppSceneViewController");
    // Hooks only in the host UI; scanning must also run from the classic
    // single-task guest UI (same process, guestAppInfo set), otherwise
    // windows opened before multitask was enabled are never recorded and
    // the drawer's original red close buttons never appear. A hook
    // compatibility failure must not abort the scan either.
    if([LCOrbitHost isHostUI]) { NSError *error=nil; [self installHooksWithError:&error]; }
    if(!WindowClass) return;
    NSMutableSet *found=[NSMutableSet set];
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if(![scene isKindOfClass:UIWindowScene.class]) continue;
        for(UIWindow *window in ((UIWindowScene *)scene).windows) {
            FindWindows(window.rootViewController,found);
            FindWindowsInView(window,found);
        }
    }
}
+ (void)refreshPresentation {
    if(!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(),^{[self refreshPresentation];});return; }
    if(!WindowClass || ![LCOrbitHost isHostUI]) return;
    NSMutableSet *found=[NSMutableSet set];
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if(![scene isKindOfClass:UIWindowScene.class]) continue;
        for(UIWindow *window in ((UIWindowScene *)scene).windows)
            FindWindows(window.rootViewController,found);
    }
    if(Fullscreen() && found.count) {
        InstallFinalSceneHook();
        UIViewController *active=[self activeWindow];
        if(active.view.hidden || active.view.alpha<.1) active=nil;
        if(!active) for(UIViewController *window in found)
            if(!window.view.hidden) active=window;
        for(UIViewController *window in found) LayoutFullscreen(window);
        if(active && !OrbitPiPProtectedWindow(active))
            Activate(active,NSSelectorFromString(@"orbit_activate"));
    } else {
        for(UIViewController *window in found) RestoreAppearance(window);
    }
}
@end
