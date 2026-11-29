// Standalone Hybrid YouTube Transport (Concept B):
// - First-class AVPlayer audio (itag 140 -> MTAudioProcessingTap -> -14 LUFS pre-gain -> SGDSPProcessExternal -> Visualizer)
// - Drift-locked muted video AVPlayer (480p-4K fMP4 or HLS fallback, automatically detached in background)
// - User Up-Next queue + YouTube Music Radio (RDAMVM) continuity
// - Lock Screen / Control Center MPNowPlayingInfoCenter & MPRemoteCommandCenter takeover while active
#import "Core/SGCore.h"
#import "Headers/SPTPlayer.h"
#import "Shared/AudioEffects/AudioEffects.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/Navigation/Links.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SpeedPitch.h"
#import "SGYouTube.h"

@interface NSObject (SGYTPlaylistHandoff)
- (void)playTrack:(NSURL *)track fromContext:(NSURL *)context;
@end
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <math.h>
#import <stdatomic.h>

NSNotificationName const SGYouTubeTransportStateDidChangeNotification = @"spotifyglass.youtube.transportStateDidChange";

static CFAbsoluteTime sg_ytHandlingRemoteUntil = 0;

static void notifyExternalStateChanged(void) {
    [NSNotificationCenter.defaultCenter postNotificationName:SGYouTubeTransportStateDidChangeNotification object:[SGYouTubeTransport shared]];
}

@interface SGYouTubeTransport () <SGPlayerStateObserver>
@property (nonatomic, readwrite) BOOL active;
@property (nonatomic, readwrite) BOOL loading;
@property (nonatomic, copy, readwrite) NSString *lastError;
@property (nonatomic, strong, readwrite) SGYouTubeCandidate *currentTrack;
@property (nonatomic, strong, readwrite) SGYouTubeResolvedVideo *resolved;
@property (nonatomic, strong, readwrite) AVPlayer *videoPlayer;
@property (nonatomic, readwrite) NSInteger activeHeight;
@property (nonatomic, copy, readwrite) NSArray<NSNumber *> *availableHeights;
@property (nonatomic, readwrite) double videoAspectRatio;
@property (nonatomic, copy, readwrite) NSArray<SGYouTubeCandidate *> *userQueue;
@property (nonatomic, copy, readwrite) NSArray<SGYouTubeCandidate *> *radioQueue;
@property (nonatomic, readwrite) BOOL shuffleEnabled;
@property (nonatomic, readwrite) SGYouTubeRepeatMode repeatMode;
@property (nonatomic, strong, readwrite) UIImage *artworkImage;

- (void)playInternalCandidate:(SGYouTubeCandidate *)candidate isRetry:(BOOL)isRetry recordHistory:(BOOL)recordHistory;
- (void)seekVideoToSeconds:(double)rawTarget accurate:(BOOL)accurate;
- (void)seekAudioToSeconds:(double)rawTarget completion:(void (^)(void))done;
- (void)publishNowPlayingInfo;
- (void)postStateChanged;
- (void)resolveSpotifyTrackForCandidate:(SGYouTubeCandidate *)candidate generation:(NSUInteger)gen;
@end

@implementation SGYouTubeTransport {
    AVPlayer *_audioPlayer;
    AVPlayerItem *_observedAudioItem;
    AVPlayerItem *_observedVideoItem;
    id _audioEndObserver;
    NSTimer *_syncTimer;
    NSUInteger _generation;

    NSMutableArray<SGYouTubeCandidate *> *_uQueue;
    NSMutableArray<SGYouTubeCandidate *> *_rQueue;
    NSMutableArray<SGYouTubeCandidate *> *_history;
    NSMutableSet<NSString *> *_playedIDs;

    BOOL _wantPlaying;
    BOOL _inBackground;
    BOOL _retriedOnError;
    BOOL _videoSeeking;
    double _queuedVideoSeekTarget;
    CFAbsoluteTime _videoSeekStartedAt;
    BOOL _audioSeeking;
    double _queuedAudioSeekTarget;
    CFAbsoluteTime _audioSeekStartedAt;
    CFAbsoluteTime _suppressSpotifyObserverUntil;

    UIImage *_artworkImage;
    NSString *_artworkVideoID;
    BOOL _syncingSpeed;
    NSString *_playlistReturnTrackURI;
    NSString *_playlistReturnContextURI;
    NSString *_pausedSpotifyTrackURI;

    id _cmdPlay;
    id _cmdPause;
    id _cmdToggle;
    id _cmdNext;
    id _cmdPrev;
    id _cmdSeek;
    BOOL _commandsInstalled;
}

+ (instancetype)shared {
    static SGYouTubeTransport *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [SGYouTubeTransport new]; });
    return inst;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _videoAspectRatio = 16.0 / 9.0;
    _playbackRate = 1.0f;
    _queuedVideoSeekTarget = NAN;
    _queuedAudioSeekTarget = NAN;
    _uQueue = [NSMutableArray array];
    _rQueue = [NSMutableArray array];
    _history = [NSMutableArray array];
    _playedIDs = [NSMutableSet set];
    SGAddPlayerStateObserver(self);
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self didEnterBackground]; });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self willEnterForeground]; });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:SGPlayerSpeedPitchDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self syncSpeedAndPitchFromSettings]; });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self handleAudioRouteChange]; });
    }];
    return self;
}

- (void)dealloc {
    [self unobserveItems];
    [self uninstallRemoteCommands];
    if (_audioEndObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_audioEndObserver];
        _audioEndObserver = nil;
    }
}

- (void)postStateChanged {
    self.userQueue = [_uQueue copy];
    self.radioQueue = [_rQueue copy];
    notifyExternalStateChanged();
}

#pragma mark - Track Lifecycle & Extraction

- (void)playCandidate:(SGYouTubeCandidate *)candidate {
    if (!candidate.videoID.length || !SGEnabled(SGKeyYouTubeEnabled)) return;
    _playlistReturnTrackURI = nil;
    _playlistReturnContextURI = nil;
    if (_currentTrack && ![_currentTrack.videoID isEqualToString:candidate.videoID]) {
        [_history addObject:_currentTrack];
        if (_history.count > 40) [_history removeObjectAtIndex:0];
    }
    [self playInternalCandidate:candidate isRetry:NO recordHistory:YES];
}

- (void)playFromPlaylistEntry:(SGYouTubePlaylistEntry *)entry
             followingEntries:(NSArray<SGYouTubePlaylistEntry *> *)following
          nextSpotifyTrackURI:(NSString *)nextTrackURI
                  playlistURI:(NSString *)playlistURI {
    SGYouTubeCandidate *first = [entry asCandidate];
    if (!first.videoID.length || !SGEnabled(SGKeyYouTubeEnabled)) return;
    if (_currentTrack && ![_currentTrack.videoID isEqualToString:first.videoID]) {
        [_history addObject:_currentTrack];
        if (_history.count > 40) [_history removeObjectAtIndex:0];
    }
    [_uQueue removeAllObjects];
    for (SGYouTubePlaylistEntry *fe in following) {
        SGYouTubeCandidate *fc = [fe asCandidate];
        if (fc.videoID.length) [_uQueue addObject:fc];
    }
    _playlistReturnTrackURI = nextTrackURI.length ? [nextTrackURI copy] : nil;
    _playlistReturnContextURI = playlistURI.length ? [playlistURI copy] : nil;
    [self playInternalCandidate:first isRetry:NO recordHistory:YES];
}

