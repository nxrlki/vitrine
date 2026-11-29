// YouTube Music Video overlay & extractor core (Shared/YouTube):
// - Dual-tier YouTube search & stream resolution (InnerTube + JavaScriptCore decipher + optional Custom Extractor URL)
// - Spotify track -> YouTube MV matching & disk cache
// - Synced MV playback controller (muted video over Spotify audio with vDSP onset-envelope intro offset,
//   or normalized Video Audio via MTAudioProcessingTap -> loudnessDb -> auxiliary SGDSPEngine)
// - Mod Settings & in-app YouTube log viewer
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

#define SGKeyYouTubeEnabled         @"spotifyglass.youtube.enabled"
#define SGKeyYouTubeAutoMatch       @"spotifyglass.youtube.autoMatch"
#define SGKeyYouTubeWiFiQuality     @"spotifyglass.youtube.quality.wifi"
#define SGKeyYouTubeCellularQuality @"spotifyglass.youtube.quality.cellular"
#define SGKeyYouTubeAudioMode       @"spotifyglass.youtube.mvAudio"
#define SGKeyYouTubeExtractorURL    @"spotifyglass.youtube.extractorURL"
#define SGKeyYouTubeAutoplay        @"spotifyglass.youtube.autoplay"

typedef NS_ENUM(NSInteger, SGYouTubeQualityTier) {
    SGYouTubeQuality480p = 0,
    SGYouTubeQuality720p = 1,
    SGYouTubeQuality1080p = 2,
    SGYouTubeQualityMax = 3,
};

typedef NS_ENUM(NSInteger, SGYouTubeMVAudioMode) {
    SGYouTubeMVAudioTrack = 0, // Keep Spotify's audio stream; play muted YouTube video in sync
    SGYouTubeMVAudioVideo = 1, // Mute Spotify output while keeping Spotify's transport synced; play YouTube audio through loudnessDb pre-gain + SGDSPEngine
};

typedef NS_ENUM(NSInteger, SGYouTubeRepeatMode) {
    SGYouTubeRepeatOff = 0,
    SGYouTubeRepeatContext = 1,
    SGYouTubeRepeatOne = 2,
};

@interface SGYouTubeCandidate : NSObject
@property (nonatomic, copy) NSString *videoID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *channelName;
@property (nonatomic, copy) NSString *channelID;
@property (nonatomic, strong) NSURL *thumbnailURL;
@property (nonatomic) double durationSeconds;
@property (nonatomic) BOOL officialChannel;
@property (nonatomic) NSInteger matchScore;
@end

@interface SGYouTubeStreamVariant : NSObject
@property (nonatomic) NSInteger itag;
@property (nonatomic) NSInteger width;
@property (nonatomic) NSInteger height;
@property (nonatomic) NSInteger fps;
@property (nonatomic) NSInteger bitrate;
@property (nonatomic, copy) NSString *mimeType;
@property (nonatomic, copy) NSString *codecs;
@property (nonatomic, strong) NSURL *url;
@property (nonatomic) BOOL audioOnly;
@property (nonatomic) BOOL muxed;
@property (nonatomic) int64_t contentLength;
@property (nonatomic) int64_t initRangeStart;
@property (nonatomic) int64_t initRangeEnd;
@property (nonatomic) int64_t indexRangeStart;
@property (nonatomic) int64_t indexRangeEnd;
@end

@interface SGYouTubeResolvedVideo : NSObject
@property (nonatomic, copy) NSString *videoID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *channelName;
@property (nonatomic, copy) NSString *channelID;
@property (nonatomic, strong) NSURL *thumbnailURL;
@property (nonatomic) double durationSeconds;
@property (nonatomic) double loudnessDB; // NAN if extractor did not supply loudnessDb
@property (nonatomic, strong) NSURL *hlsURL;
@property (nonatomic, copy) NSArray<SGYouTubeStreamVariant *> *videoVariants;
@property (nonatomic, strong) SGYouTubeStreamVariant *audioStream;
@property (nonatomic, strong) SGYouTubeStreamVariant *lowAudioStream;
@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic, copy) NSString *extractorSource;
@property (nonatomic) CFAbsoluteTime resolvedAt;
@end

