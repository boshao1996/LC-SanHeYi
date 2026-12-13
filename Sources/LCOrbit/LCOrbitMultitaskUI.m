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
static Class WindowClass, DockClass;
static IMP OriginalInit, OriginalSetup, OriginalVertical, OriginalFrame;
static IMP OriginalSafeArea, OriginalSettings, OriginalExit, OriginalInitialized;
static IMP OriginalLayout, OriginalShowDock, OriginalShowHidden, OriginalToggleDock;
static IMP OriginalHideDockToSide, OriginalExpandDock, OriginalToggleCollapse;
static IMP OriginalBringToFront;
static IMP OriginalMinimize;
static IMP OriginalPiPStopped;
static IMP OriginalPiPStarting;
static IMP OriginalWindowDidAddSubview;
static IMP OriginalHandleSetHidden, OriginalHandleSetAlpha;
static IMP OriginalHandleDidMoveToWindow, OriginalHandleLayout;
static BOOL NativeDockHandleHooksInstalled;
static void InstallNativeDockHandleHooks(void);
static __weak UIView *NativeDockSurface;
static BOOL NativeDockSuppressionActive;
static char DockVisibilityKey;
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
    if(![dock respondsToSelector:hosting]) return requested;
    UIResponder *responder=((id(*)(id,SEL))objc_msgSend)(dock,hosting);
    while(responder) {
        if([responder isKindOfClass:UIViewController.class]) return (UIViewController *)responder;
        responder=responder.nextResponder;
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
    if(LC_TOP_VARIANT==2) return YES; // C: full frame; bar removal is the fix
    return !PhysicalTopAvoidanceEnabled(bundle);
}
// An opt-in alternative to physical viewport shrinkage. The preference is
// scoped to LC's relative Guest installation path, not CFBundleIdentifier.
static BOOL UIKitTopInsetEnhanced(NSString *bundle) {
    if(LC_TOP_VARIANT!=0) return NO;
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
static BOOL FullscreenGeometry(UIViewController *window,CGRect *frame,UIInterfaceOrientation *orientation,UIEdgeInsets *insets) {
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
    return YES;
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
    [settings setInterfaceOrientation:orientation];
    if([settings respondsToSelector:@selector(setDeviceOrientation:)]) {
        NSInteger dev = UIDevice.currentDevice.orientation;
        if(dev == 0) {
            if(orientation == UIInterfaceOrientationLandscapeLeft) dev = 4;
            else if(orientation == UIInterfaceOrientationLandscapeRight) dev = 3;
            else if(orientation == UIInterfaceOrientationPortraitUpsideDown) dev = 2;
            else dev = 1;
        }
        [settings setDeviceOrientation:dev];
    }
    // Decorated LC windows disable the Guest status bar. Fullscreen Guests
    // need normal status-bar layout as well as safe-area insets and host metrics.
    // Landscape is the exception: iOS draws no status bar there, so a portrait-
    // shaped bar copied from the host would land on the right edge as stray
    // battery/signal/time glyphs inside the Guest window.
    BOOL landscape=UIInterfaceOrientationIsLandscape(orientation);
    if([settings respondsToSelector:@selector(setStatusBarDisabled:)]) [settings setStatusBarDisabled:landscape];
    if(landscape) {
        if([settings respondsToSelector:@selector(setStatusBarHeight:)]) [settings setStatusBarHeight:0];
        if([settings respondsToSelector:@selector(setStatusBarAvoidanceFrame:)]) [settings setStatusBarAvoidanceFrame:CGRectZero];
    }
    UIWindow *host=window.view.window ?: window.parentViewController.view.window;
    UIStatusBarManager *manager=host.windowScene.statusBarManager;
    if(manager) {
        CGRect avoidance=CGRectZero;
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
        // Enabling the flag alone leaves LC's zero statusbar geometry intact.
        // Copy real host metrics at the same final boundary as safe-area data.
        if([settings respondsToSelector:@selector(setStatusBarHeight:)]) [settings setStatusBarHeight:CGRectGetHeight(avoidance)];
        if([settings respondsToSelector:@selector(setStatusBarAvoidanceFrame:)]) [settings setStatusBarAvoidanceFrame:avoidance];
    }
    [settings setFrame:frame];
    [settings setPeripheryInsets:insets];
    [settings setSafeAreaInsetsPortrait:PortraitInsets(insets,orientation)];
    if([settings respondsToSelector:@selector(setSafeAreaEdgeInsets:)]) [settings setSafeAreaEdgeInsets:insets];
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
    UIViewController *scene=SceneController(window);
    if(!window.isViewLoaded || !scene || ![(id)window navigationBar]) return;
    CGRect frame;UIInterfaceOrientation orientation;UIEdgeInsets insets;
    if(!FullscreenGeometry(window,&frame,&orientation,&insets)) return;
    RememberAppearance(window);
    PositionHostingView(window,YES);
    UIView *view=window.view;
    UIWindow *host=view.window ?: window.parentViewController.view.window;
    UIView *mounted=[(id)scene contentView];
    if(mounted.window==host && host && InitialSceneWindow!=window)
        objc_setAssociatedObject(window,&ViewportReadyKey,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGRect viewport=GuestViewport(host.bounds,host.safeAreaInsets,
        [objc_getAssociatedObject(window,&ViewportReadyKey) boolValue] && !GuestOwnsTopInset([(id)scene bundleId]));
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
    [window.view.layer removeAllAnimations];
    window.view.transform=CGAffineTransformIdentity;
    window.view.alpha=visible?1:0;
    window.view.hidden=!visible;
}
static void NotifyReactivatedGuest(UIViewController *window) {
    if(!Fullscreen() || !window || OrbitPiPProtectedWindow(window)) return;
    id scene=SceneController(window);
    NSString *bundle=[scene bundleId];
    NSString *container=[scene dataUUID];
    if(![bundle isEqualToString:@"com.bd.iphone.super.app"] ||
       !UIKitTopInsetEnhanced(bundle) || !container.length) return;
    // Activation changes the host's remote scene, not necessarily the Guest's
    // UIApplication state. Wake the correct LiveProcess after that transaction.
    [LCOrbitGuestUIKitDiagnostics notifyGuestActivatedBundle:bundle container:container];
    [LCOrbitLog appendEvent:@"guest-uikit-activation-sent" details:@{
        @"guestBundle":bundle,@"guestContainer":container,
        @"trigger":@"host-task-activation"} kind:@"runtime"];
}
static void Activate(UIViewController *window,SEL selector) {
    if(![LCOrbitMultitask isEnabled] || OrbitPiPProtectedWindow(window)) return;
    if(Fullscreen()) for(UIViewController *other in [LCOrbitMultitask windows])
        SetVisible(other,selector,other==window);
    SetVisible(window,selector,YES);
    [window.view.superview bringSubviewToFront:window.view];
    [LCOrbitMultitask didActivateWindow:window];
    if(Fullscreen()) {
        UpdateScene(window,nil);
        NotifyReactivatedGuest(window);
    }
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
        if(Fullscreen()) Activate(window,NSSelectorFromString(@"orbit_activate"));
        else if([LCOrbitMultitask isEnabled]) [LCOrbitMultitask didActivateWindow:window];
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
// Native LC Swift calls showDock() directly from its own task registration.
// Those calls can bypass ObjC IMP replacement, and dispatch later. We only
// suppress the actual SwiftUI dock view, never the task manager or scene host.
static BOOL AdaptiveMenu(void) {
    return Fullscreen() && [LCOrbitMultitask usesAdaptiveSwitcher];
}
// The screenshot's edge dock is LC's own MultitaskDockManager SwiftUI surface,
// not the plugin's bead dock. Keep the two independent: this preference only
// suppresses LC's native surface and never touches the plugin overlay.
static BOOL HideNativeDockEnabled(void) {
    if(![LCOrbitMultitask shouldShowFloatingMenu]) return NO;
    id stored=[[LCOrbitStorage preferences] objectForKey:@"LCFloatingMenu.fmHideNativeDock"];
    return stored?[stored boolValue]:YES;
}
static BOOL NativeDockSuppressed(void) {
    return AdaptiveMenu() || HideNativeDockEnabled();
}
static BOOL OrbitDockShouldSuppress(BOOL suppress,NSString *name,BOOL rootView) {
    if(!suppress || rootView || ![name isKindOfClass:NSString.class]) return NO;
    return [name rangeOfString:@"HostingView"].location!=NSNotFound &&
           [name rangeOfString:@"AnyView"].location!=NSNotFound;
}
static BOOL IsNativeDockSurface(UIView *view,UIWindow *window) {
    return view && window && view.superview==window &&
       OrbitDockShouldSuppress(YES,NSStringFromClass(view.class),view==window.rootViewController.view);
}
static BOOL IsNativeDockHandle(UIView *view);
static void ApplyDockSurfaceVisibility(UIView *view,BOOL suppress) {
    if(!view) return;
    NSArray *saved=objc_getAssociatedObject(view,&DockVisibilityKey);
    if(suppress) {
        // The handle hooks may already have forced this view hidden/alpha 0
        // before the first sync, so its pre-suppression state is the native
        // collapsed state (visible), not the current forced values.
        if(!saved) objc_setAssociatedObject(view,&DockVisibilityKey,
            IsNativeDockHandle(view)?@[@NO,@YES,@1.0]
                :@[@(view.hidden),@(view.userInteractionEnabled),@(view.alpha)],
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        view.hidden=YES;view.userInteractionEnabled=NO;view.alpha=0;
    } else if(saved) {
        view.hidden=[saved[0] boolValue];view.userInteractionEnabled=[saved[1] boolValue];
        view.alpha=saved.count>2?[saved[2] doubleValue]:1;
        objc_setAssociatedObject(view,&DockVisibilityKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
static BOOL IsNativeDockHandle(UIView *view) {
    // LC's collapsed edge handle is a plain UIKit view, not part of the
    // SwiftUI HostingView surface: LCHiddenDockHandleView (seen in the
    // LiveContainerSwiftUI binary). Hiding only the hosting surface left
    // this handle visible on the screen edge.
    return view && [NSStringFromClass(view.class) rangeOfString:@"LCHiddenDockHandleView"].location!=NSNotFound;
}
// One-shot hiding is not enough: LC's SwiftUI dock re-renders the collapsed
// handle (unhides / fades it back in) after our sync, and its internal
// hideDockToSide call can bypass the ObjC selector hook, so the handle
// reappeared on the edge. Force the state on the handle class itself.
static void NativeDockHandleSetHidden(UIView *view,SEL selector,BOOL hidden) {
    if(NativeDockSuppressed()) hidden=YES;
    ((void(*)(id,SEL,BOOL))OriginalHandleSetHidden)(view,selector,hidden);
}
static void NativeDockHandleSetAlpha(UIView *view,SEL selector,CGFloat alpha) {
    if(NativeDockSuppressed()) alpha=0;
    ((void(*)(id,SEL,CGFloat))OriginalHandleSetAlpha)(view,selector,alpha);
}
static void ForceNativeDockHandleHidden(UIView *view) {
    if(!NativeDockSuppressed()) return;
    if(OriginalHandleSetHidden)
        ((void(*)(id,SEL,BOOL))OriginalHandleSetHidden)(view,@selector(setHidden:),YES);
    if(OriginalHandleSetAlpha)
        ((void(*)(id,SEL,CGFloat))OriginalHandleSetAlpha)(view,@selector(setAlpha:),0);
    view.userInteractionEnabled=NO;
}
static void NativeDockHandleDidMoveToWindow(UIView *view,SEL selector) {
    ((void(*)(id,SEL))OriginalHandleDidMoveToWindow)(view,selector);
    if(view.window) ForceNativeDockHandleHidden(view);
}
static void NativeDockHandleLayout(UIView *view,SEL selector) {
    ((void(*)(id,SEL))OriginalHandleLayout)(view,selector);
    ForceNativeDockHandleHidden(view);
}
static void CollectNativeDockViews(UIView *view,UIWindow *window,NSMutableArray *found) {
    if(!view) return;
    if(IsNativeDockSurface(view,window) || IsNativeDockHandle(view)) [found addObject:view];
    for(UIView *sub in view.subviews) CollectNativeDockViews(sub,window,found);
}
static void SyncNativeDockSurface(void) {
    if(![LCOrbitHost isHostUI] || !DockClass) return;
    InstallNativeDockHandleHooks();
    NSMutableArray *found=[NSMutableArray array];
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if(![scene isKindOfClass:UIWindowScene.class]) continue;
        for(UIWindow *window in ((UIWindowScene *)scene).windows) {
            // The handle may live in an overlay-level window, not Normal.
            for(UIView *view in window.subviews) CollectNativeDockViews(view,window,found);
        }
    }
    NativeDockSurface=found.firstObject;
    BOOL suppress=NativeDockSuppressed();
    for(UIView *view in found) ApplyDockSurfaceVisibility(view,suppress);
    if(suppress) {
        NativeDockSuppressionActive=YES;
    } else if(NativeDockSuppressionActive) {
        NativeDockSuppressionActive=NO;
        if(OriginalShowDock && Dock() && [LCOrbitMultitask windows].count) {
            dispatch_async(dispatch_get_main_queue(),^{
                if(!NativeDockSuppressed() && OriginalShowDock && Dock())
                    ((void(*)(id,SEL))OriginalShowDock)(Dock(),NSSelectorFromString(@"showDock"));
            });
        }
    }
}
static void WindowDidAddSubview(UIWindow *window,SEL selector,UIView *subview) {
    ((void(*)(id,SEL,id))OriginalWindowDidAddSubview)(window,selector,subview);
    NSMutableArray *found=[NSMutableArray array];
    if([LCOrbitHost isHostUI]) CollectNativeDockViews(subview,window,found);
    if(found.count) {
        SyncNativeDockSurface();
        [LCOrbitLog appendEvent:@"native-dock-attached"
                        details:@{@"adaptive":@(AdaptiveMenu()),
                                  @"hideNativeDock":@(HideNativeDockEnabled()),
                                  @"suppressed":@(NativeDockSuppressed())}
                           kind:@"runtime"];
    }
}
static void ShowDock(id dock,SEL selector) {
    if(NativeDockSuppressed()) {
        // Task registration should not open another menu or show LC's Dock.
        SyncNativeDockSurface();
    } else ((void(*)(id,SEL))OriginalShowDock)(dock,selector);
}
static void ShowHidden(id dock,SEL selector) {
    if(AdaptiveMenu()) [LCOrbitMultitask requestMenu];
    else if(HideNativeDockEnabled()) SyncNativeDockSurface();
    else ((void(*)(id,SEL))OriginalShowHidden)(dock,selector);
}
static void ToggleDock(id dock,SEL selector) {
    if(AdaptiveMenu()) [LCOrbitMultitask requestMenu];
    else if(HideNativeDockEnabled()) SyncNativeDockSurface();
    else ((void(*)(id,SEL))OriginalToggleDock)(dock,selector);
}
static void HideDockToSide(id dock,SEL selector) {
    ((void(*)(id,SEL))OriginalHideDockToSide)(dock,selector);
    // Collapsing creates the edge handle; suppress it right away.
    if(NativeDockSuppressed()) SyncNativeDockSurface();
}
static void ExpandDock(id dock,SEL selector) {
    if(NativeDockSuppressed()) SyncNativeDockSurface();
    else ((void(*)(id,SEL))OriginalExpandDock)(dock,selector);
}
static void ToggleCollapse(id dock,SEL selector) {
    if(NativeDockSuppressed()) SyncNativeDockSurface();
    else ((void(*)(id,SEL))OriginalToggleCollapse)(dock,selector);
}
static void HostingBringToFront(UIView *hosting,SEL selector,UIView *view) {
    ((void(*)(id,SEL,id))OriginalBringToFront)(hosting,selector,view);
    if(![LCOrbitMultitask isEnabled]) return;
    // LC's Swift Dock reorders the task view directly, bypassing orbit_activate.
    for(UIViewController *window in [LCOrbitMultitask windows]) {
        if(window.view!=view) continue;
        if(OrbitPiPProtectedWindow(window)) break;
        if(Fullscreen()) for(UIViewController *other in [LCOrbitMultitask windows])
            SetVisible(other,selector,other==window);
        [LCOrbitMultitask didActivateWindow:window];
        if(Fullscreen()) {
            UpdateScene(window,nil);
            NotifyReactivatedGuest(window);
        }
        break;
    }
}
static void Minimize(UIViewController *window,SEL selector) {
    ((void(*)(id,SEL))OriginalMinimize)(window,selector);
    if([LCOrbitMultitask isEnabled]) [LCOrbitMultitask didHideWindow:window];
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
static void InstallNativeDockHandleHooks(void) {
    if(NativeDockHandleHooksInstalled) return;
    // Private Swift class: runtime name is mangled
    // (_TtC20LiveContainerSwiftUIP33_...22LCHiddenDockHandleView), so scan
    // the class list instead of NSClassFromString. Retry on later syncs if
    // the framework has not registered it yet.
    unsigned int count=0; Class *classes=objc_copyClassList(&count);
    Class handleClass=nil;
    for(unsigned int i=0;i<count;i++) {
        if(strstr(class_getName(classes[i]),"LCHiddenDockHandleView")) { handleClass=classes[i]; break; }
    }
    free(classes);
    if(!handleClass) return;
    Replace(handleClass,@"setHidden:",(IMP)NativeDockHandleSetHidden,&OriginalHandleSetHidden);
    Replace(handleClass,@"setAlpha:",(IMP)NativeDockHandleSetAlpha,&OriginalHandleSetAlpha);
    Replace(handleClass,@"didMoveToWindow",(IMP)NativeDockHandleDidMoveToWindow,&OriginalHandleDidMoveToWindow);
    Replace(handleClass,@"layoutSubviews",(IMP)NativeDockHandleLayout,&OriginalHandleLayout);
    NativeDockHandleHooksInstalled=YES;
    [LCOrbitLog appendEvent:@"native-dock-handle-hooks" details:@{} kind:@"runtime"];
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
    for(NSString *method in @[@"showDock",@"showDockFromHidden",@"toggleDockVisibility",@"hideDock"])
        compatible=compatible && OrbitMethodMatches(DockClass,method,@encode(void),@[]);
    compatible=compatible && OrbitMethodMatches(sceneClass,@"updateSettingsWithBlock:",@encode(void),@[@"@?"])
        && OrbitMethodMatches(sceneClass,@"setUpAppPresenter",@encode(void),@[])
        && OrbitMethodMatches(sceneClass,@"delegate",@encode(id),@[])
        && OrbitMethodMatches(sceneClass,@"setScaleRatio:",@encode(void),@[@(@encode(CGFloat))])
        && OrbitMethodMatches(sceneClass,@"contentView",@encode(id),@[])
        && OrbitMethodMatches(sceneClass,@"presenter",@encode(id),@[])
        && OrbitMethodMatches(sceneClass,@"isAppRunning",@encode(BOOL),@[]);
    Class remoteClass=HostClass(@"FBScene");
    // A real UIWindow callback catches Swift's deferred addSubview even if
    // its internal showDock() call bypasses the Objective-C selector hook.
    compatible=compatible && OrbitMethodMatches(UIWindow.class,@"didAddSubview:",@encode(void),@[@"@"]);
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
    Replace(DockClass,@"showDock",(IMP)ShowDock,&OriginalShowDock);
    Replace(DockClass,@"showDockFromHidden",(IMP)ShowHidden,&OriginalShowHidden);
    Replace(DockClass,@"toggleDockVisibility",(IMP)ToggleDock,&OriginalToggleDock);
    if(OrbitMethodMatches(DockClass,@"hideDockToSide",@encode(void),@[]))
        Replace(DockClass,@"hideDockToSide",(IMP)HideDockToSide,&OriginalHideDockToSide);
    if(OrbitMethodMatches(DockClass,@"expandDockFromHidden",@encode(void),@[]))
        Replace(DockClass,@"expandDockFromHidden",(IMP)ExpandDock,&OriginalExpandDock);
    if(OrbitMethodMatches(DockClass,@"toggleDockCollapse",@encode(void),@[]))
        Replace(DockClass,@"toggleDockCollapse",(IMP)ToggleCollapse,&OriginalToggleCollapse);
    Replace(UIWindow.class,@"didAddSubview:",(IMP)WindowDidAddSubview,&OriginalWindowDidAddSubview);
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
    // Install the native-dock handle hooks even if no sync has run yet.
    if([LCOrbitHost isHostUI]) SyncNativeDockSurface();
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
    // Persist visibility across deferred native Dock animations and mode changes.
    SyncNativeDockSurface();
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
        BOOL restored=NO;
        for(UIViewController *window in found) {
            restored|=objc_getAssociatedObject(window,&SnapshotKey)!=nil;
            RestoreAppearance(window);
        }
        if(restored && OriginalShowDock && !NativeDockSuppressed()) {
            ((void(*)(id,SEL))OriginalShowDock)(Dock(),NSSelectorFromString(@"showDock"));
            // LC's hide animation clears isVisible only in its completion.
            // A quick off/on/off must not leave the restored Dock invisible.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
                if(!Fullscreen() && !NativeDockSuppressed() && [LCOrbitMultitask windows].count)
                    ((void(*)(id,SEL))OriginalShowDock)(Dock(),NSSelectorFromString(@"showDock"));
            });
        }
    }
}
@end
