#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>

// Guest-side media auto-pause, mirroring the upstream Orbit behaviour:
// when the host sends this Guest home / to the background, pause the
// players that are actually playing (video and music/audio alike, via
// AVPlayer or AVAudioPlayer); when the user genuinely enters the task,
// restore the exact rate they were playing at. External playback is
// left alone, as is this plugin's own silent keep-alive player.
// The host only posts Darwin notifications scoped to bundle+container
// (see LCOrbitMultitask); all player handling stays in the Guest process
// that owns the players. No settings entry, no host-side swizzling: the
// host's own theme background video must never be touched.

@interface LCOrbitGuestVideoAutoPause : NSObject
+ (void)startGuestVideoAutoPause;
@end

static NSHashTable<AVPlayer *> *TrackedPlayers;
static NSMapTable<AVPlayer *, NSDictionary *> *AutoPausedPlayers;
static NSHashTable<AVAudioPlayer *> *TrackedAudioPlayers;
static NSMapTable<AVAudioPlayer *, NSDictionary *> *AutoPausedAudioPlayers;
static BOOL HomePaused;
static CFAbsoluteTime HomePausedAt;
static NSMapTable *ManualPlayAttempts; // player -> first suppressed attempt
static BOOL Started;
static void SetHomePaused(BOOL paused) {
    if(paused && !HomePaused) HomePausedAt=CFAbsoluteTimeGetCurrent();
    HomePaused=paused;
    if(!paused) {
        HomePausedAt=0;
        @synchronized(LCOrbitGuestVideoAutoPause.class) {
            [ManualPlayAttempts removeAllObjects];
        }
    }
}
// Players paused because the whole app went to the iOS home screen.
// Unlike host home/switcher pauses, these must NOT auto-resume when
// the user comes back: the video stays paused until played manually.
static NSHashTable<AVPlayer *> *BackgroundPausedPlayers;
static NSHashTable<AVAudioPlayer *> *BackgroundPausedAudioPlayers;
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

