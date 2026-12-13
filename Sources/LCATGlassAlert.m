// LCATGlassAlert 实现：见头文件。无主题/宿主依赖，宿主与 guest 内均可呈现。
#import "LCATGlassAlert.h"

@interface LCATGlassAlertAction ()
@property (nonatomic, copy, readwrite, nullable) NSString *title;
@property (nonatomic, readwrite) LCATGlassAlertActionStyle style;
@property (nonatomic, copy, nullable) LCATGlassAlertActionHandler handler;
@end

@implementation LCATGlassAlertAction
+ (instancetype)actionWithTitle:(NSString *)title
                          style:(LCATGlassAlertActionStyle)style
                        handler:(LCATGlassAlertActionHandler)handler {
    LCATGlassAlertAction *action = [[self alloc] init];
    action.title = title;
    action.style = style;
    action.handler = handler;
    action.enabled = YES;
    return action;
}
@end

@interface LCATGlassAlertController () <UITextFieldDelegate>
@property (nonatomic, readwrite) LCATGlassAlertStyle preferredStyle;
@property (nonatomic, strong) NSMutableArray<LCATGlassAlertAction *> *mutableActions;
@property (nonatomic, strong) NSMutableArray<UITextField *> *mutableTextFields;
@property (nonatomic, strong, nullable) NSAttributedString *notesAttributedText;
@property (nonatomic, copy, nullable) NSString *notesPlainText;
@property (nonatomic, copy, nullable) NSString *notesDoneTitle;
@property (nonatomic, strong, nullable) UILabel *messageLabel;
@property (nonatomic, strong, nullable) UIView *cardView;
@property (nonatomic, strong, nullable) NSLayoutConstraint *cardCenterY;
@end

@implementation LCATGlassAlertController

+ (instancetype)alertControllerWithTitle:(NSString *)title
                                 message:(NSString *)message
                          preferredStyle:(LCATGlassAlertStyle)preferredStyle {
    LCATGlassAlertController *controller = [[self alloc] init];
    controller.title = title;
    controller.message = message;
    controller.preferredStyle = preferredStyle;
    return controller;
}

+ (instancetype)notesControllerWithTitle:(NSString *)title
                          attributedText:(NSAttributedString *)attributedText
                               plainText:(NSString *)plainText
                               doneTitle:(NSString *)doneTitle {
    LCATGlassAlertController *controller = [self alertControllerWithTitle:title
                                                                     message:nil
                                                              preferredStyle:LCATGlassAlertStyleAlert];
    controller.notesAttributedText = attributedText;
    controller.notesPlainText = plainText;
    controller.notesDoneTitle = doneTitle;
    return controller;
}

- (instancetype)init {
    if ((self = [super init])) {
        _mutableActions = [NSMutableArray array];
        _mutableTextFields = [NSMutableArray array];
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    }
    return self;
}

- (NSArray<LCATGlassAlertAction *> *)actions { return [self.mutableActions copy]; }
- (NSArray<UITextField *> *)textFields {
    return self.mutableTextFields.count ? [self.mutableTextFields copy] : nil;
}
- (void)addAction:(LCATGlassAlertAction *)action {
    if (action) { [self.mutableActions addObject:action]; }
}
- (void)addTextFieldWithConfigurationHandler:(void (^)(UITextField *))configurationHandler {
    UITextField *field = [[UITextField alloc] init];
    field.borderStyle = UITextBorderStyleNone;
    field.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    field.textColor = UIColor.whiteColor;
    field.tintColor = UIColor.whiteColor;
    field.layer.cornerRadius = 14.0;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.font = [UIFont systemFontOfSize:16.0];
    field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 1)];
    field.leftViewMode = UITextFieldViewModeAlways;
    field.rightView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 1)];
    field.rightViewMode = UITextFieldViewModeAlways;
    field.delegate = self;
    if (configurationHandler) { configurationHandler(field); }
    // 配置回调可能改了外观字段；深色卡片上保证文字可见。
    if (!field.textColor || [field.textColor isEqual:UIColor.labelColor]) {
        field.textColor = UIColor.whiteColor;
    }
    [self.mutableTextFields addObject:field];
}

- (void)setMessage:(NSString *)message {
    _message = [message copy];
    if (self.messageLabel && !self.attributedMessage) {
        self.messageLabel.text = message;
    }
}
- (void)setAttributedMessage:(NSAttributedString *)attributedMessage {
    _attributedMessage = [attributedMessage copy];
    if (self.messageLabel && attributedMessage) {
        self.messageLabel.attributedText = attributedMessage;
    }
}