- (void)playInternalCandidate:(SGYouTubeCandidate *)candidate isRetry:(BOOL)isRetry recordHistory:(BOOL)recordHistory {
    if (!candidate.videoID.length) return;
    if ([SGMVSyncController shared].active) {
        [[SGMVSyncController shared] stopRestoringSpotify:NO];
    }
    SGDSPSetMuteSpotifyOutput(NO);

    _suppressSpotifyObserverUntil = CFAbsoluteTimeGetCurrent() + 0.35;
    id spPlayer = SGPlayer();
    SPTPlayerState *spState = SGPlayerState();
    _pausedSpotifyTrackURI = [SGURIString(spState.track.URI) copy];
    if (spState && !spState.isPaused && [spPlayer respondsToSelector:@selector(pause:)]) {
        [(id<SPTPlayer>)spPlayer pause:nil];
    }

    [self tearDownPlayersKeepingQueues:YES];
    if (!isRetry) _retriedOnError = NO;

    _generation++;
    NSUInteger gen = _generation;
    self.active = YES;
    self.loading = YES;
    self.lastError = nil;
    self.currentTrack = candidate;
    self.resolved = nil;
    if (SGPlayerSpeed() > 0.45 && fabs(SGPlayerSpeed() - 1.0) > 0.01) {
        _playbackRate = (float)SGPlayerSpeed();
    }
    _wantPlaying = YES;
    [_playedIDs addObject:candidate.videoID];
    if (_playedIDs.count > 120) [_playedIDs removeAllObjects];

    [self installRemoteCommands];
    [self loadArtworkForCandidate:candidate];
    [self publishNowPlayingInfo];
    [self postStateChanged];

    [self resolveSpotifyTrackForCandidate:candidate generation:gen];

    if (recordHistory && SGFlag(SGKeyYouTubeAutoplay, YES)) {
        [self refreshRadioFromSeed:candidate.videoID resetExisting:(_rQueue.count < 3)];
    }

    SGYouTubeLog(@"transport starting %@ (%@)", candidate.title ?: candidate.videoID, candidate.videoID);
    __weak SGYouTubeTransport *weakSelf = self;
    SGYouTubeResolve(candidate.videoID, ^(SGYouTubeResolvedVideo *resolved, NSError *error) {
        SGYouTubeTransport *strong = weakSelf;
        if (!strong || strong->_generation != gen || !strong.active) return;
        if (!resolved || error) {
            strong.loading = NO;
            strong.lastError = error.localizedDescription ?: @"Stream extraction failed";
            SGYouTubeLog(@"transport resolve failed: %@", strong.lastError);
            [strong postStateChanged];
            return;
        }
        strong.resolved = resolved;
        if (!strong.currentTrack.title.length && resolved.title.length) strong.currentTrack.title = resolved.title;
        if (!strong.currentTrack.channelName.length && resolved.channelName.length) strong.currentTrack.channelName = resolved.channelName;
        if (strong.currentTrack.durationSeconds <= 0 && resolved.durationSeconds > 0) strong.currentTrack.durationSeconds = resolved.durationSeconds;

        NSMutableArray<NSNumber *> *heights = [NSMutableArray array];
        for (SGYouTubeStreamVariant *v in resolved.videoVariants) [heights addObject:@(v.height)];
        strong.availableHeights = heights;

        [strong configureAudioPlayerForResolved:resolved];
        [strong configureVideoPlayerWithMaxHeight:SGYouTubePreferredMaxHeight() atSeconds:0.0];
        [strong startSyncTimer];
        [strong publishNowPlayingInfo];
        [strong postStateChanged];
    });
}

- (void)loadArtworkForCandidate:(SGYouTubeCandidate *)candidate {
    if (!candidate.videoID.length && !candidate.thumbnailURL) return;
    if ([_artworkVideoID isEqualToString:candidate.videoID] && self.artworkImage) return;
    self.artworkImage = nil;
    _artworkVideoID = [candidate.videoID copy];
    NSString *vid = [candidate.videoID copy];
    __weak SGYouTubeTransport *weakSelf = self;
    SGYouTubeFetchBestArtwork(vid, candidate.thumbnailURL, ^(UIImage *img) {
        SGYouTubeTransport *strong = weakSelf;
        if (!strong || !strong.active || ![strong.currentTrack.videoID isEqualToString:vid] || !img) return;
        strong.artworkImage = img;
        strong->_artworkVideoID = vid;
        [strong publishNowPlayingInfo];
        [strong postStateChanged];
    });
}

#pragma mark - Audio + Video Player Configuration

- (void)unobserveItems {
    if (_observedAudioItem) {
        @try { [_observedAudioItem removeObserver:self forKeyPath:@"status"]; } @catch (NSException *ignored) {}
        _observedAudioItem = nil;
    }
    if (_observedVideoItem) {
        @try { [_observedVideoItem removeObserver:self forKeyPath:@"status"]; } @catch (NSException *ignored) {}
        _observedVideoItem = nil;
    }
}

- (SGYouTubeStreamVariant *)variantForMaxHeight:(NSInteger)maxHeight {
    SGYouTubeStreamVariant *picked = nil;
    for (SGYouTubeStreamVariant *v in _resolved.videoVariants) {
        if (v.height <= maxHeight) picked = v;
    }
    return picked ?: _resolved.videoVariants.firstObject;
}