@interface SGYouTubeMatch : NSObject
@property (nonatomic, copy) NSString *spotifyTrackURI;
@property (nonatomic, copy) NSString *videoID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *channelName;
@property (nonatomic, strong) NSURL *thumbnailURL;
@property (nonatomic) double durationSeconds;
@property (nonatomic) NSInteger score;
@property (nonatomic) double introOffset;
@property (nonatomic) BOOL manual;
@end

#pragma mark - In-app diagnostics logging

void SGYouTubeLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
NSString *SGYouTubeFormattedLogs(void);
void SGYouTubeClearLogs(void);

#pragma mark - Client & Extractor

NSInteger SGYouTubePreferredMaxHeight(void);
void SGYouTubeSearch(NSString *query, NSUInteger limit,
                     void (^completion)(NSArray<SGYouTubeCandidate *> *results, NSError *error));
void SGYouTubeFetchRadio(NSString *videoID, NSUInteger limit,
                         void (^completion)(NSArray<SGYouTubeCandidate *> *tracks, NSError *error));
void SGYouTubeResolve(NSString *videoID,
                      void (^completion)(SGYouTubeResolvedVideo *resolved, NSError *error));
void SGYouTubeInvalidateCacheForVideo(NSString *videoID);
AVURLAsset *SGYouTubeAssetForVariant(SGYouTubeStreamVariant *variant, NSString *userAgent);
void SGYouTubeProbeVariant(SGYouTubeStreamVariant *variant, NSString *userAgent,
                           void (^completion)(BOOL ok, NSInteger statusCode, NSInteger segmentCount, NSString *detail));
AVMutableAudioMix *SGYouTubeBuildNormalizedAudioMix(AVAssetTrack *track, double loudnessDB);

#pragma mark - Track <-> MV Matching

NSString *SGYouTubeCleanQueryTitle(NSString *rawTitle);
void SGYouTubeParseTitleAndArtist(NSString *rawTitle, NSString *channelName, NSString **outTitle, NSString **outArtist);
void SGYouTubeFetchBestArtwork(NSString *videoID, NSURL *fallbackURL, void (^done)(UIImage *image));
void SGYouTubeSetSleepGain(float gain);
float SGYouTubeSleepGain(void);
SGYouTubeMatch *SGYouTubeCachedMatch(NSString *trackURI);
void SGYouTubeMatchTrack(NSString *trackURI, NSString *title, NSString *artist, double durationSeconds,
                         void (^completion)(SGYouTubeMatch *match));
void SGYouTubeSaveManualMatch(NSString *trackURI, SGYouTubeCandidate *candidate);
void SGYouTubeSaveOffset(NSString *trackURI, NSString *videoID, double offsetSeconds);
NSString *SGYouTubeLookupSpotifyTrackIDForVideo(NSString *videoID);
void SGYouTubeClearCache(void);

#pragma mark - Synced Playback Coordinator (Concept A)

extern NSNotificationName const SGMVStateDidChangeNotification;
extern NSNotificationName const SGMVMatchDidUpdateNotification;

@interface SGMVSyncController : NSObject
+ (instancetype)shared;

@property (nonatomic, strong, readonly) AVPlayer *videoPlayer;
@property (nonatomic, strong, readonly) SGYouTubeResolvedVideo *resolved;
@property (nonatomic, strong, readonly) SGYouTubeMatch *activeMatch;
@property (nonatomic, strong, readonly) SGYouTubeMatch *currentTrackMatch;
@property (nonatomic, copy, readonly) NSString *currentTrackURI;
@property (nonatomic, readonly) BOOL active;
@property (nonatomic, readonly) BOOL loading;
@property (nonatomic, copy, readonly) NSString *lastError;
@property (nonatomic, readonly) NSInteger activeHeight;
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *availableHeights;
@property (nonatomic, readonly) SGYouTubeMVAudioMode audioMode;
@property (nonatomic, readonly) double introOffset;
@property (nonatomic, readonly) double manualNudge;
@property (nonatomic, readonly) BOOL offsetSynced;
@property (nonatomic, readonly) double videoAspectRatio;
@property (nonatomic) BOOL surfaceVisible;

