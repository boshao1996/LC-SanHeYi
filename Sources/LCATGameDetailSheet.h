#import <UIKit/UIKit.h>
#import "LCATHostBridge.h"
#import "LCATThemeModel.h"

NS_ASSUME_NONNULL_BEGIN

// Full-featured Steam / Honkai: Star Rail style Liquid Glass Game Detail Page.
// Shows wide hero cover, smart dominant-color accent, play count & last played time,
// bio, multi-container quick launchers, and one-tap customization/folder/URL utilities.
@interface LCATGameDetailSheetViewController : UIViewController

@property (nonatomic, copy, nullable) void (^onStateChanged)(void);

- (instancetype)initWithAppEntry:(LCATAppEntry *)entry
                      cachedIcon:(nullable UIImage *)icon
                     onLaunchApp:(void (^)(NSString * _Nullable containerUUID, NSNumber * _Nullable forceJIT))onLaunch
                    onEditAppear:(void (^)(void))onEditAppear
                   onQuickRename:(void (^)(void))onQuickRename
                     onQuickIcon:(void (^)(void))onQuickIcon
                  onPickCategory:(void (^)(void))onPickCategory;

@end

NS_ASSUME_NONNULL_END