- (void)configureAudioPlayerForResolved:(SGYouTubeResolvedVideo *)resolved {
    [self unobserveItems];
    if (_audioEndObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_audioEndObserver];
        _audioEndObserver = nil;
    }
    _audioSeeking = NO;
    _queuedAudioSeekTarget = NAN;

    AVURLAsset *aAsset = nil;
    BOOL usesTap = NO;
    if (resolved.audioStream.url) {
        aAsset = SGYouTubeAssetForVariant(resolved.audioStream, resolved.userAgent);
        usesTap = YES;
    } else if (resolved.hlsURL) {
        NSDictionary *opts = resolved.userAgent.length
            ? @{@"AVURLAssetHTTPHeaderFieldsKey": @{@"User-Agent": resolved.userAgent}}
            : nil;
        aAsset = [AVURLAsset URLAssetWithURL:resolved.hlsURL options:opts];
    }
    if (!aAsset) {
        self.loading = NO;
        self.lastError = @"No playable YouTube audio stream";
        return;
    }

    NSUInteger gen = _generation;
    __weak SGYouTubeTransport *weakSelf = self;
    [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback error:nil];
    [AVAudioSession.sharedInstance setActive:YES error:nil];

    void (^attachItem)(AVPlayerItem *, AVMutableAudioMix *, float) = ^(AVPlayerItem *aItem, AVMutableAudioMix *mix, float vol) {
        if (!self.active || self->_generation != gen) return;
        aItem.preferredForwardBufferDuration = 8.0;
        aItem.allowedAudioSpatializationFormats = AVAudioSpatializationFormatNone;
        aItem.audioTimePitchAlgorithm = SGPlayerPitchFollowsSpeed()
            ? AVAudioTimePitchAlgorithmVarispeed
            : AVAudioTimePitchAlgorithmTimeDomain;
        if (mix) aItem.audioMix = mix;

        self->_observedAudioItem = aItem;
        [aItem addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew context:nil];
        self->_audioEndObserver = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                                                                                   object:aItem
                                                                                    queue:nil
                                                                               usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{
                SGYouTubeTransport *strong = weakSelf;
                if (!strong || !strong.active || strong->_generation != gen) return;
                [strong handleTrackEnded];
            });
        }];

        if (!self->_audioPlayer) {
            self->_audioPlayer = [AVPlayer playerWithPlayerItem:aItem];
        } else {
            [self->_audioPlayer replaceCurrentItemWithPlayerItem:aItem];
        }
        self->_audioPlayer.automaticallyWaitsToMinimizeStalling = YES;
        self->_audioPlayer.muted = NO;
        self->_audioPlayer.volume = vol;
        SGDSPSetExternalActive(mix != nil);
        if (self->_wantPlaying) {
            self->_audioPlayer.rate = self.playbackRate;
            [self->_audioPlayer play];
            self->_audioPlayer.rate = self.playbackRate;
        }
    };

    if (usesTap) {
        double loudness = resolved.loudnessDB;
        float fallbackNorm = isnan(loudness) ? 0.59566f : powf(10.0f, -fmaxf(0.0f, fminf(18.0f, (float)loudness)) / 20.0f);
        [aAsset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
            AVAssetTrack *track = tracks.firstObject;
            AVMutableAudioMix *mix = SGYouTubeBuildNormalizedAudioMix(track, loudness);
            dispatch_async(dispatch_get_main_queue(), ^{
                SGYouTubeTransport *strong = weakSelf;
                if (!strong || !strong.active || strong->_generation != gen) return;
                AVPlayerItem *aItem = [AVPlayerItem playerItemWithAsset:aAsset];
                attachItem(aItem, mix, mix ? 1.0f : fallbackNorm);
            });
        }];
    } else {
        AVPlayerItem *aItem = [AVPlayerItem playerItemWithAsset:aAsset];
        attachItem(aItem, nil, 1.0f);
    }
}

- (void)configureVideoPlayerWithMaxHeight:(NSInteger)maxHeight atSeconds:(double)seconds {
    SGYouTubeStreamVariant *videoVar = [self variantForMaxHeight:maxHeight];
    if (!videoVar && !_resolved.hlsURL) return;

    self.activeHeight = videoVar ? videoVar.height : 1080;
    if (videoVar.width > 0 && videoVar.height > 0) {
        self.videoAspectRatio = (double)videoVar.width / (double)videoVar.height;
    }

    NSDictionary *opts = _resolved.userAgent.length
        ? @{@"AVURLAssetHTTPHeaderFieldsKey": @{@"User-Agent": _resolved.userAgent}}
        : nil;
    AVURLAsset *vAsset = videoVar ? SGYouTubeAssetForVariant(videoVar, _resolved.userAgent) : [AVURLAsset URLAssetWithURL:_resolved.hlsURL options:opts];
    if (!vAsset) return;

    AVPlayerItem *vItem = [AVPlayerItem playerItemWithAsset:vAsset];
    if (!videoVar && _resolved.hlsURL) {
        vItem.preferredMaximumResolution = CGSizeMake(maxHeight * 16.0 / 9.0, maxHeight);
    }
    vItem.preferredForwardBufferDuration = 6.0;

    if (!(videoVar.width > 0 && videoVar.height > 0)) {
        NSUInteger gen = _generation;
        __weak SGYouTubeTransport *weakSelf = self;
        [vAsset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
            AVAssetTrack *vt = tracks.firstObject;
            if (!vt) return;
            CGSize nat = CGSizeApplyAffineTransform(vt.naturalSize, vt.preferredTransform);
            double w = fabs(nat.width), h = fabs(nat.height);
            if (w > 10 && h > 10) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    SGYouTubeTransport *strong = weakSelf;
                    if (!strong || strong->_generation != gen) return;
                    strong.videoAspectRatio = w / h;
                    [strong postStateChanged];
                });
            }
        }];
    }

    if (_observedVideoItem) {
        @try { [_observedVideoItem removeObserver:self forKeyPath:@"status"]; } @catch (NSException *ignored) {}
        _observedVideoItem = nil;
    }
    _videoSeeking = NO;
    _queuedVideoSeekTarget = NAN;

    if (!_videoPlayer) {
        _videoPlayer = [AVPlayer playerWithPlayerItem:vItem];
        _videoPlayer.muted = YES;
        _videoPlayer.automaticallyWaitsToMinimizeStalling = YES;
    } else {
        [_videoPlayer replaceCurrentItemWithPlayerItem:vItem];
        _videoPlayer.muted = YES;
        _videoPlayer.automaticallyWaitsToMinimizeStalling = YES;
    }
    _observedVideoItem = vItem;
    [vItem addObserver:self forKeyPath:@"status" options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew context:nil];

    if (seconds > 0.25) [self seekVideoToSeconds:seconds accurate:YES];
    if (_wantPlaying && _videoSurfaceVisible && !_inBackground) [_videoPlayer play];
    else [_videoPlayer pause];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if ([keyPath isEqualToString:@"status"] && [object isKindOfClass:AVPlayerItem.class]) {
        AVPlayerItem *item = (AVPlayerItem *)object;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self.active) return;
            if (item == self->_observedAudioItem && item == self->_audioPlayer.currentItem) {
                if (item.status == AVPlayerItemStatusReadyToPlay) {
                    self.loading = NO;
                    self.lastError = nil;
                    self->_retriedOnError = NO;
                    if (self->_wantPlaying) {
                        [self->_audioPlayer play];
                        self->_audioPlayer.rate = self.playbackRate;
                    }
                    [self publishNowPlayingInfo];
                    [self postStateChanged];
                } else if (item.status == AVPlayerItemStatusFailed) {
                    if (!self->_retriedOnError && self.currentTrack.videoID.length) {
                        self->_retriedOnError = YES;
                        SGYouTubeLog(@"transport retrying fresh extraction after audio failure: %@", item.error.localizedDescription ?: @"");
                        SGYouTubeInvalidateCacheForVideo(self.currentTrack.videoID);
                        [self playInternalCandidate:self.currentTrack isRetry:YES recordHistory:NO];
                        return;
                    }
                    self.loading = NO;
                    self.lastError = item.error.localizedDescription ?: @"YouTube audio failed";
                    SGYouTubeLog(@"transport audio failed: %@", item.error);
                    [self postStateChanged];
                }
                return;
            }
            if (item == self->_observedVideoItem && item == self->_videoPlayer.currentItem) {
                if (item.status == AVPlayerItemStatusReadyToPlay) {
                    double cur = [self currentTimeSeconds];
                    [self seekVideoToSeconds:cur accurate:YES];
                    if (self->_wantPlaying && self.videoSurfaceVisible && !self->_inBackground) {
                        [self.videoPlayer play];
                    } else {
                        [self.videoPlayer pause];
                    }
                    [self postStateChanged];
                } else if (item.status == AVPlayerItemStatusFailed) {
                    SGYouTubeLog(@"transport video item failed (%ldp): %@", (long)self.activeHeight, item.error);
                }
            }
        });
        return;
    }
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