- (void)startForCurrentTrackWithMatch:(SGYouTubeMatch *)match;
- (void)stopRestoringSpotify:(BOOL)restoreSpotify;
- (void)selectHeight:(NSInteger)height;
- (void)setAudioMode:(SGYouTubeMVAudioMode)mode;
- (void)adjustManualNudge:(double)delta;
- (void)resetManualNudge;
- (double)currentPlaybackTimeSeconds;
- (double)currentDurationSeconds;
- (BOOL)isPaused;
- (void)togglePlayPause;
- (void)seekToSeconds:(double)seconds;
- (NSString *)syncStatusText;
@end

#pragma mark - Local Saved Music & Playlists Store (Position-Preserving)

extern NSString *const SGYouTubeLikedSongsURI;
extern NSNotificationName const SGYouTubePlaylistsDidChangeNotification;

@interface SGYouTubePlaylistInfo : NSObject
@property (nonatomic, copy) NSString *uri;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *ownerName;
@property (nonatomic, strong) NSURL *imageURL;
@property (nonatomic) NSInteger spotifyTrackCount;
@property (nonatomic) BOOL isLikedSongs;
@end

@interface SGYouTubePlaylistEntry : NSObject
@property (nonatomic, copy) NSString *entryID;
@property (nonatomic, copy) NSString *playlistURI;
@property (nonatomic, copy) NSString *videoID;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *channelName;
@property (nonatomic, strong) NSURL *thumbnailURL;
@property (nonatomic) double durationSeconds;
@property (nonatomic) NSTimeInterval addedAt;
@property (nonatomic) NSInteger positionIndex;
@property (nonatomic, copy) NSString *anchorTrackURI;
@property (nonatomic) BOOL anchorBefore;
- (SGYouTubeCandidate *)asCandidate;
@end

@interface SGYouTubePlaylistStore : NSObject
+ (instancetype)shared;
- (BOOL)isVideoSavedAnywhere:(NSString *)videoID;
- (BOOL)isVideo:(NSString *)videoID inPlaylist:(NSString *)playlistURI;
- (NSArray<NSString *> *)playlistURIsContainingVideo:(NSString *)videoID;
- (NSArray<SGYouTubePlaylistEntry *> *)entriesForPlaylist:(NSString *)playlistURI;
- (NSString *)nameForPlaylistURI:(NSString *)playlistURI;
- (void)noteKnownPlaylistURI:(NSString *)uri name:(NSString *)name imageURL:(NSURL *)imageURL;
- (void)addCandidate:(SGYouTubeCandidate *)candidate
          toPlaylist:(NSString *)playlistURI
        playlistName:(NSString *)name
               atTop:(BOOL)atTop
          completion:(void (^)(BOOL ok))done;
- (void)removeEntryWithID:(NSString *)entryID fromPlaylist:(NSString *)playlistURI;
- (void)removeVideo:(NSString *)videoID fromPlaylist:(NSString *)playlistURI;
- (void)moveEntryWithID:(NSString *)entryID inPlaylist:(NSString *)playlistURI delta:(NSInteger)delta;
- (void)moveEntryWithID:(NSString *)entryID inPlaylist:(NSString *)playlistURI toExtreme:(BOOL)toTop;
- (void)noteTrackCount:(NSInteger)count forPlaylist:(NSString *)playlistURI;
- (NSArray<SGYouTubePlaylistInfo *> *)knownPlaylistListSync;
- (void)fetchUserPlaylists:(void (^)(NSArray<SGYouTubePlaylistInfo *> *playlists))completion;
- (void)addPlaylistByLinkOrURI:(NSString *)input
                    completion:(void (^)(SGYouTubePlaylistInfo *info, NSString *errorMessage))completion;
