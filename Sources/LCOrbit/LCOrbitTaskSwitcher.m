#import "LCOrbitTaskSwitcher.h"
#import "LCATGlassAlert.h"
#import "LCOrbitMultitask.h"
#import "LCOrbitStorage.h"
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static id TaskObject(id object,SEL selector) {
    return [object respondsToSelector:selector]?((id(*)(id,SEL))objc_msgSend)(object,selector):nil;
}
// 「显示应用栏」开关（默认开）：关掉后自适应切换界面不建底部应用栏，
// 卡片区回收应用栏预留的底部空间。已有存值照旧，只改缺省。
static BOOL TaskShowDock(void) {
    id stored=[[LCOrbitStorage preferences] objectForKey:@"LCFloatingMenu.fmShowDock"];
    return stored?[stored boolValue]:YES;
}
// One overview element fading in after the others, so the switcher mirrors the
// drawer's staggered pop-in. The model alpha stays at its final value and the
// backwards fill holds the first frame hidden while the delay runs.
static void TaskFadeInLayer(CALayer *layer,CFTimeInterval delay) {
    if(!layer)return;
    CABasicAnimation *fade=[CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue=@0;fade.toValue=@1;fade.duration=.26;
    fade.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    fade.beginTime=[layer convertTime:CACurrentMediaTime() fromLayer:nil]+delay;
    fade.fillMode=kCAFillModeBackwards;
    [layer addAnimation:fade forKey:@"task.stagger.in"];
}
static BOOL TaskUsesPiP(UIViewController *window) {
    id scene=TaskObject(window,NSSelectorFromString(@"appSceneVC"));
    SEL ignoreSelector=NSSelectorFromString(@"shouldIgnoreSceneUpdates");
    return [scene respondsToSelector:ignoreSelector] && ((BOOL(*)(id,SEL))objc_msgSend)(scene,ignoreSelector);
}
static UIView *TaskFirstResponder(UIView *view) {
    if(view.isFirstResponder) return view;
    for(UIView *child in view.subviews) { UIView *responder=TaskFirstResponder(child);if(responder)return responder; }
    return nil;
}
static BOOL SameGuest(NSDictionary *app,NSDictionary *task) {
    return [app[@"path"] isEqual:task[@"path"]]&&[app[@"uuid"] isEqual:task[@"uuid"]]&&[app[@"folder"] isEqual:task[@"folder"]];
}

static void SuppressLayerInput(CALayer *layer,NSMapTable<CALayer *,NSNumber *> *saved) {
    SEL get=NSSelectorFromString(@"allowsHitTesting"),set=NSSelectorFromString(@"setAllowsHitTesting:");
    if([layer respondsToSelector:get]&&[layer respondsToSelector:set]) {
        if(![saved objectForKey:layer])
            [saved setObject:@(((BOOL(*)(id,SEL))objc_msgSend)(layer,get)) forKey:layer];
        ((void(*)(id,SEL,BOOL))objc_msgSend)(layer,set,NO);
    }
}

static void SuppressRemoteLayers(CALayer *layer,Class hostClass,NSMapTable<CALayer *,NSNumber *> *saved) {
    if([layer isKindOfClass:hostClass])SuppressLayerInput(layer,saved);
    for(CALayer *child in layer.sublayers)SuppressRemoteLayers(child,hostClass,saved);
}

@interface LCOrbitTaskPlacement : NSObject
@property(nonatomic,strong) UIViewController *controller;
@property(nonatomic,strong) UIView *view;
@property(nonatomic,strong) UIView *parent;
@property(nonatomic,strong) UIView *shadow;
@property(nonatomic,strong) NSArray<NSLayoutConstraint *> *externalConstraints;
@property(nonatomic) CGRect originalFrame;
@property(nonatomic) CGPoint center;
@property(nonatomic) CGAffineTransform transform;
@property(nonatomic) BOOL clipsToBounds;
@property(nonatomic) CGFloat alpha, cornerRadius, depth;
@property(nonatomic) CGFloat shadowRadius;
@property(nonatomic) CGRect lastCropRect;
@property(nonatomic) CGFloat lastMaskRadius;
@property(nonatomic,copy) CALayerCornerCurve cornerCurve;
@property(nonatomic,strong) UIView *firstResponder;
@property(nonatomic,strong) NSMapTable<CALayer *,NSNumber *> *layerInput;
@property(nonatomic) BOOL hidden, interactive, accessibilityHidden;
- (instancetype)initWithController:(UIViewController *)controller;
- (void)restore;
- (void)restoreConstraints;
- (void)suppressLayerInput;
@end
@implementation LCOrbitTaskPlacement
- (instancetype)initWithController:(UIViewController *)controller {
    if((self=[super init])) {
        _controller=controller;_view=controller.view;_parent=_view.superview;
        _hidden=_view.hidden;_interactive=_view.userInteractionEnabled;
        _accessibilityHidden=_view.accessibilityElementsHidden;
        // Only the foreground guest can own the active responder. Searching the
        // full UIKit tree of every background guest stalls large task decks.
        _firstResponder=controller==[LCOrbitMultitask activeWindow]?TaskFirstResponder(_view):nil;
        _originalFrame=[_view convertRect:_view.bounds toView:_parent];
        _center=_view.center;_transform=_view.transform;_alpha=_view.alpha;_depth=_view.layer.zPosition;
        _clipsToBounds=_view.clipsToBounds;_cornerRadius=_view.layer.cornerRadius;_cornerCurve=_view.layer.cornerCurve;
        NSMutableArray<NSLayoutConstraint *> *external=[NSMutableArray array];
        for(UIView *container=_parent;container;container=container.superview)for(NSLayoutConstraint *constraint in container.constraints)
            if(constraint.firstItem==_view||constraint.secondItem==_view)[external addObject:constraint];
        _externalConstraints=external;
        [NSLayoutConstraint deactivateConstraints:_externalConstraints];
        _layerInput=[NSMapTable weakToStrongObjectsMapTable];
        [self suppressLayerInput];
        _view.hidden=NO;_view.alpha=1;_view.clipsToBounds=YES;
        _view.layer.cornerCurve=kCACornerCurveContinuous;

        _shadow=[UIView new];
        _shadow.userInteractionEnabled=NO;
        _shadow.layer.shadowColor=UIColor.blackColor.CGColor;
        _shadow.layer.shadowOpacity=.30;
        _shadow.layer.shadowRadius=16;
        _shadow.layer.shadowOffset=CGSizeMake(0,8);
        [_parent insertSubview:_shadow belowSubview:_view];
    }
    return self;
}
- (void)suppressLayerInput {
    // A hosted scene can receive touches at its Core Animation context
    // even when the enclosing UIKit view has userInteractionEnabled=NO.
    SuppressLayerInput(self.view.layer,self.layerInput);
    Class hostClass=NSClassFromString(@"CALayerHost");
    if(hostClass)SuppressRemoteLayers(self.view.layer,hostClass,self.layerInput);
}
- (void)restore {
    [self.shadow removeFromSuperview];
    self.view.hidden=self.hidden;self.view.userInteractionEnabled=self.interactive;
    self.view.accessibilityElementsHidden=self.accessibilityHidden;
    self.view.transform=self.transform;self.view.center=self.center;self.view.alpha=self.alpha;self.view.clipsToBounds=self.clipsToBounds;
    self.view.layer.cornerCurve=self.cornerCurve;self.view.layer.cornerRadius=self.cornerRadius;self.view.layer.zPosition=self.depth;self.view.layer.mask=nil;
    SEL set=NSSelectorFromString(@"setAllowsHitTesting:");
    for(CALayer *layer in self.layerInput)
        ((void(*)(id,SEL,BOOL))objc_msgSend)(layer,set,[[self.layerInput objectForKey:layer] boolValue]);
}
- (void)restoreConstraints {
    for(NSLayoutConstraint *constraint in self.externalConstraints) {
        id item=constraint.firstItem==self.view?constraint.secondItem:constraint.firstItem;
        UIView *other=[item isKindOfClass:UILayoutGuide.class]?[(UILayoutGuide *)item owningView]:item;
        if([other isKindOfClass:UIView.class]&&self.view.window&&self.view.window==other.window)constraint.active=YES;
    }
}
@end

// snapshotView 对远程 guest 画面常返回整块黑图（非 nil），只判 nil
// 兜不住。把快照缩到 24x24 采样：近乎全黑才判取不到，走图标兜底；
// 正常深色界面只要有亮部就保留。
static BOOL SnapshotLooksBlank(UIView *snapshot) {
    if(!snapshot||CGRectIsEmpty(snapshot.bounds))return YES;
    const size_t side=24;
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    uint8_t *pixels=calloc(side*side*4,1);
    CGContextRef context=CGBitmapContextCreate(pixels,side,side,8,side*4,space,
        kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big);
    if(!context){free(pixels);CGColorSpaceRelease(space);return YES;}
    CGContextTranslateCTM(context,0,side);
    CGContextScaleCTM(context,side/snapshot.bounds.size.width,
                      -side/snapshot.bounds.size.height);
    [snapshot.layer renderInContext:context];
    double total=0;uint8_t peak=0;
    for(size_t i=0;i<side*side;i++) {
        uint8_t lum=(uint8_t)(pixels[i*4]*.299+pixels[i*4+1]*.587+pixels[i*4+2]*.114);
        total+=lum;if(lum>peak)peak=lum;
    }
    CGContextRelease(context);CGColorSpaceRelease(space);free(pixels);
    return total/(side*side)<10&&peak<32;
}
static BOOL ImageLooksBlank(UIImage *image) {
    CGImageRef cg=image.CGImage;if(!cg)return YES;
    const size_t side=24;
    CGColorSpaceRef space=CGColorSpaceCreateDeviceRGB();
    uint8_t *pixels=calloc(side*side*4,1);
    CGContextRef context=CGBitmapContextCreate(pixels,side,side,8,side*4,space,
        kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big);
    if(!context){free(pixels);CGColorSpaceRelease(space);return YES;}
    CGContextDrawImage(context,CGRectMake(0,0,side,side),cg);
    double total=0;uint8_t peak=0;
    for(size_t i=0;i<side*side;i++) {
        uint8_t lum=(uint8_t)(pixels[i*4]*.299+pixels[i*4+1]*.587+pixels[i*4+2]*.114);
        total+=lum;if(lum>peak)peak=lum;
    }
    CGContextRelease(context);CGColorSpaceRelease(space);free(pixels);
    return total/(side*side)<10&&peak<32;
}
// guest 画面是远程场景（CALayerHost），snapshotView/renderInContext/
// drawViewHierarchy 都在本进程本地渲染，抓不到远程像素，只会得到
// 黑图——之前卡片黑、加黑图检测后又被丢弃变空白，都是这个原因。
// 能显示的路径是克隆一份同 contextId 的 CALayerHost，让合成器把
// 同一远程画面再画一份到小卡里（中间大窗用的是原视图，互不抢）。
static void FindLargestLayerHost(CALayer *layer,Class hostClass,
                                 CALayer **best,CGFloat *bestArea) {
    if([layer isKindOfClass:hostClass]) {
        CGFloat area=layer.bounds.size.width*layer.bounds.size.height;
        if(area>*bestArea){*bestArea=area;*best=layer;}
    }
    for(CALayer *child in layer.sublayers)
        FindLargestLayerHost(child,hostClass,best,bestArea);
}
static UIView *LayerHostClonePreview(UIView *sourceView) {
    Class hostClass=NSClassFromString(@"CALayerHost");
    if(!hostClass||!sourceView||CGRectIsEmpty(sourceView.bounds))return nil;
    CALayer *host=nil;CGFloat area=0;
    FindLargestLayerHost(sourceView.layer,hostClass,&host,&area);
    if(!host||area<=0)return nil;
    uint32_t contextId=0;
    SEL getId=NSSelectorFromString(@"contextId");
    @try {
        if([host respondsToSelector:getId])
            contextId=((uint32_t(*)(id,SEL))objc_msgSend)(host,getId);
        if(!contextId)
            contextId=(uint32_t)[[host valueForKey:@"contextId"] unsignedIntValue];
    } @catch(NSException *exception) { contextId=0; }
    if(!contextId)return nil;
    CALayer *clone=nil;
    @try {
        clone=[hostClass respondsToSelector:@selector(layer)]?[hostClass layer]
                                                             :[[hostClass alloc] init];
        SEL setId=NSSelectorFromString(@"setContextId:");
        if([clone respondsToSelector:setId])
            ((void(*)(id,SEL,uint32_t))objc_msgSend)(clone,setId,contextId);
        else [clone setValue:@(contextId) forKey:@"contextId"];
    } @catch(NSException *exception) { clone=nil; }
    if(!clone)return nil;
    // 克隆层在源视图坐标系里的位置照原远程层摆，包装视图与源视图
    // 同尺寸，布局时整体等比缩放进小卡内容区。
    CGRect rect=[host convertRect:host.bounds toLayer:sourceView.layer];
    if(CGRectIsEmpty(rect))rect=sourceView.bounds;
    clone.bounds=CGRectMake(0,0,rect.size.width,rect.size.height);
    clone.position=CGPointMake(CGRectGetMidX(rect),CGRectGetMidY(rect));
    clone.contentsScale=host.contentsScale;
    clone.masksToBounds=YES;
    NSMapTable *saved=[NSMapTable weakToStrongObjectsMapTable];
    SuppressLayerInput(clone,saved);
    UIView *wrapper=[[UIView alloc] initWithFrame:sourceView.bounds];
    wrapper.backgroundColor=UIColor.clearColor;
    wrapper.clipsToBounds=YES;
    [wrapper.layer addSublayer:clone];
    return wrapper;
}
// 顶部小卡预览多路径兜底：远程层克隆 → 快照（刷新后/刷新前）→
// 视图层级绘制成图；每条都过黑图检测，全失败才返回 nil（白卡+图标）。
static UIView *TopCardPreview(UIView *sourceView) {
    if(!sourceView||CGRectIsEmpty(sourceView.bounds))return nil;
    UIView *clone=LayerHostClonePreview(sourceView);
    if(clone)return clone;
    if(sourceView.hidden||sourceView.alpha<=.01)return nil;
    for(NSNumber *after in @[@YES,@NO]) {
        UIView *snapshot=[sourceView snapshotViewAfterScreenUpdates:after.boolValue];
        if(snapshot&&!SnapshotLooksBlank(snapshot))return snapshot;
    }
    UIGraphicsImageRendererFormat *format=[UIGraphicsImageRendererFormat preferredFormat];
    format.scale=1;format.opaque=YES;
    UIImage *image=[[[UIGraphicsImageRenderer alloc]
        initWithBounds:sourceView.bounds format:format]
        imageWithActions:^(UIGraphicsImageRendererContext *context){
            [sourceView drawViewHierarchyInRect:sourceView.bounds
                             afterScreenUpdates:NO];
        }];
    if(image&&!ImageLooksBlank(image)) {
        UIImageView *view=[[UIImageView alloc] initWithImage:image];
        view.contentMode=UIViewContentModeScaleToFill;
        view.frame=sourceView.bounds;
        return view;
    }
    return nil;
}
static UIImage *TaskIcon(NSDictionary *task) {
    NSString *folder=task[@"folder"];if(![folder isKindOfClass:NSString.class]||!folder.length)return nil;
    for(NSString *file in @[@"LCAppIconLight.png",@"LCAppIconDark.png"]) { UIImage *icon=[UIImage imageWithContentsOfFile:[folder stringByAppendingPathComponent:file]];if(icon)return icon; }
    NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"Info.plist"]];
    id icons=info[@"CFBundleIcons"]?:info[@"CFBundleIcons~ipad"];id primary=[icons isKindOfClass:NSDictionary.class]?icons[@"CFBundlePrimaryIcon"]:nil;if(![primary isKindOfClass:NSDictionary.class])primary=nil;
    NSMutableArray *names=[NSMutableArray array];
    for(id name in @[primary[@"CFBundleIconName"]?:@"",info[@"CFBundleIconFile"]?:@""])if([name isKindOfClass:NSString.class]&&[name length])[names addObject:name];
    for(id files in @[primary[@"CFBundleIconFiles"]?:@[],info[@"CFBundleIconFiles"]?:@[]])if([files isKindOfClass:NSArray.class])for(id name in [files reverseObjectEnumerator])if([name isKindOfClass:NSString.class])[names addObject:name];
    NSBundle *bundle=[NSBundle bundleWithPath:folder];
    for(NSString *name in names) {
        UIImage *icon=nil;
        @try { if(bundle)icon=[UIImage imageNamed:name inBundle:bundle compatibleWithTraitCollection:nil]; } @catch(NSException *exception) {}
        if(icon)return icon;
        NSString *base=name.stringByDeletingPathExtension;
        for(NSString *variant in @[name,[base stringByAppendingString:@"@3x.png"],[base stringByAppendingString:@"@2x.png"],[base stringByAppendingString:@".png"]]) { icon=[UIImage imageWithContentsOfFile:[folder stringByAppendingPathComponent:variant]];if(icon)return icon; }
    }
    return nil;
}
@class LCOrbitTaskOverviewController;
@interface LCOrbitTaskCard : UIView
@property(nonatomic,weak) LCOrbitTaskOverviewController *owner;
@property(nonatomic) NSUInteger index;
@property(nonatomic,strong) UIView *preview;
@property(nonatomic,strong) UIView *touchShield;
@property(nonatomic,strong) UIImageView *icon;
@property(nonatomic,strong) UIImageView *centerIcon;
@property(nonatomic,strong) UIView *staticPoster;
@property(nonatomic,strong) UILabel *name;
@property(nonatomic,strong) UIView *tile; // 新布局顶部小卡底板
@property(nonatomic,strong) UIView *topPreview; // 新布局顶部小卡：各自软件预览快照
@property(nonatomic,strong) UIView *topHeader; // 新布局小卡顶部图标+名称底衬
@property(nonatomic,strong) UIView *topPreviewClip; // 新布局小卡内容预览裁切容器（图标下方，无标题）
@property(nonatomic) CGSize topPreviewSourceSize;
@property(nonatomic,strong) LCOrbitTaskPlacement *placement;
@property(nonatomic) CGAffineTransform restingTransform;
@end
@interface LCOrbitTaskOverviewController : UIViewController <UIScrollViewDelegate,UIGestureRecognizerDelegate>
@property(nonatomic,weak) UIWindowScene *hostScene;
@property(nonatomic,strong) NSArray<NSDictionary *> *tasks;
@property(nonatomic,copy) NSArray<NSDictionary *> *apps;
@property(nonatomic,copy) void (^launchHandler)(NSDictionary *app);
@property(nonatomic,copy) LCOrbitTaskDockIconProvider iconProvider;
@property(nonatomic) CGFloat dockIconSize;
@property(nonatomic) CGFloat dockBottomGap;
@property(nonatomic) BOOL gridPresentation;
@property(nonatomic) BOOL topRowPresentation; // 三击新布局：顶部横排卡片+底部坞
@property(nonatomic) BOOL activePreviewOnly;
@property(nonatomic) BOOL initialDockVisible;
@property(nonatomic) BOOL dockEnabled;
@property(nonatomic) NSUInteger cardsPerPage;
@property(nonatomic,strong) UIView *dock;
@property(nonatomic,strong) UIVisualEffectView *dockGlass;
@property(nonatomic,strong) UIVisualEffectView *backdrop;
@property(nonatomic,strong) UIView *centerWindow; // 新布局中间大窗口底板（宿主层，不盖实时预览）
@property(nonatomic) CGRect centerFrame; // 中间大窗口在 overview 坐标系中的位置
@property(nonatomic,strong) UILabel *emptyLabel;
@property(nonatomic,strong) UIScrollView *dockScroll;
@property(nonatomic,strong) NSMutableArray<LCOrbitTaskPlacement *> *placements;
@property(nonatomic,strong) NSMutableArray<LCOrbitTaskCard *> *cards;
@property(nonatomic,strong) UIScrollView *pages;
@property(nonatomic,strong) UIPageControl *topRowPageControl; // 新布局：卡片下方滑动圆点（页指示）
@property(nonatomic,strong) CADisplayLink *displayLink;
@property(nonatomic,strong) CADisplayLink *glideLink;
@property(nonatomic,strong) CADisplayLink *dockAutoLink; // 滚动坞自动滚动
@property(nonatomic) CGFloat dockAutoDirection; // +1 向右滚 / -1 向左滚
@property(nonatomic) CFTimeInterval dockAutoLastTime;
@property(nonatomic) CFTimeInterval dockAutoPauseUntil; // 到端停顿 / 手动后延迟恢复的截止时间
@property(nonatomic) BOOL dockAutoUserPaused; // 手动滑动中暂停自动滚动
@property(nonatomic) NSInteger lastDockSelectedTag; // 新布局坞选中图标（变化时才滚动到可见）
@property(nonatomic) BOOL programmaticPageScroll; // 点坞/点卡跨页选中时程序滚动，期间不让 selectPage 覆盖选中项
@property(nonatomic) CGFloat glideTarget, glideVelocity, pendingGlideTarget, pendingGlideVelocity;
@property(nonatomic) CFTimeInterval glideLastTime;
@property(nonatomic) BOOL hasPendingGlide;
@property(nonatomic,strong) UIViewPropertyAnimator *entranceAnimator, *transitionAnimator, *reboundAnimator;
@property(nonatomic) CGRect sceneBounds;
@property(nonatomic) BOOL restoring, transitioning, scrollingDeck;
@property(nonatomic) CGRect laidOutBounds;
@property(nonatomic) UIEdgeInsets laidOutSafeInsets;
@property(nonatomic) CFTimeInterval lastValidation;
@property(nonatomic) CGFloat stride;
@property(nonatomic) CGFloat dragStartPage;
@property(nonatomic) NSUInteger selectedIndex;
@property(nonatomic,weak) LCOrbitTaskCard *draggingCard, *reboundingCard;
@property(nonatomic) CGFloat dragStartOffset;
- (void)stopAndRestore;
- (void)animateDismissWithCompletion:(void(^)(void))completion;
- (void)animateReflowFromFrames:(NSDictionary<NSString *,NSValue *> *)frames;
- (void)finishEntrance;
- (void)stopRebound;
- (void)startDeckGlide;
- (void)stopDeckGlide;
- (void)deckGlideStep:(CADisplayLink *)link;
- (void)activateCard:(LCOrbitTaskCard *)card;
- (void)closeCard:(LCOrbitTaskCard *)card;
- (void)restorePlacementsForClose;
- (void)removeClosedTaskWithToken:(NSString *)token;
- (void)buildDockIfNeeded;
- (void)refreshDockVisibility;
- (void)updateDockAutoScroll;
- (void)stopDockAutoScroll;
- (void)dockManualScrollEnded;
- (void)refreshTopRowSelection;
- (void)refreshDockSelection;
- (void)refreshTopRowPageControl;
- (void)selectTopRowTaskAtIndex:(NSUInteger)index;
@end
@interface LCOrbitTaskDockButton : UIButton
@property(nonatomic,strong) UIView *artwork;
@property(nonatomic,strong) UIView *selectionRing; // 新布局：选中高亮描边
@property(nonatomic,strong) UIView *selectionDot;  // 新布局：图标下指示（默认小圆点，选中横条）
@property(nonatomic) BOOL selectionIndicatorSelected; // YES=横条选中效果，NO=小圆点
@property(nonatomic) CGFloat artworkFitScale; // 坞图标缩放（现恒为 1=原尺寸，溢出靠滚动）
@end
@implementation LCOrbitTaskDockButton
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat fitScale=self.artworkFitScale>0?self.artworkFitScale:1;
    CGFloat selectedScale=self.selectionIndicatorSelected?1.12:1;
    CGFloat effectiveScale=fitScale*selectedScale;
    CGSize artworkSize=self.artwork.bounds.size;
    if(self.selectionDot) {
        // 新布局：图标靠上，小点/选中横条完整落在图标下方，
        // 不再压进图标底部；坞高已预留指示区。
        self.artwork.center=CGPointMake(CGRectGetMidX(self.bounds),
                                        8+artworkSize.height*effectiveScale*.5);
    } else {
        self.artwork.center=CGPointMake(CGRectGetMidX(self.bounds),CGRectGetMidY(self.bounds));
    }
    if(self.selectionRing) {
        // 描边框比图标大一圈，圆角随图标（约 22.5%）放大。
        CGFloat ringSize=MAX(artworkSize.width,artworkSize.height)*effectiveScale+8;
        self.selectionRing.bounds=CGRectMake(0,0,ringSize,ringSize);
        self.selectionRing.center=self.artwork.center;
        self.selectionRing.layer.cornerRadius=ringSize*.24;
    }
    if(self.selectionDot) {
        // 默认小圆点 5×5；选中（中间大卡片应用）拉长成 18×5 横条。
        CGFloat indicatorWidth=self.selectionIndicatorSelected?18:5;
        self.selectionDot.bounds=CGRectMake(0,0,indicatorWidth,5);
        CGFloat artworkBottom=CGRectGetMidY(self.artwork.frame)+
            artworkSize.height*effectiveScale*.5;
        self.selectionDot.center=CGPointMake(CGRectGetMidX(self.bounds),
                                             artworkBottom+7.5);
        self.selectionDot.layer.cornerRadius=2.5;
        self.selectionDot.alpha=self.selectionIndicatorSelected?1:.45;
    }
}
@end
@interface LCOrbitTaskSwitcher ()
+ (BOOL)presentInScene:(UIWindowScene *)scene apps:(NSArray *)apps dockIconSize:(CGFloat)size
          iconProvider:(LCOrbitTaskDockIconProvider)provider launchHandler:(void (^)(NSDictionary *))handler
           focusToken:(NSString *)focusToken excludedToken:(NSString *)excludedToken
          restoredDock:(BOOL)restoredDock error:(NSError **)error;
