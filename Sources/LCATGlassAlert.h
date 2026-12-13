// LCATGlassAlert — 插件统一弹窗（图三样式）：背景压暗、居中深色玻璃
// 卡片（半透明模糊+大圆角）、标题/正文左对齐、胶囊按钮纵排。
// API 与 UIAlertController/UIAlertAction 对齐，调用方只换类名，
// 按钮文案/顺序/回调/输入框行为不变：preferredAction 蓝底白字，
// destructive 红字，cancel 排最后，长正文在卡片内滚动。
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCATGlassAlertStyle) {
    LCATGlassAlertStyleActionSheet = 0,
    LCATGlassAlertStyleAlert = 1,
};
typedef NS_ENUM(NSInteger, LCATGlassAlertActionStyle) {
    LCATGlassAlertActionStyleDefault = 0,
    LCATGlassAlertActionStyleCancel = 1,
    LCATGlassAlertActionStyleDestructive = 2,
};

@class LCATGlassAlertAction;
typedef void (^LCATGlassAlertActionHandler)(LCATGlassAlertAction *action);

@interface LCATGlassAlertAction : NSObject
@property (nonatomic, copy, readonly, nullable) NSString *title;
@property (nonatomic, readonly) LCATGlassAlertActionStyle style;
@property (nonatomic, getter=isEnabled) BOOL enabled;
+ (instancetype)actionWithTitle:(nullable NSString *)title
                          style:(LCATGlassAlertActionStyle)style
                        handler:(nullable LCATGlassAlertActionHandler)handler;
@end

@interface LCATGlassAlertController : UIViewController
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic, copy, nullable) NSString *message;
// 富文本正文（小字脚注等）；设置后优先于 message 显示。
@property (nonatomic, copy, nullable) NSAttributedString *attributedMessage;
@property (nonatomic, readonly) LCATGlassAlertStyle preferredStyle;
@property (nonatomic, readonly) NSArray<LCATGlassAlertAction *> *actions;
@property (nonatomic, readonly, nullable) NSArray<UITextField *> *textFields;
@property (nonatomic, strong, nullable) LCATGlassAlertAction *preferredAction;

+ (instancetype)alertControllerWithTitle:(nullable NSString *)title
                                 message:(nullable NSString *)message
                          preferredStyle:(LCATGlassAlertStyle)preferredStyle;
- (void)addAction:(LCATGlassAlertAction *)action;
- (void)addTextFieldWithConfigurationHandler:(void (^ _Nullable)(UITextField *textField))configurationHandler;

// 长内容说明页（更新说明等）：同款居中玻璃卡片，正文可滚动，
// 底部一个胶囊关闭按钮。doneTitle 为空时用「完成」。
+ (instancetype)notesControllerWithTitle:(nullable NSString *)title
                          attributedText:(nullable NSAttributedString *)attributedText
                               plainText:(nullable NSString *)plainText
                               doneTitle:(nullable NSString *)doneTitle;
@end

NS_ASSUME_NONNULL_END
