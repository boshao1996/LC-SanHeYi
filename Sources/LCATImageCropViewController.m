#import "LCATImageCropViewController.h"
#import <QuartzCore/QuartzCore.h>

@interface LCATImageCropViewController () <UIScrollViewDelegate>
@property (nonatomic, strong) UIImage *sourceImage;
@property (nonatomic, copy) NSString *cropTitle;
@property (nonatomic) LCATCropAspectPreset currentPreset;
@property (nonatomic) CGFloat maxOutputPixels;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIImageView *imageView;
@property (nonatomic, strong) UIView *overlayMaskView;
@property (nonatomic, strong) CAShapeLayer *dimScrimLayer;
@property (nonatomic, strong) CAShapeLayer *cropFrameBorderLayer;
@property (nonatomic, strong) CAShapeLayer *gridLinesLayer;

@property (nonatomic, strong) UIView *topBar;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *cancelButton;
@property (nonatomic, strong) UIButton *resetButton;
@property (nonatomic, strong) UIButton *confirmButton;

@property (nonatomic, strong) UIScrollView *ratioScroll;
@property (nonatomic, strong) UIStackView *ratioStack;
@property (nonatomic, strong) NSArray<UIButton *> *ratioButtons;

@property (nonatomic) CGRect cropRectInView;
@property (nonatomic) CGSize lastLayoutSize;
@property (nonatomic) BOOL didInitialZoom;
@end

@implementation LCATImageCropViewController

+ (UIImage *)normalizeUpright:(UIImage *)img {
    if (!img) return nil;
    if (img.imageOrientation == UIImageOrientationUp) return img;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.scale = img.scale > 0 ? img.scale : 1.0;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:img.size format:fmt];
    return [r imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
        [img drawInRect:CGRectMake(0, 0, img.size.width, img.size.height)];
    }];
}

- (instancetype)initWithImage:(UIImage *)image
                        title:(NSString *)title
                 defaultRatio:(LCATCropAspectPreset)defaultRatio
              maxOutputPixels:(CGFloat)maxOutputPixels {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _sourceImage = [LCATImageCropViewController normalizeUpright:image];
        _cropTitle = [title copy] ?: @"裁剪图片";
        _currentPreset = defaultRatio;
        _maxOutputPixels = maxOutputPixels > 100.0 ? maxOutputPixels : 2400.0;
        self.modalPresentationStyle = UIModalPresentationFullScreen;
    }
    return self;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.05 alpha:1.0];

    self.scrollView = [[UIScrollView alloc] initWithFrame:self.view.bounds];
    self.scrollView.delegate = self;
    self.scrollView.showsHorizontalScrollIndicator = NO;
    self.scrollView.showsVerticalScrollIndicator = NO;
    self.scrollView.bouncesZoom = YES;
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.alwaysBounceHorizontal = YES;
    self.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.scrollView.backgroundColor = UIColor.clearColor;
    [self.view addSubview:self.scrollView];

    self.imageView = [[UIImageView alloc] initWithImage:self.sourceImage];
    self.imageView.contentMode = UIViewContentModeScaleAspectFit;
    CGSize imgSz = self.sourceImage.size;
    if (imgSz.width < 1) imgSz = CGSizeMake(100, 100);
    self.imageView.frame = CGRectMake(0, 0, imgSz.width, imgSz.height);
    self.scrollView.contentSize = imgSz;
    [self.scrollView addSubview:self.imageView];

    UITapGestureRecognizer *dbl = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap)];
    dbl.numberOfTapsRequired = 2;
    [self.scrollView addGestureRecognizer:dbl];

    self.overlayMaskView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.overlayMaskView.userInteractionEnabled = NO;
    self.overlayMaskView.backgroundColor = UIColor.clearColor;
    [self.view addSubview:self.overlayMaskView];

    self.dimScrimLayer = [CAShapeLayer layer];
    self.dimScrimLayer.fillRule = kCAFillRuleEvenOdd;
    self.dimScrimLayer.fillColor = [UIColor colorWithWhite:0.0 alpha:0.62].CGColor;
    [self.overlayMaskView.layer addSublayer:self.dimScrimLayer];

    self.gridLinesLayer = [CAShapeLayer layer];
    self.gridLinesLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    self.gridLinesLayer.fillColor = UIColor.clearColor.CGColor;
    self.gridLinesLayer.lineWidth = 0.5;
    [self.overlayMaskView.layer addSublayer:self.gridLinesLayer];

    self.cropFrameBorderLayer = [CAShapeLayer layer];
    self.cropFrameBorderLayer.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.92].CGColor;
    self.cropFrameBorderLayer.fillColor = UIColor.clearColor.CGColor;
    self.cropFrameBorderLayer.lineWidth = 1.5;
    [self.overlayMaskView.layer addSublayer:self.cropFrameBorderLayer];

    [self buildTopBar];
    [self buildBottomRatioBar];
}

