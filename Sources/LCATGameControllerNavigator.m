#import "LCATGameControllerNavigator.h"
#import "LCATCommon.h"
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>

@interface LCATGameControllerNavigator ()
@property (nonatomic) BOOL listening;
@property (nonatomic) CFTimeInterval lastStickEventTime;
@property (nonatomic, copy, readwrite, nullable) NSString *activeControllerName;
@end

@implementation LCATGameControllerNavigator

- (void)dealloc {
    [self stopListeningAndUnbindAll];
}

- (BOOL)hasConnectedController {
    return GCController.controllers.count > 0;
}

- (void)startListening {
    if (self.listening) {
        [self bindAllConnectedControllers];
        return;
    }
    self.listening = YES;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(controllerDidConnect:) name:GCControllerDidConnectNotification object:nil];
    [nc addObserver:self selector:@selector(controllerDidDisconnect:) name:GCControllerDidDisconnectNotification object:nil];
    [self bindAllConnectedControllers];
    [self notifyConnectionState];
}

- (void)stopListeningAndUnbindAll {
    self.listening = NO;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    for (GCController *c in GCController.controllers) {
        [self unbindController:c];
    }
}

- (void)controllerDidConnect:(NSNotification *)note {
    GCController *c = note.object;
    if ([c isKindOfClass:GCController.class] && self.listening) {
        [self bindController:c];
    }
    [self notifyConnectionState];
}

- (void)controllerDidDisconnect:(NSNotification *)note {
    [self notifyConnectionState];
}

- (void)notifyConnectionState {
    GCController *first = GCController.controllers.firstObject;
    self.activeControllerName = first.vendorName ?: (first ? @"蓝牙手柄" : nil);
    if (self.onConnectionChanged) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.onConnectionChanged) {
                self.onConnectionChanged(first != nil, self.activeControllerName);
            }
        });
    }
}

- (void)bindAllConnectedControllers {
    for (GCController *c in GCController.controllers) {
        [self bindController:c];
    }
}

- (void)emitAction:(LCATGamepadAction)action {
    if (!self.listening || !self.onAction) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.listening && self.onAction) {
            self.onAction(action);
        }
    });
}

- (void)bindController:(GCController *)controller {
    GCExtendedGamepad *pad = controller.extendedGamepad;
    if (!pad) return;
    __weak typeof(self) weakSelf = self;

    pad.dpad.valueChangedHandler = ^(GCControllerDirectionPad *dpad, float xValue, float yValue) {
        if (xValue < -0.5f) [weakSelf emitAction:LCATGamepadActionLeft];
        else if (xValue > 0.5f) [weakSelf emitAction:LCATGamepadActionRight];
        else if (yValue > 0.5f) [weakSelf emitAction:LCATGamepadActionUp];
        else if (yValue < -0.5f) [weakSelf emitAction:LCATGamepadActionDown];
    };

    pad.leftThumbstick.valueChangedHandler = ^(GCControllerDirectionPad *stick, float xValue, float yValue) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        CFTimeInterval now = CACurrentMediaTime();
        if (now - strongSelf.lastStickEventTime < 0.22) return;
        if (fabsf(xValue) > 0.65f) {
            strongSelf.lastStickEventTime = now;
            [strongSelf emitAction:(xValue < 0 ? LCATGamepadActionLeft : LCATGamepadActionRight)];
        } else if (fabsf(yValue) > 0.65f) {
            strongSelf.lastStickEventTime = now;
            [strongSelf emitAction:(yValue > 0 ? LCATGamepadActionUp : LCATGamepadActionDown)];
        }
    };

    pad.buttonA.pressedChangedHandler = ^(GCControllerButtonInput *btn, float val, BOOL pressed) {
        if (pressed) [weakSelf emitAction:LCATGamepadActionConfirmA];
    };
    pad.buttonX.pressedChangedHandler = ^(GCControllerButtonInput *btn, float val, BOOL pressed) {
        if (pressed) [weakSelf emitAction:LCATGamepadActionDetailX];
    };
    pad.buttonY.pressedChangedHandler = ^(GCControllerButtonInput *btn, float val, BOOL pressed) {
        if (pressed) [weakSelf emitAction:LCATGamepadActionLayoutY];
    };
    pad.buttonB.pressedChangedHandler = ^(GCControllerButtonInput *btn, float val, BOOL pressed) {
        if (pressed) [weakSelf emitAction:LCATGamepadActionBackB];
    };
    pad.leftShoulder.pressedChangedHandler = ^(GCControllerButtonInput *btn, float val, BOOL pressed) {
        if (pressed) [weakSelf emitAction:LCATGamepadActionPrevCategoryL1];
    };
    pad.rightShoulder.pressedChangedHandler = ^(GCControllerButtonInput *btn, float val, BOOL pressed) {
        if (pressed) [weakSelf emitAction:LCATGamepadActionNextCategoryR1];
    };
}

- (void)unbindController:(GCController *)controller {
    GCExtendedGamepad *pad = controller.extendedGamepad;
    if (!pad) return;
    pad.dpad.valueChangedHandler = nil;
    pad.leftThumbstick.valueChangedHandler = nil;
    pad.buttonA.pressedChangedHandler = nil;
    pad.buttonX.pressedChangedHandler = nil;
    pad.buttonY.pressedChangedHandler = nil;
    pad.buttonB.pressedChangedHandler = nil;
    pad.leftShoulder.pressedChangedHandler = nil;
    pad.rightShoulder.pressedChangedHandler = nil;
}

@end