// The plugin's silent keep-alive AVAudioPlayer (marked in
// LCFloatingMenu) must never be paused or suppressed: it only plays
// while the app is not active, exactly when home-pause is armed.
static BOOL IsKeepAlivePlayer(AVAudioPlayer *player) {
    return objc_getAssociatedObject(player,
        @selector(lcSanHeYiKeepAlivePlayer)) != nil;
}
static void TrackPlayer(AVPlayer *player) {
    if(!player) return;
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        if(!TrackedPlayers) TrackedPlayers=[NSHashTable weakObjectsHashTable];
        [TrackedPlayers addObject:player];
    }
}
static void TrackAudioPlayer(AVAudioPlayer *player) {
    if(!player || IsKeepAlivePlayer(player)) return;
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        if(!TrackedAudioPlayers)
            TrackedAudioPlayers=[NSHashTable weakObjectsHashTable];
        [TrackedAudioPlayers addObject:player];
    }
}
static BOOL (*OriginalAudioPlay)(id,SEL);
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
    NSMutableArray<NSArray *> *pausedAudio=[NSMutableArray array];
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        for(AVAudioPlayer *player in AutoPausedAudioPlayers)
            [pausedAudio addObject:@[player,
                [AutoPausedAudioPlayers objectForKey:player]]];
        [AutoPausedAudioPlayers removeAllObjects];
    }
    for(NSArray *entry in pausedAudio) {
        AVAudioPlayer *player=entry[0];
        NSDictionary *state=entry[1];
        // Already playing again, or the app moved to another track:
        // leave it exactly as the app left it.
        if(player.isPlaying || IsKeepAlivePlayer(player)) continue;
        id url=state[@"url"];
        if((url!=NSNull.null && ![player.url isEqual:url]) ||
           (url==NSNull.null && player.url)) continue;
        if(OriginalAudioPlay) OriginalAudioPlay(player,@selector(play));
    }
}
static void PausePlayingMedia(void) {
    NSArray<AVPlayer *> *players;
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        players=TrackedPlayers.allObjects ?: @[];
        if(!AutoPausedPlayers)
            AutoPausedPlayers=[NSMapTable weakToStrongObjectsMapTable];
    }
    for(AVPlayer *player in players) {
        float rate=player.rate;
        if(rate<=0 || player.isExternalPlaybackActive)
            continue;
        @synchronized(LCOrbitGuestVideoAutoPause.class) {
            // Keep the first saved rate if pause fires twice.
            if(![AutoPausedPlayers objectForKey:player])
                [AutoPausedPlayers setObject:@{@"rate":@(rate),
                    @"item":player.currentItem ?: NSNull.null} forKey:player];
        }
        [player setRate:0];
    }
    NSArray<AVAudioPlayer *> *audioPlayers;
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        audioPlayers=TrackedAudioPlayers.allObjects ?: @[];
        if(!AutoPausedAudioPlayers)
            AutoPausedAudioPlayers=[NSMapTable weakToStrongObjectsMapTable];
    }
    for(AVAudioPlayer *player in audioPlayers) {
        if(!player.isPlaying || IsKeepAlivePlayer(player)) continue;
        @synchronized(LCOrbitGuestVideoAutoPause.class) {
            if(![AutoPausedAudioPlayers objectForKey:player])
                [AutoPausedAudioPlayers setObject:
                    @{@"url":player.url ?: NSNull.null} forKey:player];
        }
        [player pause];
    }
}
static void EnforceBackgroundPause(void);
static void FinishBackgroundPause(void);
static void PauseForAppBackground(void) {
    if(!BackgroundPaused) {
        BackgroundWasHomePaused=HomePaused;
        if(HomePaused) NoAutoPlayUntilEntry=YES;
    }
    SetHomePaused(YES);
    PausePlayingMedia();
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        if(!BackgroundPausedPlayers)
            BackgroundPausedPlayers=[NSHashTable weakObjectsHashTable];
        for(AVPlayer *player in AutoPausedPlayers)
            [BackgroundPausedPlayers addObject:player];
        // Also cover video players the app paused itself (their saved
        // entry was forgotten on the app's own pause): the app may
        // still auto-resume them when LC returns to the foreground.
        for(AVPlayer *player in TrackedPlayers)
            if(!player.isExternalPlaybackActive)
                [BackgroundPausedPlayers addObject:player];
        if(!BackgroundPausedAudioPlayers)
            BackgroundPausedAudioPlayers=[NSHashTable weakObjectsHashTable];
        for(AVAudioPlayer *player in AutoPausedAudioPlayers)
            [BackgroundPausedAudioPlayers addObject:player];
        for(AVAudioPlayer *player in TrackedAudioPlayers)
            if(!IsKeepAlivePlayer(player))
                [BackgroundPausedAudioPlayers addObject:player];
        BackgroundPaused=BackgroundPausedPlayers.count>0 ||
            BackgroundPausedAudioPlayers.count>0;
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
        if(player.rate>0 && !player.isExternalPlaybackActive)
            [player setRate:0];
    NSArray<AVAudioPlayer *> *audioPlayers;
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        audioPlayers=BackgroundPausedAudioPlayers.allObjects ?: @[];
    }
    for(AVAudioPlayer *player in audioPlayers)
        if(player.isPlaying && !IsKeepAlivePlayer(player))
            [player pause];
}
static void FinishBackgroundPause(void) {
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        [BackgroundPausedPlayers removeAllObjects];
        [BackgroundPausedAudioPlayers removeAllObjects];
        BackgroundPaused=NO;
    }
    // The saved rate in AutoPausedPlayers is kept: entering the task
    // (host "playing" signal) resumes playback at that rate. If the
    // Guest was in the foreground when LC left (e.g. a brief system
    // interruption), release the home-paused state so manual play
    // works; behind the app list it stays until entry.
    if(!BackgroundWasHomePaused) SetHomePaused(NO);
}
static void ForgetAutoPaused(AVPlayer *player) {
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        [AutoPausedPlayers removeObjectForKey:player];
    }
}
static void ForgetAutoPausedAudio(AVAudioPlayer *player) {
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        [AutoPausedAudioPlayers removeObjectForKey:player];
    }
}

