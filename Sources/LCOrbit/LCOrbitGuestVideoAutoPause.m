#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>

// Guest-side video auto-pause, mirroring the upstream Orbit behaviour:
// when the host sends this Guest home / to the background, pause the
// AVPlayers that are actually playing video (audio included); when the
// Guest comes back, restore the exact rate they were playing at.
// Audio-only players (music) are left alone, as is external playback.
// The host only posts Darwin notifications scoped to bundle+container
// (see LCOrbitMultitask); all player handling stays in the Guest process
// that owns the players. No settings entry, no host-side swizzling: the
// host's own theme background video must never be touched.

@interface LCOrbitGuestVideoAutoPause : NSObject
+ (void)startGuestVideoAutoPause;
@end

static NSHashTable<AVPlayer *> *TrackedPlayers;
static NSMapTable<AVPlayer *, NSDictionary *> *AutoPausedPlayers;
static BOOL HomePaused;
static BOOL Started;
// Players paused because the whole app went to the iOS home screen.
// Unlike host home/switcher pauses, these must NOT auto-resume when
// the user comes back: the video stays paused until played manually.
static NSHashTable<AVPlayer *> *BackgroundPausedPlayers;
static BOOL BackgroundPaused;

static BOOL PlayerIsVideo(AVPlayer *player) {
    AVPlayerItem *item=player.currentItem;
    if(!item) return NO;
    if(!CGSizeEqualToSize(item.presentationSize,CGSizeZero)) return YES;
    for(AVPlayerItemTrack *track in item.tracks)
        if(track.enabled && [track.assetTrack.mediaType isEqualToString:AVMediaTypeVideo])
            return YES;
    return NO;
}
static void TrackPlayer(AVPlayer *player) {
    if(!player) return;
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        if(!TrackedPlayers) TrackedPlayers=[NSHashTable weakObjectsHashTable];
        [TrackedPlayers addObject:player];
    }
}
// Resume only when the host says this Guest is playing again.
static void ResumeIfClear(void) {
    if(HomePaused) return;
    NSMutableArray<NSArray *> *paused=[NSMutableArray array];
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        // AVPlayer is not NSCopying, so snapshot as pairs, not a dict.
        for(AVPlayer *player in AutoPausedPlayers)
            [paused addObject:@[player,[AutoPausedPlayers objectForKey:player]]];
        [AutoPausedPlayers removeAllObjects];
    }
    for(NSArray *entry in paused) {
        AVPlayer *player=entry[0];
        NSDictionary *state=entry[1];
        // The app moved on to another item, or already resumed on its
        // own: leave it exactly as the app left it.
        if(player.currentItem!=state[@"item"] || player.rate!=0) continue;
        float rate=[state[@"rate"] floatValue];
        if(rate>0) [player setRate:rate];
    }
}
static void PausePlayingVideo(void) {
    NSArray<AVPlayer *> *players;
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        players=TrackedPlayers.allObjects ?: @[];
        if(!AutoPausedPlayers)
            AutoPausedPlayers=[NSMapTable weakToStrongObjectsMapTable];
    }
    for(AVPlayer *player in players) {
        float rate=player.rate;
        if(rate<=0 || player.isExternalPlaybackActive || !PlayerIsVideo(player))
            continue;
        @synchronized(LCOrbitGuestVideoAutoPause.class) {
            // Keep the first saved rate if pause fires twice.
            if(![AutoPausedPlayers objectForKey:player])
                [AutoPausedPlayers setObject:@{@"rate":@(rate),
                    @"item":player.currentItem ?: NSNull.null} forKey:player];
        }
        [player setRate:0];
    }
}
static void PauseForAppBackground(void) {
    HomePaused=YES;
    PausePlayingVideo();
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        if(!BackgroundPausedPlayers)
            BackgroundPausedPlayers=[NSHashTable weakObjectsHashTable];
        for(AVPlayer *player in AutoPausedPlayers)
            [BackgroundPausedPlayers addObject:player];
        BackgroundPaused=BackgroundPausedPlayers.count>0;
    }
}
// The app (or a host "playing" signal) may auto-resume on return;
// re-pause during a short window, then drop the saved state so no
// later signal resumes it either. Manual play after the window works.
static void EnforceBackgroundPause(void) {
    if(!BackgroundPaused) return;
    NSArray<AVPlayer *> *players;
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        players=BackgroundPausedPlayers.allObjects ?: @[];
    }
    for(AVPlayer *player in players)
        if(player.rate>0 && PlayerIsVideo(player) &&
           !player.isExternalPlaybackActive)
            [player setRate:0];
}
static void FinishBackgroundPause(void) {
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        for(AVPlayer *player in BackgroundPausedPlayers)
            [AutoPausedPlayers removeObjectForKey:player];
        [BackgroundPausedPlayers removeAllObjects];
        BackgroundPaused=NO;
    }
    HomePaused=NO;
}
static void ForgetAutoPaused(AVPlayer *player) {
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        [AutoPausedPlayers removeObjectForKey:player];
    }
}

static void (*OriginalPlay)(id,SEL);
static void PlayHook(AVPlayer *self,SEL selector) {
    TrackPlayer(self);
    // The app explicitly playing again wins over our pending resume.
    ForgetAutoPaused(self);
    OriginalPlay(self,selector);
}
static void (*OriginalPause)(id,SEL);
static void PauseHook(AVPlayer *self,SEL selector) {
    // An explicit pause by the app must not be undone on return.
    ForgetAutoPaused(self);
    OriginalPause(self,selector);
}
static void (*OriginalSetRate)(id,SEL,float);
static void SetRateHook(AVPlayer *self,SEL selector,float rate) {
    if(rate>0) { TrackPlayer(self); ForgetAutoPaused(self); }
    OriginalSetRate(self,selector,rate);
}
static void (*OriginalPlayImmediately)(id,SEL,float);
static void PlayImmediatelyHook(AVPlayer *self,SEL selector,float rate) {
    if(rate>0) { TrackPlayer(self); ForgetAutoPaused(self); }
    OriginalPlayImmediately(self,selector,rate);
}
static void Swizzle(Class cls,SEL selector,IMP hook,IMP *original) {
    Method method=class_getInstanceMethod(cls,selector);
    if(!method) return;
    *original=method_getImplementation(method);
    method_setImplementation(method,hook);
}

