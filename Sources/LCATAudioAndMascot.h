#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const LCATBGMStateDidChangeNotification;

// Background Music Manager: MP3/AAC/WAV/M4A, single loop / shuffle, fade-in/out.
// Strictly stops, deallocates, and deactivates audio session BEFORE any game runs.
@interface LCATBGMManager : NSObject <NSCopying>
+ (instancetype)shared;
- (void)reloadFromSettingsAndPlayIfForeground;
- (void)updateVolumeLive:(CGFloat)volume;
- (void)togglePlayPause;
- (void)playNextTrack;
- (void)stopImmediatelyForGameLaunch;
- (void)suspendForBackground;
- (void)resumeForForeground;
- (BOOL)isPlaying;
- (BOOL)hasValidTracks;
- (nullable NSString *)currentTrackDisplayName;

// Mascot voice playback (also stops immediately before game launch)
- (void)playVoiceAtPath:(NSString *)fullPath;
- (void)stopVoice;
@end

// Compact floating Liquid Glass mini BGM controller pill (play/pause + next + track title).
@interface LCATMiniBGMPillView : UIView
- (void)refreshAppearanceAndState;
@end

// Interactive Anime Mascot (看板娘) overlay view:
// - Strictly passes through touches outside the mascot sprite so apps/buttons are never blocked.
// - Supports transparent PNG, drag positioning, scale/opacity, breathing animation, tap voice & speech bubble,
//   time-of-day greetings, and optional local sandboxed Live2D HTML container (torn down before game launch).
@interface LCATMascotView : UIView
@property (nonatomic) BOOL dragEditModeEnabled;

- (void)reloadFromSettings;
- (void)showTimeOfDayGreetingIfAppropriate;
- (void)suspendForBackgroundOrGameLaunch:(BOOL)purgeTexture;
- (void)resumeForForeground;
@end

NS_ASSUME_NONNULL_END