#pragma mark - Queue & Radio

- (void)refreshRadioFromSeed:(NSString *)videoID resetExisting:(BOOL)resetExisting {
    if (videoID.length != 11) return;
    __weak SGYouTubeTransport *weakSelf = self;
    SGYouTubeFetchRadio(videoID, 30, ^(NSArray<SGYouTubeCandidate *> *tracks, NSError *error) {
        SGYouTubeTransport *strong = weakSelf;
        if (!strong || !strong.active) return;
        if (resetExisting) [strong->_rQueue removeAllObjects];
        NSMutableSet<NSString *> *existing = [NSMutableSet setWithSet:strong->_playedIDs];
        for (SGYouTubeCandidate *c in strong->_rQueue) [existing addObject:c.videoID];
        for (SGYouTubeCandidate *c in strong->_uQueue) [existing addObject:c.videoID];
        for (SGYouTubeCandidate *c in tracks) {
            if (!c.videoID.length || [existing containsObject:c.videoID]) continue;
            [existing addObject:c.videoID];
            [strong->_rQueue addObject:c];
        }
        [strong postStateChanged];
    });
}

- (void)playNextCandidate:(SGYouTubeCandidate *)candidate {
    if (!candidate.videoID.length) return;
    if (!_active) {
        [self playCandidate:candidate];
        return;
    }
    [_uQueue insertObject:candidate atIndex:0];
    [self postStateChanged];
}

- (void)addCandidateToQueue:(SGYouTubeCandidate *)candidate {
    if (!candidate.videoID.length) return;
    if (!_active) {
        [self playCandidate:candidate];
        return;
    }
    [_uQueue addObject:candidate];
    [self postStateChanged];
}

- (void)removeUserQueueItemAtIndex:(NSUInteger)index {
    if (index >= _uQueue.count) return;
    [_uQueue removeObjectAtIndex:index];
    [self postStateChanged];
}

- (void)clearUserQueue {
    [_uQueue removeAllObjects];
    [self postStateChanged];
}

- (void)playFromQueueAtIndex:(NSUInteger)index inRadio:(BOOL)inRadio {
    if (!inRadio) {
        if (index >= _uQueue.count) return;
        SGYouTubeCandidate *picked = _uQueue[index];
        [_uQueue removeObjectsInRange:NSMakeRange(0, index + 1)];
        [self playCandidate:picked];
    } else {
        if (index >= _rQueue.count) return;
        SGYouTubeCandidate *picked = _rQueue[index];
        [_rQueue removeObjectsInRange:NSMakeRange(0, index + 1)];
        [self playCandidate:picked];
    }
}

- (BOOL)repeatOne {
    return self.repeatMode == SGYouTubeRepeatOne;
}

- (void)shuffleMutableArray:(NSMutableArray *)arr {
    for (NSUInteger i = arr.count; i > 1; i--) {
        NSUInteger j = arc4random_uniform((uint32_t)i);
        if (j != i - 1) [arr exchangeObjectAtIndex:i - 1 withObjectAtIndex:j];
    }
}

- (void)toggleShuffle {
    _shuffleEnabled = !_shuffleEnabled;
    if (_shuffleEnabled) {
        [self shuffleMutableArray:_uQueue];
        [self shuffleMutableArray:_rQueue];
    }
    [self postStateChanged];
}

- (void)cycleRepeatMode {
    switch (_repeatMode) {
        case SGYouTubeRepeatOff:
            _repeatMode = SGYouTubeRepeatContext;
            break;
        case SGYouTubeRepeatContext:
            _repeatMode = SGYouTubeRepeatOne;
            break;
        case SGYouTubeRepeatOne:
        default:
            _repeatMode = SGYouTubeRepeatOff;
            break;
    }
    [self postStateChanged];
}

- (void)handleTrackEnded {
    if (self.repeatMode == SGYouTubeRepeatOne) {
        [self seekToSeconds:0];
        [self resume];
        return;
    }
    if (self.repeatMode == SGYouTubeRepeatContext && _uQueue.count == 0 && _rQueue.count == 0 &&
        !SGFlag(SGKeyYouTubeAutoplay, YES) && _history.count > 0) {
        SGYouTubeCandidate *first = _history.firstObject;
        if (_history.count > 1) {
            [_uQueue addObjectsFromArray:[_history subarrayWithRange:NSMakeRange(1, _history.count - 1)]];
        }
        if (_currentTrack) [_uQueue addObject:_currentTrack];
        [_history removeAllObjects];
        [self playInternalCandidate:first isRetry:NO recordHistory:NO];
        return;
    }
    [self skipNext];
}

- (void)skipNext {
    if (!_active) return;
    if (_uQueue.count > 0) {
        SGYouTubeCandidate *next = _uQueue.firstObject;
        [_uQueue removeObjectAtIndex:0];
        [self playInternalCandidate:next isRetry:NO recordHistory:YES];
        return;
    }
    if (_playlistReturnTrackURI.length) {
        NSString *trackURI = _playlistReturnTrackURI;
        NSString *ctxURI = _playlistReturnContextURI;
        _playlistReturnTrackURI = nil;
        _playlistReturnContextURI = nil;
        [self stop];
        NSURL *u = [NSURL URLWithString:trackURI];
        id spPlayer = SGPlayer();
        if (u && [spPlayer respondsToSelector:@selector(playTrack:fromContext:)]) {
            NSURL *cu = ctxURI.length ? [NSURL URLWithString:ctxURI] : nil;
            [(NSObject *)spPlayer playTrack:u fromContext:cu];
            return;
        }
        if (u) SGOpenSpotifyURI(u);
        return;
    }
    if (SGFlag(SGKeyYouTubeAutoplay, YES)) {
        if (_rQueue.count > 0) {
            SGYouTubeCandidate *next = _rQueue.firstObject;
            [_rQueue removeObjectAtIndex:0];
            [self playCandidate:next];
            return;
        }
        if (_currentTrack.videoID.length) {
            NSString *seed = _currentTrack.videoID;
            __weak SGYouTubeTransport *weakSelf = self;
            SGYouTubeFetchRadio(seed, 25, ^(NSArray<SGYouTubeCandidate *> *tracks, NSError *error) {
                SGYouTubeTransport *strong = weakSelf;
                if (!strong || !strong.active) return;
                NSMutableArray<SGYouTubeCandidate *> *fresh = [NSMutableArray array];
                for (SGYouTubeCandidate *c in tracks) {
                    if (![strong->_playedIDs containsObject:c.videoID]) [fresh addObject:c];
                }
                SGYouTubeCandidate *next = fresh.firstObject ?: tracks.firstObject;
                if (next) {
                    if (fresh.count > 1) {
                        [strong->_rQueue addObjectsFromArray:[fresh subarrayWithRange:NSMakeRange(1, fresh.count - 1)]];
                    }
                    [strong playCandidate:next];
                } else {
                    [strong pause];
                }
            });
            return;
        }
    }
    [self pause];
}

