// LCATGlassAlert — 插件统一弹窗：背景轻压暗、居中清透原生液态玻璃
// 卡片（长按菜单同款半透明模糊+大圆角+黑字）、标题/正文左对齐、
// 清透玻璃胶囊按钮纵排（原生顶部胶囊同款），圆润系统字体。
// API 与 UIAlertController/UIAlertAction 对齐，调用方只换类名，
// 按钮文案/顺序/回调/输入框行为不变：preferredAction 蓝底白字实心
// 胶囊排第一，destructive 红字，cancel 排最后，长正文卡内滚动。
// 卡/标题/正文/按钮配色随主题「弹窗样式」四选一（液态玻璃默认/
// 深色磨砂/浅色清透/二次元星框），排版与防卡死逻辑不变。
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
// 仅明确等待（下载/导入/签名等）才置 YES 显示转圈且无按钮；
// 默认 NO：无按钮时自动补「好」，不会误当等待卡死。
@property (nonatomic) BOOL showsActivityIndicator;

+ (instancetype)alertControllerWithTitle:(nullable NSString *)title
                                 message:(nullable NSString *)message
                          preferredStyle:(LCATGlassAlertStyle)preferredStyle;
- (void)addAction:(LCATGlassAlertAction *)action;
- (void)addTextFieldWithConfigurationHandler:(void (^ _Nullable)(UITextField *textField))configurationHandler;

// 长内容说明页（更新说明等）：同款居中玻璃卡片，正文可滚动，
// 底部一个玻璃胶囊关闭按钮。doneTitle 为空时用「完成」。
+ (instancetype)notesControllerWithTitle:(nullable NSString *)title
                          attributedText:(nullable NSAttributedString *)attributedText
                               plainText:(nullable NSString *)plainText
                               doneTitle:(nullable NSString *)doneTitle;
@end

NS_ASSUME_NONNULL_END