#pragma mark - 呈现

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(dimTapped:)];
    tap.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:tap];

    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.layer.cornerRadius = 28.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.masksToBounds = YES;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    [self.view addSubview:card];
    self.cardView = card;

    UIVisualEffectView *glass = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark]];
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:glass];
    UIView *tint = [[UIView alloc] init];
    tint.translatesAutoresizingMaskIntoConstraints = NO;
    tint.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    [card addSubview:tint];
    for (UIView *fill in @[glass, tint]) {
        [NSLayoutConstraint activateConstraints:@[
            [fill.leadingAnchor constraintEqualToAnchor:card.leadingAnchor],
            [fill.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
            [fill.topAnchor constraintEqualToAnchor:card.topAnchor],
            [fill.bottomAnchor constraintEqualToAnchor:card.bottomAnchor],
        ]];
    }

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12.0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:stack];

    if (self.title.length) {
        UILabel *titleLabel = [[UILabel alloc] init];
        titleLabel.text = self.title;
        titleLabel.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightSemibold];
        titleLabel.textColor = UIColor.whiteColor;
        titleLabel.numberOfLines = 0;
        titleLabel.textAlignment = NSTextAlignmentLeft;
        [stack addArrangedSubview:titleLabel];
    }

    BOOL isNotes = self.notesAttributedText.length || self.notesPlainText.length;
    if (isNotes) {
        UITextView *textView = [[UITextView alloc] init];
        textView.editable = NO;
        textView.selectable = YES;
        textView.backgroundColor = UIColor.clearColor;
        textView.textColor = [UIColor colorWithWhite:1.0 alpha:0.85];
        textView.font = [UIFont systemFontOfSize:15.0];
        textView.textContainerInset = UIEdgeInsetsZero;
        textView.textContainer.lineFragmentPadding = 0;
        if (self.notesAttributedText.length) {
            NSMutableAttributedString *text = [self.notesAttributedText mutableCopy];
            [text addAttribute:NSForegroundColorAttributeName
                         value:[UIColor colorWithWhite:1.0 alpha:0.88]
                         range:NSMakeRange(0, text.length)];
            textView.attributedText = text;
        } else {
            textView.text = self.notesPlainText;
        }
        [textView.heightAnchor constraintLessThanOrEqualToConstant:420.0].active = YES;
        [textView.heightAnchor constraintGreaterThanOrEqualToConstant:60.0].active = YES;
        [stack addArrangedSubview:textView];
    } else if (self.message.length || self.attributedMessage.length) {
        UILabel *messageLabel = [[UILabel alloc] init];
        messageLabel.numberOfLines = 0;
        messageLabel.textAlignment = NSTextAlignmentLeft;
        messageLabel.font = [UIFont systemFontOfSize:15.0];
        messageLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.78];
        if (self.attributedMessage.length) {
            messageLabel.attributedText = self.attributedMessage;
        } else {
            messageLabel.text = self.message;
        }
        self.messageLabel = messageLabel;
        UIScrollView *scroll = [[UIScrollView alloc] init];
        messageLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [scroll addSubview:messageLabel];
        [NSLayoutConstraint activateConstraints:@[
            [messageLabel.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
            [messageLabel.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
            [messageLabel.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
            [messageLabel.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
            [messageLabel.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
            [scroll.heightAnchor constraintLessThanOrEqualToConstant:300.0],
        ]];
        [stack addArrangedSubview:scroll];
    }

    for (UITextField *field in self.mutableTextFields) {
        field.translatesAutoresizingMaskIntoConstraints = NO;
        [field.heightAnchor constraintEqualToConstant:48.0].active = YES;
        [stack addArrangedSubview:field];
    }

    // 无按钮 = 等待提示（下载/导入/签名中），转圈代替按钮区。
    if (!self.mutableActions.count && !isNotes) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        spinner.color = UIColor.whiteColor;
        [spinner startAnimating];
        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[spinner]];
        row.alignment = UIStackViewAlignmentLeading;
        [stack addArrangedSubview:row];
    }

    UIStackView *buttons = [[UIStackView alloc] init];
    buttons.axis = UILayoutConstraintAxisVertical;
    buttons.spacing = 10.0;
    NSMutableArray<LCATGlassAlertAction *> *ordered = [NSMutableArray array];
    LCATGlassAlertAction *cancel = nil;
    for (LCATGlassAlertAction *action in self.mutableActions) {
        if (action.style == LCATGlassAlertActionStyleCancel && !cancel) {
            cancel = action;
        } else {
            [ordered addObject:action];
        }
    }
    if (cancel) { [ordered addObject:cancel]; }
    if (isNotes) {
        [ordered addObject:[LCATGlassAlertAction
            actionWithTitle:self.notesDoneTitle.length ? self.notesDoneTitle : @"完成"
                      style:LCATGlassAlertActionStyleDefault handler:nil]];
    }
    for (LCATGlassAlertAction *action in ordered) {
        [buttons addArrangedSubview:[self buttonForAction:action]];
    }
    if (ordered.count) {
        UIScrollView *buttonScroll = [[UIScrollView alloc] init];
        buttons.translatesAutoresizingMaskIntoConstraints = NO;
        [buttonScroll addSubview:buttons];
        [NSLayoutConstraint activateConstraints:@[
            [buttons.leadingAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.leadingAnchor],
            [buttons.trailingAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.trailingAnchor],
            [buttons.topAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.topAnchor],
            [buttons.bottomAnchor constraintEqualToAnchor:buttonScroll.contentLayoutGuide.bottomAnchor],
            [buttons.widthAnchor constraintEqualToAnchor:buttonScroll.frameLayoutGuide.widthAnchor],
            [buttonScroll.heightAnchor constraintLessThanOrEqualToConstant:360.0],
        ]];
        [stack addArrangedSubview:buttonScroll];
    }

    CGFloat width = MIN(360.0, UIScreen.mainScreen.bounds.size.width - 40.0);
    self.cardCenterY = [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor];
    [NSLayoutConstraint activateConstraints:@[
        [card.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        self.cardCenterY,
        [card.widthAnchor constraintEqualToConstant:width],
        [card.topAnchor constraintGreaterThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:20.0],
        [card.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-20.0],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:22.0],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-22.0],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:22.0],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-22.0],
    ]];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(keyboardWillChangeFrame:)
                                                 name:UIKeyboardWillChangeFrameNotification
                                               object:nil];
}