@end
static LCOrbitTaskOverviewController *CurrentOverview;
static UIWindow *OverviewWindow;
static UIWindow *WindowSwitchWindow;
@implementation LCOrbitTaskCard
- (BOOL)accessibilityActivate { [self.owner activateCard:self];return YES; }
@end

@implementation LCOrbitTaskOverviewController
- (UIView *)dockArtworkForApp:(NSDictionary *)app size:(CGFloat)size current:(BOOL)current {
    UIView *artwork=self.iconProvider?self.iconProvider(app,size,current):nil;
    if(!artwork) {
        UIImageView *image=[[UIImageView alloc] initWithImage:TaskIcon(app)?:[UIImage systemImageNamed:@"app.fill"]];
        image.contentMode=UIViewContentModeScaleAspectFit;
        image.tintColor=UIColor.whiteColor;
        image.layer.cornerRadius=size*.225;
        image.layer.cornerCurve=kCACornerCurveContinuous;
        image.clipsToBounds=YES;
        artwork=image;
    }
    artwork.frame=CGRectMake(0,0,size,size);
    artwork.userInteractionEnabled=NO;
    artwork.accessibilityElementsHidden=YES;
    return artwork;
}
- (void)buildDockIfNeeded {
    if(self.dock || !self.apps.count || !self.dockEnabled) return;
        // The icons must not live inside UIVisualEffectView.contentView. On
        // newer UIKit glass implementations its internal content tree can
        // change when the effect is animated to nil, leaving a visible rail
        // with no icon artwork. Keep glass and icons as sibling layers.
        self.lastDockSelectedTag=-1;
        self.dock=[UIView new];self.dock.accessibilityIdentifier=@"orbit.dock";self.dock.layer.cornerRadius=self.topRowPresentation?28:19;self.dock.layer.cornerCurve=kCACornerCurveContinuous;self.dock.clipsToBounds=YES;self.dock.layer.borderWidth=.5;self.dock.layer.borderColor=[UIColor.whiteColor colorWithAlphaComponent:.16].CGColor;
        // 参考图新布局坞：深色胶囊底（普通布局保持原玻璃坞）。
        if(self.topRowPresentation)self.dock.backgroundColor=[UIColor colorWithWhite:.07 alpha:.94];
        [self.view addSubview:self.dock];
        self.dockGlass=[[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];self.dockGlass.accessibilityIdentifier=@"orbit.dock.glass";self.dockGlass.userInteractionEnabled=NO;self.dockGlass.frame=self.dock.bounds;self.dockGlass.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;[self.dock addSubview:self.dockGlass];
        self.dockScroll=[UIScrollView new];self.dockScroll.accessibilityIdentifier=@"orbit.dock.scroll";self.dockScroll.delegate=self;self.dockScroll.showsHorizontalScrollIndicator=NO;self.dockScroll.showsVerticalScrollIndicator=NO;self.dockScroll.alwaysBounceHorizontal=YES;self.dockScroll.scrollEnabled=YES;self.dockScroll.bounces=YES;self.dockScroll.directionalLockEnabled=YES;self.dockScroll.contentInsetAdjustmentBehavior=UIScrollViewContentInsetAdjustmentNever;[self.dock addSubview:self.dockScroll];
        NSDictionary *active=nil;
        for(NSDictionary *task in self.tasks)if([task[@"active"] boolValue]){active=task;break;}
        for(NSUInteger index=0;index<self.apps.count;index++) {
            NSDictionary *app=self.apps[index];
            LCOrbitTaskDockButton *button=[LCOrbitTaskDockButton buttonWithType:UIButtonTypeCustom];
            button.tag=index;
            button.accessibilityIdentifier=[NSString stringWithFormat:@"orbit.dock.app.%lu",(unsigned long)index];
            button.accessibilityLabel=app[@"title"]?:@"App";
            // 新布局选中效果只用图标下方小点/横条，不再叠原来图标内的蓝色小点。
            button.artwork=[self dockArtworkForApp:app size:self.dockIconSize current:!self.topRowPresentation&&SameGuest(app,active)];
            button.artworkFitScale=1;
            button.accessibilityValue=button.artwork.accessibilityValue;
            if(self.topRowPresentation) {
                // 中间大窗口选中应用在坞里的对应效果：白描边高亮框 +
                // 图标放大 + 图标下横条，未选中图标略压暗、下方默认小圆点
                // （refreshDockSelection）。
                UIView *ring=[UIView new];
                ring.backgroundColor=[UIColor.whiteColor colorWithAlphaComponent:.14];
                ring.layer.borderWidth=2;
                ring.layer.borderColor=UIColor.whiteColor.CGColor;
                ring.layer.cornerCurve=kCACornerCurveContinuous;
                ring.userInteractionEnabled=NO;ring.hidden=YES;
                ring.accessibilityIdentifier=[NSString stringWithFormat:@"orbit.dock.selection.%lu",(unsigned long)index];
                button.selectionRing=ring;
                [button addSubview:ring];
                UIView *dot=[UIView new];
                dot.backgroundColor=UIColor.whiteColor;
                dot.userInteractionEnabled=NO;dot.hidden=NO; // 默认小圆点常显
                button.selectionDot=dot;
            }
            [button addSubview:button.artwork];
            if(button.selectionDot)[button addSubview:button.selectionDot];
            [button addTarget:self action:@selector(dockAppTapped:) forControlEvents:UIControlEventTouchUpInside];
            [self.dockScroll addSubview:button];
        }
}
- (void)refreshDockVisibility {
    self.dockEnabled=self.topRowPresentation||TaskShowDock();
    if(self.dockEnabled) [self buildDockIfNeeded];
    self.dock.hidden=!self.dockEnabled;
    // 卡片区底部预留随应用栏显隐回收/恢复：清布局缓存强制重排。
    self.laidOutBounds=CGRectZero;
    [self setDockVisible:self.dockEnabled];
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
}
- (void)viewDidLoad {
    [super viewDidLoad];self.view.backgroundColor=UIColor.clearColor;self.view.accessibilityViewIsModal=YES;
    self.pages=[UIScrollView new];self.pages.accessibilityIdentifier=@"orbit.task.pages";self.pages.delegate=self;self.pages.clipsToBounds=YES;self.pages.showsHorizontalScrollIndicator=NO;self.pages.decelerationRate=UIScrollViewDecelerationRateNormal;self.pages.directionalLockEnabled=YES;self.pages.bounces=NO;self.pages.delaysContentTouches=NO;self.pages.contentInsetAdjustmentBehavior=UIScrollViewContentInsetAdjustmentNever;self.pages.contentInset=UIEdgeInsetsZero;self.pages.scrollIndicatorInsets=UIEdgeInsetsZero;[self.view addSubview:self.pages];
    if(self.topRowPresentation) {
        // 卡片下方页指示圆点：超过 4 个应用横滑翻页，圆点随页更新；
        // 只有一页时隐藏。点圆点也可跳页。
        self.topRowPageControl=[UIPageControl new];
        self.topRowPageControl.accessibilityIdentifier=@"orbit.task.page-control";
        self.topRowPageControl.hidesForSinglePage=YES;
        self.topRowPageControl.pageIndicatorTintColor=[UIColor.whiteColor colorWithAlphaComponent:.35];
        self.topRowPageControl.currentPageIndicatorTintColor=UIColor.whiteColor;
        [self.topRowPageControl addTarget:self action:@selector(topRowPageControlChanged:) forControlEvents:UIControlEventValueChanged];
        [self.view addSubview:self.topRowPageControl];
    }
    if(!self.tasks.count) {
        UILabel *empty=[UILabel new];empty.accessibilityIdentifier=@"orbit.task.empty";empty.text=@"没有正在运行的 App";empty.textAlignment=NSTextAlignmentCenter;empty.font=[UIFont systemFontOfSize:15 weight:UIFontWeightMedium];empty.textColor=[UIColor.whiteColor colorWithAlphaComponent:.82];[self.view addSubview:empty];self.emptyLabel=empty;
    }
    [self buildDockIfNeeded];
    [self setDockVisible:self.initialDockVisible];
    UITapGestureRecognizer *background=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(backgroundTapped:)];background.delegate=self;[self.view addGestureRecognizer:background];
    self.cards=[NSMutableArray array];
    for(NSUInteger index=0;index<self.tasks.count;index++) {
        NSDictionary *task=self.tasks[index];UIViewController *controller=task[@"window"];NSString *token=task[@"token"];
        LCOrbitTaskCard *card=[LCOrbitTaskCard new];card.owner=self;card.index=index;card.accessibilityIdentifier=[@"orbit.task.card." stringByAppendingString:token];card.isAccessibilityElement=YES;card.accessibilityTraits=UIAccessibilityTraitButton;card.accessibilityLabel=task[@"title"]?:@"App";[self.pages addSubview:card];[self.cards addObject:card];
        if(self.topRowPresentation) {
            // 顶部小卡直接显示各自软件打开时的预览画面（下方取任务窗口
            // 快照填充），不再用占位线/图标；底板只作边框与兜底底色。
            card.tile=[UIView new];card.tile.accessibilityIdentifier=[@"orbit.task.tile." stringByAppendingString:token];
            card.tile.backgroundColor=[UIColor colorWithWhite:.96 alpha:1]; // 参照图白卡
            card.tile.layer.cornerRadius=16;card.tile.layer.cornerCurve=kCACornerCurveContinuous;
            card.tile.layer.borderWidth=.5;card.tile.layer.borderColor=[UIColor.blackColor colorWithAlphaComponent:.12].CGColor;
            card.tile.userInteractionEnabled=NO;[card addSubview:card.tile];
            card.topHeader=[UIView new];
            card.topHeader.backgroundColor=UIColor.clearColor;
            card.topHeader.userInteractionEnabled=NO;[card addSubview:card.topHeader];
            // 内容预览区（名称下方）裁切容器：快照等比放大铺满、超出裁掉。
            card.topPreviewClip=[UIView new];
            card.topPreviewClip.accessibilityIdentifier=[@"orbit.task.top-preview-clip." stringByAppendingString:token];
            card.topPreviewClip.backgroundColor=[UIColor colorWithWhite:.92 alpha:1];
            card.topPreviewClip.clipsToBounds=YES;
            card.topPreviewClip.layer.cornerRadius=10;card.topPreviewClip.layer.cornerCurve=kCACornerCurveContinuous;
            card.topPreviewClip.userInteractionEnabled=NO;[card addSubview:card.topPreviewClip];
            // 无预览时只留白卡+图标，不放占位条纹。
        }
        card.icon=[[UIImageView alloc] initWithImage:TaskIcon(task)?:[UIImage systemImageNamed:@"app.fill"]];card.icon.accessibilityIdentifier=[@"orbit.task.icon." stringByAppendingString:token];card.icon.contentMode=UIViewContentModeScaleAspectFit;card.icon.layer.cornerRadius=6;card.icon.clipsToBounds=YES;card.icon.tintColor=UIColor.whiteColor;[card addSubview:card.icon];
        card.name=[UILabel new];card.name.text=card.accessibilityLabel;card.name.font=[UIFont systemFontOfSize:self.topRowPresentation?13:14 weight:UIFontWeightSemibold];card.name.textColor=UIColor.whiteColor;card.name.numberOfLines=1;card.name.lineBreakMode=NSLineBreakByTruncatingTail;card.name.accessibilityIdentifier=[@"orbit.task.name." stringByAppendingString:token];[card addSubview:card.name];
        card.preview=[UIView new];card.preview.accessibilityIdentifier=[@"orbit.task.preview." stringByAppendingString:token];card.preview.backgroundColor=UIColor.clearColor;card.preview.clipsToBounds=YES;card.preview.layer.cornerRadius=28;card.preview.layer.cornerCurve=kCACornerCurveContinuous;
        // Live App previews are already rounded and shadowed; an extra transparent
        // outline can draw across a neighboring card in the stacked switcher.
        [card addSubview:card.preview];
        LCOrbitTaskPlacement *placement=nil;for(LCOrbitTaskPlacement *candidate in self.placements)if(candidate.controller==controller)placement=candidate;
        if(placement) {
            card.placement=placement;
            // The real controller and view stay in the original window; the
            // transparent overview is the sole touch surface for gestures.
            placement.view.userInteractionEnabled=NO;placement.view.accessibilityElementsHidden=YES;
        } else {
            if(self.activePreviewOnly && !TaskUsesPiP(controller)) {
                // The overview lives in a *higher UIWindow*. Any opaque icon
                // card in it will cover the live scene regardless of card order.
                // Render static artwork beside the real scene instead, using
                // the same host-layer zPosition as all the live task previews.
                UIView *posterParent=self.placements.firstObject.parent ?: self.backdrop.superview;
                UIView *poster=[UIView new];
                poster.backgroundColor=self.topRowPresentation?UIColor.clearColor:[UIColor colorWithWhite:.16 alpha:1];
                poster.layer.cornerRadius=28;
                poster.layer.cornerCurve=kCACornerCurveContinuous;
                poster.clipsToBounds=YES;
                poster.layer.borderWidth=self.topRowPresentation?0:.5;
                poster.layer.borderColor=[UIColor.whiteColor colorWithAlphaComponent:.20].CGColor;
                poster.userInteractionEnabled=NO;
                poster.accessibilityIdentifier=[@"orbit.task.static-poster." stringByAppendingString:token];
                if(posterParent) {
                    [posterParent addSubview:poster];
                    card.staticPoster=poster;
                } else {
                    // Defensive fallback: no host available, so leave the icon
                    // card in the overview rather than showing an empty card.
                    [poster removeFromSuperview];
                    poster=card.preview;
                }
                if(poster==card.preview) {
                    poster.backgroundColor=self.topRowPresentation?UIColor.clearColor:[UIColor colorWithWhite:.16 alpha:1];
                    poster.layer.borderWidth=self.topRowPresentation?0:.5;
                    poster.layer.borderColor=[UIColor.whiteColor colorWithAlphaComponent:.20].CGColor;
                }
                if(!self.topRowPresentation) {
                    card.centerIcon=[[UIImageView alloc] initWithImage:card.icon.image];
                    card.centerIcon.accessibilityIdentifier=[@"orbit.task.center-icon." stringByAppendingString:token];
                    card.centerIcon.contentMode=UIViewContentModeScaleAspectFit;
                    card.centerIcon.tintColor=UIColor.whiteColor;
                    card.centerIcon.layer.cornerRadius=18;
                    card.centerIcon.layer.cornerCurve=kCACornerCurveContinuous;
                    card.centerIcon.clipsToBounds=YES;
                    [poster addSubview:card.centerIcon];
                }
                card.accessibilityHint=self.topRowPresentation?@"轻点切换到此 App":@"静态图标预览，轻点切换到此 App";
            } else {
                card.preview.backgroundColor=self.topRowPresentation?UIColor.clearColor:[UIColor colorWithWhite:.16 alpha:1];
                card.preview.layer.borderWidth=self.topRowPresentation?0:.5;
                card.preview.layer.borderColor=[UIColor.whiteColor colorWithAlphaComponent:.20].CGColor;
                UIImageView *pip=[[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"pip.fill"]];
                pip.contentMode=UIViewContentModeScaleAspectFit;
                pip.tintColor=UIColor.whiteColor;
                pip.tag=12;
                pip.accessibilityIdentifier=[@"orbit.task.pip." stringByAppendingString:token];
                [card.preview addSubview:pip];card.accessibilityHint=@"此 App 的画面保留在画中画中";
            }
        }
        if(self.topRowPresentation) {
            // 每张顶部小卡取各自任务窗口当前画面快照。此时 placement
            // 尚未被缩放/隐藏，snapshotView 拿到的是软件打开的预览图；
            // 中间大窗口仍显示选中任务的实时画面，两者互不抢同一视图。
            UIView *sourceView=card.placement?card.placement.view:controller.view;
            UIView *snapshot=TopCardPreview(sourceView);
            if(snapshot&&!CGRectIsEmpty(sourceView.bounds)) {
                card.topPreview=snapshot;
                card.topPreviewSourceSize=sourceView.bounds.size;
                card.topPreview.accessibilityIdentifier=[@"orbit.task.top-preview." stringByAppendingString:token];
                card.topPreview.userInteractionEnabled=NO;
                card.topPreview.clipsToBounds=YES;
                card.topPreview.layer.cornerCurve=kCACornerCurveContinuous;
                [card.topPreviewClip addSubview:card.topPreview];
            }
            // 小卡只显示图标+各自预览图，不要标题（无障碍标签保留）。
            card.icon.hidden=NO;card.name.hidden=YES;
            // 预览区压在透明 preview 之上、图标之下，避免被盖住。
            [card bringSubviewToFront:card.topPreviewClip];
            [card bringSubviewToFront:card.topHeader];
            [card bringSubviewToFront:card.icon];
        }
        // The entire App-content rectangle belongs to task gestures, including
        // areas that depict buttons, lists, web views or a playing video.
        card.touchShield=[UIView new];card.touchShield.backgroundColor=UIColor.clearColor;card.touchShield.accessibilityIdentifier=[@"orbit.task.shield." stringByAppendingString:token];[card addSubview:card.touchShield];
        SEL opaqueHitTest=NSSelectorFromString(@"setHitTestsAsOpaque:");
        if([card.touchShield.layer respondsToSelector:opaqueHitTest])
            ((void(*)(id,SEL,BOOL))objc_msgSend)(card.touchShield.layer,opaqueHitTest,YES);
        UITapGestureRecognizer *tap=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cardTapped:)];tap.delegate=self;[card addGestureRecognizer:tap];
        UIPanGestureRecognizer *pan=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(cardPanned:)];pan.delegate=self;[card addGestureRecognizer:pan];[tap requireGestureRecognizerToFail:pan];[self.pages.panGestureRecognizer requireGestureRecognizerToFail:pan];
        __weak LCOrbitTaskCard *weakCard=card;
        card.accessibilityCustomActions=@[[[UIAccessibilityCustomAction alloc] initWithName:@"打开 App" actionHandler:^BOOL(UIAccessibilityCustomAction *action){[weakCard.owner activateCard:weakCard];return YES;}],[[UIAccessibilityCustomAction alloc] initWithName:@"关闭 App" actionHandler:^BOOL(UIAccessibilityCustomAction *action){[weakCard.owner closeCard:weakCard];return YES;}]];
    }
    NSNotificationCenter *notifications=NSNotificationCenter.defaultCenter;
    for(NSString *name in @[UIApplicationWillResignActiveNotification,UIApplicationDidEnterBackgroundNotification,LCOrbitMultitaskConfigurationChangedNotification]) [notifications addObserver:self selector:@selector(applicationChanged:) name:name object:nil];
    for(NSString *name in @[UISceneWillDeactivateNotification,UISceneDidEnterBackgroundNotification,UISceneDidDisconnectNotification]) [notifications addObserver:self selector:@selector(applicationChanged:) name:name object:self.hostScene];
    self.displayLink=[CADisplayLink displayLinkWithTarget:self selector:@selector(validateTasks:)];self.displayLink.preferredFramesPerSecond=1;[self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)installBackdrop {
    UIView *host=self.placements.firstObject.parent;
    if(host) {
        for(LCOrbitTaskPlacement *placement in self.placements)
            while(host&&![placement.view isDescendantOfView:host])host=host.superview;
    } else {
        for(UIWindow *window in self.hostScene.windows) {
            if(window.windowLevel==UIWindowLevelNormal&&!window.hidden&&window.rootViewController.view) {
                host=window.rootViewController.view;
                break;
            }
        }
    }
    if(!host)return;
    UIVisualEffectView *backdrop=[[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
    backdrop.accessibilityIdentifier=@"orbit.task.backdrop";
    backdrop.userInteractionEnabled=NO;
    backdrop.frame=host.bounds;
    backdrop.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    // Keep the system material in the host hierarchy below every live surface.
    // A blur in the overlay window would also sample the guest pixels.
    NSMutableSet<UIView *> *taskBranches=[NSMutableSet set];
    for(LCOrbitTaskPlacement *placement in self.placements) {
        UIView *branch=placement.view;
        while(branch&&branch.superview!=host)branch=branch.superview;
        if(branch)[taskBranches addObject:branch];
    }
    UIView *firstTask=nil;
    for(UIView *subview in host.subviews)if([taskBranches containsObject:subview]){firstTask=subview;break;}
    if(firstTask)[host insertSubview:backdrop belowSubview:firstTask];
    else [host addSubview:backdrop];
    self.backdrop=backdrop;
    if(self.topRowPresentation) {
        // 中间大窗口不再垫灰底板：选中应用画面 aspectFill 铺满整个
        // 大窗口（updateLiveGeometry 裁剪），底板只留透明占位供显隐逻辑。
        UIView *center=[UIView new];
        center.accessibilityIdentifier=@"orbit.task.center-window";
        center.backgroundColor=UIColor.clearColor;
        center.layer.cornerRadius=24;center.layer.cornerCurve=kCACornerCurveContinuous;
        center.layer.zPosition=1;
        center.userInteractionEnabled=NO;
        UIView *parent=self.placements.firstObject.parent ?: host;
        [parent addSubview:center];
        self.centerWindow=center;
    }
}
// 新布局：选中任务的实时预览铺满整个中间大窗口（aspectFill：
// 等比放大到盖满、超出部分裁掉，不留灰边/留白，见
// updateLiveGeometry 的 mask 裁剪）。返回的 frame 是卡片自身
// 坐标系（preview 是卡片子视图，位置在小卡下方的大窗口区）。
// 未选中卡的 preview 隐藏，只显示小卡。
- (CGRect)topRowPreviewFrameForCard:(LCOrbitTaskCard *)card {
    CGRect fit=self.centerFrame;
    // overview 坐标 -> pages 内容坐标（加当前滚动偏移）-> 卡片坐标。
    fit.origin.x+=self.pages.contentOffset.x;
    fit.origin.x-=CGRectGetMinX(card.frame);
    fit.origin.y-=CGRectGetMinY(card.frame);
    return fit;
}
// 新布局：中间大窗口选中的应用，在下方坞里同步选中效果
// （白描边高亮框 + 图标放大 1.12 + 图标下横条；未选中略压暗、
// 图标下默认小圆点）。按 SameGuest 对应任务与坞应用；
// 选中应用不在坞里时全部回到小圆点、不压暗。
- (void)refreshDockSelection {
    if(!self.topRowPresentation||!self.dockScroll)return;
    NSDictionary *selectedTask=self.selectedIndex<self.tasks.count?
        self.tasks[self.selectedIndex]:nil;
    NSInteger selectedTag=-1;
    LCOrbitTaskDockButton *selectedButton=nil;
    for(UIView *subview in self.dockScroll.subviews) {
        if(![subview isKindOfClass:LCOrbitTaskDockButton.class])continue;
        LCOrbitTaskDockButton *button=(LCOrbitTaskDockButton *)subview;
        if(selectedTask&&button.tag>=0&&
           (NSUInteger)button.tag<self.apps.count&&
           SameGuest(self.apps[button.tag],selectedTask)) {
            selectedTag=button.tag;selectedButton=button;break;
        }
    }
    for(UIView *subview in self.dockScroll.subviews) {
        if(![subview isKindOfClass:LCOrbitTaskDockButton.class])continue;
        LCOrbitTaskDockButton *button=(LCOrbitTaskDockButton *)subview;
        BOOL selected=button==selectedButton;
        button.selectionRing.hidden=!selected;
        // 指示常显：选中拉长成横条，未选中缩回小圆点，带过渡动画。
        if(button.selectionIndicatorSelected!=selected) {
            button.selectionIndicatorSelected=selected;
            [button setNeedsLayout];
            if(UIAccessibilityIsReduceMotionEnabled()) {
                [button layoutIfNeeded];
            } else {
                [UIView animateWithDuration:.25
                                      delay:0
                                    options:UIViewAnimationOptionCurveEaseInOut|
                                            UIViewAnimationOptionBeginFromCurrentState
                                 animations:^{ [button layoutIfNeeded]; }
                                 completion:nil];
            }
        }
        CGFloat fitScale=button.artworkFitScale>0?button.artworkFitScale:1;
        CGFloat artworkScale=fitScale*(selected?1.12:1);
        button.artwork.transform=CGAffineTransformMakeScale(artworkScale,artworkScale);
        [button setNeedsLayout];
        // 选中应用不在坞里时不压暗全部图标。
        button.artwork.alpha=(selected||!selectedButton)?1:.72;
        button.accessibilityTraits=selected?
            (UIAccessibilityTraitButton|UIAccessibilityTraitSelected):
            UIAccessibilityTraitButton;
    }
    // 新布局坞与普通布局一样可滚动：选中变化时把选中图标滚到可见区
    // （只在变化时滚，不跟手动滑动/自动滚动抢位置）；布局未完成时
    // 不记账，等 viewDidLayoutSubviews 后的刷新再滚。
    BOOL dockLaidOut=self.dockScroll.contentSize.width>0 &&
        CGRectGetWidth(self.dockScroll.bounds)>0;
    if(dockLaidOut) {
        if(selectedButton && selectedTag!=self.lastDockSelectedTag &&
           !self.dockScroll.dragging && !self.dockScroll.decelerating) {
            [self.dockScroll scrollRectToVisible:
                CGRectInset(selectedButton.frame,-6,0)
                animated:!UIAccessibilityIsReduceMotionEnabled()];
            // 选中定位后停一会儿再恢复自动滚动，避免刚滚到就被带走。
            self.dockAutoPauseUntil=CACurrentMediaTime()+2.5;
            [self updateDockAutoScroll];
        }
        self.lastDockSelectedTag=selectedTag;
    }
}
- (void)refreshTopRowPageControl {
    if(!self.topRowPresentation||!self.topRowPageControl)return;
    NSUInteger perPage=MAX((NSUInteger)1,self.cardsPerPage);
    NSUInteger pageCount=self.cards.count?(self.cards.count+perPage-1)/perPage:0;
    if(self.topRowPageControl.numberOfPages!=(NSInteger)pageCount)self.topRowPageControl.numberOfPages=pageCount;
    if(self.topRowPageControl.hidden!=(pageCount<=1))self.topRowPageControl.hidden=pageCount<=1;
    if(pageCount) {
        NSInteger page=self.stride>0?
            (NSInteger)llround(self.pages.contentOffset.x/self.stride):
            (NSInteger)(self.selectedIndex/perPage);
        NSInteger cp=MIN((NSInteger)pageCount-1,MAX(0,page));
        if(self.topRowPageControl.currentPage!=cp)self.topRowPageControl.currentPage=cp;
    }
}
- (void)topRowPageControlChanged:(UIPageControl *)control {
    if(!self.stride)return;
    [self.pages setContentOffset:CGPointMake(control.currentPage*self.stride,0)
                        animated:!UIAccessibilityIsReduceMotionEnabled()];
}
- (void)refreshTopRowSelection {
    if(!self.topRowPresentation)return;
    // 切换先清旧：所有卡的中间画面/海报先隐藏并停掉残留动画，
    // 再上新选中，避免新旧画面同帧重叠串字。
    for(LCOrbitTaskCard *card in self.cards) {
        card.preview.hidden=YES;
        if(card.placement) {
            [card.placement.view.layer removeAllAnimations];
            if(card.index!=self.selectedIndex) {
                card.placement.view.alpha=0;
                // 非选中任务的阴影必须同步关掉：updateLiveGeometry 对
                // 非选中直接跳过，不关会留下上一选中任务的大阴影遮罩。
                card.placement.shadow.alpha=0;
            }
        }
        if(card.staticPoster&&card.index!=self.selectedIndex)
            card.staticPoster.hidden=YES;
    }
    for(LCOrbitTaskCard *card in self.cards) {
        BOOL selected=card.index==self.selectedIndex;
        card.preview.hidden=!selected;
        card.preview.layer.cornerRadius=selected?24:16;
        if(selected) {
            card.preview.frame=[self topRowPreviewFrameForCard:card];
            [card.preview viewWithTag:12].frame=CGRectMake((card.preview.bounds.size.width-54)/2,
                                                           (card.preview.bounds.size.height-54)/2,54,54);
            // 中间大卡片不叠软件图标，只显示任务画面本身。
        }
        card.tile.layer.borderWidth=selected?2:.5;
        card.tile.layer.borderColor=selected?UIColor.systemBlueColor.CGColor:
            [UIColor.blackColor colorWithAlphaComponent:.12].CGColor;
    }
    [self refreshDockSelection];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];if(self.restoring||self.transitioning||self.draggingCard||self.scrollingDeck||self.glideLink||self.pages.dragging||self.pages.decelerating)return;
    CGRect bounds=self.view.bounds;
    // UIKit can request layout while the scroll view follows a finger. Do not
    // reassign its frame/offset for unchanged geometry.
    UIEdgeInsets safe=self.view.safeAreaInsets;
    if(CGRectEqualToRect(bounds,self.laidOutBounds)&&UIEdgeInsetsEqualToEdgeInsets(safe,self.laidOutSafeInsets))return;self.laidOutBounds=bounds;self.laidOutSafeInsets=safe;
    CGFloat width=bounds.size.width,height=bounds.size.height;
    // Keep an actual 8pt inset around the artwork, even at maximum size.
    // A fixed 56pt cap previously made larger icons hug the glass border.
    CGFloat dockHeight=self.topRowPresentation?ceil(self.dockIconSize)+26:MAX(54,ceil(self.dockIconSize)+16);
    CGFloat dockTop=MAX(safe.top+12,height-safe.bottom-dockHeight-self.dockBottomGap);
    if(self.dock) {
        // 滚动坞左右间距：内缩滚动视口本身（而非只靠 contentInset/内容留白），
        // 这样静止、滑动中、滑到两端时图标距坞玻璃左右边缘都保持该间距，
        // 图标在视口边缘被裁，不会贴到坞边。
        CGFloat dockSideInset=14;
        NSMutableArray<LCOrbitTaskDockButton *> *dockButtons=[NSMutableArray array];
        for(UIView *subview in self.dockScroll.subviews)
            if([subview isKindOfClass:LCOrbitTaskDockButton.class])
                [dockButtons addObject:(LCOrbitTaskDockButton *)subview];
        CGFloat maxDockWidth=MAX(0,width-safe.left-safe.right-28);
        CGFloat dockWidth=0,dockContentWidth=0;
        if(self.topRowPresentation) {
            // 新布局坞恢复滚动（与 iPhone/iPad 普通布局同一效果）：
            // 坞排满可用宽度，图标固定槽宽不再等分缩小；放得下时
            // 等距排开，放不下时内容溢出视口，可手动滑 + 自动滚。
            dockWidth=maxDockWidth;
            CGFloat viewportWidth=MAX(0,dockWidth-dockSideInset*2);
            CGFloat fixedSlotWidth=MAX(52,ceil(self.dockIconSize*1.12)+10);
            CGFloat fixedSpacing=8;
            CGFloat fixedContentWidth=dockButtons.count?
                dockButtons.count*fixedSlotWidth+(dockButtons.count-1)*fixedSpacing:0;
            BOOL dockOverflows=fixedContentWidth>viewportWidth;
            CGFloat slotWidth=dockButtons.count?
                (dockOverflows?fixedSlotWidth:viewportWidth/dockButtons.count):0;
            CGFloat spacing=dockOverflows?fixedSpacing:0;
            dockContentWidth=dockOverflows?fixedContentWidth:viewportWidth;
            for(NSUInteger index=0;index<dockButtons.count;index++) {
                LCOrbitTaskDockButton *button=dockButtons[index];
                button.artworkFitScale=1;
                button.frame=CGRectMake(index*(slotWidth+spacing),0,slotWidth,dockHeight);
                CGFloat artworkScale=button.selectionIndicatorSelected?1.12:1;
                button.artwork.transform=CGAffineTransformMakeScale(artworkScale,artworkScale);
                [button setNeedsLayout];
                [button layoutIfNeeded];
            }
        } else {
            CGFloat x=0,buttonWidth=MAX(44,self.dockIconSize);
            for(LCOrbitTaskDockButton *button in dockButtons) {
                button.artworkFitScale=1;
                button.frame=CGRectMake(x,8,buttonWidth,dockHeight-16);
                x+=buttonWidth+10;
            }
            dockContentWidth=x>0?x-10:0;
            dockWidth=MIN(maxDockWidth,dockContentWidth+dockSideInset*2);
        }
        // The entrance animation initially translates the Dock by 32pt. Setting
        // frame while transformed bakes that translation into its base position;
        // clearing the transform then lifts the visible Dock above its target.
        // bounds + center describe the untransformed geometry in both states.
        self.dock.bounds=CGRectMake(0,0,dockWidth,dockHeight);
        self.dock.center=CGPointMake(width*.5,dockTop+dockHeight*.5);
        self.dockScroll.frame=CGRectMake(dockSideInset,0,MAX(0,dockWidth-dockSideInset*2),dockHeight);
        self.dockScroll.contentInset=UIEdgeInsetsZero;
        self.dockScroll.contentSize=CGSizeMake(dockContentWidth,dockHeight);
        // 三种布局（iPhone/iPad 普通 + 新布局）坞滚动一致：
        // 手动滑动常开，内容溢出时自动滚动（updateDockAutoScroll 内判定）。
        self.dockScroll.scrollEnabled=YES;
        self.dockScroll.bounces=YES;
        self.dockScroll.alwaysBounceHorizontal=YES;
        CGFloat maxDockOffset=MAX(0,dockContentWidth-CGRectGetWidth(self.dockScroll.bounds));
        if(self.dockScroll.contentOffset.x>maxDockOffset)
            self.dockScroll.contentOffset=CGPointMake(maxDockOffset,0);
        [self updateDockAutoScroll];
    }
    // Reserve a visible 28pt gutter above the Dock, even in a dense deck.
    CGFloat cardBottom=(self.dock && !self.dock.hidden)?dockTop-28:height-safe.bottom-16;
    CGFloat availableHeight=MAX(35,cardBottom-safe.top);
    self.emptyLabel.frame=CGRectMake(0,safe.top,width,availableHeight);
    NSUInteger columns=self.topRowPresentation?4:(self.gridPresentation?(width>height?3:2):1);
    self.cardsPerPage=self.topRowPresentation?columns:(self.gridPresentation?columns*2:1);
    // 参考图（540x960）：顶部 4 张小卡边距约14、卡宽约22%、高约1.48倍卡宽；
    // 中间大窗口左右边距14、占剩余高度，底部坞在其下。
    CGFloat gridInset=self.topRowPresentation?14:MAX(safe.left,safe.right)+16;
    CGFloat cellWidth=(width-2*gridInset)/columns;
    CGFloat topCardWidth=MIN(120,MAX(1,cellWidth-8));
    CGFloat topCardHeight=self.topRowPresentation?
        MIN(availableHeight*(height>width?.24:.34),MAX(84,topCardWidth*1.48)):0;
    if(self.topRowPresentation) {
        CGFloat centerTop=safe.top+10+topCardHeight+22; // 卡片与大窗口之间留圆点行
        self.centerFrame=CGRectMake(14,centerTop,MAX(1,width-28),
                                    MAX(1,cardBottom-centerTop));
        self.emptyLabel.frame=self.centerFrame;
        if(self.centerWindow) {
            UIView *parent=self.centerWindow.superview;
            CGRect inWindow=[self.view convertRect:self.centerFrame toView:nil];
            self.centerWindow.frame=parent?[parent convertRect:inWindow fromView:nil]:self.centerFrame;
            self.centerWindow.alpha=self.cards.count?1:0;
            self.centerWindow.hidden=!self.cards.count;
        }
    }
    CGFloat cellHeight=availableHeight/2;
    CGFloat previewHeight=self.gridPresentation?MAX(1,cellHeight-46):MAX(1,MIN(height*.70,availableHeight-60));
    CGFloat maxCardWidth=self.gridPresentation?MAX(1,cellWidth-12):(width>height?previewHeight*.78:width*.72);
    CGFloat deckCenterX=width/2+(self.cards.count>1?maxCardWidth*.125:0);
    NSUInteger selectedIndex=self.selectedIndex;
    NSUInteger lastPage=self.cards.count?(self.cards.count-1)/self.cardsPerPage:0;
    self.pages.frame=bounds;
    self.stride=(self.gridPresentation||self.topRowPresentation)?width:maxCardWidth*.77;
    self.pages.contentSize=CGSizeMake(width+self.stride*lastPage,height);
    for(NSUInteger index=0;index<self.cards.count;index++) {
        LCOrbitTaskCard *card=self.cards[index];
        NSUInteger slot=index%self.cardsPerPage;
        card.transform=CGAffineTransformIdentity;
        if(self.topRowPresentation) {
            // 小卡承载各自软件预览快照；选中任务的实时预览由
            // refreshTopRowSelection 放到中间大窗口（preview 在卡外）。
            CGFloat centerX=gridInset+(slot%columns+.5)*cellWidth;
            CGFloat centerY=safe.top+10+topCardHeight*.5;
            card.bounds=CGRectMake(0,0,topCardWidth,topCardHeight);
            card.center=CGPointMake(centerX+(index/self.cardsPerPage)*self.stride,centerY);
            card.tile.frame=card.bounds;
            // 参照图结构：左上小图标，软件自身预览图填图标下方
            // 全部区域（等比裁切，不拉伸），不要标题、不要占位条纹。
            CGFloat iconSize=MIN(30,MAX(22,topCardWidth*.34));
            card.icon.hidden=NO;card.icon.alpha=1;
            card.icon.frame=CGRectMake(9,9,iconSize,iconSize);
            card.icon.layer.cornerRadius=iconSize*.24;
            card.icon.layer.cornerCurve=kCACornerCurveContinuous;
            card.name.hidden=YES;card.name.alpha=0;
            card.topHeader.hidden=YES;
            CGRect contentRect=CGRectMake(7,9+iconSize+6,
                MAX(1,topCardWidth-14),
                MAX(1,topCardHeight-(9+iconSize+6)-7));
            card.topPreviewClip.frame=contentRect;
            BOOL hasPreview=card.topPreview&&card.topPreviewSourceSize.width>0&&
                card.topPreviewSourceSize.height>0;
            card.topPreviewClip.hidden=!hasPreview;
            if(hasPreview) {
                card.topPreview.hidden=NO;card.topPreview.alpha=1;
                CGFloat scale=MAX(contentRect.size.width/card.topPreviewSourceSize.width,
                                  contentRect.size.height/card.topPreviewSourceSize.height);
                card.topPreview.bounds=CGRectMake(0,0,card.topPreviewSourceSize.width,
                                                  card.topPreviewSourceSize.height);
                card.topPreview.center=CGPointMake(contentRect.size.width*.5,
                                                   contentRect.size.height*.5);
                card.topPreview.transform=CGAffineTransformMakeScale(scale,scale);
            }
            card.preview.frame=CGRectMake(8,8,MAX(1,topCardWidth-16),MAX(1,topCardHeight-16));
            card.touchShield.frame=card.bounds;
            continue;
        }
        CGSize source=card.placement.view.bounds.size;
        CGFloat aspect=source.height>0&&source.width>0?source.width/source.height:maxCardWidth/previewHeight;
        CGFloat cardWidth=MIN(maxCardWidth,previewHeight*aspect),cardHeight=MIN(previewHeight,maxCardWidth/aspect);
        CGFloat centerX=self.gridPresentation?gridInset+(slot%columns+.5)*cellWidth:deckCenterX;
        CGFloat centerY=safe.top+(self.gridPresentation?(slot/columns+.5)*cellHeight:availableHeight*.52);
        // The preview begins 34pt below the card top, so its bottom is
        // centerY + 17 + cardHeight/2. Account for the deck's 1.018x
        // scale to keep even a non-focused card clear of the Dock.
        CGFloat maxDeckScale=self.gridPresentation?1:1.018;
        centerY=MIN(centerY,cardBottom-maxDeckScale*(17+cardHeight*.5));
        card.bounds=CGRectMake(0,0,cardWidth,cardHeight+34);
        card.center=CGPointMake(centerX+(index/self.cardsPerPage)*self.stride,centerY);
        card.preview.frame=CGRectMake(0,34,cardWidth,cardHeight);card.touchShield.frame=card.preview.frame;
        [card.preview viewWithTag:12].frame=CGRectMake((cardWidth-54)/2,(cardHeight-54)/2,54,54);
        if(card.centerIcon && !card.staticPoster) {
            CGFloat iconSize=MIN(94,MAX(44,MIN(cardWidth,cardHeight)*.30));
            card.centerIcon.frame=CGRectMake((cardWidth-iconSize)*.5,(cardHeight-iconSize)*.5,iconSize,iconSize);
            card.centerIcon.layer.cornerRadius=iconSize*.225;
        }
    }
    self.selectedIndex=selectedIndex;
    self.pages.contentOffset=CGPointMake((selectedIndex/self.cardsPerPage)*self.stride,0);
    if(self.topRowPageControl) {
        // 圆点居中在顶部卡片正下方。
        self.topRowPageControl.frame=CGRectMake(0,safe.top+10+topCardHeight+2,width,18);
        [self.view bringSubviewToFront:self.topRowPageControl];
        [self refreshTopRowPageControl];
    }
    [self refreshTopRowSelection];
    [self updateDeck];
    [self updateLiveGeometry];
}
- (void)updateLiveGeometry {
    if(self.restoring)return;
    // During a swipe, update only the currently visible cards and one
    // neighboring stride on either side. Every task has already received its
    // initial offscreen placement before dragging begins. This avoids
    // reconfiguring every remote app layer at each scroll callback.
    BOOL scrolling=self.scrollingDeck||self.glideLink||self.pages.dragging||self.pages.decelerating;
    CGFloat preload=MAX(1,self.stride);
    CGRect nearby=CGRectMake(self.pages.contentOffset.x-preload,-1,
                             self.pages.bounds.size.width+preload*2,
                             self.pages.bounds.size.height+2);
    for(LCOrbitTaskCard *card in self.cards) {
        if(scrolling&&!CGRectIntersectsRect(card.frame,nearby))continue;
        if(card.staticPoster) {
            UIView *poster=card.staticPoster;
            CGRect frame=[card.preview convertRect:card.preview.bounds toView:poster.superview];
            if(!CGRectIsEmpty(frame) && isfinite(frame.origin.x) && isfinite(frame.origin.y)
               && isfinite(frame.size.width) && isfinite(frame.size.height)) {
                if(!CGRectEqualToRect(poster.frame,frame))poster.frame=frame;
                poster.layer.cornerRadius=card.preview.layer.cornerRadius*fabs(card.transform.a);
                if(self.topRowPresentation) {
                    // 中间大卡片不放软件图标；无实时画面时只保留大窗口底板。
                    card.centerIcon.hidden=YES;
                } else {
                    CGFloat iconSize=MIN(94,MAX(44,MIN(frame.size.width,frame.size.height)*.30));
                    card.centerIcon.frame=CGRectMake((frame.size.width-iconSize)*.5,
                                                     (frame.size.height-iconSize)*.5,
                                                     iconSize,iconSize);
                    card.centerIcon.layer.cornerRadius=iconSize*.225;
                }
            }
            poster.alpha=card.alpha*card.preview.alpha;
            poster.hidden=card.hidden||card.preview.hidden;
        }
        LCOrbitTaskPlacement *placement=card.placement;
        if(!placement)continue;
        if(self.topRowPresentation&&card.index!=self.selectedIndex) {
            if(placement.shadow.alpha!=0)placement.shadow.alpha=0;
            continue;
        }
        CGRect frame=[card.preview convertRect:card.preview.bounds toView:placement.parent];
        CGSize source=placement.view.bounds.size;
        if(source.width<=0||source.height<=0||CGRectIsEmpty(frame))continue;
        CGFloat sx=frame.size.width/source.width,sy=frame.size.height/source.height;
        CGRect shadowBounds=(CGRect){CGPointZero,source};
        CGFloat radius;
        if(self.topRowPresentation) {
            // aspectFill：等比放大到盖满大窗口，超出部分用 mask 按
            // 大窗口圆角矩形裁掉，画面铺满、无灰边无留白不拉伸。
            CGFloat scale=MAX(sx,sy);
            placement.view.transform=CGAffineTransformMakeScale(scale,scale);
            placement.view.center=CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame));
            CGSize crop=CGSizeMake(frame.size.width/scale,frame.size.height/scale);
            CGRect cropRect=CGRectMake((source.width-crop.width)*.5,
                                       (source.height-crop.height)*.5,
                                       crop.width,crop.height);
            radius=card.preview.layer.cornerRadius/scale;
            if(![placement.view.layer.mask isKindOfClass:CAShapeLayer.class]||
               !CGRectEqualToRect(placement.lastCropRect,cropRect)||
               fabs(placement.lastMaskRadius-radius)>.5) {
                CAShapeLayer *mask=[placement.view.layer.mask isKindOfClass:CAShapeLayer.class]?
                    (CAShapeLayer *)placement.view.layer.mask:[CAShapeLayer layer];
                CGPathRef path=[UIBezierPath bezierPathWithRoundedRect:cropRect
                                                          cornerRadius:radius].CGPath;
                if((self.transitioning||self.entranceAnimator)&&mask.path) {
                    CABasicAnimation *anim=[CABasicAnimation animationWithKeyPath:@"path"];
                    anim.fromValue=(__bridge id)mask.path;
                    anim.toValue=(__bridge id)path;
                    anim.duration=.35;
                    [mask addAnimation:anim forKey:@"task.center.crop"];
                }
                // mask 图层几何必须与被裁视图 bounds 对齐，否则 path
                // 坐标系原点不确定，裁剪/阴影会错位。
                mask.frame=placement.view.bounds;
                mask.path=path;
                placement.view.layer.mask=mask;
                placement.lastCropRect=cropRect;
                placement.lastMaskRadius=radius;
            }
            placement.view.layer.cornerRadius=0;
            shadowBounds=(CGRect){CGPointZero,crop};
        } else {
            placement.view.layer.mask=nil;
            placement.view.transform=CGAffineTransformMakeScale(sx,sy);
            placement.view.center=CGPointMake(CGRectGetMidX(frame),CGRectGetMidY(frame));
            radius=card.preview.layer.cornerRadius/MAX(.01,sx)*fabs(card.transform.a);
            placement.view.layer.cornerRadius=radius;
        }
        if(!CGRectEqualToRect(placement.shadow.bounds,shadowBounds)||fabs(placement.shadowRadius-radius)>.5) {
            placement.shadow.bounds=shadowBounds;
            placement.shadowRadius=radius;
            placement.shadow.layer.shadowPath=[UIBezierPath bezierPathWithRoundedRect:shadowBounds cornerRadius:radius].CGPath;
        }
        if(!CGAffineTransformEqualToTransform(placement.shadow.transform,placement.view.transform))
            placement.shadow.transform=placement.view.transform;
        if(!CGPointEqualToPoint(placement.shadow.center,placement.view.center))
            placement.shadow.center=placement.view.center;
        CGFloat shadowZ=placement.view.layer.zPosition-.01;
        if(placement.shadow.layer.zPosition!=shadowZ)placement.shadow.layer.zPosition=shadowZ;
        if(placement.shadow.alpha!=placement.view.alpha)placement.shadow.alpha=placement.view.alpha;
    }
}
- (void)updateDeck {
    if(self.restoring||self.transitioning||!self.stride||!self.cards.count)return;
    CGFloat pagePosition=self.pages.contentOffset.x/self.stride;
    // During scrolling, skip visual updates for cards beyond the visible
    // page and its immediate neighbors. They catch up on entering the range.
    BOOL scrolling=self.scrollingDeck||self.glideLink||self.pages.dragging||self.pages.decelerating;
    CGFloat preload=MAX(1,self.stride);
    CGRect nearby=CGRectMake(self.pages.contentOffset.x-preload,-1,
                             self.pages.bounds.size.width+preload*2,
                             self.pages.bounds.size.height+2);
    for(LCOrbitTaskCard *card in self.cards) {
        if(scrolling&&!CGRectIntersectsRect(card.frame,nearby))continue;
        card.restingTransform=CGAffineTransformIdentity;
        if(!self.gridPresentation&&!self.topRowPresentation) {
            CGFloat distance=(CGFloat)card.index-pagePosition;
            CGFloat pageX=distance*self.stride;
            // Earlier cards compress behind the focal card, with matching scroll speed at the focal point.
            CGFloat deckX=distance<0?pageX/(1-2.25*distance):pageX;
            CGFloat scale=1+.018*MAX(-3,MIN(1,distance));
            card.restingTransform=CGAffineTransformMake(scale,0,0,scale,deckX-pageX,0);
        }
        if(card!=self.draggingCard&&card!=self.reboundingCard &&
           !CGAffineTransformEqualToTransform(card.transform,card.restingTransform))
            card.transform=card.restingTransform;
        CGFloat z=2+card.index;
        if(card.placement && card.placement.view.layer.zPosition!=z)
            card.placement.view.layer.zPosition=z;
        if(card.staticPoster && card.staticPoster.layer.zPosition!=z)
            card.staticPoster.layer.zPosition=z;
        if(card.alpha!=1)card.alpha=1;
        if(self.topRowPresentation && card.placement) {
            card.placement.view.alpha=(card.index==self.selectedIndex)?1:0;
            if(card.index!=self.selectedIndex&&card.placement.shadow.alpha!=0)
                card.placement.shadow.alpha=0;
        }
    }
    CGFloat leftEdge=self.pages.contentOffset.x,rightEdge=leftEdge+self.pages.bounds.size.width;
    for(LCOrbitTaskCard *card in self.cards) {
        if(scrolling&&!CGRectIntersectsRect(card.frame,nearby))continue;
        if(self.topRowPresentation) {
            if(card.icon.alpha!=1)card.icon.alpha=1;
            if(card.icon.hidden)card.icon.hidden=NO;
            if(card.name.alpha!=0)card.name.alpha=0;
            if(!card.name.hidden)card.name.hidden=YES;
            continue;
        }
        CGRect cardFrame=card.frame;
        CGFloat left=MAX(leftEdge+12,CGRectGetMinX(cardFrame));
        CGFloat right=MIN(rightEdge-12,CGRectGetMaxX(cardFrame));
        if(!self.gridPresentation&&!self.topRowPresentation&&card.index+1<self.cards.count)
            right=MIN(right,CGRectGetMinX(self.cards[card.index+1].frame)-5);
        CGFloat iconX=[card convertPoint:CGPointMake(left,0) fromView:self.pages].x;
        card.icon.alpha=MAX(0,MIN(1,(right-left-16)/9));
        card.icon.frame=CGRectMake(iconX,0,25,25);
        CGFloat titleWidth=MAX(0,(right-left)/card.transform.a-33);
        card.name.frame=CGRectMake(iconX+33,1,titleWidth,24);
        CGFloat titleVisibility=self.gridPresentation?(titleWidth>=26):MAX(0,MIN(1,(titleWidth-48)/20));
        card.name.alpha=titleVisibility*card.icon.alpha;
    }
}
- (void)selectPage:(NSUInteger)page {
    if(self.selectedIndex/self.cardsPerPage!=page) {
        self.selectedIndex=MIN(self.cards.count-1,page*self.cardsPerPage);
        [self refreshTopRowSelection];
    }
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if(scrollView!=self.pages)return;
    if(self.stride>0&&self.cards.count&&!self.programmaticPageScroll) {
        NSUInteger lastPage=(self.cards.count-1)/self.cardsPerPage;
        [self selectPage:MIN(lastPage,(NSUInteger)MAX(0,llround(scrollView.contentOffset.x/self.stride)))];
    }
    // UIKit scroll delegates run every frame. Disable Core Animation's
    // implicit actions for the geometry updates, without disabling the
    // explicit spring animations used by entry, exit, and task selection.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // 横滑翻页时中间大窗口保持居中，不随小卡一起滑走：preview 是
    // 选中卡的子视图，其 frame 按当时 contentOffset 算，滚动中偏移
    // 每帧都在变，必须逐帧重算，否则大窗口随滚动错位/停错位置。
    if(self.topRowPresentation&&self.selectedIndex<self.cards.count) {
        LCOrbitTaskCard *selected=self.cards[self.selectedIndex];
        selected.preview.frame=[self topRowPreviewFrameForCard:selected];
    }
    [self refreshTopRowPageControl];
    [self updateDeck];
    [self updateLiveGeometry];
    [CATransaction commit];
}
- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    if(scrollView==self.dockScroll) { // 手动滑动坞：自动滚动立即停止
        self.dockAutoUserPaused=YES;
        [self stopDockAutoScroll];
        return;
    }
    if(scrollView!=self.pages)return;
    self.programmaticPageScroll=NO;
    [self finishEntrance];
    // Grabbing the deck mid-glide keeps the current offset; the finger
    // takes over from exactly where the cards are, like the native switcher.
    [self stopDeckGlide];
    self.hasPendingGlide=NO;
    self.dragStartPage=round(scrollView.contentOffset.x/MAX(1,self.stride));
    self.scrollingDeck=YES;
}
- (void)scrollViewWillEndDragging:(UIScrollView *)scrollView withVelocity:(CGPoint)velocity targetContentOffset:(inout CGPoint *)offset {
    if(scrollView!=self.pages||!self.stride||!self.cards.count)return;
    // Slide parameters aligned with the reference build: velocity is
    // pt/ms, the release point is projected 320ms ahead, and only a
    // medium forward flick (0.35..0.55 pt/ms, not reaching the last
    // page) is driven by the deckGlide spring. Everything else is left
    // to UIKit deceleration (Normal rate, no bounce) toward the target
    // page; a hard forward flick (>=0.55) targets the last page.
    CGFloat vel=velocity.x;
    CGFloat currentPage=scrollView.contentOffset.x/self.stride;
    CGFloat lastPage=(self.cards.count-1)/MAX((NSUInteger)1,self.cardsPerPage);
    CGFloat projectedPage=(scrollView.contentOffset.x+vel*320)/self.stride;
    CGFloat page=fabs(vel)>.05?round(projectedPage):round(currentPage);
    if(vel>=.55&&currentPage<lastPage-.5)page=lastPage;
    else if(vel>.35&&projectedPage>=lastPage-1)page=lastPage;
    else if(projectedPage<=1&&vel<-.35)page=0;
    page=MIN(MAX(0,page),lastPage);
    CGFloat target=page*self.stride;
    scrollView.decelerationRate=UIScrollViewDecelerationRateNormal;
    BOOL glide=page<lastPage&&vel>.35&&currentPage<lastPage-.5&&
        fabs(target-scrollView.contentOffset.x)>=.5&&
        !UIAccessibilityIsReduceMotionEnabled();
    if(glide) {
        self.pendingGlideTarget=target;
        self.pendingGlideVelocity=MIN(MAX(vel*1000,-3400),3400);
        self.hasPendingGlide=YES;
        offset->x=scrollView.contentOffset.x;
    } else {
        offset->x=target;
    }
    offset->y=0;
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView willDecelerate:(BOOL)decelerate {
    if(scrollView==self.dockScroll) {
        if(!decelerate) [self dockManualScrollEnded];
        return;
    }
    if(scrollView!=self.pages)return;
    if(self.hasPendingGlide) {
        self.hasPendingGlide=NO;
        if(UIAccessibilityIsReduceMotionEnabled()) {
            [scrollView setContentOffset:CGPointMake(self.pendingGlideTarget,0) animated:NO];
            self.scrollingDeck=NO;
            return;
        }
        self.glideTarget=self.pendingGlideTarget;
        self.glideVelocity=self.pendingGlideVelocity;
        [self startDeckGlide];
        return;
    }
    if(decelerate)return;
    if(self.stride&&self.cards.count) {
        CGFloat target=(self.selectedIndex/self.cardsPerPage)*self.stride;
        if(fabs(scrollView.contentOffset.x-target)>=.5&&!UIAccessibilityIsReduceMotionEnabled()) {
            self.glideTarget=target;self.glideVelocity=0;
            [self startDeckGlide];
            return;
        }
    }
    self.scrollingDeck=NO;
}
- (void)startDeckGlide {
    [self stopDeckGlide];
    if(fabs(self.glideTarget-self.pages.contentOffset.x)<=.5){[self deckScrollSettled];return;}
    self.scrollingDeck=YES;
    self.glideLastTime=0;
    self.glideLink=[CADisplayLink displayLinkWithTarget:self selector:@selector(deckGlideStep:)];
    if(@available(iOS 15.0,*))
        self.glideLink.preferredFrameRateRange=CAFrameRateRangeMake(80,120,120);
    [self.glideLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)stopDeckGlide {
    [self.glideLink invalidate];
    self.glideLink=nil;
}
- (void)deckScrollSettled {
    [self stopDeckGlide];
    self.pages.contentOffset=CGPointMake(self.glideTarget,0);
    self.scrollingDeck=NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self updateDeck];
    [self updateLiveGeometry];
    [CATransaction commit];
}
- (void)deckGlideStep:(CADisplayLink *)link {
    if(self.restoring||self.transitioning){[self stopDeckGlide];return;}
    CFTimeInterval now=link.timestamp;
    CFTimeInterval dt=self.glideLastTime?now-self.glideLastTime:1.0/120;
    self.glideLastTime=now;
    dt=MIN(MAX(dt,1.0/240),1.0/30);
    CGFloat x=self.pages.contentOffset.x;
    CGFloat v=self.glideVelocity;
    if(fabs(self.glideTarget-x)<=.5&&fabs(v)<=60){[self deckScrollSettled];return;}
    // Reference spring: stiffness 225, damping coefficient 28.2
    // (zeta .94), integrated in round(dt*240)+1 substeps with no
    // offset clamp; settles within .5pt once slower than 60pt/s.
    NSInteger substeps=MAX(1,(NSInteger)llround(dt*240));
    if(substeps>1)substeps+=1;
    CFTimeInterval h=dt/substeps;
    for(NSInteger i=0;i<substeps;i++) {
        v+=(225*(self.glideTarget-x)-28.2*v)*h;
        x+=v*h;
    }
    self.glideVelocity=v;
    self.pages.contentOffset=CGPointMake(x,0);
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if(scrollView==self.dockScroll) { [self dockManualScrollEnded]; return; }
    if(scrollView==self.pages&&!self.glideLink)self.scrollingDeck=NO;
}
// 手动滑动结束：停 2.5 秒再恢复自动滚动，不跟手指抢位置。
- (void)dockManualScrollEnded {
    self.dockAutoUserPaused=NO;
    self.dockAutoPauseUntil=CACurrentMediaTime()+2.5;
    [self updateDockAutoScroll];
}
// 滚动坞自动滚动：图标溢出视口时缓慢来回滚动（到端停 0.8 秒再反向），
// 不溢出/坞隐藏/手动滑动中/减弱动态效果时不滚。
- (void)updateDockAutoScroll {
    CGFloat maxOffset=self.dockScroll?self.dockScroll.contentSize.width-CGRectGetWidth(self.dockScroll.bounds):0;
    // iPhone/iPad 普通布局与新布局都自动滚动（选中变化时先定位到可见区）。
    BOOL shouldRun=self.dockEnabled && self.dock && !self.dock.hidden &&
        self.dockScroll.alpha>0 && maxOffset>1 && !self.dockAutoUserPaused &&
        !self.dockScroll.dragging && !self.dockScroll.decelerating &&
        !self.restoring && !self.transitioning &&
        !UIAccessibilityIsReduceMotionEnabled();
    if(!shouldRun) { [self stopDockAutoScroll]; return; }
    if(self.dockAutoLink) return;
    if(!self.dockAutoDirection) self.dockAutoDirection=1;
    self.dockAutoLastTime=0;
    self.dockAutoLink=[CADisplayLink displayLinkWithTarget:self selector:@selector(dockAutoScrollStep:)];
    self.dockAutoLink.preferredFramesPerSecond=30; // 慢滚不用满帧，省电
    [self.dockAutoLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)stopDockAutoScroll {
    [self.dockAutoLink invalidate];
    self.dockAutoLink=nil;
    self.dockAutoLastTime=0;
}
- (void)dockAutoScrollStep:(CADisplayLink *)link {
    CGFloat maxOffset=self.dockScroll.contentSize.width-CGRectGetWidth(self.dockScroll.bounds);
    if(maxOffset<=1 || self.dock.hidden || self.dockScroll.alpha<=0 ||
       self.dockAutoUserPaused || self.dockScroll.dragging || self.dockScroll.decelerating ||
       self.restoring || self.transitioning) { [self stopDockAutoScroll]; return; }
    CFTimeInterval now=link.timestamp;
    CFTimeInterval dt=self.dockAutoLastTime?now-self.dockAutoLastTime:1.0/30;
    self.dockAutoLastTime=now;
    if(now<self.dockAutoPauseUntil) return; // 到端停顿 / 手动后等待恢复
    dt=MIN(MAX(dt,0),1.0/15);
    CGFloat x=self.dockScroll.contentOffset.x+self.dockAutoDirection*18*dt; // 约 18pt/秒缓慢滚动
    if(x>=maxOffset) { x=maxOffset; self.dockAutoDirection=-1; self.dockAutoPauseUntil=now+.8; }
    else if(x<=0) { x=0; self.dockAutoDirection=1; self.dockAutoPauseUntil=now+.8; }
    self.dockScroll.contentOffset=CGPointMake(x,0);
}
- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    if(scrollView!=self.pages)return;
    if(!self.glideLink)self.scrollingDeck=NO;
    if(self.programmaticPageScroll) {
        // 点坞/点卡跨页选中滚动结束：以最终偏移再同步一次选中态。
        self.programmaticPageScroll=NO;
        [self refreshTopRowSelection];
        [self refreshTopRowPageControl];
        [self updateDeck];
        [self updateLiveGeometry];
    }
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if(self.restoring||self.transitioning)return NO;
    if([gesture isKindOfClass:UIPanGestureRecognizer.class]) { CGPoint velocity=[(UIPanGestureRecognizer *)gesture velocityInView:self.view];return fabs(velocity.y)>fabs(velocity.x)*1.2; }
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if(gesture.view==self.view) { if([touch.view isDescendantOfView:self.dock])return NO;if(self.topRowPageControl&&[touch.view isDescendantOfView:self.topRowPageControl])return NO;for(LCOrbitTaskCard *card in self.cards)if([touch.view isDescendantOfView:card])return NO; }
    return YES;
}
// 新布局统一选中入口：点顶部小卡与点下方坞图标共用同一套切换，
// 顶部卡片选中态（蓝边）、中间大窗口画面、下方坞选中效果
// （描边+放大+横条）在同一个 0.25s 动画里同步切换；选中任务
// 不在当前页时顶部卡片先滚到该页（程序滚动不触发 selectPage
// 覆盖选中项），滚动中 scrollViewDidScroll 逐帧刷新大窗口位置。
- (void)selectTopRowTaskAtIndex:(NSUInteger)index {
    if(!self.topRowPresentation||index>=self.cards.count)return;
    self.selectedIndex=index;
    NSUInteger perPage=MAX((NSUInteger)1,self.cardsPerPage);
    CGFloat targetOffset=self.stride>0?(index/perPage)*self.stride:self.pages.contentOffset.x;
    BOOL pageChanged=fabs(self.pages.contentOffset.x-targetOffset)>.5;
    // 先清旧再上新，且全程关隐式动画：旧写法把 alpha 0/1 切换放进
    // 0.25s UIView 动画，新旧画面交叉淡入淡出同帧重叠串字。
    // 现在同一事务内清掉全部中间画面、摆好新画面几何、最后只显示
    // 新选中；翻页滚动动画与坞选中动画各自保留，不带画面交叉。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for(LCOrbitTaskCard *card in self.cards) {
        card.preview.hidden=YES;
        if(card.placement) {
            [card.placement.view.layer removeAllAnimations];
            card.placement.view.alpha=0;
            card.placement.shadow.alpha=0;
        }
        if(card.staticPoster)card.staticPoster.hidden=YES;
    }
    [self refreshTopRowSelection];
    [self refreshTopRowPageControl];
    [self updateLiveGeometry]; // 新画面先摆到大窗口位置/裁剪
    [self updateDeck];         // 最后只把新选中 alpha 置 1
    [CATransaction commit];
    if(pageChanged) {
        if(UIAccessibilityIsReduceMotionEnabled()) {
            self.pages.contentOffset=CGPointMake(targetOffset,0);
        } else {
            self.programmaticPageScroll=YES;
            [self.pages setContentOffset:CGPointMake(targetOffset,0) animated:YES];
        }
    }
}
- (void)cardTapped:(UITapGestureRecognizer *)tap {
    if(tap.state!=UIGestureRecognizerStateEnded)return;
    LCOrbitTaskCard *card=(id)tap.view;
    if(self.topRowPresentation && card.index!=self.selectedIndex) {
        // 点顶部小卡先选中，中间大窗口切到该任务；再点已选卡才进入。
        [self selectTopRowTaskAtIndex:card.index];
        return;
    }
    [self activateCard:card];
}
- (void)backgroundTapped:(UITapGestureRecognizer *)tap {
    if(tap.state!=UIGestureRecognizerStateEnded)return;
    if(self.topRowPresentation && self.cards.count &&
       CGRectContainsPoint(self.centerFrame,[tap locationInView:self.view])) {
        [self activateCard:self.cards[self.selectedIndex]];
        return;
    }
    [LCOrbitTaskSwitcher dismissAnimatedWithHome];
}
- (void)setDockVisible:(BOOL)visible {
    visible=visible && self.dockEnabled;
    self.dock.transform=visible?CGAffineTransformIdentity:CGAffineTransformMakeTranslation(0,32);
    self.dockGlass.effect=visible?[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]:nil;
    self.dockScroll.alpha=visible?1:0;
    self.emptyLabel.alpha=(visible || !self.dockEnabled)?1:0;
    if(visible) [self updateDockAutoScroll]; else [self stopDockAutoScroll];
}
// 纯计算不落值：展开动画前先算好终点 transform，动画块里只赋值，
- (CGAffineTransform)transformAligningPreviewOfCard:(LCOrbitTaskCard *)card toFrame:(CGRect)frame {
    if(CGRectIsEmpty(frame)||CGRectIsEmpty(card.preview.bounds))return card.transform;
    CGRect target=[self.pages convertRect:frame fromView:self.view];
    CGFloat sx=target.size.width/card.preview.bounds.size.width;
    CGFloat sy=target.size.height/card.preview.bounds.size.height;
    CGFloat x=CGRectGetMidX(target)-card.center.x;
    CGFloat y=CGRectGetMidY(target)-card.center.y-sy*(CGRectGetMidY(card.preview.frame)-CGRectGetMidY(card.bounds));
    return CGAffineTransformMake(sx,0,0,sy,x,y);
}
- (void)alignPreviewOfCard:(LCOrbitTaskCard *)card toFrame:(CGRect)frame {
    card.transform=[self transformAligningPreviewOfCard:card toFrame:frame];
}
- (CGRect)expandedFrameForCard:(LCOrbitTaskCard *)card {
    LCOrbitTaskPlacement *placement=card.placement;
    return placement?[self.view convertRect:placement.originalFrame fromView:placement.parent]:self.view.bounds;
}
- (void)runTransitionWithDuration:(NSTimeInterval)duration damping:(CGFloat)damping velocity:(CGFloat)velocity
                      animations:(void (^)(void))animations completion:(void (^)(void))completion {
    [self stopDeckGlide];
    self.transitioning=YES;
    self.pages.scrollEnabled=NO;
    if(UIAccessibilityIsReduceMotionEnabled()){completion();return;}
    UISpringTimingParameters *timing=[[UISpringTimingParameters alloc] initWithDampingRatio:damping
                                                                         initialVelocity:CGVectorMake(0,velocity)];
    self.transitionAnimator=[[UIViewPropertyAnimator alloc] initWithDuration:duration timingParameters:timing];
    [self.transitionAnimator addAnimations:animations];
    __weak typeof(self) weakSelf=self;
    [self.transitionAnimator addCompletion:^(UIViewAnimatingPosition position){
        LCOrbitTaskOverviewController *owner=weakSelf;
        if(!owner||CurrentOverview!=owner||owner.restoring)return;
        owner.transitionAnimator=nil;
        if(position==UIViewAnimatingPositionEnd)completion();
    }];
    [self.transitionAnimator startAnimation];
}
- (void)closeCard:(LCOrbitTaskCard *)card velocity:(CGFloat)velocity closeInPlace:(BOOL)closeInPlace {
    if(!card||self.restoring||self.transitioning||card.index>=self.tasks.count)return;
    [self finishEntrance];
    [self stopRebound];
    NSUInteger index=card.index;
    CGRect frame=self.topRowPresentation?
        [card convertRect:card.bounds toView:self.view]:
        [card.preview convertRect:card.preview.bounds toView:self.view];
    CGFloat travel=MAX(30,CGRectGetMaxY(frame)+60);
    CGFloat speed=MAX(0,MIN(5,-velocity/travel));
    __weak typeof(self) weakSelf=self;
    [self runTransitionWithDuration:.30 damping:1 velocity:speed animations:^{
        card.transform=CGAffineTransformConcat(card.transform,CGAffineTransformMakeTranslation(0,-travel));
        card.alpha=0;
        card.placement.view.alpha=0;
        if(weakSelf.topRowPresentation && index==weakSelf.selectedIndex)
            weakSelf.centerWindow.alpha=0;
        [weakSelf updateLiveGeometry];
    } completion:^{[weakSelf performTaskAtIndex:index close:YES];}];
}
- (void)expandCard:(LCOrbitTaskCard *)card completion:(void (^)(void))completion {
    [self finishEntrance];
    [self stopRebound];
    // 卡片本身已展开全屏，随后激活不要再播坞的窗口展开效果叠一层。
    if(card.index<self.tasks.count) {
        NSDictionary *task=self.tasks[card.index];
        [LCOrbitMultitask suppressDockSwitchAnimationForBundle:task[@"path"] container:task[@"uuid"]];
    }
    BOOL topRow=self.topRowPresentation;
    LCOrbitTaskPlacement *placement=card.placement;
    // 终点几何全部在动画开始前算好：动画块里不再 convertRect / 遍历
    // 全部卡片重算 live geometry，避免首帧布局重算把标题卡住一瞬。
    CGRect expandedFrame=[self expandedFrameForCard:card];
    CGAffineTransform cardTransform=[self transformAligningPreviewOfCard:card toFrame:expandedFrame];
    CGAffineTransform placementTransform=placement?placement.view.transform:CGAffineTransformIdentity;
    CGPoint placementCenter=placement?placement.view.center:CGPointZero;
    if(topRow&&placement&&placement.parent) {
        CGSize source=placement.view.bounds.size;
        if(source.width>0&&source.height>0&&!CGRectIsEmpty(expandedFrame)) {
            CGRect inParent=[placement.parent convertRect:expandedFrame fromView:self.view];
            placementTransform=CGAffineTransformMakeScale(inParent.size.width/source.width,
                                                          inParent.size.height/source.height);
            placementCenter=CGPointMake(CGRectGetMidX(inParent),CGRectGetMidY(inParent));
        }
    }
    CGRect posterFrame=card.staticPoster?card.staticPoster.frame:CGRectZero;
    CGRect centerIconFrame=card.centerIcon?card.centerIcon.frame:CGRectZero;
    CGFloat centerIconRadius=card.centerIcon?card.centerIcon.layer.cornerRadius:0;
    if(topRow&&card.staticPoster&&card.staticPoster.superview&&!CGRectIsEmpty(expandedFrame)) {
        posterFrame=[card.staticPoster.superview convertRect:expandedFrame fromView:self.view];
        if(card.centerIcon) {
            centerIconFrame=(CGRect){CGPointZero,posterFrame.size};
            centerIconRadius=0;
        }
    }
    if(topRow) {
        // 全屏后阴影不可见，先关掉，省掉展开时 shadowPath 重建。
        placement.shadow.alpha=0;
        // 标题/图标/小卡底板先 0.12s 快速淡出，不跟弹簧一起被 transform
        // 缩放拖着走（文字栅格缩放重绘就是卡字一瞬的主因）；淡完直接
        // hidden 摘掉图层，展开后半程只剩大窗口本身在动。
        void (^fadeChrome)(void)=^{
            for(LCOrbitTaskCard *other in self.cards) {
                other.icon.alpha=0;
                other.name.alpha=0;
                if(other==card)continue;
                other.alpha=0;
                other.placement.view.alpha=0;
                if(other.staticPoster)other.staticPoster.alpha=0;
            }
            card.tile.alpha=0;
            card.topPreview.alpha=0;
        };
        if(UIAccessibilityIsReduceMotionEnabled())fadeChrome();
        else [UIView animateWithDuration:.12 delay:0
                                 options:UIViewAnimationOptionCurveEaseOut|UIViewAnimationOptionBeginFromCurrentState
                              animations:fadeChrome
                              completion:^(BOOL finished){
                                  if(!finished)return;
                                  card.name.hidden=YES;card.icon.hidden=YES;card.tile.hidden=YES;
                                  card.topPreview.hidden=YES;
                              }];
    }
    // 新布局 .30s 临界阻尼：无过冲、无长尾，标题淡出后大窗口一口气
    // 到位；其他布局保持原 .34/.92 不变。
    [self runTransitionWithDuration:topRow?.30:.34 damping:topRow?1:.92 velocity:0 animations:^{
        if(topRow) {
            // 模糊只淡 alpha（合成器活），不在首帧拆 effect 触发整屏
            // 模糊重算；坞同理只动 alpha/transform，不拆玻璃 effect。
            self.backdrop.alpha=0;
            self.centerWindow.alpha=0;
            self.dock.alpha=0;
            self.dock.transform=CGAffineTransformMakeTranslation(0,32);
        } else {
            self.backdrop.effect=nil;
            self.centerWindow.alpha=0;
            [self setDockVisible:NO];
            for(LCOrbitTaskCard *other in self.cards) {
                other.icon.alpha=0;
                other.name.alpha=0;
                if(other==card)continue;
                other.alpha=0;
                other.placement.view.alpha=0;
            }
            card.tile.alpha=0;
            card.topPreview.alpha=0;
        }
        card.alpha=1;
        card.preview.hidden=NO;
        card.placement.view.alpha=1;
        card.preview.alpha=card.placement?0:1;
        card.transform=cardTransform;
        if(topRow) {
            if(placement) {
                placement.view.transform=placementTransform;
                placement.view.center=placementCenter;
                // aspectFill 裁剪同步展开到整个画面，不突然露出溢出部分。
                CAShapeLayer *mask=[placement.view.layer.mask isKindOfClass:CAShapeLayer.class]?
                    (CAShapeLayer *)placement.view.layer.mask:nil;
                if(mask) {
                    CGPathRef path=[UIBezierPath bezierPathWithRoundedRect:placement.view.bounds
                                                              cornerRadius:placement.cornerRadius].CGPath;
                    if(mask.path&&!CGPathEqualToPath(mask.path,path)) {
                        CABasicAnimation *anim=[CABasicAnimation animationWithKeyPath:@"path"];
                        anim.fromValue=(__bridge id)mask.path;
                        anim.toValue=(__bridge id)path;
                        anim.duration=.30;
                        [mask addAnimation:anim forKey:@"task.center.crop"];
                    }
                    mask.frame=placement.view.bounds;
                    mask.path=path;
                }
            }
            if(card.staticPoster) {
                card.staticPoster.frame=posterFrame;
                card.staticPoster.alpha=card.placement?0:1;
                card.staticPoster.hidden=NO;
                if(card.centerIcon){card.centerIcon.frame=centerIconFrame;card.centerIcon.layer.cornerRadius=centerIconRadius;}
            }
        } else {
            [self updateLiveGeometry];
        }
        // Icon-only posters live in the host layer and must expand with the
        // card instead of remaining a rounded tile during task activation.
        if(card.staticPoster)card.staticPoster.layer.cornerRadius=0;
        if(card.placement)card.placement.view.layer.cornerRadius=card.placement.cornerRadius;
    } completion:completion];
}
- (void)dockAppTapped:(LCOrbitTaskDockButton *)button {
    if(self.restoring||self.transitioning||button.tag<0||(NSUInteger)button.tag>=self.apps.count)return;
    NSDictionary *app=self.apps[button.tag];
    if(self.topRowPresentation) {
        // 新布局：点坞图标先选中对应任务，顶部卡片选中态+中间
        // 大窗口+坞选中效果同步切换（与点小卡同一动画）；再点
        // 已选中图标才进入该 App。坞里没有对应任务（未运行）
        // 时走下方原启动逻辑。
        for(LCOrbitTaskCard *card in self.cards) {
            if(!SameGuest(app,self.tasks[card.index]))continue;
            if(card.index!=self.selectedIndex)[self selectTopRowTaskAtIndex:card.index];
            else [self activateCard:card];
            return;
        }
    }
    void(^handler)(NSDictionary *)=self.launchHandler;
    void (^complete)(void)=^{
        [LCOrbitTaskSwitcher dismiss];
        if(handler)handler(app);
    };
    [self finishEntrance];
    [self stopRebound];
    [button layoutIfNeeded];
    CGRect sourceFrame=[button.artwork convertRect:button.artwork.bounds toView:self.view];
    for(LCOrbitTaskCard *card in self.cards) {
        NSDictionary *task=self.tasks[card.index];
        if(SameGuest(app,task)) {
            CGRect preview=[card.preview convertRect:card.preview.bounds toView:self.view];
            if(!CGRectIntersectsRect(preview,self.view.bounds)){
                [self alignPreviewOfCard:card toFrame:sourceFrame];
                [self updateLiveGeometry];
            }
            [self expandCard:card completion:complete];
            return;
        }
    }
    // 点开直接启动：不播图标放大/展开动画，不盖过渡层。
    complete();
}
- (BOOL)accessibilityPerformEscape { [LCOrbitTaskSwitcher dismiss];return YES; }
- (void)stopRebound {
    if(!self.reboundAnimator)return;
    [self.reboundAnimator stopAnimation:YES];
    self.reboundAnimator=nil;
    LCOrbitTaskCard *card=self.reboundingCard;
    self.reboundingCard=nil;
    card.transform=card.restingTransform;
    [self updateLiveGeometry];
}
- (void)cardPanned:(UIPanGestureRecognizer *)pan {
    LCOrbitTaskCard *card=(id)pan.view;
    if(![card isKindOfClass:LCOrbitTaskCard.class]||self.restoring||self.transitioning)return;
    CGPoint translation=[pan translationInView:self.view],velocity=[pan velocityInView:self.view];
    if(pan.state==UIGestureRecognizerStateBegan) {
        if(fabs(velocity.y)<=fabs(velocity.x)*1.2)return;
        [self finishEntrance];
        CALayer *visible=self.reboundingCard==card?card.layer.presentationLayer:nil;
        CGFloat offset=visible?visible.affineTransform.ty-card.restingTransform.ty:0;
        [self stopRebound];
        self.draggingCard=card;
        self.dragStartOffset=offset;
        [self updateDeck];
    }
    if(self.draggingCard!=card)return;
    if(pan.state==UIGestureRecognizerStateBegan||pan.state==UIGestureRecognizerStateChanged||pan.state==UIGestureRecognizerStateEnded) {
        CGFloat y=translation.y+self.dragStartOffset;
        CGFloat dragHeight=self.topRowPresentation?card.bounds.size.height:card.preview.bounds.size.height;
        if(y>0)y=.25*y/(1+y/MAX(1,dragHeight));
        card.transform=CGAffineTransformConcat(card.restingTransform,CGAffineTransformMakeTranslation(0,y));
        [self updateLiveGeometry];
    }
    if(pan.state!=UIGestureRecognizerStateEnded&&pan.state!=UIGestureRecognizerStateCancelled&&pan.state!=UIGestureRecognizerStateFailed)return;
    self.draggingCard=nil;
    CGFloat projected=translation.y+self.dragStartOffset+.12*MAX(-2200,MIN(1400,velocity.y));
    BOOL upward=translation.y< -8&&fabs(translation.y)>fabs(translation.x)*1.12;
    CGFloat closeHeight=self.topRowPresentation?card.bounds.size.height:card.preview.bounds.size.height;
    if(pan.state==UIGestureRecognizerStateEnded&&upward&&projected< -closeHeight*.23) {
        [self closeCard:card velocity:velocity.y];
        return;
    }

    CGFloat offset=card.transform.ty-card.restingTransform.ty;
    if(UIAccessibilityIsReduceMotionEnabled()||fabs(offset)<.5) {
        card.transform=card.restingTransform;
        [self updateDeck];[self updateLiveGeometry];
        return;
    }
    CGFloat springVelocity=pan.state==UIGestureRecognizerStateEnded?MAX(-4,MIN(4,velocity.y/-offset)):0;
    UISpringTimingParameters *timing=[[UISpringTimingParameters alloc] initWithDampingRatio:.84
                                                                         initialVelocity:CGVectorMake(0,springVelocity)];
    self.reboundingCard=card;
    self.reboundAnimator=[[UIViewPropertyAnimator alloc] initWithDuration:.32 timingParameters:timing];
    __weak typeof(self) weakSelf=self;
    [self.reboundAnimator addAnimations:^{ card.transform=card.restingTransform;[weakSelf updateLiveGeometry]; }];
    [self.reboundAnimator addCompletion:^(UIViewAnimatingPosition position){
        LCOrbitTaskOverviewController *owner=weakSelf;
        owner.reboundAnimator=nil;owner.reboundingCard=nil;
        [owner updateDeck];[owner updateLiveGeometry];
    }];
    [self.reboundAnimator startAnimation];
}
- (void)activateCard:(LCOrbitTaskCard *)card {
    if(!card||self.restoring||self.transitioning||card.index>=self.tasks.count)return;
    NSUInteger index=card.index;
    __weak typeof(self) weakSelf=self;
    [self expandCard:card completion:^{[weakSelf performTaskAtIndex:index close:NO];}];
}
- (void)closeCard:(LCOrbitTaskCard *)card { [self closeCard:card velocity:0]; }
- (void)closeCard:(LCOrbitTaskCard *)card velocity:(CGFloat)velocity {
    [self closeCard:card velocity:velocity closeInPlace:YES];
}
- (void)performTaskAtIndex:(NSUInteger)index close:(BOOL)close {
    NSDictionary *task=self.tasks[index];
    UIWindowScene *scene=self.hostScene;
    NSError *error=nil;
    if(close) {
        LCOrbitTaskCard *card=self.cards[index];
        LCOrbitTaskPlacement *placement=card.placement;
        NSMutableDictionary *frames=[NSMutableDictionary dictionary];
        for(LCOrbitTaskCard *other in self.cards) if(other!=card)
            frames[self.tasks[other.index][@"token"]]=[NSValue valueWithCGRect:
                [other.preview convertRect:other.preview.bounds toView:self.view]];

        // Exit callbacks can run synchronously. Release only this preview
        // before closing so a callback cannot dismiss the surviving deck.
        if(placement) [self.placements removeObjectIdenticalTo:placement];
        BOOL success=[LCOrbitMultitask closeTaskFromOverview:task error:&error];
        self.transitioning=NO;
        self.pages.scrollEnabled=YES;
        if(success) {
            if(placement) {
                placement.hidden=YES;
                [placement restore];
                [placement restoreConstraints];
            }
            [self removeClosedTaskWithToken:task[@"token"]];
            // 关掉最后一个运行任务就回 LC 列表收起切换器：旧版还要求
            // 坞应用列表为空才回家，坞里永远有应用，于是关完 app
            // 回到列表坞的列表还展开着。还有其他任务时留在切换器。
            if(!self.cards.count) {
                [LCOrbitTaskSwitcher dismissAnimatedWithHome];
                return;
            }
            if(!UIAccessibilityIsReduceMotionEnabled()) [self animateReflowFromFrames:frames];
            return;
        }
        if(placement) [self.placements addObject:placement];
        if(self.topRowPresentation)self.centerWindow.alpha=self.cards.count?1:0;
        card.alpha=1;
        placement.view.alpha=1;
        [self updateDeck];
        [self updateLiveGeometry];
    } else {
        BOOL success=[LCOrbitMultitask activateTask:task error:&error];
        if(success)return;
        [LCOrbitTaskSwitcher dismiss];
    }
    NSString *message=error.localizedDescription?:@"此任务已结束或发生变化。";
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,message);
    UIViewController *presenter=CurrentOverview?:scene.keyWindow.rootViewController;
    LCATGlassAlertController *alert=[LCATGlassAlertController alertControllerWithTitle:@"无法操作此 App" message:message preferredStyle:LCATGlassAlertStyleAlert];
    [alert addAction:[LCATGlassAlertAction actionWithTitle:@"好" style:LCATGlassAlertActionStyleDefault handler:nil]];
    [presenter presentViewController:alert animated:NO completion:nil];
}

