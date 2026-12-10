#import <UIKit/UIKit.h>
#import "LCATHostBridge.h"
#import "LCATThemeModel.h"

NS_ASSUME_NONNULL_BEGIN

// Dedicated one-tap JIT Quick Manager sheet launched from the top bar "⚡ JIT" button.
// Allows toggling default JIT (isJITNeeded), configuring JIT launch scripts, and picking
// per-app Tweak Folders for any installed app without switching back to Native List mode.
@interface LCATJITManagerViewController : UITableViewController

@property (nonatomic, copy, nullable) void (^onJITStateChanged)(void);
@property (nonatomic, copy, nullable) void (^onLaunchApp)(LCATAppEntry *entry, NSNumber * _Nullable forceJIT);

- (instancetype)initWithEntries:(NSArray<LCATAppEntry *> *)entries;

@end

NS_ASSUME_NONNULL_END