- (void)buildTopBar {
    self.topBar = [UIView new];
    self.topBar.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.78];
    [self.view addSubview:self.topBar];

    self.cancelButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.cancelButton setTitle:@"取消" forState:UIControlStateNormal];
    [self.cancelButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.cancelButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    [self.cancelButton addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:self.cancelButton];

    self.titleLabel = [UILabel new];
    self.titleLabel.text = self.cropTitle;
    self.titleLabel.textColor = UIColor.whiteColor;
    self.titleLabel.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    [self.topBar addSubview:self.titleLabel];

    self.resetButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.resetButton setTitle:@"重置" forState:UIControlStateNormal];
    [self.resetButton setTitleColor:[UIColor colorWithWhite:0.85 alpha:1.0] forState:UIControlStateNormal];
    self.resetButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [self.resetButton addTarget:self action:@selector(resetTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:self.resetButton];

    self.confirmButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.confirmButton setTitle:@"完成" forState:UIControlStateNormal];
    [self.confirmButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.confirmButton.backgroundColor = UIColor.systemBlueColor;
    self.confirmButton.titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
    self.confirmButton.layer.cornerRadius = 14.0;
    self.confirmButton.layer.cornerCurve = kCACornerCurveContinuous;
    [self.confirmButton addTarget:self action:@selector(confirmTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:self.confirmButton];
}

- (void)buildBottomRatioBar {
    self.ratioScroll = [UIScrollView new];
    self.ratioScroll.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.80];
    self.ratioScroll.showsHorizontalScrollIndicator = NO;
    [self.view addSubview:self.ratioScroll];

    self.ratioStack = [UIStackView new];
    self.ratioStack.axis = UILayoutConstraintAxisHorizontal;
    self.ratioStack.spacing = 8.0;
    self.ratioStack.alignment = UIStackViewAlignmentCenter;
    [self.ratioScroll addSubview:self.ratioStack];

    NSArray<NSDictionary *> *items = @[
        @{@"preset": @(LCATCropAspectPresetPortraitScreen), @"title": @"竖屏屏幕"},
        @{@"preset": @(LCATCropAspectPresetLandscapeScreen), @"title": @"横屏屏幕"},
        @{@"preset": @(LCATCropAspectPresetOriginal), @"title": @"原图比例"},
        @{@"preset": @(LCATCropAspectPresetRatio16x9), @"title": @"16:9"},
        @{@"preset": @(LCATCropAspectPresetRatio16x10), @"title": @"16:10"},
        @{@"preset": @(LCATCropAspectPresetRatio4x3), @"title": @"4:3"},
        @{@"preset": @(LCATCropAspectPresetRatio3x4), @"title": @"3:4"},
        @{@"preset": @(LCATCropAspectPresetRatio1x1), @"title": @"1:1"}
    ];
    NSMutableArray<UIButton *> *btns = [NSMutableArray array];
    for (NSDictionary *it in items) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = [it[@"preset"] integerValue];
        [btn setTitle:[NSString stringWithFormat:@"  %@  ", it[@"title"]] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
        btn.layer.cornerRadius = 14.0;
        btn.layer.cornerCurve = kCACornerCurveContinuous;
        [btn.heightAnchor constraintEqualToConstant:28.0].active = YES;
        [btn addTarget:self action:@selector(ratioButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.ratioStack addArrangedSubview:btn];
        [btns addObject:btn];
    }
    self.ratioButtons = btns;
    [self refreshRatioButtonStyles];
}

- (void)refreshRatioButtonStyles {
    for (UIButton *b in self.ratioButtons) {
        BOOL sel = (b.tag == self.currentPreset);
        b.backgroundColor = sel ? UIColor.systemBlueColor : [UIColor colorWithWhite:1.0 alpha:0.12];
        [b setTitleColor:sel ? UIColor.whiteColor : [UIColor colorWithWhite:0.90 alpha:1.0] forState:UIControlStateNormal];
    }
}

- (CGFloat)aspectRatioValueForPreset:(LCATCropAspectPreset)preset {
    CGRect screen = UIScreen.mainScreen.bounds;
    CGFloat minSide = MAX(1.0, MIN(screen.size.width, screen.size.height));
    CGFloat maxSide = MAX(1.0, MAX(screen.size.width, screen.size.height));
    switch (preset) {
        case LCATCropAspectPresetPortraitScreen: return minSide / maxSide;
        case LCATCropAspectPresetLandscapeScreen: return maxSide / minSide;
        case LCATCropAspectPresetOriginal:
            return self.sourceImage.size.width / MAX(1.0, self.sourceImage.size.height);
        case LCATCropAspectPresetRatio16x9: return 16.0 / 9.0;
        case LCATCropAspectPresetRatio16x10: return 16.0 / 10.0;
        case LCATCropAspectPresetRatio4x3: return 4.0 / 3.0;
        case LCATCropAspectPresetRatio3x4: return 3.0 / 4.0;
        case LCATCropAspectPresetRatio1x1: return 1.0;
    }
    return minSide / maxSide;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    if (CGRectIsEmpty(b)) return;
    UIEdgeInsets safe = self.view.safeAreaInsets;

    CGFloat topH = safe.top + 52.0;
    self.topBar.frame = CGRectMake(0, 0, b.size.width, topH);
    CGFloat rowY = safe.top + 8.0;
    self.cancelButton.frame = CGRectMake(14, rowY, 56, 34);
    self.confirmButton.frame = CGRectMake(b.size.width - 74, rowY + 3, 60, 28);
    self.resetButton.frame = CGRectMake(CGRectGetMinX(self.confirmButton.frame) - 56, rowY, 48, 34);
    self.titleLabel.frame = CGRectMake(74, rowY, MAX(60.0, CGRectGetMinX(self.resetButton.frame) - 78.0), 34);

    CGFloat botH = safe.bottom + 54.0;
    self.ratioScroll.frame = CGRectMake(0, b.size.height - botH, b.size.width, botH);
    CGSize stackFit = [self.ratioStack systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
    CGFloat stackW = MAX(b.size.width - 24.0, stackFit.width);
    self.ratioStack.frame = CGRectMake(12, 12, stackW, 30);
    self.ratioScroll.contentSize = CGSizeMake(stackW + 24.0, 54.0);

    self.scrollView.frame = b;
    self.overlayMaskView.frame = b;

    if (!CGSizeEqualToSize(self.lastLayoutSize, b.size) || !self.didInitialZoom) {
        self.lastLayoutSize = b.size;
        [self updateCropFrameAndZoomReset:!self.didInitialZoom];
        self.didInitialZoom = YES;
    }
}

- (void)updateCropFrameAndZoomReset:(BOOL)resetZoom {
    CGRect b = self.view.bounds;
    CGFloat topLimit = CGRectGetMaxY(self.topBar.frame) + 18.0;
    CGFloat botLimit = CGRectGetMinY(self.ratioScroll.frame) - 18.0;
    CGFloat availW = MAX(80.0, b.size.width - 36.0);
    CGFloat availH = MAX(80.0, botLimit - topLimit);

    CGFloat ratio = MAX(0.25, MIN(4.0, [self aspectRatioValueForPreset:self.currentPreset]));
    CGFloat cropW = availW;
    CGFloat cropH = cropW / ratio;
    if (cropH > availH) {
        cropH = availH;
        cropW = cropH * ratio;
    }
    CGRect cropRect = CGRectMake(floor((b.size.width - cropW) * 0.5),
                                 floor(topLimit + (availH - cropH) * 0.5),
                                 floor(cropW),
                                 floor(cropH));
    self.cropRectInView = cropRect;

    UIBezierPath *outer = [UIBezierPath bezierPathWithRect:b];
    UIBezierPath *hole = [UIBezierPath bezierPathWithRect:cropRect];
    [outer appendPath:hole];
    self.dimScrimLayer.path = outer.CGPath;
    self.cropFrameBorderLayer.path = hole.CGPath;

    UIBezierPath *grid = [UIBezierPath bezierPath];
    for (int i = 1; i <= 2; i++) {
        CGFloat x = cropRect.origin.x + cropRect.size.width * ((CGFloat)i / 3.0);
        [grid moveToPoint:CGPointMake(x, cropRect.origin.y)];
        [grid addLineToPoint:CGPointMake(x, CGRectGetMaxY(cropRect))];
        CGFloat y = cropRect.origin.y + cropRect.size.height * ((CGFloat)i / 3.0);
        [grid moveToPoint:CGPointMake(cropRect.origin.x, y)];
        [grid addLineToPoint:CGPointMake(CGRectGetMaxX(cropRect), y)];
    }
    self.gridLinesLayer.path = grid.CGPath;

    CGSize imgSz = self.sourceImage.size;
    if (imgSz.width < 1 || imgSz.height < 1) return;

    CGFloat minScaleX = cropRect.size.width / imgSz.width;
    CGFloat minScaleY = cropRect.size.height / imgSz.height;
    CGFloat minScale = MAX(minScaleX, minScaleY);
    self.scrollView.minimumZoomScale = minScale;
    self.scrollView.maximumZoomScale = MAX(minScale * 6.0, 4.0);

    // Set contentInset so edges of image align with cropRect edges
    self.scrollView.contentInset = UIEdgeInsetsMake(cropRect.origin.y,
                                                    cropRect.origin.x,
                                                    b.size.height - CGRectGetMaxY(cropRect),
                                                    b.size.width - CGRectGetMaxX(cropRect));

    if (resetZoom || self.scrollView.zoomScale < minScale) {
        self.scrollView.zoomScale = minScale;
        CGFloat scaledW = imgSz.width * minScale;
        CGFloat scaledH = imgSz.height * minScale;
        CGFloat offsetX = (scaledW - cropRect.size.width) * 0.5 - cropRect.origin.x;
        CGFloat offsetY = (scaledH - cropRect.size.height) * 0.5 - cropRect.origin.y;
        self.scrollView.contentOffset = CGPointMake(offsetX, offsetY);
    }
}

- (nullable UIView *)viewForZoomingInScrollView:(UIScrollView *)scrollView {
    return self.imageView;
}

- (void)ratioButtonTapped:(UIButton *)btn {
    self.currentPreset = (LCATCropAspectPreset)btn.tag;
    [self refreshRatioButtonStyles];
    [self updateCropFrameAndZoomReset:YES];
}

- (void)handleDoubleTap {
    [self updateCropFrameAndZoomReset:YES];
}

- (void)resetTapped {
    [self updateCropFrameAndZoomReset:YES];
}

- (void)cancelTapped {
    __weak typeof(self) weakSelf = self;
    [self dismissViewControllerAnimated:YES completion:^{
        if (weakSelf.onCropCancel) weakSelf.onCropCancel();
    }];
}

- (void)confirmTapped {
    UIImage *cropped = [self renderCroppedImage];
    __weak typeof(self) weakSelf = self;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cropped && weakSelf.onCropComplete) {
            weakSelf.onCropComplete(cropped);
        }
    }];
}