- (void)restorePlacementsForClose {
    NSArray *ordered=[self.placements copy];
    for(LCOrbitTaskPlacement *placement in ordered) [placement restore];
    for(LCOrbitTaskPlacement *placement in ordered) [placement restoreConstraints];
}

- (void)removeClosedTaskWithToken:(NSString *)token {
    NSUInteger index=NSNotFound;
    for(NSUInteger candidate=0;candidate<self.tasks.count;candidate++)
        if([self.tasks[candidate][@"token"] isEqual:token]){index=candidate;break;}
    if(index==NSNotFound)return;

    UIViewController *retiring=self.tasks[index][@"window"];
    if(!retiring.view.hidden)retiring.view.hidden=YES;
    for(LCOrbitTaskCard *card in self.cards)if(card.placement.controller==retiring)card.placement.view.alpha=0;

    NSMutableArray *tasks=[self.tasks mutableCopy];
    [tasks removeObjectAtIndex:index];
    NSMutableArray *cards=[self.cards mutableCopy];
    LCOrbitTaskCard *closed=cards[index];
    [cards removeObjectAtIndex:index];
    [closed.staticPoster removeFromSuperview];
    [closed removeFromSuperview];

    self.tasks=tasks;
    self.cards=cards;
    for(NSUInteger cardIndex=0;cardIndex<cards.count;cardIndex++)((LCOrbitTaskCard *)cards[cardIndex]).index=cardIndex;
    if(index<self.selectedIndex) self.selectedIndex--;
    if(self.selectedIndex>=cards.count)self.selectedIndex=cards.count?cards.count-1:0;

    if(!cards.count) {
        if(!self.emptyLabel) {
            UILabel *empty=[UILabel new];empty.accessibilityIdentifier=@"orbit.task.empty";empty.text=@"没有正在运行的 App";empty.textAlignment=NSTextAlignmentCenter;empty.font=[UIFont systemFontOfSize:15 weight:UIFontWeightMedium];empty.textColor=[UIColor.whiteColor colorWithAlphaComponent:.82];[self.view addSubview:empty];self.emptyLabel=empty;
        }
        self.laidOutBounds=CGRectNull;
        self.pages.alpha=0;
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
        return;
    }

    self.laidOutBounds=CGRectNull;
    self.selectedIndex=MIN(self.selectedIndex,cards.count-1);
    self.pages.alpha=1;
    [self.view setNeedsLayout];
    [self.view layoutIfNeeded];
    [self updateDeck];
    [self updateLiveGeometry];
}

- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator { [LCOrbitTaskSwitcher dismiss];[super viewWillTransitionToSize:size withTransitionCoordinator:coordinator]; }
- (void)applicationChanged:(NSNotification *)notification {
    UIViewController *exitedWindow=notification.userInfo[@"exitedWindow"];
    if(exitedWindow&&![LCOrbitTaskSwitcher isPresentingWindow:exitedWindow])return;
    [LCOrbitTaskSwitcher dismiss];
}
- (void)animateEntrance {
    if(UIAccessibilityIsReduceMotionEnabled())return;
    LCOrbitTaskCard *card=self.cards.count?self.cards[self.selectedIndex]:nil;
    BOOL fromApp=card.placement&&!card.placement.hidden&&[self.tasks[self.selectedIndex][@"active"] boolValue];
    self.backdrop.effect=nil;
    self.centerWindow.alpha=0;
    [self setDockVisible:NO];
    for(LCOrbitTaskCard *other in self.cards) {
        other.alpha=0;
        other.placement.view.alpha=other==card&&fromApp?1:0;
    }
    if(fromApp) {
        [self alignPreviewOfCard:card toFrame:[self expandedFrameForCard:card]];
    } else {
        for(LCOrbitTaskCard *other in self.cards)
            other.transform=CGAffineTransformConcat(CGAffineTransformScale(other.restingTransform,.91,.91),CGAffineTransformMakeTranslation(0,32));
    }
    [self updateLiveGeometry];
    if(fromApp)card.placement.view.layer.cornerRadius=card.placement.cornerRadius;
    __weak typeof(self) weakSelf=self;
    UISpringTimingParameters *timing=[[UISpringTimingParameters alloc] initWithDampingRatio:.91];
    self.entranceAnimator=[[UIViewPropertyAnimator alloc] initWithDuration:.38 timingParameters:timing];
    [self.entranceAnimator addAnimations:^{
        LCOrbitTaskOverviewController *owner=weakSelf;
        owner.backdrop.effect=[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark];
        owner.centerWindow.alpha=owner.cards.count?1:0;
        [owner setDockVisible:YES];
        [owner updateDeck];
        for(LCOrbitTaskCard *other in owner.cards)
            other.placement.view.alpha=(!owner.topRowPresentation||other.index==owner.selectedIndex)?1:0;
        [owner updateLiveGeometry];
        // Stagger the visible cards only; the rest of the live scenes
        // should not receive three offscreen CA animations each.
        NSUInteger step=0;
        NSUInteger currentPage=owner.selectedIndex/MAX((NSUInteger)1,owner.cardsPerPage);
        for(LCOrbitTaskCard *other in owner.cards) {
            NSUInteger page=other.index/MAX((NSUInteger)1,owner.cardsPerPage);
            if(page>currentPage+1 || (currentPage>0 && page+1<currentPage))continue;
            TaskFadeInLayer(other.layer,.045*step);
            TaskFadeInLayer(other.placement.view.layer,.045*step);
            TaskFadeInLayer(other.placement.shadow.layer,.045*step);
            TaskFadeInLayer(other.staticPoster.layer,.045*step);
            step++;
        }
        NSUInteger buttonStep=0;
        CGRect visibleDock=CGRectMake(owner.dockScroll.contentOffset.x,0,
                                      owner.dockScroll.bounds.size.width,
                                      owner.dockScroll.bounds.size.height);
        for(UIView *button in owner.dockScroll.subviews)
            if(CGRectIntersectsRect(button.frame,visibleDock))
                TaskFadeInLayer(button.layer,.03*buttonStep++);
    }];
    [self.entranceAnimator addCompletion:^(UIViewAnimatingPosition position){weakSelf.entranceAnimator=nil;}];
    [self.entranceAnimator startAnimation];
}
- (void)animateReflowFromFrames:(NSDictionary<NSString *,NSValue *> *)frames {
    if(self.topRowPresentation)return;
    if(!frames.count||!self.cards.count)return;
    BOOL moved=NO;
    for(LCOrbitTaskCard *card in self.cards) {
        NSValue *previous=frames[self.tasks[card.index][@"token"]];
        if(!previous)continue;
        CGRect current=[card.preview convertRect:card.preview.bounds toView:self.view];
        if(CGRectEqualToRect(current,previous.CGRectValue))continue;
        [self alignPreviewOfCard:card toFrame:previous.CGRectValue];
        moved=YES;
    }
    if(!moved)return;
    [self updateLiveGeometry];
    UISpringTimingParameters *timing=[[UISpringTimingParameters alloc] initWithDampingRatio:.88];
    self.entranceAnimator=[[UIViewPropertyAnimator alloc] initWithDuration:.28 timingParameters:timing];
    __weak typeof(self) weakSelf=self;
    [self.entranceAnimator addAnimations:^{[weakSelf updateDeck];[weakSelf updateLiveGeometry];}];
    [self.entranceAnimator addCompletion:^(UIViewAnimatingPosition position){weakSelf.entranceAnimator=nil;}];
    [self.entranceAnimator startAnimation];
}
- (void)finishEntrance {
    UIViewPropertyAnimator *animator=self.entranceAnimator;
    if(animator.state==UIViewAnimatingStateActive) {
        [animator stopAnimation:NO];
        [animator finishAnimationAtPosition:UIViewAnimatingPositionEnd];
    }
}
- (void)animateDismissWithCompletion:(void (^)(void))completion {
    if(self.restoring||self.transitioning)return;
    [self finishEntrance];
    [self stopRebound];
    [self stopDeckGlide];
    [self runTransitionWithDuration:.28 damping:1 velocity:0 animations:^{
        self.backdrop.effect=nil;
        self.centerWindow.alpha=0;
        [self setDockVisible:NO];
        self.pages.alpha=0;
        for(LCOrbitTaskCard *card in self.cards) {
            [card.layer removeAnimationForKey:@"task.stagger.in"];
            [card.staticPoster.layer removeAnimationForKey:@"task.stagger.in"];
            card.transform=CGAffineTransformConcat(CGAffineTransformScale(card.restingTransform,.86,.86),CGAffineTransformMakeTranslation(0,46));
            card.placement.view.alpha=0;
            // pages.alpha alone cannot fade sibling views in the host.
            // UpdateLiveGeometry derives their opacity from preview.alpha.
            if(card.staticPoster)card.preview.alpha=0;
        }
        [self updateLiveGeometry];
    } completion:completion];
}
- (void)validateTasks:(CADisplayLink *)link {
    // 展开/关闭动画期间跳过 1Hz 任务校验，避免重查询落在动画帧上卡一瞬。
    if(self.restoring||self.transitioning||link.timestamp-self.lastValidation<.8)return;self.lastValidation=link.timestamp;
    [self updateDockAutoScroll]; // 兜底：入场动画等时机错过启动时，1Hz 校验顺带补启
    if(![LCOrbitMultitask usesAdaptiveSwitcher]||[LCOrbitMultitask usesNativeTaskWindows]||![LCOrbitMultitask isManagingWindows]||!CGRectEqualToRect(self.hostScene.coordinateSpace.bounds,self.sceneBounds)){[LCOrbitTaskSwitcher dismiss];return;}
    NSArray *running=self.apps?[LCOrbitMultitask runningTasksForApps:self.apps]:[LCOrbitMultitask runningTasks];
    for(NSDictionary *task in self.tasks) { BOOL exists=NO;for(NSDictionary *current in running)if([current[@"token"] isEqual:task[@"token"]]&&current[@"window"]==task[@"window"])exists=YES;if(!exists){[LCOrbitTaskSwitcher dismiss];return;} }
    for(LCOrbitTaskPlacement *placement in self.placements) {
        if(TaskUsesPiP(placement.controller)||placement.view.superview!=placement.parent){[LCOrbitTaskSwitcher dismiss];return;}
        [placement suppressLayerInput];
    }
}
- (void)stopAndRestore {
    if(self.restoring)return;self.restoring=YES;[self stopDockAutoScroll];[self.displayLink invalidate];[self.glideLink invalidate];self.glideLink=nil;self.displayLink=nil;[NSNotificationCenter.defaultCenter removeObserver:self];
    [self.entranceAnimator stopAnimation:YES];self.entranceAnimator=nil;
    [self.transitionAnimator stopAnimation:YES];self.transitionAnimator=nil;
    [self.reboundAnimator stopAnimation:YES];self.reboundAnimator=nil;
    [self.backdrop removeFromSuperview];self.backdrop=nil;
    [self.centerWindow removeFromSuperview];self.centerWindow=nil;
    // The static posters are temporary host-surface siblings, not Guest views.
    // Remove them before restoring any real windows or their constraints.
    for(LCOrbitTaskCard *card in self.cards) {
        [card.staticPoster removeFromSuperview];
        card.staticPoster=nil;
        // 克隆的远程层（同 contextId 的 CALayerHost）必须在恢复真实
        // 窗口前先拆掉：切换器关闭后克隆还挂在卡片上，之后从 App
        // 列表点进软件时同一远程场景被两处托管，可能闪退。
        [card.topPreview removeFromSuperview];
        card.topPreview=nil;
    }
    NSArray *ordered=[self.placements copy];
    [self restorePlacementsForClose];
    for(LCOrbitTaskPlacement *placement in ordered)if(placement.firstResponder && !placement.hidden) [placement.firstResponder becomeFirstResponder];
    // Keep every task guarded until visibility and input have been restored.
    [self.placements removeAllObjects];
}
- (void)dealloc { [self.dockAutoLink invalidate];[self.displayLink invalidate];[self.glideLink invalidate];self.glideLink=nil;[NSNotificationCenter.defaultCenter removeObserver:self]; }
@end