- (void)skipPrevious {
    if (!_active) return;
    if ([self currentTimeSeconds] > 3.5 || _history.count == 0) {
        [self seekToSeconds:0];
        [self resume];
        return;
    }
    SGYouTubeCandidate *prev = _history.lastObject;
    [_history removeLastObject];
    if (_currentTrack) [_uQueue insertObject:_currentTrack atIndex:0];
    [self playInternalCandidate:prev isRetry:NO recordHistory:NO];
}

#pragma mark - Playback Controls, Seeking & Drift Sync

- (BOOL)isPaused {
    return !_wantPlaying;
}

- (double)currentTimeSeconds {
    if (!_active || !_audioPlayer) return 0;
    double t = CMTimeGetSeconds(_audioPlayer.currentTime);
    return (isfinite(t) && t >= 0) ? t : 0;
}

- (double)durationSeconds {
    if (_resolved.durationSeconds > 0) return _resolved.durationSeconds;
    if (_currentTrack.durationSeconds > 0) return _currentTrack.durationSeconds;
    if (_audioPlayer.currentItem) {
        double d = CMTimeGetSeconds(_audioPlayer.currentItem.duration);
        if (isfinite(d) && d > 0) return d;
    }
    return 0;
}

- (void)syncSpeedAndPitchFromSettings {
    if (_syncingSpeed) return;
    _syncingSpeed = YES;
    double sp = SGPlayerSpeed();
    float clamped = (sp >= 0.49 && sp <= 2.01) ? (float)sp : 1.0f;
    BOOL changedRate = fabsf(_playbackRate - clamped) > 0.005f;
    _playbackRate = clamped;
    AVPlayerItem *item = _audioPlayer.currentItem;
    if (item) {
        NSString *algo = SGPlayerPitchFollowsSpeed() ? AVAudioTimePitchAlgorithmVarispeed : AVAudioTimePitchAlgorithmTimeDomain;
        if (![item.audioTimePitchAlgorithm isEqualToString:algo]) {
            item.audioTimePitchAlgorithm = algo;
        }
    }
    if (_active && _wantPlaying && _audioPlayer && _audioPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
        _audioPlayer.rate = clamped;
        if (_videoSurfaceVisible && !_inBackground && _videoPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
            _videoPlayer.rate = clamped;
        }
    }
    _syncingSpeed = NO;
    if (changedRate) {
        [self publishNowPlayingInfo];
        [self postStateChanged];
    }
}

- (void)setPlaybackRate:(float)playbackRate {
    float clamped = fmaxf(0.5f, fminf(2.0f, playbackRate));
    _playbackRate = clamped;
    AVPlayerItem *item = _audioPlayer.currentItem;
    if (item) {
        NSString *algo = SGPlayerPitchFollowsSpeed() ? AVAudioTimePitchAlgorithmVarispeed : AVAudioTimePitchAlgorithmTimeDomain;
        if (![item.audioTimePitchAlgorithm isEqualToString:algo]) {
            item.audioTimePitchAlgorithm = algo;
        }
    }
    if (_active && _wantPlaying && _audioPlayer) {
        _audioPlayer.rate = clamped;
        if (_videoSurfaceVisible && !_inBackground && _videoPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
            _videoPlayer.rate = clamped;
        }
    }
    [self publishNowPlayingInfo];
    [self postStateChanged];
}

- (void)toggleRepeatOne {
    self.repeatMode = (self.repeatMode == SGYouTubeRepeatOne) ? SGYouTubeRepeatOff : SGYouTubeRepeatOne;
    [self postStateChanged];
}

- (void)pause {
    if (!_active) return;
    _wantPlaying = NO;
    [_audioPlayer pause];
    [_videoPlayer pause];
    [self publishNowPlayingInfo];
    [self postStateChanged];
}

- (void)resume {
    if (!_active) return;
    _suppressSpotifyObserverUntil = CFAbsoluteTimeGetCurrent() + 0.8;
    id spPlayer = SGPlayer();
    SPTPlayerState *spState = SGPlayerState();
    if (spState && !spState.isPaused && [spPlayer respondsToSelector:@selector(pause:)]) {
        [(id<SPTPlayer>)spPlayer pause:nil];
    }
    _wantPlaying = YES;
    [AVAudioSession.sharedInstance setCategory:AVAudioSessionCategoryPlayback error:nil];
    [AVAudioSession.sharedInstance setActive:YES error:nil];
    if (_audioPlayer) {
        [_audioPlayer play];
        _audioPlayer.rate = _playbackRate;
    }
    if (_videoSurfaceVisible && !_inBackground && _videoPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
        [self seekVideoToSeconds:[self currentTimeSeconds] accurate:YES];
        [_videoPlayer play];
    }
    [self publishNowPlayingInfo];
    [self postStateChanged];
}

- (void)togglePlayPause {
    if (!_active) return;
    if (_wantPlaying) [self pause];
    else [self resume];
}

- (double)clampedTarget:(double)raw {
    double d = [self durationSeconds];
    double t = isfinite(raw) ? MAX(0.0, raw) : 0.0;
    if (d > 1.0 && t > d - 0.25) t = d - 0.25;
    return t;
}

- (void)seekVideoToSeconds:(double)rawTarget accurate:(BOOL)accurate {
    if (!_videoPlayer.currentItem) return;
    double target = [self clampedTarget:rawTarget];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (_videoSeeking && now - _videoSeekStartedAt < 1.5) {
        _queuedVideoSeekTarget = target;
        return;
    }
    _videoSeeking = YES;
    _queuedVideoSeekTarget = NAN;
    _videoSeekStartedAt = now;
    CMTime t = CMTimeMakeWithSeconds(target, 600);
    CMTime tol = CMTimeMakeWithSeconds(accurate ? 0.05 : 0.18, 600);
    __weak SGYouTubeTransport *weakSelf = self;
    [_videoPlayer seekToTime:t toleranceBefore:tol toleranceAfter:tol completionHandler:^(BOOL finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGYouTubeTransport *strong = weakSelf;
            if (!strong) return;
            strong->_videoSeeking = NO;
            double queued = strong->_queuedVideoSeekTarget;
            if (isfinite(queued)) {
                strong->_queuedVideoSeekTarget = NAN;
                [strong seekVideoToSeconds:queued accurate:YES];
                return;
            }
            if (strong.active && strong.videoSurfaceVisible && !strong->_inBackground && strong->_wantPlaying) {
                [strong.videoPlayer play];
            }
        });
    }];
}

- (void)seekAudioToSeconds:(double)rawTarget completion:(void (^)(void))done {
    if (!_audioPlayer.currentItem) {
        if (done) done();
        return;
    }
    double target = [self clampedTarget:rawTarget];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (_audioSeeking && now - _audioSeekStartedAt < 1.5) {
        _queuedAudioSeekTarget = target;
        if (done) done();
        return;
    }
    _audioSeeking = YES;
    _queuedAudioSeekTarget = NAN;
    _audioSeekStartedAt = now;
    CMTime t = CMTimeMakeWithSeconds(target, 600);
    CMTime tol = CMTimeMakeWithSeconds(0.05, 600);
    __weak SGYouTubeTransport *weakSelf = self;
    [_audioPlayer seekToTime:t toleranceBefore:tol toleranceAfter:tol completionHandler:^(BOOL finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGYouTubeTransport *strong = weakSelf;
            if (!strong) return;
            strong->_audioSeeking = NO;
            double queued = strong->_queuedAudioSeekTarget;
            if (isfinite(queued)) {
                strong->_queuedAudioSeekTarget = NAN;
                [strong seekAudioToSeconds:queued completion:done];
                return;
            }
            if (strong.active && strong->_wantPlaying) {
                [strong->_audioPlayer play];
                strong->_audioPlayer.rate = strong.playbackRate;
            }
            [strong publishNowPlayingInfo];
            if (done) done();
        });
    }];
}

