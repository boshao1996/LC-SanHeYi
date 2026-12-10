#import <UIKit/UIKit.h>
#import "LCATHostBridge.h"
#import "LCATThemeModel.h"

NS_ASSUME_NONNULL_BEGIN

// Dedicated per-game customization screen (custom display name, icon, vertical/horizontal covers,
// detail backdrop, theme color, bio) stored strictly inside LCAnimeTheme plugin storage without
// ever modifying original IPA, Bundle ID, or game save data.
@interface LCATGameDetailEditorViewController : UITableViewController
@property (nonatomic, copy, nullable) void (^onStateChanged)(void);
- (instancetype)initWithAppEntry:(LCATAppEntry *)entry
                  onLaunchAction:(nullable void (^)(NSString * _Nullable containerUUID, NSNumber * _Nullable forceJIT))launchAction;
@end

NS_ASSUME_NONNULL_END