@implementation LCOrbitTaskSwitcher
+ (BOOL)presentInScene:(UIWindowScene *)scene apps:(NSArray<NSDictionary *> *)apps dockIconSize:(CGFloat)size
          iconProvider:(LCOrbitTaskDockIconProvider)provider launchHandler:(void (^)(NSDictionary *))handler error:(NSError **)error {
    return [self presentInScene:scene apps:apps dockIconSize:size iconProvider:provider launchHandler:handler
                     focusToken:nil excludedToken:nil restoredDock:NO error:error];
}
+ (BOOL)presentInScene:(UIWindowScene *)scene apps:(NSArray *)apps dockIconSize:(CGFloat)size
          iconProvider:(LCOrbitTaskDockIconProvider)provider launchHandler:(void (^)(NSDictionary *))handler
           focusToken:(NSString *)focusToken excludedToken:(NSString *)excludedToken
          restoredDock:(BOOL)restoredDock error:(NSError **)error {
    if(!NSThread.isMainThread||!scene||scene.activationState!=UISceneActivationStateForegroundActive||![LCOrbitMultitask usesAdaptiveSwitcher]||[LCOrbitMultitask usesNativeTaskWindows]||![LCOrbitMultitask isManagingWindows]) {
        if(error)*error=[NSError errorWithDomain:@"LCOrbitTaskSwitcher" code:1 userInfo:@{NSLocalizedDescriptionKey:@"请在当前 LC 窗口启用原生自适应多任务后打开任务切换。"}];return NO;
    }
    [self dismiss];NSMutableArray *tasks=[NSMutableArray array];
    for(NSDictionary *task in (apps?[LCOrbitMultitask runningTasksForApps:apps]:[LCOrbitMultitask runningTasks])) {
        UIViewController *controller=task[@"window"];
        if([task[@"native"] boolValue]||![controller isKindOfClass:UIViewController.class]||![task[@"token"] isKindOfClass:NSString.class])continue;
        if([task[@"token"] isEqual:excludedToken])continue;
        if(controller.isViewLoaded&&controller.view.superview&&controller.view.window.windowScene==scene)[tasks addObject:task];
    }
    if(!tasks.count&&!apps.count){[LCOrbitMultitask showHome];return YES;}
    BOOL activePreviewOnly=NO;
    UIViewController *liveWindow=[LCOrbitMultitask activeWindow];
    BOOL isTracked=NO;
    for(NSDictionary *task in tasks)if(task[@"window"]==liveWindow){isTracked=YES;break;}
    if(!isTracked) {
        liveWindow=nil;
        for(NSDictionary *task in tasks)if([task[@"active"] boolValue]){liveWindow=task[@"window"];break;}
    }
    NSMutableArray *placements=[NSMutableArray array];
    for(NSDictionary *task in tasks)if(!TaskUsesPiP(task[@"window"]) &&
            (!activePreviewOnly || task[@"window"]==liveWindow)) {
        LCOrbitTaskPlacement *placement=[[LCOrbitTaskPlacement alloc] initWithController:task[@"window"]];
        [placements addObject:placement];
    }
    LCOrbitTaskOverviewController *controller=[LCOrbitTaskOverviewController new];controller.hostScene=scene;controller.tasks=tasks;controller.apps=[apps copy];controller.launchHandler=handler;controller.placements=placements;controller.sceneBounds=scene.coordinateSpace.bounds;
    controller.gridPresentation=[LCOrbitMultitask taskSwitcherPresentation]==1;
    controller.topRowPresentation=[LCOrbitMultitask taskSwitcherPresentation]==2;
    controller.activePreviewOnly=activePreviewOnly;
    controller.dockEnabled=controller.topRowPresentation||TaskShowDock();
    controller.initialDockVisible=(restoredDock||controller.topRowPresentation) && controller.dockEnabled;
    controller.dockIconSize=MIN(50,MAX(24,size));
    controller.dockBottomGap=4;
    controller.iconProvider=provider;
    for(NSUInteger index=0;index<tasks.count;index++)if([tasks[index][@"active"] boolValue]){controller.selectedIndex=index;break;}
    if(focusToken)for(NSUInteger index=0;index<tasks.count;index++)if([tasks[index][@"token"] isEqual:focusToken]){controller.selectedIndex=index;break;}
    // Switcher is opening over the current task: pause its playing
    // video. Cancelling/dismissing does not resume; entering a task
    // (card or dock) does, through the activation paths.
    [LCOrbitMultitask pauseActiveGuestVideoForTaskSwitcher];
    CurrentOverview=controller;OverviewWindow=[[UIWindow alloc] initWithWindowScene:scene];OverviewWindow.accessibilityIdentifier=@"orbit.task.overview";OverviewWindow.backgroundColor=UIColor.clearColor;OverviewWindow.opaque=NO;OverviewWindow.windowLevel=UIWindowLevelNormal+80;OverviewWindow.rootViewController=controller;
    [controller installBackdrop];
    OverviewWindow.hidden=NO;[controller.view setNeedsLayout];[controller.view layoutIfNeeded];
    if(!restoredDock&&!focusToken)[controller animateEntrance];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification,controller.cards.count?controller.cards[controller.selectedIndex]:controller.dock);return YES;
}