// playing 信号丢失自愈：HomePaused 后应用自启播放先抑制；用户手动
// 点播放（短时间内第二次 play，或 HomePaused 超过 60 秒后在前台
// play）放行并清状态。手动暂停不自动续播见 PauseHook。
static BOOL ManualPlayRelease(id player) {
    if(!HomePaused && !NoAutoPlayUntilEntry) return NO;
    // 回桌面返回的抑制窗口内不放行，避免列表后自启复活。
    if(BackgroundPaused &&
       CFAbsoluteTimeGetCurrent()<SuppressPlayUntil) return NO;
    CFAbsoluteTime now=CFAbsoluteTimeGetCurrent();
    NSTimeInterval age=HomePausedAt?now-HomePausedAt:0;
    if(age<1.0) return NO; // 刚隐藏的自启爆发，先抑制
    BOOL active=UIApplication.sharedApplication.applicationState==
        UIApplicationStateActive;
    if(active && age>60) {
        NoAutoPlayUntilEntry=NO;
        SetHomePaused(NO);
        return YES;
    }
    @synchronized(LCOrbitGuestVideoAutoPause.class) {
        if(!ManualPlayAttempts)
            ManualPlayAttempts=[NSMapTable weakToStrongObjectsMapTable];
        NSNumber *first=[ManualPlayAttempts objectForKey:player];
        if(!first) {
            [ManualPlayAttempts setObject:@(now) forKey:player];
            return NO;
        }
        NSTimeInterval gap=now-first.doubleValue;
        if(gap<0.4) return NO; // 同一波自启重试
        if(gap>4.0) {
            [ManualPlayAttempts setObject:@(now) forKey:player];
            return NO;
        }
        [ManualPlayAttempts removeObjectForKey:player];
    }
    NoAutoPlayUntilEntry=NO;
    SetHomePaused(NO);
    return YES;
}
static BOOL ShouldSuppressPlay(AVPlayer *player) {
    if(player.isExternalPlaybackActive)
        return NO;
    // Home/switcher-paused: the switcher live preview unhides this
    // Guest's window, which makes apps like Douyin autoplay media on their
    // own before the user enters the task. Block app-initiated play
    // until the host "playing" signal (genuine entry) clears it.
    if(HomePaused || NoAutoPlayUntilEntry) return YES;
    return BackgroundPaused &&
        CFAbsoluteTimeGetCurrent()<SuppressPlayUntil;
}
static void (*OriginalPlay)(id,SEL);
static void PlayHook(AVPlayer *self,SEL selector) {
    TrackPlayer(self);
    if(ShouldSuppressPlay(self) && !ManualPlayRelease(self)) return;
    // The app explicitly playing again wins over our pending resume.
    ForgetAutoPaused(self);
    OriginalPlay(self,selector);
}
static void (*OriginalPause)(id,SEL);
static void PauseHook(AVPlayer *self,SEL selector) {
    // An explicit pause by the app must not be undone on return.
    // But a pause the app issues because it was hidden behind the
    // app list must keep the saved rate, so entering the task can
    // resume playback. A pause long after home-pause while active
    // is the user pausing manually: forget the saved rate so a
    // later "playing" signal does not auto-resume against it.
    BOOL manualPause=HomePaused && HomePausedAt &&
        CFAbsoluteTimeGetCurrent()-HomePausedAt>3.0 &&
        UIApplication.sharedApplication.applicationState==
            UIApplicationStateActive;
    if(!HomePaused || manualPause) ForgetAutoPaused(self);
    OriginalPause(self,selector);
}
static void (*OriginalSetRate)(id,SEL,float);
static void SetRateHook(AVPlayer *self,SEL selector,float rate) {
    if(rate>0) {
        TrackPlayer(self);
        if(ShouldSuppressPlay(self) && !ManualPlayRelease(self)) return;
        ForgetAutoPaused(self);
    }
    OriginalSetRate(self,selector,rate);
}
static void (*OriginalPlayImmediately)(id,SEL,float);
static void PlayImmediatelyHook(AVPlayer *self,SEL selector,float rate) {
    if(rate>0) {
        TrackPlayer(self);
        if(ShouldSuppressPlay(self) && !ManualPlayRelease(self)) return;
        ForgetAutoPaused(self);
    }
    OriginalPlayImmediately(self,selector,rate);
}
static BOOL ShouldSuppressAudioPlay(AVAudioPlayer *player) {
    if(IsKeepAlivePlayer(player)) return NO;
    if(HomePaused || NoAutoPlayUntilEntry) return YES;
    return BackgroundPaused &&
        CFAbsoluteTimeGetCurrent()<SuppressPlayUntil;
}
static BOOL AudioPlayHook(AVAudioPlayer *self,SEL selector) {
    TrackAudioPlayer(self);
    if(ShouldSuppressAudioPlay(self) && !ManualPlayRelease(self)) return NO;
    ForgetAutoPausedAudio(self);
    return OriginalAudioPlay(self,selector);
}
static BOOL (*OriginalAudioPlayAtTime)(id,SEL,NSTimeInterval);
static BOOL AudioPlayAtTimeHook(AVAudioPlayer *self,SEL selector,
                                NSTimeInterval time) {
    TrackAudioPlayer(self);
    if(ShouldSuppressAudioPlay(self) && !ManualPlayRelease(self)) return NO;
    ForgetAutoPausedAudio(self);
    return OriginalAudioPlayAtTime(self,selector,time);
}
static void (*OriginalAudioPause)(id,SEL);
static void AudioPauseHook(AVAudioPlayer *self,SEL selector) {
    BOOL manualPause=HomePaused && HomePausedAt &&
        CFAbsoluteTimeGetCurrent()-HomePausedAt>3.0 &&
        UIApplication.sharedApplication.applicationState==
            UIApplicationStateActive;
    if(!HomePaused || manualPause) ForgetAutoPausedAudio(self);
    OriginalAudioPause(self,selector);
}
static void (*OriginalAudioStop)(id,SEL);
static void AudioStopHook(AVAudioPlayer *self,SEL selector) {
    // Stopped (or track finished/changed): never resume it on entry.
    ForgetAutoPausedAudio(self);
    OriginalAudioStop(self,selector);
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
            SetHomePaused(YES);
            PausePlayingMedia();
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
            SetHomePaused(NO);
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
    id guestInfo=[NSUserDefaults respondsToSelector:info] ?
        ((id(*)(id,SEL))objc_msgSend)(NSUserDefaults.class,info) : nil;
    BOOL hasGuest=guestInfo!=nil;
    if([guestInfo isKindOfClass:NSDictionary.class]) {
        hasGuest=NO;
        for(id key in (NSDictionary *)guestInfo) if(![key isEqual:@"LCTweakFolder"]) { hasGuest=YES; break; }
    }
    if(!hasGuest) return;
    Started=YES;
    Swizzle(AVPlayer.class,@selector(play),(IMP)PlayHook,(IMP *)&OriginalPlay);
    Swizzle(AVPlayer.class,@selector(pause),(IMP)PauseHook,(IMP *)&OriginalPause);
    Swizzle(AVPlayer.class,@selector(setRate:),(IMP)SetRateHook,(IMP *)&OriginalSetRate);
    Swizzle(AVPlayer.class,@selector(playImmediatelyAtRate:),
            (IMP)PlayImmediatelyHook,(IMP *)&OriginalPlayImmediately);
    Swizzle(AVAudioPlayer.class,@selector(play),
            (IMP)AudioPlayHook,(IMP *)&OriginalAudioPlay);
    Swizzle(AVAudioPlayer.class,@selector(playAtTime:),
            (IMP)AudioPlayAtTimeHook,(IMP *)&OriginalAudioPlayAtTime);
    Swizzle(AVAudioPlayer.class,@selector(pause),
            (IMP)AudioPauseHook,(IMP *)&OriginalAudioPause);
    Swizzle(AVAudioPlayer.class,@selector(stop),
            (IMP)AudioStopHook,(IMP *)&OriginalAudioStop);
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