- (SGYouTubePlaylistInfo *)createLocalPlaylistNamed:(NSString *)name;
- (NSArray<NSString *> *)cachedSpotifyTracksForPlaylist:(NSString *)playlistURI;
- (void)resolveSpotifyTracksForPlaylist:(NSString *)playlistURI
                             completion:(void (^)(NSArray<NSString *> *trackURIs))completion;
@end

#pragma mark - Standalone Hybrid YouTube Transport (Concept B)

extern NSNotificationName const SGYouTubeTransportStateDidChangeNotification;

@interface SGYouTubeTransport : NSObject
+ (instancetype)shared;

@property (nonatomic, readonly) BOOL active;
@property (nonatomic, readonly) BOOL loading;
@property (nonatomic, copy, readonly) NSString *lastError;
@property (nonatomic, strong, readonly) SGYouTubeCandidate *currentTrack;
@property (nonatomic, strong, readonly) SGYouTubeResolvedVideo *resolved;
@property (nonatomic, strong, readonly) AVPlayer *videoPlayer;
@property (nonatomic, readonly) NSInteger activeHeight;
@property (nonatomic, copy, readonly) NSArray<NSNumber *> *availableHeights;
@property (nonatomic, readonly) double videoAspectRatio;
@property (nonatomic, copy, readonly) NSArray<SGYouTubeCandidate *> *userQueue;
@property (nonatomic, copy, readonly) NSArray<SGYouTubeCandidate *> *radioQueue;
@property (nonatomic, readonly) BOOL shuffleEnabled;
@property (nonatomic, readonly) SGYouTubeRepeatMode repeatMode;
@property (nonatomic, readonly) BOOL repeatOne;
@property (nonatomic, strong, readonly) UIImage *artworkImage;
@property (nonatomic) BOOL videoSurfaceVisible;
@property (nonatomic) float playbackRate;

- (void)playCandidate:(SGYouTubeCandidate *)candidate;
- (void)playFromPlaylistEntry:(SGYouTubePlaylistEntry *)entry
             followingEntries:(NSArray<SGYouTubePlaylistEntry *> *)following
          nextSpotifyTrackURI:(NSString *)nextTrackURI
                  playlistURI:(NSString *)playlistURI;
- (void)playNextCandidate:(SGYouTubeCandidate *)candidate;
- (void)addCandidateToQueue:(SGYouTubeCandidate *)candidate;
- (void)removeUserQueueItemAtIndex:(NSUInteger)index;
- (void)clearUserQueue;
- (void)playFromQueueAtIndex:(NSUInteger)index inRadio:(BOOL)inRadio;
- (void)toggleShuffle;
- (void)cycleRepeatMode;
- (void)toggleRepeatOne;
- (void)syncSpeedAndPitchFromSettings;
- (void)togglePlayPause;
- (void)pause;
- (void)resume;
- (void)skipNext;
- (void)skipPrevious;
- (void)seekToSeconds:(double)seconds;
- (void)selectHeight:(NSInteger)height;
- (void)stop;
- (BOOL)isPaused;
- (double)currentTimeSeconds;
- (double)durationSeconds;
- (NSString *)audioStatusText;
@end

#pragma mark - Lyrics & Ecosystem Bridge

BOOL SGYouTubeLyricsIs(NSString *trackID);
NSString *SGYouTubeLyricsPlayingTrack(void);
NSDictionary<NSString *, id> *SGYouTubeLyricsInfo(NSString *trackID);

#pragma mark - Mod Settings & UI Bridge

void SGYouTubeRegisterOpenSearchHandler(void (^handler)(UIViewController *presenter));
NSString *SGYouTubeSummary(void);
UIViewController *SGYouTubeSettingsPage(void);