+ (void)cancelWindowSwitchTransition {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{[self cancelWindowSwitchTransition];});return;}
    WindowSwitchWindow.hidden=YES;WindowSwitchWindow.rootViewController=nil;WindowSwitchWindow=nil;
}
+ (void)playWindowSwitchTransitionInScene:(UIWindowScene *)scene homeward:(BOOL)homeward {
    (void)homeward; // home is the only direction; see header
    if(!NSThread.isMainThread||!scene||UIAccessibilityIsReduceMotionEnabled())return;
    if(scene.activationState!=UISceneActivationStateForegroundActive)return;
    CGRect bounds=scene.coordinateSpace.bounds;
    if(CGRectIsEmpty(bounds))return;
    // Composite only normal-level windows (host/guest), never our bead,
    // dock, switcher or settings overlays.
    NSMutableArray<UIWindow *> *windows=[NSMutableArray array];
    for(UIWindow *window in scene.windows)
        if(!window.hidden&&window.alpha>.01&&window.windowLevel==UIWindowLevelNormal&&
           window!=WindowSwitchWindow)[windows addObject:window];
    if(!windows.count)return;
    [windows sortUsingComparator:^NSComparisonResult(UIWindow *a,UIWindow *b){
        return a.windowLevel<b.windowLevel?NSOrderedAscending:NSOrderedDescending;}];
    UIGraphicsImageRendererFormat *format=[UIGraphicsImageRendererFormat preferredFormat];
    format.opaque=YES;
    UIImage *snapshot=[[[UIGraphicsImageRenderer alloc] initWithBounds:bounds format:format]
        imageWithActions:^(UIGraphicsImageRendererContext *context){
            [UIColor.blackColor setFill];
            UIRectFill(bounds);
            for(UIWindow *window in windows)
                [window drawViewHierarchyInRect:window.bounds afterScreenUpdates:NO];
        }];
    if(!snapshot)return;
    [self cancelWindowSwitchTransition];
    UIViewController *controller=[UIViewController new];
    controller.view.backgroundColor=UIColor.clearColor;
    controller.view.userInteractionEnabled=NO;
    UIView *backdrop=[[UIView alloc] initWithFrame:bounds];
    backdrop.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:.18];
    backdrop.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [controller.view addSubview:backdrop];
    UIImageView *card=[[UIImageView alloc] initWithImage:snapshot];
    card.frame=bounds;
    card.contentMode=UIViewContentModeScaleToFill;
    card.clipsToBounds=YES;
    card.layer.cornerCurve=kCACornerCurveContinuous;
    card.layer.shadowColor=UIColor.blackColor.CGColor;
    card.layer.shadowOpacity=.35;
    card.layer.shadowRadius=24;
    card.layer.shadowOffset=CGSizeMake(0,8);
    card.layer.shadowPath=[UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:card.layer.cornerRadius].CGPath; // 动画优化：预设阴影路径减掉帧
    [controller.view addSubview:card];
    UIWindow *overlay=[[UIWindow alloc] initWithWindowScene:scene];
    overlay.accessibilityIdentifier=@"orbit.window.switch";
    overlay.backgroundColor=UIColor.clearColor;
    overlay.opaque=NO;
    overlay.userInteractionEnabled=NO;
    overlay.windowLevel=UIWindowLevelNormal+70;
    overlay.rootViewController=controller;
    overlay.hidden=NO;
    WindowSwitchWindow=overlay;
    CGFloat width=CGRectGetWidth(bounds);
    CGAffineTransform shrink=CGAffineTransformMakeScale(.94,.94);
    CGAffineTransform end=CGAffineTransformConcat(shrink,
        CGAffineTransformMakeTranslation(width*.55,0));
    [UIView animateKeyframesWithDuration:.38 delay:0
        options:UIViewKeyframeAnimationOptionCalculationModeCubic animations:^{
        [UIView addKeyframeWithRelativeStartTime:0 relativeDuration:1 animations:^{
            card.transform=end;
            card.layer.cornerRadius=36;
            backdrop.alpha=0;
        }];
        // Hold opacity while shrinking/sliding (video: old window stays
        // solid over the list), then fade out.
        [UIView addKeyframeWithRelativeStartTime:.45 relativeDuration:.55 animations:^{
            card.alpha=0;
        }];
    } completion:^(BOOL finished){
        if(WindowSwitchWindow==overlay)[self cancelWindowSwitchTransition];
    }];
}
+ (void)refreshDockVisibility {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{[self refreshDockVisibility];});return;}
    [CurrentOverview refreshDockVisibility];
}
+ (void)dismiss {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{[self dismiss];});return;}
    LCOrbitTaskOverviewController *controller=CurrentOverview;if(!controller||controller.restoring)return;
    [controller dismissViewControllerAnimated:NO completion:nil];OverviewWindow.hidden=YES;[controller stopAndRestore];OverviewWindow.rootViewController=nil;OverviewWindow=nil;CurrentOverview=nil;
}
+ (void)dismissAnimatedWithHome {
    if(!NSThread.isMainThread){dispatch_async(dispatch_get_main_queue(),^{[self dismissAnimatedWithHome];});return;}
    LCOrbitTaskOverviewController *controller=CurrentOverview;if(!controller){[LCOrbitMultitask showHome];return;}
    [controller animateDismissWithCompletion:^{
        [self dismiss];[LCOrbitMultitask showHome];
    }];
}
+ (BOOL)isPresentingWindow:(UIViewController *)window {
    if(!window)return NO;
    // Icon-only cards are still part of the overview even though they don't
    // borrow the live scene. Preserve task-exit ownership and notifications.
    for(NSDictionary *task in CurrentOverview.tasks)if(task[@"window"]==window)return YES;
    return NO;
}
@end