static NSString *GuestContainer(void) {
    const char *raw=getenv("HOME");
    NSString *home=raw?[NSString stringWithUTF8String:raw]:nil;
    if([home.stringByDeletingLastPathComponent.lastPathComponent
            isEqualToString:@"Application"])
        return home.lastPathComponent;
    SEL info=NSSelectorFromString(@"guestAppInfo");
    id guest=[NSUserDefaults respondsToSelector:info] ?
        ((id(*)(id,SEL))objc_msgSend)(NSUserDefaults.class,info) : nil;
    id container=[guest isKindOfClass:NSDictionary.class] ? guest[@"LCDataUUID"] : nil;
    return [container isKindOfClass:NSString.class] ? container : nil;
}
static void VideoSignalCallback(CFNotificationCenterRef center,void *observer,
                                CFNotificationName name,const void *object,
                                CFDictionaryRef userInfo) {
    NSString *signal=(__bridge NSString *)name;
    dispatch_async(dispatch_get_main_queue(), ^{
        if([signal containsString:@".guest-video-background."]) {
            HomePaused=YES;
            PausePlayingVideo();
        } else if([signal containsString:@".guest-video-playing."]) {
            if(BackgroundPaused) { EnforceBackgroundPause(); return; }
            HomePaused=NO;
            ResumeIfClear();
        }
    });
}

@implementation LCOrbitGuestVideoAutoPause
+ (void)startGuestVideoAutoPause {
    if(Started) return;
    // Guest processes only. The host has no guestAppInfo and its own
    // AVPlayers (theme background) are never hooked.
    SEL info=NSSelectorFromString(@"guestAppInfo");
    if(![NSUserDefaults respondsToSelector:info] ||
       !((id(*)(id,SEL))objc_msgSend)(NSUserDefaults.class,info)) return;
    Started=YES;
    Swizzle(AVPlayer.class,@selector(play),(IMP)PlayHook,(IMP *)&OriginalPlay);
    Swizzle(AVPlayer.class,@selector(pause),(IMP)PauseHook,(IMP *)&OriginalPause);
    Swizzle(AVPlayer.class,@selector(setRate:),(IMP)SetRateHook,(IMP *)&OriginalSetRate);
    Swizzle(AVPlayer.class,@selector(playImmediatelyAtRate:),
            (IMP)PlayImmediatelyHook,(IMP *)&OriginalPlayImmediately);
    dispatch_async(dispatch_get_main_queue(), ^{
        // Host signals, scoped to this bundle+container. The host records
        // the bundle as LC reports it, which may or may not carry ".app",
        // so listen under every spelling of our own identity.
        NSString *container=GuestContainer();
        NSMutableSet<NSString *> *bundles=[NSMutableSet set];
        NSString *install=NSBundle.mainBundle.bundlePath.lastPathComponent;
        if(install.length) {
            [bundles addObject:install];
            if([install hasSuffix:@".app"])
                [bundles addObject:[install stringByDeletingPathExtension]];
        }
        SEL guestId=NSSelectorFromString(@"lcGuestAppId");
        id identifier=[NSUserDefaults respondsToSelector:guestId] ?
            ((id(*)(id,SEL))objc_msgSend)(NSUserDefaults.class,guestId) : nil;
        if([identifier isKindOfClass:NSString.class] && [identifier length])
            [bundles addObject:identifier];
        if(NSBundle.mainBundle.bundleIdentifier.length)
            [bundles addObject:NSBundle.mainBundle.bundleIdentifier];
        if(container.length) {
            for(NSString *bundle in bundles) {
                if(![bundle isEqualToString:bundle.lastPathComponent]) continue;
                for(NSString *action in @[@"background",@"playing"]) {
                    NSString *name=[NSString stringWithFormat:
                        @"com.dompling.lcorbit.guest-video-%@.%@.%@",
                        action,bundle,container];
                    CFNotificationCenterAddObserver(
                        CFNotificationCenterGetDarwinNotifyCenter(),NULL,
                        VideoSignalCallback,(__bridge CFStringRef)name,NULL,
                        CFNotificationSuspensionBehaviorDeliverImmediately);
                }
            }
        }
        // App-level background only (home screen / app switcher away):
        // scene-level notifications fire on rotation in LC and must not
        // pause. Returning keeps the video paused (user request): the
        // app may auto-resume on becoming active, so re-pause briefly,
        // then clear the saved state. No host signal resumes it after.
        NSNotificationCenter *center=NSNotificationCenter.defaultCenter;
        [center addObserverForName:UIApplicationDidEnterBackgroundNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *note) {
                PauseForAppBackground();
            }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *note) {
                if(!BackgroundPaused) return;
                EnforceBackgroundPause();
                for(NSNumber *delay in @[@0.3,@0.8,@1.5]) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                        (int64_t)(delay.doubleValue*NSEC_PER_SEC)),
                        dispatch_get_main_queue(), ^{
                            EnforceBackgroundPause();
                            if(delay.doubleValue>=1.5)
                                FinishBackgroundPause();
                        });
                }
            }];
    });
}
@end