- (UIImage *)renderCroppedImage {
    UIImage *img = self.sourceImage;
    if (!img) return nil;

    // Convert cropRectInView into imageView's local point coordinate space (which equals original image.size points)
    CGRect cropInImageCoords = [self.view convertRect:self.cropRectInView toView:self.imageView];
    CGSize imgPtSize = img.size;
    CGRect clamped = CGRectIntersection(cropInImageCoords, CGRectMake(0, 0, imgPtSize.width, imgPtSize.height));
    if (CGRectIsEmpty(clamped) || clamped.size.width < 2.0 || clamped.size.height < 2.0) {
        clamped = CGRectMake(0, 0, imgPtSize.width, imgPtSize.height);
    }

    CGFloat scalePx = img.scale > 0 ? img.scale : 1.0;
    CGFloat targetW = clamped.size.width * scalePx;
    CGFloat targetH = clamped.size.height * scalePx;
    CGFloat maxDim = MAX(targetW, targetH);
    if (maxDim > self.maxOutputPixels) {
        CGFloat s = self.maxOutputPixels / maxDim;
        targetW *= s;
        targetH *= s;
    }
    CGSize outSize = CGSizeMake(MAX(16.0, round(targetW)), MAX(16.0, round(targetH)));

    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.scale = 1.0;
    fmt.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:outSize format:fmt];
    return [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
        CGFloat scaleX = outSize.width / clamped.size.width;
        CGFloat scaleY = outSize.height / clamped.size.height;
        CGRect drawRect = CGRectMake(-clamped.origin.x * scaleX,
                                     -clamped.origin.y * scaleY,
                                     imgPtSize.width * scaleX,
                                     imgPtSize.height * scaleY);
        [img drawInRect:drawRect];
    }];
}

@end