- (UIButton *)buttonForAction:(LCATGlassAlertAction *)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    [button setTitle:action.title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:17.0
                                               weight:action == self.preferredAction
                                                   ? UIFontWeightSemibold : UIFontWeightRegular];
    button.titleLabel.numberOfLines = 2;
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    button.contentEdgeInsets = UIEdgeInsetsMake(6, 16, 6, 16);
    button.layer.cornerRadius = 26.0;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    button.enabled = action.enabled;
    if (action == self.preferredAction) {
        button.backgroundColor = UIColor.systemBlueColor;
        [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    } else if (action.style == LCATGlassAlertActionStyleDestructive) {
        button.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.13];
        [button setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
    } else {
        button.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.13];
        [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    }
    [button setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.35] forState:UIControlStateDisabled];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:52.0].active = YES;
    __weak __typeof(self) weakSelf = self;
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *uiAction) {
        [weakSelf finishWithAction:action];
    }] forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)finishWithAction:(LCATGlassAlertAction *)action {
    [self.view endEditing:YES];
    LCATGlassAlertActionHandler handler = action.handler;
    [self dismissViewControllerAnimated:YES completion:^{
        if (handler) { handler(action); }
    }];
}

- (void)dimTapped:(UITapGestureRecognizer *)tap {
    // 与系统一致：actionSheet 点外面 = 取消；alert 不消失。
    if (self.preferredStyle != LCATGlassAlertStyleActionSheet) { return; }
    CGPoint point = [tap locationInView:self.view];
    if (CGRectContainsPoint(self.cardView.frame, point)) { return; }
    for (LCATGlassAlertAction *action in self.mutableActions) {
        if (action.style == LCATGlassAlertActionStyleCancel) {
            [self finishWithAction:action];
            return;
        }
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)keyboardWillChangeFrame:(NSNotification *)note {
    CGRect end = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGFloat overlap = MAX(0.0, CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(end));
    self.cardCenterY.constant = overlap > 0 ? -overlap / 2.0 : 0.0;
    [UIView animateWithDuration:0.25 animations:^{ [self.view layoutIfNeeded]; }];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.cardView.transform = CGAffineTransformMakeScale(0.92, 0.92);
    self.cardView.alpha = 0.0;
    [UIView animateWithDuration:0.28 delay:0
         usingSpringWithDamping:0.86 initialSpringVelocity:0.3
                        options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.cardView.transform = CGAffineTransformIdentity;
        self.cardView.alpha = 1.0;
    } completion:nil];
    if (self.mutableTextFields.count) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.mutableTextFields.firstObject becomeFirstResponder];
        });
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
@end
