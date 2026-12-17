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
// While LC has just become active again, the app may call play on its
// own; suppress those calls briefly. Manual play after the window,
// or after genuinely entering the task, works as normal.
static CFAbsoluteTime SuppressPlayUntil;
// Set when LC left while this Guest was already behind the app list:
// the app must not play again until the host says the user entered
// the task, at which point the saved rate resumes playback.
static BOOL NoAutoPlayUntilEntry;
static BOOL BackgroundWasHomePaused;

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
static void EnforceBackgroundPause(void);
static void FinishBackgroundPause(void);
static void PauseForAppBackground(void) {
    if(!BackgroundPaused) {
        BackgroundWasHomePaused=HomePaused;
        if(HomePaused) NoAutoPlayUntilEntry=YES;
    }
    HomePaused=YES;
    PausePlayingVideo();
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        if(!BackgroundPausedPlayers)
            BackgroundPausedPlayers=[NSHashTable weakObjectsHashTable];
        for(AVPlayer *player in AutoPausedPlayers)
            [BackgroundPausedPlayers addObject:player];
        // Also cover video players the app paused itself (their saved
        // entry was forgotten on the app's own pause): the app may
        // still auto-resume them when LC returns to the foreground.
        for(AVPlayer *player in TrackedPlayers)
            if(PlayerIsVideo(player) && !player.isExternalPlaybackActive)
                [BackgroundPausedPlayers addObject:player];
        BackgroundPaused=BackgroundPausedPlayers.count>0;
    }
}
static void HandleAppActive(void) {
    if(!BackgroundPaused) return;
    SuppressPlayUntil=CFAbsoluteTimeGetCurrent()+2.5;
    EnforceBackgroundPause();
    for(NSNumber *delay in @[@0.3,@0.8,@1.5,@3.0,@5.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(delay.doubleValue*NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                EnforceBackgroundPause();
                if(delay.doubleValue>=5.0)
                    FinishBackgroundPause();
            });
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
        [BackgroundPausedPlayers removeAllObjects];
        BackgroundPaused=NO;
    }
    // The saved rate in AutoPausedPlayers is kept: entering the task
    // (host "playing" signal) resumes playback at that rate. If the
    // Guest was in the foreground when LC left (e.g. a brief system
    // interruption), release the home-paused state so manual play
    // works; behind the app list it stays until entry.
    if(!BackgroundWasHomePaused) HomePaused=NO;
}
static void ForgetAutoPaused(AVPlayer *player) {
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        [AutoPausedPlayers removeObjectForKey:player];
    }
}

static BOOL ShouldSuppressPlay(AVPlayer *player) {
    if(!PlayerIsVideo(player) || player.isExternalPlaybackActive)
        return NO;
    // Home/switcher-paused: the switcher live preview unhides this
    // Guest's window, which makes apps like Douyin autoplay on their
    // own before the user enters the task. Block app-initiated play
    // until the host "playing" signal (genuine entry) clears it.
    if(HomePaused || NoAutoPlayUntilEntry) return YES;
    return BackgroundPaused &&
        CFAbsoluteTimeGetCurrent()<SuppressPlayUntil;
}
static void (*OriginalPlay)(id,SEL);
static void PlayHook(AVPlayer *self,SEL selector) {
    TrackPlayer(self);
    if(ShouldSuppressPlay(self)) return;
    // The app explicitly playing again wins over our pending resume.
    ForgetAutoPaused(self);
    OriginalPlay(self,selector);
}
static void (*OriginalPause)(id,SEL);
static void PauseHook(AVPlayer *self,SEL selector) {
    // An explicit pause by the app must not be undone on return.
    // But a pause the app issues because it was hidden behind the
    // app list must keep the saved rate, so entering the task can
    // resume playback.
    if(!HomePaused) ForgetAutoPaused(self);
    OriginalPause(self,selector);
}
static void (*OriginalSetRate)(id,SEL,float);
static void SetRateHook(AVPlayer *self,SEL selector,float rate) {
    if(rate>0) {
        TrackPlayer(self);
        if(ShouldSuppressPlay(self)) return;
        ForgetAutoPaused(self);
    }
    OriginalSetRate(self,selector,rate);
}
static void (*OriginalPlayImmediately)(id,SEL,float);
static void PlayImmediatelyHook(AVPlayer *self,SEL selector,float rate) {
    if(rate>0) {
        TrackPlayer(self);
        if(ShouldSuppressPlay(self)) return;
        ForgetAutoPaused(self);
    }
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
        if([signal containsString:@".guest-video-appbackground."]) {
            // Host saw LC leave to the home screen / another app. The
            // Guest's own UIApplication notifications are not guaranteed
            // to fire in this process, so the host signal is primary.
            PauseForAppBackground();
        } else if([signal containsString:@".guest-video-appactive."]) {
            HandleAppActive();
        } else if([signal containsString:@".guest-video-background."]) {
            HomePaused=YES;
            PausePlayingVideo();
        } else if([signal containsString:@".guest-video-playing."]) {
            if(BackgroundPaused &&
               CFAbsoluteTimeGetCurrent()<SuppressPlayUntil) {
                // A "playing" signal racing LC's return to the
                // foreground must not resurrect the video behind
                // the app list.
                EnforceBackgroundPause();
                return;
            }
            // Genuine entry into the task: allow play again and
            // resume at the saved rate.
            NoAutoPlayUntilEntry=NO;
            if(BackgroundPaused) FinishBackgroundPause();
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
                for(NSString *action in @[@"background",@"playing",
                                          @"appbackground",@"appactive"]) {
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
                HandleAppActive();
            }];
    });
}
@end
