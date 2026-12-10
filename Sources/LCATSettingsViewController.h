#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Dedicated "主题美化" settings controller with live interactive preview header,
// real-time updates to the launcher underneath, media/font/audio pickers,
// .lctheme import/export, and Reset to Defaults.
@interface LCATSettingsViewController : UITableViewController
@property (nonatomic, copy, nullable) UIImage * _Nullable (^capturePreviewBlock)(void);
@property (nonatomic, copy, nullable) void (^toggleMascotDragBlock)(BOOL enabled);
@end

NS_ASSUME_NONNULL_END