- (void)seekToSeconds:(double)seconds {
    if (!_active) return;
    double target = [self clampedTarget:seconds];
    [self seekAudioToSeconds:target completion:nil];
    if (_videoSurfaceVisible && !_inBackground) {
        [self seekVideoToSeconds:target accurate:YES];
    }
    [self publishNowPlayingInfo];
}

- (void)selectHeight:(NSInteger)height {
    if (!_active || !_resolved || height == _activeHeight) return;
    double cur = [self currentTimeSeconds];
    SGYouTubeLog(@"transport switching video quality to %ldp", (long)height);
    [self configureVideoPlayerWithMaxHeight:height atSeconds:cur];
    [self postStateChanged];
}

- (void)setVideoSurfaceVisible:(BOOL)videoSurfaceVisible {
    if (_videoSurfaceVisible == videoSurfaceVisible) return;
    _videoSurfaceVisible = videoSurfaceVisible;
    if (!_active || _inBackground) return;
    if (!videoSurfaceVisible) {
        [_videoPlayer pause];
    } else if (_wantPlaying && _videoPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
        [self seekVideoToSeconds:[self currentTimeSeconds] accurate:YES];
        [_videoPlayer play];
    }
}

- (void)startSyncTimer {
    [_syncTimer invalidate];
    __weak SGYouTubeTransport *weakSelf = self;
    _syncTimer = [NSTimer scheduledTimerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer) {
        [weakSelf syncTick];
    }];
}

- (void)syncTick {
    if (!_active) return;
    if (!_wantPlaying || !_videoSurfaceVisible || _inBackground) {
        if (_videoPlayer.rate != 0) [_videoPlayer pause];
        return;
    }
    if (_videoPlayer.currentItem.status != AVPlayerItemStatusReadyToPlay) return;
    if (_audioPlayer.currentItem.status != AVPlayerItemStatusReadyToPlay) return;

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (_videoSeeking && now - _videoSeekStartedAt >= 1.5) _videoSeeking = NO;
    if (_videoSeeking || _audioSeeking) return;

    double target = [self currentTimeSeconds];
    double current = CMTimeGetSeconds(_videoPlayer.currentTime);
    if (!isfinite(target) || !isfinite(current)) return;

    double drift = current - target;
    if (fabs(drift) > 0.35) {
        [self seekVideoToSeconds:target accurate:NO];
    } else if (_videoPlayer.timeControlStatus == AVPlayerTimeControlStatusPaused &&
               target < ([self durationSeconds] > 1 ? [self durationSeconds] - 0.5 : 1e9)) {
        [_videoPlayer play];
    } else if (_videoPlayer.timeControlStatus == AVPlayerTimeControlStatusPlaying &&
               _videoPlayer.currentItem.isPlaybackLikelyToKeepUp) {
        float adj = _playbackRate * (float)fmax(0.96, fmin(1.04, 1.0 - drift * 0.5));
        if (fabsf(_videoPlayer.rate - adj) > 0.008f) _videoPlayer.rate = adj;
    }
}

- (void)didEnterBackground {
    _inBackground = YES;
    if (_active) [_videoPlayer pause];
}

- (void)willEnterForeground {
    _inBackground = NO;
    if (_active && _videoSurfaceVisible && _wantPlaying && _videoPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
        [self seekVideoToSeconds:[self currentTimeSeconds] accurate:YES];
        [_videoPlayer play];
    }
}

- (void)handleAudioRouteChange {
    if (!_active || !_wantPlaying) return;
    __weak SGYouTubeTransport *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGYouTubeTransport *strong = weakSelf;
        if (!strong || !strong.active || !strong->_wantPlaying) return;
        if (strong->_audioPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
            [strong->_audioPlayer play];
            strong->_audioPlayer.rate = strong.playbackRate;
        }
        if (strong.videoSurfaceVisible && !strong->_inBackground && strong.videoPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
            [strong seekVideoToSeconds:[strong currentTimeSeconds] accurate:YES];
            [strong.videoPlayer play];
        }
    });
}

- (void)tearDownPlayersKeepingQueues:(BOOL)keepQueues {
    [_syncTimer invalidate];
    _syncTimer = nil;
    [self unobserveItems];
    if (_audioEndObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_audioEndObserver];
        _audioEndObserver = nil;
    }
    _audioSeeking = NO;
    _queuedAudioSeekTarget = NAN;
    _videoSeeking = NO;
    _queuedVideoSeekTarget = NAN;
    [_audioPlayer pause];
    [_audioPlayer replaceCurrentItemWithPlayerItem:nil];
    [_videoPlayer pause];
    [_videoPlayer replaceCurrentItemWithPlayerItem:nil];
    SGDSPSetExternalActive(NO);
    if (!keepQueues) {
        [_uQueue removeAllObjects];
        [_rQueue removeAllObjects];
    }
}

- (void)stop {
    if (!_active) return;
    _generation++;
    self.active = NO;
    self.loading = NO;
    _wantPlaying = NO;
    _playlistReturnTrackURI = nil;
    _playlistReturnContextURI = nil;
    [self tearDownPlayersKeepingQueues:NO];
    [self uninstallRemoteCommands];
    self.currentTrack = nil;
    self.resolved = nil;
    self.availableHeights = nil;
    [self postStateChanged];
}

- (NSString *)audioStatusText {
    double ldb = _resolved.loudnessDB;
    NSString *norm = isnan(ldb) ? @"-4.5 dB norm" : [NSString stringWithFormat:@"%.1f dB norm", -fmax(0.0, ldb)];
    return [NSString stringWithFormat:@"YouTube Audio · %@ · DSP", norm];
}

#pragma mark - Spotify Observation

- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (!_active) return;
    if (CFAbsoluteTimeGetCurrent() < sg_ytHandlingRemoteUntil) return;
    NSString *uri = SGURIString(state.track.URI);
    BOOL loading = [state respondsToSelector:@selector(isLoading)] && state.isLoading;
    BOOL changedTrack = uri.length && ![uri isEqualToString:_pausedSpotifyTrackURI] && (!state.isPaused || loading);
    BOOL resumedPlaying = state.isPlaying && !state.isPaused && CFAbsoluteTimeGetCurrent() >= _suppressSpotifyObserverUntil;
    if (changedTrack || resumedPlaying) {
        SGYouTubeLog(@"Spotify playback active (%@); stopping standalone YouTube transport", uri ?: @"");
        [self stop];
    }
}

#pragma mark - Lock Screen / Remote Commands

