#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCATGamepadAction) {
    LCATGamepadActionLeft = 0,
    LCATGamepadActionRight = 1,
    LCATGamepadActionUp = 2,
    LCATGamepadActionDown = 3,
    LCATGamepadActionConfirmA = 4,      // Launch focused game
    LCATGamepadActionDetailX = 5,       // Open Game Detail Sheet
    LCATGamepadActionLayoutY = 6,       // Switch layout mode
    LCATGamepadActionBackB = 7,         // Back / dismiss
    LCATGamepadActionPrevCategoryL1 = 8,// Switch category left
    LCATGamepadActionNextCategoryR1 = 9 // Switch category right
};

// Native GameController.framework navigator for Xbox/PS/Switch/Backbone controllers.
// Automatically unbinds all handlers on suspend/game launch so guest games receive 100% raw input.
@interface LCATGameControllerNavigator : NSObject
@property (nonatomic, copy, nullable) void (^onAction)(LCATGamepadAction action);
@property (nonatomic, copy, nullable) void (^onConnectionChanged)(BOOL connected, NSString * _Nullable controllerName);
@property (nonatomic, readonly) BOOL hasConnectedController;
@property (nonatomic, copy, readonly, nullable) NSString *activeControllerName;

- (void)startListening;
- (void)stopListeningAndUnbindAll;
@end

NS_ASSUME_NONNULL_END