- (void)publishNowPlayingInfo {
    if (!_active || !_currentTrack) return;
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[@"_sgYTOwned"] = @YES;
    NSString *cleanTitle = nil, *cleanArtist = nil;
    SGYouTubeParseTitleAndArtist(_currentTrack.title ?: (_resolved.title ?: @"YouTube"),
                                 _currentTrack.channelName ?: (_resolved.channelName ?: @"YouTube"),
                                 &cleanTitle, &cleanArtist);
    info[MPMediaItemPropertyTitle] = cleanTitle;
    info[MPMediaItemPropertyArtist] = cleanArtist;
    double dur = [self durationSeconds];
    if (dur > 0) info[MPMediaItemPropertyPlaybackDuration] = @(dur);
    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @([self currentTimeSeconds]);
    info[MPNowPlayingInfoPropertyPlaybackRate] = @(_wantPlaying ? _playbackRate : 0.0f);
    if (_artworkImage && [_artworkVideoID isEqualToString:_currentTrack.videoID]) {
        UIImage *img = _artworkImage;
        info[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:img.size requestHandler:^UIImage *(CGSize size) {
            return img;
        }];
    }
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = info;
}

- (void)installRemoteCommands {
    if (_commandsInstalled) return;
    _commandsInstalled = YES;
    MPRemoteCommandCenter *cc = MPRemoteCommandCenter.sharedCommandCenter;
    __weak SGYouTubeTransport *weakSelf = self;

    _cmdPlay = [cc.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        sg_ytHandlingRemoteUntil = CFAbsoluteTimeGetCurrent() + 0.5;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf resume]; });
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    _cmdPause = [cc.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        sg_ytHandlingRemoteUntil = CFAbsoluteTimeGetCurrent() + 0.5;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf pause]; });
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    _cmdToggle = [cc.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        sg_ytHandlingRemoteUntil = CFAbsoluteTimeGetCurrent() + 0.5;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf togglePlayPause]; });
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    _cmdNext = [cc.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        sg_ytHandlingRemoteUntil = CFAbsoluteTimeGetCurrent() + 0.5;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf skipNext]; });
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    _cmdPrev = [cc.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        sg_ytHandlingRemoteUntil = CFAbsoluteTimeGetCurrent() + 0.5;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf skipPrevious]; });
        return MPRemoteCommandHandlerStatusSuccess;
    }];
    _cmdSeek = [cc.changePlaybackPositionCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        if (![e isKindOfClass:MPChangePlaybackPositionCommandEvent.class]) return MPRemoteCommandHandlerStatusCommandFailed;
        double pos = ((MPChangePlaybackPositionCommandEvent *)e).positionTime;
        sg_ytHandlingRemoteUntil = CFAbsoluteTimeGetCurrent() + 0.5;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf seekToSeconds:pos]; });
        return MPRemoteCommandHandlerStatusSuccess;
    }];
}

- (void)uninstallRemoteCommands {
    if (!_commandsInstalled) return;
    _commandsInstalled = NO;
    MPRemoteCommandCenter *cc = MPRemoteCommandCenter.sharedCommandCenter;
    if (_cmdPlay) { [cc.playCommand removeTarget:_cmdPlay]; _cmdPlay = nil; }
    if (_cmdPause) { [cc.pauseCommand removeTarget:_cmdPause]; _cmdPause = nil; }
    if (_cmdToggle) { [cc.togglePlayPauseCommand removeTarget:_cmdToggle]; _cmdToggle = nil; }
    if (_cmdNext) { [cc.nextTrackCommand removeTarget:_cmdNext]; _cmdNext = nil; }
    if (_cmdPrev) { [cc.previousTrackCommand removeTarget:_cmdPrev]; _cmdPrev = nil; }
    if (_cmdSeek) { [cc.changePlaybackPositionCommand removeTarget:_cmdSeek]; _cmdSeek = nil; }
}

@end

#pragma mark - Shared Lyrics Bridge for YouTube Tracks (Vitrine Native Pipeline + Spotify ID Resolution)

static NSMutableDictionary<NSString *, NSString *> *sg_ytResolvedSpotifyIDByVideo;
static NSMutableDictionary<NSString *, NSDictionary *> *sg_ytSpotifyMetaByTrackID;

@implementation SGYouTubeTransport (SGYTSpotifyLyricsResolve)

- (void)resolveSpotifyTrackForCandidate:(SGYouTubeCandidate *)candidate generation:(NSUInteger)gen {
    NSString *vid = candidate.videoID;
    if (!vid.length) return;
    if (!sg_ytResolvedSpotifyIDByVideo) sg_ytResolvedSpotifyIDByVideo = [NSMutableDictionary dictionary];
    if (!sg_ytSpotifyMetaByTrackID) sg_ytSpotifyMetaByTrackID = [NSMutableDictionary dictionary];

    NSString *cachedID = sg_ytResolvedSpotifyIDByVideo[vid] ?: SGYouTubeLookupSpotifyTrackIDForVideo(vid);
    if (cachedID.length == 22) {
        sg_ytResolvedSpotifyIDByVideo[vid] = cachedID;
        NSString *parsedTitle = nil, *parsedArtist = nil;
        SGYouTubeParseTitleAndArtist(candidate.title ?: @"", candidate.channelName ?: @"", &parsedTitle, &parsedArtist);
        if (!sg_ytSpotifyMetaByTrackID[cachedID]) {
            sg_ytSpotifyMetaByTrackID[cachedID] = @{
                @"title": parsedTitle ?: (candidate.title ?: vid),
                @"artist": parsedArtist ?: (candidate.channelName ?: @""),
                @"album": @"",
                @"seconds": @(0),
            };
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            SGKaraokeRequestLyrics(cachedID);
            [self postStateChanged];
        });
        return;
    }

    NSString *ytFallbackKey = [@"yt:" stringByAppendingString:vid];
    NSDictionary<NSString *, NSString *> *headers = SGCurrentSpclientHeaders();
    NSString *auth = headers[@"authorization"];
    NSString *parsedTitle = nil, *parsedArtist = nil;
    SGYouTubeParseTitleAndArtist(candidate.title ?: @"", candidate.channelName ?: @"", &parsedTitle, &parsedArtist);

    if (!auth.length || !parsedTitle.length) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGKaraokeRequestLyrics(ytFallbackKey);
        });
        return;
    }

    NSString *queryStr = parsedArtist.length && ![parsedArtist isEqualToString:@"YouTube"]
        ? [NSString stringWithFormat:@"%@ %@", parsedTitle, parsedArtist]
        : parsedTitle;
    NSString *encoded = [queryStr stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
    if (!encoded.length) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGKaraokeRequestLyrics(ytFallbackKey);
        });
        return;
    }

    NSURL *searchURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.spotify.com/v1/search?type=track&limit=5&q=%@", encoded]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:searchURL];
    req.timeoutInterval = 4.0;
    [req setValue:auth forHTTPHeaderField:@"Authorization"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];

    __weak SGYouTubeTransport *weakSelf = self;
    NSString *targetTitle = SGLyricsFoldedText(SGLyricsBareTitle(parsedTitle));
    NSString *targetArtist = SGLyricsFoldedText(SGLyricsLeadArtist(parsedArtist ?: @""));
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger status = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        id json = (status == 200 && data.length) ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSArray *items = ([json isKindOfClass:NSDictionary.class] && [json[@"tracks"] isKindOfClass:NSDictionary.class]) ? json[@"tracks"][@"items"] : nil;

        NSString *matchedID = nil;
        NSDictionary *matchedMeta = nil;
        NSInteger bestScore = 0;

        if ([items isKindOfClass:NSArray.class]) {
            for (id item in items) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *tid = item[@"id"];
                NSString *tName = item[@"name"];
                if (![tid isKindOfClass:NSString.class] || tid.length != 22 || ![tName isKindOfClass:NSString.class]) continue;

                NSString *firstArtist = @"";
                NSArray *artists = item[@"artists"];
                if ([artists isKindOfClass:NSArray.class] && [artists.firstObject isKindOfClass:NSDictionary.class]) {
                    NSString *an = artists.firstObject[@"name"];
                    if ([an isKindOfClass:NSString.class]) firstArtist = an;
                }
                NSString *albumName = @"";
                if ([item[@"album"] isKindOfClass:NSDictionary.class] && [item[@"album"][@"name"] isKindOfClass:NSString.class]) {
                    albumName = item[@"album"][@"name"];
                }
                NSInteger durSec = [item[@"duration_ms"] respondsToSelector:@selector(integerValue)] ? ([item[@"duration_ms"] integerValue] / 1000) : 0;

                NSString *candT = SGLyricsFoldedText(SGLyricsBareTitle(tName));
                NSString *candA = SGLyricsFoldedText(SGLyricsLeadArtist(firstArtist));
                NSInteger sc = 0;
                if (targetTitle.length && candT.length) {
                    if ([candT isEqualToString:targetTitle]) sc += 40;
                    else if ([candT containsString:targetTitle] || [targetTitle containsString:candT]) sc += 25;
                }
                if (targetArtist.length > 1 && candA.length > 1) {
                    if ([candA isEqualToString:targetArtist] || [candA containsString:targetArtist] || [targetArtist containsString:candA]) sc += 30;
                }
                if (candidate.durationSeconds > 0 && durSec > 0 && fabs(candidate.durationSeconds - durSec) <= 20.0) {
                    sc += 10;
                }
                if (sc >= 50 && sc > bestScore) {
                    bestScore = sc;
                    matchedID = tid;
                    matchedMeta = @{
                        @"title": tName,
                        @"artist": firstArtist,
                        @"album": albumName,
                        @"seconds": @(durSec),
                    };
                }
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            SGYouTubeTransport *strong = weakSelf;
            if (!strong) return;
            if (matchedID) {
                if (!sg_ytResolvedSpotifyIDByVideo) sg_ytResolvedSpotifyIDByVideo = [NSMutableDictionary dictionary];
                if (!sg_ytSpotifyMetaByTrackID) sg_ytSpotifyMetaByTrackID = [NSMutableDictionary dictionary];
                sg_ytResolvedSpotifyIDByVideo[vid] = matchedID;
                sg_ytSpotifyMetaByTrackID[matchedID] = matchedMeta;
                SGYouTubeLog(@"matched YT %@ -> Spotify track %@ for Vitrine lyrics", vid, matchedID);
                if (strong.active && strong->_generation == gen && [strong.currentTrack.videoID isEqualToString:vid]) {
                    SGKaraokeRequestLyrics(matchedID);
                    [strong postStateChanged];
                }
            } else if (strong.active && strong->_generation == gen && [strong.currentTrack.videoID isEqualToString:vid]) {
                SGKaraokeRequestLyrics(ytFallbackKey);
            }
        });
    }] resume];
}

@end

BOOL SGYouTubeLyricsIs(NSString *trackID) {
    return [trackID isKindOfClass:NSString.class] && [trackID hasPrefix:@"yt:"];
}

NSString *SGYouTubeLyricsPlayingTrack(void) {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    if (!xt.active || !xt.currentTrack.videoID.length) return nil;
    NSString *resolvedSP = sg_ytResolvedSpotifyIDByVideo[xt.currentTrack.videoID];
    if (resolvedSP.length == 22) return resolvedSP;
    return [@"yt:" stringByAppendingString:xt.currentTrack.videoID];
}

NSDictionary<NSString *, id> *SGYouTubeLyricsInfo(NSString *trackID) {
    if (!trackID.length) return nil;
    if (sg_ytSpotifyMetaByTrackID[trackID]) return sg_ytSpotifyMetaByTrackID[trackID];
    if (!SGYouTubeLyricsIs(trackID)) return nil;
    NSString *vid = [trackID substringFromIndex:3];
    if (!vid.length) return nil;

    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    SGYouTubeCandidate *match = nil;
    if ([xt.currentTrack.videoID isEqualToString:vid]) {
        match = xt.currentTrack;
    } else {
        for (SGYouTubeCandidate *c in xt.userQueue) {
            if ([c.videoID isEqualToString:vid]) { match = c; break; }
        }
        if (!match) {
            for (SGYouTubeCandidate *c in xt.radioQueue) {
                if ([c.videoID isEqualToString:vid]) { match = c; break; }
            }
        }
    }
    if (!match) return nil;

    NSString *parsedTitle = nil;
    NSString *parsedArtist = nil;
    SGYouTubeParseTitleAndArtist(match.title ?: @"", match.channelName ?: @"", &parsedTitle, &parsedArtist);
    // Keep seconds = 0 for fallback "yt:" queries so BiniLyrics/Unison do not drop MVs over intro/credits duration deltas.
    return @{
        @"title": parsedTitle ?: (match.title ?: vid),
        @"artist": parsedArtist ?: (match.channelName ?: @""),
        @"album": @"",
        @"seconds": @(0),
    };
}

#pragma mark - Lock Screen & Player Hijack Prevention While Active

%hook SPTEsperantoPlayer
- (id)resume:(id)options {
    if ([SGYouTubeTransport shared].active && CFAbsoluteTimeGetCurrent() < sg_ytHandlingRemoteUntil) return nil;
    return %orig;
}
- (id)skipToNextTrackWithOptions:(id)options {
    if ([SGYouTubeTransport shared].active && CFAbsoluteTimeGetCurrent() < sg_ytHandlingRemoteUntil) return nil;
    return %orig;
}
- (id)skipToPreviousTrackWithOptions:(id)options {
    if ([SGYouTubeTransport shared].active && CFAbsoluteTimeGetCurrent() < sg_ytHandlingRemoteUntil) return nil;
    return %orig;
}
- (void)seekTo:(double)seconds {
    if ([SGYouTubeTransport shared].active && CFAbsoluteTimeGetCurrent() < sg_ytHandlingRemoteUntil) return;
    %orig;
}
%end

%hook MPNowPlayingInfoCenter
- (void)setNowPlayingInfo:(NSDictionary *)info {
    if ([SGYouTubeTransport shared].active) {
        if (![info[@"_sgYTOwned"] boolValue]) return;
        NSMutableDictionary *clean = [info mutableCopy];
        [clean removeObjectForKey:@"_sgYTOwned"];
        %orig(clean);
        return;
    }
    %orig;
}
%end

%ctor {
    %init;
    SGRequireClasses(@[@"SPTEsperantoPlayer", @"MPNowPlayingInfoCenter"]);
}
