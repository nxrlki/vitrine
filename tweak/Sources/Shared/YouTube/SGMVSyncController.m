#import "Core/SGCore.h"
#import "Shared/AudioEffects/AudioEffects.h"
#import "Shared/Player/PlayerState.h"
#import "SGYouTube.h"
#import <Accelerate/Accelerate.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <MediaToolbox/MediaToolbox.h>
#import <math.h>
#import <stdatomic.h>

NSNotificationName const SGMVStateDidChangeNotification = @"spotifyglass.mv.stateDidChange";
NSNotificationName const SGMVMatchDidUpdateNotification = @"spotifyglass.mv.matchDidUpdate";

#pragma mark - MTAudioProcessingTap for Normalized YouTube Audio + SGDSPEngine

static atomic_uint sg_sleepGainBits = 0x3f800000u; // 1.0f
static float sg_smoothedSleepGain = 1.0f;

void SGYouTubeSetSleepGain(float gain) {
    float clamped = fmaxf(0.0f, fminf(1.0f, gain));
    uint32_t bits;
    memcpy(&bits, &clamped, sizeof bits);
    atomic_store_explicit(&sg_sleepGainBits, bits, memory_order_release);
}

float SGYouTubeSleepGain(void) {
    uint32_t bits = atomic_load_explicit(&sg_sleepGainBits, memory_order_acquire);
    float val;
    memcpy(&val, &bits, sizeof val);
    return val;
}

typedef struct {
    double loudnessDB;
    double sampleRate;
    UInt32 formatFlags;
    UInt32 bytesPerSample;
    UInt32 channels;
    BOOL prepared;
} SGYTAudioTapContext;

static inline float ytReadSample(const void *data, UInt32 index, UInt32 bytes, BOOL isFloat, UInt32 fraction) {
    if (bytes == 4) {
        if (isFloat) return ((const float *)data)[index];
        int32_t value = ((const int32_t *)data)[index];
        return fraction ? (float)((double)value / (double)(1u << fraction)) : (float)(value / 2147483648.0);
    }
    return ((const int16_t *)data)[index] / 32768.0f;
}

static inline void ytWriteSample(void *data, UInt32 index, float value, UInt32 bytes, BOOL isFloat, UInt32 fraction) {
    if (bytes == 4 && isFloat) {
        ((float *)data)[index] = value;
        return;
    }
    if (bytes == 4) {
        double scale = fraction ? (double)(1u << fraction) : 2147483648.0;
        ((int32_t *)data)[index] = (int32_t)llrint(fmax(-2147483648.0, fmin(value * scale, 2147483647.0)));
    } else {
        ((int16_t *)data)[index] = (int16_t)lrintf(fmaxf(-32768, fminf(value * 32768, 32767)));
    }
}

static void ytTapInit(MTAudioProcessingTapRef tap, void *clientInfo, void **tapStorageOut) {
    *tapStorageOut = clientInfo;
}

static void ytTapFinalize(MTAudioProcessingTapRef tap) {
    SGYTAudioTapContext *ctx = MTAudioProcessingTapGetStorage(tap);
    if (ctx) free(ctx);
}

static void ytTapPrepare(MTAudioProcessingTapRef tap, CMItemCount maxFrames, const AudioStreamBasicDescription *processingFormat) {
    SGYTAudioTapContext *ctx = MTAudioProcessingTapGetStorage(tap);
    if (!ctx || !processingFormat) return;
    ctx->sampleRate = processingFormat->mSampleRate > 0 ? processingFormat->mSampleRate : 44100.0;
    ctx->formatFlags = processingFormat->mFormatFlags;
    ctx->bytesPerSample = processingFormat->mBitsPerChannel >= 8 ? processingFormat->mBitsPerChannel / 8 : 4;
    ctx->channels = processingFormat->mChannelsPerFrame >= 1 ? processingFormat->mChannelsPerFrame : 2;
    ctx->prepared = YES;
    SGDSPPrepareExternal(ctx->sampleRate);
    SGDSPSetExternalActive(YES);
    SGYouTubeLog(@"audio tap prepared at %.0f Hz ch=%u bits=%u float=%d split=%d (loudnessDb=%.1f)",
                 ctx->sampleRate, (unsigned)ctx->channels, (unsigned)(ctx->bytesPerSample * 8),
                 (ctx->formatFlags & kAudioFormatFlagIsFloat) != 0,
                 (ctx->formatFlags & kAudioFormatFlagIsNonInterleaved) != 0,
                 isnan(ctx->loudnessDB) ? -4.5 : ctx->loudnessDB);
}

static void ytTapUnprepare(MTAudioProcessingTapRef tap) {
    SGDSPSetExternalActive(NO);
}

static void ytTapProcess(MTAudioProcessingTapRef tap, CMItemCount numberFrames, MTAudioProcessingTapFlags flags,
                         AudioBufferList *bufferListInOut, CMItemCount *numberFramesOut, MTAudioProcessingTapFlags *flagsOut) {
    OSStatus status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, NULL, numberFramesOut);
    if (status != noErr || !numberFramesOut || *numberFramesOut <= 0) return;

    SGYTAudioTapContext *ctx = MTAudioProcessingTapGetStorage(tap);
    UInt32 frames = (UInt32)*numberFramesOut;
    // Normalize down to Spotify's ~-14 LUFS headroom so Audio Effects never slam into the -0.1 dBFS limiter.
    float normGain = (!ctx || isnan(ctx->loudnessDB))
        ? 0.59566f // -4.5 dB safe fallback when extractor didn't provide loudnessDb
        : powf(10.0f, -fmaxf(0.0f, fminf(18.0f, (float)ctx->loudnessDB)) / 20.0f);
    float targetSleep = SGYouTubeSleepGain();
    float step = 0.02f;
    float sleepNow = sg_smoothedSleepGain + fmaxf(-step, fminf(targetSleep - sg_smoothedSleepGain, step));
    sg_smoothedSleepGain = sleepNow;
    float preGain = normGain * sleepNow;
    double rate = ctx && ctx->sampleRate > 0 ? ctx->sampleRate : 44100.0;

    UInt32 formatFlags = ctx ? ctx->formatFlags : (kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved);
    UInt32 bytes = ctx && (ctx->bytesPerSample == 2 || ctx->bytesPerSample == 4) ? ctx->bytesPerSample : 4;
    BOOL isFloat = (formatFlags & kAudioFormatFlagIsFloat) != 0;
    BOOL split = (formatFlags & kAudioFormatFlagIsNonInterleaved) != 0 || bufferListInOut->mNumberBuffers >= 2;
    UInt32 fraction = (formatFlags & kLinearPCMFormatFlagsSampleFractionMask) >> kLinearPCMFormatFlagsSampleFractionShift;
    UInt32 ch = split ? bufferListInOut->mNumberBuffers : (bufferListInOut->mNumberBuffers > 0 ? MAX(1u, bufferListInOut->mBuffers[0].mNumberChannels) : 0);
    if (ch < 1 || !bufferListInOut->mNumberBuffers) return;

    if (split && isFloat && bytes == 4 && bufferListInOut->mNumberBuffers >= 2 &&
        bufferListInOut->mBuffers[0].mData && bufferListInOut->mBuffers[1].mData) {
        float *l = (float *)bufferListInOut->mBuffers[0].mData;
        float *r = (float *)bufferListInOut->mBuffers[1].mData;
        vDSP_vsmul(l, 1, &preGain, l, 1, frames);
        vDSP_vsmul(r, 1, &preGain, r, 1, frames);
        SGDSPProcessExternal(l, r, frames, rate);
    } else if (bufferListInOut->mBuffers[0].mData) {
        float scratchL[4096], scratchR[4096];
        const void *first = bufferListInOut->mBuffers[0].mData;
        const void *second = (split && bufferListInOut->mNumberBuffers > 1 && bufferListInOut->mBuffers[1].mData)
            ? bufferListInOut->mBuffers[1].mData : first;
        void *firstOut = bufferListInOut->mBuffers[0].mData;
        void *secondOut = (split && bufferListInOut->mNumberBuffers > 1 && bufferListInOut->mBuffers[1].mData)
            ? bufferListInOut->mBuffers[1].mData : firstOut;
        UInt32 stride = split ? 1 : ch;
        UInt32 secondOffset = (!split && ch > 1) ? 1 : 0;
        for (UInt32 done = 0; done < frames;) {
            UInt32 count = MIN(frames - done, (UInt32)4096);
            for (UInt32 i = 0; i < count; i++) {
                UInt32 at = (done + i) * stride;
                scratchL[i] = ytReadSample(first, at, bytes, isFloat, fraction) * preGain;
                scratchR[i] = ytReadSample(second, at + secondOffset, bytes, isFloat, fraction) * preGain;
            }
            SGDSPProcessExternal(scratchL, scratchR, count, rate);
            for (UInt32 i = 0; i < count; i++) {
                UInt32 at = (done + i) * stride;
                if (ch == 1) {
                    ytWriteSample(firstOut, at, 0.5f * (scratchL[i] + scratchR[i]), bytes, isFloat, fraction);
                } else {
                    ytWriteSample(firstOut, at, scratchL[i], bytes, isFloat, fraction);
                    ytWriteSample(secondOut, at + secondOffset, scratchR[i], bytes, isFloat, fraction);
                }
            }
            done += count;
        }
    }
}

AVMutableAudioMix *SGYouTubeBuildNormalizedAudioMix(AVAssetTrack *track, double loudnessDB) {
    if (!track) return nil;
    SGYTAudioTapContext *ctx = calloc(1, sizeof(SGYTAudioTapContext));
    ctx->loudnessDB = loudnessDB;
    ctx->sampleRate = 44100.0;
    ctx->formatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved;
    ctx->bytesPerSample = 4;
    ctx->channels = 2;

    MTAudioProcessingTapCallbacks callbacks;
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.clientInfo = ctx;
    callbacks.init = ytTapInit;
    callbacks.finalize = ytTapFinalize;
    callbacks.prepare = ytTapPrepare;
    callbacks.unprepare = ytTapUnprepare;
    callbacks.process = ytTapProcess;

    MTAudioProcessingTapRef tap = NULL;
    if (MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) != noErr || !tap) {
        free(ctx);
        return nil;
    }
    AVMutableAudioMixInputParameters *params = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    params.audioTapProcessor = tap;
    CFRelease(tap);

    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[params];
    return mix;
}

#pragma mark - Background Onset-Envelope Intro Cross-Correlation

enum { kProbeRate = 16000, kProbeMaxSamples = 16000 * 48, kSpCapSeconds = 4 };
static float *sg_spBuf;
static uint32_t sg_spCapLen, sg_spCapFill;
static double sg_spCapRate;
static atomic_bool sg_spArming, sg_spDone;

static void secondaryCapture(const float *samples, uint32_t count, double sampleRate) {
    if (!atomic_load_explicit(&sg_spArming, memory_order_acquire) || atomic_load_explicit(&sg_spDone, memory_order_relaxed)) return;
    if (!sg_spBuf || !samples || !count || sampleRate <= 0) return;
    if (sg_spCapRate <= 0) {
        sg_spCapRate = sampleRate;
        sg_spCapLen = (uint32_t)MIN((double)(kSpCapSeconds * 96000), kSpCapSeconds * sampleRate);
    }
    uint32_t room = sg_spCapLen > sg_spCapFill ? sg_spCapLen - sg_spCapFill : 0;
    uint32_t take = MIN(count, room);
    if (take > 0) {
        memcpy(sg_spBuf + sg_spCapFill, samples, take * sizeof(float));
        sg_spCapFill += take;
    }
    if (sg_spCapFill >= sg_spCapLen) {
        atomic_store_explicit(&sg_spDone, true, memory_order_release);
        atomic_store_explicit(&sg_spArming, false, memory_order_release);
    }
}

static NSArray<NSNumber *> *onsetEnvelope100Hz(const float *pcm, uint32_t count, double sampleRate) {
    if (!pcm || !count || sampleRate < 4000) return nil;
    uint32_t hop = (uint32_t)llround(sampleRate / 100.0);
    if (hop < 10) return nil;
    uint32_t frames = count / hop;
    if (frames < 50) return nil;
    NSMutableArray<NSNumber *> *env = [NSMutableArray arrayWithCapacity:frames];
    float prevLog = -6.0f;
    for (uint32_t f = 0; f < frames; f++) {
        float meanSq = 0;
        vDSP_measqv(pcm + f * hop, 1, &meanSq, hop);
        float logE = log10f(sqrtf(meanSq) + 1e-4f);
        float diff = f == 0 ? 0.0f : fmaxf(0.0f, logE - prevLog);
        prevLog = logE;
        [env addObject:@(diff)];
    }
    return env;
}

#pragma mark - SGMVSyncController

@interface SGMVSyncController () <SGPlayerStateObserver>
@property (nonatomic, strong, readwrite) AVPlayer *videoPlayer;
@property (nonatomic, strong, readwrite) SGYouTubeResolvedVideo *resolved;
@property (nonatomic, strong, readwrite) SGYouTubeMatch *activeMatch;
@property (nonatomic, strong, readwrite) SGYouTubeMatch *currentTrackMatch;
@property (nonatomic, copy, readwrite) NSString *currentTrackURI;
@property (nonatomic, readwrite) BOOL active;
@property (nonatomic, readwrite) BOOL loading;
@property (nonatomic, copy, readwrite) NSString *lastError;
@property (nonatomic, readwrite) NSInteger activeHeight;
@property (nonatomic, copy, readwrite) NSArray<NSNumber *> *availableHeights;
@property (nonatomic, readwrite) SGYouTubeMVAudioMode audioMode;
@property (nonatomic, readwrite) double introOffset;
@property (nonatomic, readwrite) double manualNudge;
@property (nonatomic, readwrite) BOOL offsetSynced;
@property (nonatomic, readwrite) double videoAspectRatio;
- (void)startInternalWithMatch:(SGYouTubeMatch *)match isRetry:(BOOL)isRetry;
- (void)stopYouTubeAudio;
- (void)seekVideoToSeconds:(double)rawTarget accurate:(BOOL)accurate;
- (void)seekAudioToSeconds:(double)rawTarget completion:(void (^)(void))done;
- (double)clampedMediaTarget:(double)rawTarget;
- (void)postStateChanged;
@end

@implementation SGMVSyncController {
    AVPlayer *_audioPlayer;
    AVPlayerItem *_observedVideoItem;
    AVPlayerItem *_observedAudioItem;
    id _audioEndObserver;
    NSTimer *_syncTimer;
    NSUInteger _generation;
    NSUInteger _audioSwitchToken;
    BOOL _inBackground;
    BOOL _correlating;
    BOOL _pendingFromSpotify;
    double _pendingTargetPos;
    double _trackDuration;
    BOOL _videoSeeking;
    double _queuedVideoSeekTarget;
    CFAbsoluteTime _videoSeekStartedAt;
    BOOL _audioSeeking;
    double _queuedAudioSeekTarget;
    CFAbsoluteTime _audioSeekStartedAt;
    double _lastSpotifyPos;
    BOOL _retriedResolveOnError;
}

+ (instancetype)shared {
    static SGMVSyncController *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [SGMVSyncController new]; });
    return inst;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _videoAspectRatio = 16.0 / 9.0;
    _audioMode = (SGYouTubeMVAudioMode)SGInt(SGKeyYouTubeAudioMode, SGYouTubeMVAudioTrack);
    _queuedVideoSeekTarget = NAN;
    _queuedAudioSeekTarget = NAN;
    _lastSpotifyPos = NAN;
    SGAddPlayerStateObserver(self);
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self didEnterBackground]; });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self willEnterForeground]; });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self handleAudioRouteChange]; });
    }];
    SPTPlayerState *now = SGPlayerState();
    if (now) [self playerStateDidChange:now];
    return self;
}

- (void)dealloc {
    [self unobserveVideoItem];
    [self unobserveAudioItem];
    SGDSPSetMuteSpotifyOutput(NO);
    if (_audioEndObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_audioEndObserver];
        _audioEndObserver = nil;
    }
}

- (void)unobserveVideoItem {
    if (_observedVideoItem) {
        @try {
            [_observedVideoItem removeObserver:self forKeyPath:@"status"];
        } @catch (NSException *ignored) {}
        _observedVideoItem = nil;
    }
}

- (void)unobserveAudioItem {
    if (_observedAudioItem) {
        @try {
            [_observedAudioItem removeObserver:self forKeyPath:@"status"];
        } @catch (NSException *ignored) {}
        _observedAudioItem = nil;
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if ([keyPath isEqualToString:@"status"] && [object isKindOfClass:AVPlayerItem.class]) {
        AVPlayerItem *item = (AVPlayerItem *)object;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (item == self->_observedAudioItem && item == self->_audioPlayer.currentItem && self.active) {
                if (item.status == AVPlayerItemStatusReadyToPlay) {
                    if (self.audioMode == SGYouTubeMVAudioVideo) {
                        double liveTarget = [self clampedMediaTarget:[self spotifyPositionSeconds] + self.introOffset + self.manualNudge];
                        NSUInteger tok = self->_audioSwitchToken;
                        [self seekAudioToSeconds:liveTarget completion:^{
                            if (!self.active || self.audioMode != SGYouTubeMVAudioVideo || self->_audioSwitchToken != tok) return;
                            SGDSPSetMuteSpotifyOutput(YES);
                            if (![self spotifyIsPaused]) {
                                [self->_audioPlayer play];
                            } else {
                                [self->_audioPlayer pause];
                            }
                            [self postStateChanged];
                        }];
                    }
                } else if (item.status == AVPlayerItemStatusFailed) {
                    SGYouTubeLog(@"YT Audio item failed: %@", item.error);
                    SGDSPSetMuteSpotifyOutput(NO);
                    self.audioMode = SGYouTubeMVAudioTrack;
                    [self stopYouTubeAudio];
                    [self postStateChanged];
                }
                return;
            }
            if (item != self->_observedVideoItem || item != self->_videoPlayer.currentItem || !self.active) return;
            if (item.status == AVPlayerItemStatusReadyToPlay) {
                self.loading = NO;
                self.lastError = nil;
                self->_retriedResolveOnError = NO;
                double pos = self->_pendingFromSpotify
                    ? MAX(0, [self currentPlaybackTimeSeconds] + self.introOffset + self.manualNudge)
                    : MAX(0, self->_pendingTargetPos);
                [self seekVideoToSeconds:pos accurate:YES];
                if (![self isPaused] && self.surfaceVisible && !self->_inBackground) {
                    [self.videoPlayer play];
                } else {
                    [self.videoPlayer pause];
                }
                SGYouTubeLog(@"MV ready (%ldp) at %.1fs", (long)self.activeHeight, pos);
                [self postStateChanged];
            } else if (item.status == AVPlayerItemStatusFailed) {
                if (!self->_retriedResolveOnError && self.activeMatch.videoID.length) {
                    self->_retriedResolveOnError = YES;
                    SGYouTubeLog(@"MV retrying fresh extraction after %ldp error: %@",
                                 (long)self.activeHeight, item.error.localizedDescription ?: @"");
                    SGYouTubeInvalidateCacheForVideo(self.activeMatch.videoID);
                    [self startInternalWithMatch:self.activeMatch isRetry:YES];
                    return;
                }
                self.loading = NO;
                self.lastError = item.error.localizedDescription ?: @"Video stream failed";
                SGYouTubeLog(@"MV playback failed (%ldp): %@", (long)self.activeHeight, item.error);
                [self postStateChanged];
            }
        });
        return;
    }
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}

- (void)postStateChanged {
    [NSNotificationCenter.defaultCenter postNotificationName:SGMVStateDidChangeNotification object:self];
}

- (void)postMatchUpdated {
    [NSNotificationCenter.defaultCenter postNotificationName:SGMVMatchDidUpdateNotification object:self];
}

#pragma mark - Track Observation & Auto-Match

- (void)playerStateDidChange:(SPTPlayerState *)state {
    NSString *uri = SGURIString(state.track.URI);
    BOOL isSpotifyTrack = [uri hasPrefix:@"spotify:track:"];
    if (!isSpotifyTrack) {
        if (_active) [self stopRestoringSpotify:NO];
        if (_currentTrackURI) {
            _currentTrackURI = nil;
            _currentTrackMatch = nil;
            _lastSpotifyPos = NAN;
            [self postMatchUpdated];
        }
        return;
    }

    if (![uri isEqualToString:_currentTrackURI]) {
        _currentTrackURI = [uri copy];
        _currentTrackMatch = nil;
        _trackDuration = state.duration;
        _lastSpotifyPos = NAN;
        _retriedResolveOnError = NO;
        if (_active) [self stopRestoringSpotify:NO];

        if (!SGEnabled(SGKeyYouTubeEnabled)) {
            [self postMatchUpdated];
            return;
        }

        SGYouTubeMatch *cached = SGYouTubeCachedMatch(uri);
        if (cached) {
            _currentTrackMatch = cached;
            [self postMatchUpdated];
        } else if (SGEnabled(SGKeyYouTubeAutoMatch)) {
            [self postMatchUpdated];
            NSString *title = state.track.trackTitle ?: @"";
            NSString *artist = state.track.artistName ?: @"";
            double dur = state.duration;
            __weak SGMVSyncController *weakSelf = self;
            SGYouTubeMatchTrack(uri, title, artist, dur, ^(SGYouTubeMatch *match) {
                SGMVSyncController *strong = weakSelf;
                if (!strong || ![strong.currentTrackURI isEqualToString:uri]) return;
                strong.currentTrackMatch = match;
                [strong postMatchUpdated];
            });
        } else {
            [self postMatchUpdated];
        }
    } else if (state.duration > 0) {
        _trackDuration = state.duration;
    }

    double spPos = [self spotifyPositionSeconds];
    if (_active) {
        if ([self spotifyIsPaused]) {
            [_videoPlayer pause];
            if (_audioMode == SGYouTubeMVAudioVideo) [_audioPlayer pause];
        } else {
            BOOL jumped = isfinite(_lastSpotifyPos) && fabs(spPos - _lastSpotifyPos) > 0.75;
            if (jumped) {
                double mediaTarget = spPos + _introOffset + _manualNudge;
                [self seekVideoToSeconds:mediaTarget accurate:YES];
                if (_audioMode == SGYouTubeMVAudioVideo) [self seekAudioToSeconds:mediaTarget completion:nil];
            }
            [self syncVideoTick];
        }
    }
    _lastSpotifyPos = spPos;
}

#pragma mark - Start / Stop

- (void)startForCurrentTrackWithMatch:(SGYouTubeMatch *)match {
    [self startInternalWithMatch:match isRetry:NO];
}

- (void)startInternalWithMatch:(SGYouTubeMatch *)match isRetry:(BOOL)isRetry {
    if (!match.videoID.length || !SGEnabled(SGKeyYouTubeEnabled)) return;
    if ([SGYouTubeTransport shared].active) [[SGYouTubeTransport shared] stop];
    [self tearDownPlayers];
    if (!isRetry) _retriedResolveOnError = NO;

    _generation++;
    NSUInteger gen = _generation;
    _active = YES;
    _loading = YES;
    _lastError = nil;
    _activeMatch = match;
    _currentTrackMatch = match;
    _introOffset = match.introOffset;
    _manualNudge = 0;
    _offsetSynced = (fabs(match.introOffset) > 0.001);
    _audioMode = (SGYouTubeMVAudioMode)SGInt(SGKeyYouTubeAudioMode, SGYouTubeMVAudioTrack);
    [self postStateChanged];

    __weak SGMVSyncController *weakSelf = self;
    SGYouTubeResolve(match.videoID, ^(SGYouTubeResolvedVideo *resolved, NSError *error) {
        SGMVSyncController *strong = weakSelf;
        if (!strong || strong->_generation != gen || !strong.active) return;
        if (!resolved || error) {
            strong.loading = NO;
            strong.lastError = error.localizedDescription ?: @"Stream extraction failed";
            SGYouTubeLog(@"MV start failed: %@", strong.lastError);
            [strong postStateChanged];
            return;
        }
        strong.resolved = resolved;
        NSMutableArray<NSNumber *> *heights = [NSMutableArray array];
        for (SGYouTubeStreamVariant *v in resolved.videoVariants) [heights addObject:@(v.height)];
        strong.availableHeights = heights;
        [strong configurePlayersWithMaxHeight:SGYouTubePreferredMaxHeight() startAtSpotifyPos:YES];
        [strong startSyncTimer];
        [strong postStateChanged];

        if (!strong.offsetSynced &&
            strong->_trackDuration > 20 && fabs(resolved.durationSeconds - strong->_trackDuration) > 2.0 &&
            resolved.lowAudioStream.url) {
            [strong runIntroOffsetCorrelationForGen:gen];
        }
    });
}

- (SGYouTubeStreamVariant *)variantForMaxHeight:(NSInteger)maxHeight {
    SGYouTubeStreamVariant *picked = nil;
    for (SGYouTubeStreamVariant *v in _resolved.videoVariants) {
        if (v.height <= maxHeight) picked = v;
    }
    return picked ?: _resolved.videoVariants.firstObject;
}

- (AVURLAsset *)assetForURL:(NSURL *)url {
    if (!url) return nil;
    NSDictionary *opts = _resolved.userAgent.length
        ? @{@"AVURLAssetHTTPHeaderFieldsKey": @{@"User-Agent": _resolved.userAgent}}
        : nil;
    return [AVURLAsset URLAssetWithURL:url options:opts];
}

- (void)configurePlayersWithMaxHeight:(NSInteger)maxHeight startAtSpotifyPos:(BOOL)fromSpotify {
    double targetPos = fromSpotify ? ([self spotifyPositionSeconds] + _introOffset + _manualNudge) : [self currentPlaybackTimeSeconds];
    if (targetPos < 0) targetPos = 0;

    SGYouTubeStreamVariant *videoVar = [self variantForMaxHeight:maxHeight];
    if (!videoVar && !_resolved.hlsURL) {
        _loading = NO;
        _lastError = @"No playable video URL";
        return;
    }

    _loading = YES;
    _lastError = nil;
    _pendingFromSpotify = fromSpotify;
    _pendingTargetPos = targetPos;
    _activeHeight = videoVar ? videoVar.height : 1080;

    if (videoVar.width > 0 && videoVar.height > 0) {
        _videoAspectRatio = (double)videoVar.width / (double)videoVar.height;
    }

    AVURLAsset *vAsset = videoVar ? SGYouTubeAssetForVariant(videoVar, _resolved.userAgent) : [self assetForURL:_resolved.hlsURL];
    if (!vAsset) {
        _loading = NO;
        _lastError = @"Unable to build video asset";
        return;
    }

    AVPlayerItem *vItem = [AVPlayerItem playerItemWithAsset:vAsset];
    if (!videoVar && _resolved.hlsURL) {
        vItem.preferredMaximumResolution = CGSizeMake(maxHeight * 16.0 / 9.0, maxHeight);
    }
    vItem.preferredForwardBufferDuration = 6.0;

    if (!(videoVar.width > 0 && videoVar.height > 0)) {
        __weak SGMVSyncController *weakSelf = self;
        [vAsset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
            AVAssetTrack *vt = tracks.firstObject;
            if (!vt) return;
            CGSize nat = CGSizeApplyAffineTransform(vt.naturalSize, vt.preferredTransform);
            double w = fabs(nat.width), h = fabs(nat.height);
            if (w > 10 && h > 10) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    SGMVSyncController *strong = weakSelf;
                    if (!strong) return;
                    strong.videoAspectRatio = w / h;
                    [strong postStateChanged];
                });
            }
        }];
    }

    [self unobserveVideoItem];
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

    [self seekVideoToSeconds:targetPos accurate:YES];

    if (_audioMode == SGYouTubeMVAudioVideo && _resolved.audioStream.url) {
        [self startYouTubeAudioAtSeconds:targetPos];
    } else {
        [self stopYouTubeAudio];
    }
    if (![self spotifyIsPaused] && _surfaceVisible && !_inBackground) [_videoPlayer play];
    else [_videoPlayer pause];
}

- (void)startYouTubeAudioAtSeconds:(double)seconds {
    if (!_resolved.audioStream.url) {
        _audioMode = SGYouTubeMVAudioTrack;
        SGDSPSetMuteSpotifyOutput(NO);
        return;
    }

    NSUInteger token = ++_audioSwitchToken;
    [self unobserveAudioItem];
    if (_audioEndObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_audioEndObserver];
        _audioEndObserver = nil;
    }
    _audioSeeking = NO;
    _queuedAudioSeekTarget = NAN;

    AVURLAsset *aAsset = SGYouTubeAssetForVariant(_resolved.audioStream, _resolved.userAgent);
    double loudness = _resolved.loudnessDB;
    __weak SGMVSyncController *weakSelf = self;

    [aAsset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
        AVAssetTrack *track = tracks.firstObject;
        AVMutableAudioMix *mix = SGYouTubeBuildNormalizedAudioMix(track, loudness);
        dispatch_async(dispatch_get_main_queue(), ^{
            SGMVSyncController *strong = weakSelf;
            if (!strong || !strong.active || strong.audioMode != SGYouTubeMVAudioVideo || strong->_audioSwitchToken != token) return;

            AVPlayerItem *aItem = [AVPlayerItem playerItemWithAsset:aAsset];
            aItem.preferredForwardBufferDuration = 6.0;
            // AirPods Pro 2 Spatial Audio / Spatialize Stereo conflicts with MTAudioProcessingTap unless disabled on the item.
            aItem.allowedAudioSpatializationFormats = AVAudioSpatializationFormatNone;
            if (mix) {
                aItem.audioMix = mix;
                SGDSPSetExternalActive(YES);
            }
            float fallbackNorm = isnan(loudness) ? 0.59566f : powf(10.0f, -fmaxf(0.0f, fminf(18.0f, (float)loudness)) / 20.0f);

            strong->_observedAudioItem = aItem;
            [aItem addObserver:strong forKeyPath:@"status" options:NSKeyValueObservingOptionInitial | NSKeyValueObservingOptionNew context:nil];

            strong->_audioEndObserver = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                                                                                       object:aItem
                                                                                        queue:nil
                                                                                   usingBlock:^(NSNotification *note) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    SGMVSyncController *sc = weakSelf;
                    if (!sc || !sc.active || sc.audioMode != SGYouTubeMVAudioVideo || sc->_audioSwitchToken != token) return;
                    // If MV ends earlier than Spotify's track, unmute Spotify cleanly rather than cutting off the track.
                    [sc stopYouTubeAudio];
                    sc.audioMode = SGYouTubeMVAudioTrack;
                    [sc postStateChanged];
                });
            }];

            if (!strong->_audioPlayer) {
                strong->_audioPlayer = [AVPlayer playerWithPlayerItem:aItem];
            } else {
                [strong->_audioPlayer replaceCurrentItemWithPlayerItem:aItem];
            }
            strong->_audioPlayer.automaticallyWaitsToMinimizeStalling = YES;
            strong->_audioPlayer.muted = NO;
            strong->_audioPlayer.volume = mix ? 1.0f : fallbackNorm;
        });
    }];
}

- (void)stopYouTubeAudio {
    _audioSwitchToken++;
    [self unobserveAudioItem];
    if (_audioEndObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_audioEndObserver];
        _audioEndObserver = nil;
    }
    _audioSeeking = NO;
    _queuedAudioSeekTarget = NAN;
    [_audioPlayer pause];
    [_audioPlayer replaceCurrentItemWithPlayerItem:nil];
    SGDSPSetMuteSpotifyOutput(NO);
    SGDSPSetExternalActive(NO);
}

- (void)tearDownPlayers {
    [_syncTimer invalidate];
    _syncTimer = nil;
    [self unobserveVideoItem];
    _videoSeeking = NO;
    _queuedVideoSeekTarget = NAN;
    _lastSpotifyPos = NAN;
    atomic_store_explicit(&sg_spArming, false, memory_order_release);
    SGAudioSetSecondaryReader(NULL);
    [self stopYouTubeAudio];
    [_videoPlayer pause];
    [_videoPlayer replaceCurrentItemWithPlayerItem:nil];
    _resolved = nil;
}

- (void)stopRestoringSpotify:(BOOL)restoreSpotify {
    if (!_active) return;
    _generation++;
    _active = NO;
    _loading = NO;
    [self tearDownPlayers];
    _activeMatch = nil;
    [self postStateChanged];
}

#pragma mark - Controls & Mode Switches

- (void)selectHeight:(NSInteger)height {
    if (!_active || !_resolved || height == _activeHeight) return;
    SGYouTubeLog(@"switching MV resolution to %ldp", (long)height);
    [self configurePlayersWithMaxHeight:height startAtSpotifyPos:YES];
    [self postStateChanged];
}

- (void)setAudioMode:(SGYouTubeMVAudioMode)mode {
    if (_audioMode == mode) return;
    if (mode == SGYouTubeMVAudioVideo && !_resolved.audioStream.url) {
        SGYouTubeLog(@"video audio mode unavailable (HLS-only stream)");
        return;
    }
    _audioMode = mode;
    if (!_active) {
        [self postStateChanged];
        return;
    }
    if (mode == SGYouTubeMVAudioVideo) {
        double target = [self clampedMediaTarget:[self spotifyPositionSeconds] + _introOffset + _manualNudge];
        [self startYouTubeAudioAtSeconds:target];
    } else {
        [self stopYouTubeAudio];
    }
    [self postStateChanged];
}

- (void)adjustManualNudge:(double)delta {
    _manualNudge += delta;
    if (_activeMatch && _currentTrackURI) {
        SGYouTubeSaveOffset(_currentTrackURI, _activeMatch.videoID, _introOffset + _manualNudge);
    }
    if (_active) {
        double target = [self spotifyPositionSeconds] + _introOffset + _manualNudge;
        [self seekVideoToSeconds:target accurate:YES];
        if (_audioMode == SGYouTubeMVAudioVideo) [self seekAudioToSeconds:target completion:nil];
    }
    [self postStateChanged];
}

- (void)resetManualNudge {
    _manualNudge = 0;
    _introOffset = 0;
    _offsetSynced = NO;
    if (_activeMatch && _currentTrackURI) {
        SGYouTubeSaveOffset(_currentTrackURI, _activeMatch.videoID, 0);
    }
    if (_active) {
        double target = [self spotifyPositionSeconds];
        [self seekVideoToSeconds:target accurate:YES];
        if (_audioMode == SGYouTubeMVAudioVideo) [self seekAudioToSeconds:target completion:nil];
    }
    [self postStateChanged];
}

- (void)setSurfaceVisible:(BOOL)surfaceVisible {
    _surfaceVisible = surfaceVisible;
    if (!_active || _inBackground) return;
    if (!surfaceVisible) {
        [_videoPlayer pause];
    } else if (![self isPaused]) {
        [self syncVideoTick];
        [_videoPlayer play];
    }
}

#pragma mark - Coalesced Seek & Single-Clock Drift Sync

- (double)clampedMediaTarget:(double)rawTarget {
    double t = isfinite(rawTarget) ? MAX(0.0, rawTarget) : 0.0;
    if (_resolved.durationSeconds > 1.0 && t > _resolved.durationSeconds - 0.25) {
        t = _resolved.durationSeconds - 0.25;
    }
    return t;
}

- (void)seekVideoToSeconds:(double)rawTarget accurate:(BOOL)accurate {
    if (!_videoPlayer.currentItem) return;
    double target = [self clampedMediaTarget:rawTarget];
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
    __weak SGMVSyncController *weakSelf = self;
    [_videoPlayer seekToTime:t toleranceBefore:tol toleranceAfter:tol completionHandler:^(BOOL finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGMVSyncController *strong = weakSelf;
            if (!strong) return;
            strong->_videoSeeking = NO;
            double queued = strong->_queuedVideoSeekTarget;
            if (isfinite(queued)) {
                strong->_queuedVideoSeekTarget = NAN;
                [strong seekVideoToSeconds:queued accurate:YES];
                return;
            }
            if (strong.active && strong.surfaceVisible && !strong->_inBackground && ![strong spotifyIsPaused]) {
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
    double target = [self clampedMediaTarget:rawTarget];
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
    __weak SGMVSyncController *weakSelf = self;
    [_audioPlayer seekToTime:t toleranceBefore:tol toleranceAfter:tol completionHandler:^(BOOL finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGMVSyncController *strong = weakSelf;
            if (!strong) return;
            strong->_audioSeeking = NO;
            double queued = strong->_queuedAudioSeekTarget;
            if (isfinite(queued)) {
                strong->_queuedAudioSeekTarget = NAN;
                [strong seekAudioToSeconds:queued completion:done];
                return;
            }
            if (strong.active && strong.audioMode == SGYouTubeMVAudioVideo && ![strong spotifyIsPaused]) {
                [strong->_audioPlayer play];
            }
            if (done) done();
        });
    }];
}

- (double)spotifyPositionSeconds {
    SPTPlayerState *st = SGPlayerState();
    if (!st) return 0;
    return st.isPaused ? st.positionAsOfTimestamp : st.position;
}

- (BOOL)spotifyIsPaused {
    SPTPlayerState *st = SGPlayerState();
    return !st || st.isPaused || !st.isPlaying;
}

- (double)currentPlaybackTimeSeconds {
    return [self spotifyPositionSeconds];
}

- (double)currentDurationSeconds {
    return _trackDuration > 0 ? _trackDuration : _resolved.durationSeconds;
}

- (BOOL)isPaused {
    return [self spotifyIsPaused];
}

- (void)togglePlayPause {
    id player = SGPlayer();
    if ([self spotifyIsPaused]) [(id<SPTPlayer>)player resume:nil];
    else [(id<SPTPlayer>)player pause:nil];
}

- (void)seekToSeconds:(double)seconds {
    double clamped = MAX(0, seconds);
    double vTarget = clamped + _introOffset + _manualNudge;
    id player = SGPlayer();
    if ([player respondsToSelector:@selector(seekTo:)]) [(id<SPTPlayer>)player seekTo:clamped];
    _lastSpotifyPos = clamped;
    [self seekVideoToSeconds:vTarget accurate:YES];
    if (_audioMode == SGYouTubeMVAudioVideo && _audioPlayer.currentItem) {
        [self seekAudioToSeconds:vTarget completion:nil];
    }
}

- (void)startSyncTimer {
    [_syncTimer invalidate];
    __weak SGMVSyncController *weakSelf = self;
    _syncTimer = [NSTimer scheduledTimerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer) {
        [weakSelf syncVideoTick];
    }];
}

- (void)syncVideoTick {
    if (!_active) {
        SGDSPSetMuteSpotifyOutput(NO);
        return;
    }

    BOOL paused = [self spotifyIsPaused];
    float baseRate = (SGPlayerState().playbackSpeed > 0.25) ? (float)SGPlayerState().playbackSpeed : 1.0f;

    // 1. Keep YouTube Video Audio locked to Spotify's clock when in Video Audio mode.
    if (_audioMode == SGYouTubeMVAudioVideo && _audioPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
        if (paused) {
            if (_audioPlayer.rate != 0) [_audioPlayer pause];
        } else {
            double desiredAudio = [self clampedMediaTarget:[self spotifyPositionSeconds] + _introOffset + _manualNudge];
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (_audioSeeking && now - _audioSeekStartedAt >= 1.5) _audioSeeking = NO;
            if (!_audioSeeking) {
                double curAudio = CMTimeGetSeconds(_audioPlayer.currentTime);
                if (isfinite(curAudio) && fabs(curAudio - desiredAudio) > 0.45 && desiredAudio < (_resolved.durationSeconds > 1 ? _resolved.durationSeconds - 0.5 : 1e9)) {
                    [self seekAudioToSeconds:desiredAudio completion:nil];
                } else if (_audioPlayer.timeControlStatus == AVPlayerTimeControlStatusPaused &&
                           desiredAudio < (_resolved.durationSeconds > 1 ? _resolved.durationSeconds - 0.5 : 1e9)) {
                    [_audioPlayer play];
                } else if (_audioPlayer.timeControlStatus == AVPlayerTimeControlStatusPlaying &&
                           fabsf(_audioPlayer.rate - baseRate) > 0.01f) {
                    _audioPlayer.rate = baseRate;
                }
            }
        }
    }

    if (!_videoPlayer.currentItem || !_surfaceVisible || _inBackground) return;
    if (_videoPlayer.currentItem.status != AVPlayerItemStatusReadyToPlay) return;

    if (paused) {
        if (_videoPlayer.rate != 0) [_videoPlayer pause];
        return;
    }

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (_videoSeeking && now - _videoSeekStartedAt >= 1.5) _videoSeeking = NO;
    if (_videoSeeking) return;

    double target = (_audioMode == SGYouTubeMVAudioVideo && _audioPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay)
        ? CMTimeGetSeconds(_audioPlayer.currentTime)
        : [self clampedMediaTarget:[self spotifyPositionSeconds] + _introOffset + _manualNudge];
    if (!isfinite(target) || target < 0) return;

    double current = CMTimeGetSeconds(_videoPlayer.currentTime);
    if (!isfinite(current)) return;

    double drift = current - target;
    if (fabs(drift) > 0.35) {
        [self seekVideoToSeconds:target accurate:NO];
    } else if (_videoPlayer.timeControlStatus == AVPlayerTimeControlStatusPaused &&
               target < (_resolved.durationSeconds > 1 ? _resolved.durationSeconds - 0.5 : 1e9)) {
        [_videoPlayer play];
    } else if (_videoPlayer.timeControlStatus == AVPlayerTimeControlStatusPlaying &&
               _videoPlayer.currentItem.isPlaybackLikelyToKeepUp) {
        float adj = baseRate * (float)fmax(0.96, fmin(1.04, 1.0 - drift * 0.5));
        if (fabsf(_videoPlayer.rate - adj) > 0.008f) _videoPlayer.rate = adj;
    }
}

- (void)didEnterBackground {
    _inBackground = YES;
    if (_active) [_videoPlayer pause];
}

- (void)willEnterForeground {
    _inBackground = NO;
    if (_active && _surfaceVisible && ![self isPaused]) {
        [self syncVideoTick];
        [_videoPlayer play];
    }
}

- (void)handleAudioRouteChange {
    if (!_active || _audioMode != SGYouTubeMVAudioVideo) return;
    __weak SGMVSyncController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGMVSyncController *strong = weakSelf;
        if (!strong || !strong.active || strong.audioMode != SGYouTubeMVAudioVideo) return;
        if (![strong spotifyIsPaused] && strong->_audioPlayer.currentItem.status == AVPlayerItemStatusReadyToPlay) {
            [strong syncVideoTick];
            [strong->_audioPlayer play];
        }
    });
}

- (NSString *)syncStatusText {
    if (_audioMode == SGYouTubeMVAudioVideo) {
        double ldb = _resolved.loudnessDB;
        return isnan(ldb) ? @"YT Audio (-4.5 dB norm)" : [NSString stringWithFormat:@"YT Audio (%.1f dB norm)", -fmax(0.0, ldb)];
    }
    double off = _introOffset + _manualNudge;
    if (fabs(off) < 0.05) return _offsetSynced ? @"Track Audio · Locked" : @"Track Audio";
    return [NSString stringWithFormat:@"Track Audio · %@%.1fs", off >= 0 ? @"+" : @"", off];
}

#pragma mark - Background Onset Cross-Correlator (for cinematic MV intros)

- (void)runIntroOffsetCorrelationForGen:(NSUInteger)gen {
    if (_correlating || !_resolved.lowAudioStream.url) return;
    NSURL *audioURL = _resolved.lowAudioStream.url;
    NSString *ua = _resolved.userAgent ?: @"";
    NSString *vid = _resolved.videoID;
    NSString *trackURI = _currentTrackURI;
    if (!audioURL || !vid.length || !trackURI.length) return;

    _correlating = YES;
    if (!sg_spBuf) sg_spBuf = calloc(kSpCapSeconds * 96000, sizeof(float));
    sg_spCapFill = 0;
    sg_spCapLen = 0;
    sg_spCapRate = 0;
    atomic_store_explicit(&sg_spDone, false, memory_order_release);
    atomic_store_explicit(&sg_spArming, true, memory_order_release);
    double spStartPos = [self spotifyPositionSeconds];
    SGAudioSetSecondaryReader(secondaryCapture);

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        // 1. Fetch first ~448 KB of low-bitrate M4A using query &range= (googlevideo 403s open-ended headers)
        NSString *abs = audioURL.absoluteString ?: @"";
        NSString *sep = [abs containsString:@"?"] ? @"&" : @"?";
        NSURL *probeURL = [NSURL URLWithString:[NSString stringWithFormat:@"%@%@range=0-458751", abs, sep]] ?: audioURL;
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:probeURL];
        if (ua.length) [req setValue:ua forHTTPHeaderField:@"User-Agent"];

        dispatch_semaphore_t dlSem = dispatch_semaphore_create(0);
        __block NSData *m4aData = nil;
        [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
            m4aData = data;
            dispatch_semaphore_signal(dlSem);
        }] resume];
        dispatch_semaphore_wait(dlSem, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));

        // 2. Wait up to 6s for Spotify capture to complete
        for (int i = 0; i < 60 && !atomic_load_explicit(&sg_spDone, memory_order_acquire); i++) {
            usleep(100000);
        }
        atomic_store_explicit(&sg_spArming, false, memory_order_release);
        SGAudioSetSecondaryReader(NULL);

        if (!m4aData.length || !atomic_load_explicit(&sg_spDone, memory_order_acquire)) {
            dispatch_async(dispatch_get_main_queue(), ^{ self->_correlating = NO; });
            return;
        }

        // 3. Decode probe audio with AVAssetReader to 16 kHz mono Float32
        NSString *tmpPath = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"sg_probe_%@.m4a", vid]];
        [m4aData writeToFile:tmpPath atomically:YES];
        NSURL *tmpURL = [NSURL fileURLWithPath:tmpPath];
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:tmpURL options:nil];
        __block AVAssetTrack *aTrack = nil;
        dispatch_semaphore_t trackSem = dispatch_semaphore_create(0);
        [asset loadTracksWithMediaType:AVMediaTypeAudio completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
            aTrack = tracks.firstObject;
            dispatch_semaphore_signal(trackSem);
        }];
        dispatch_semaphore_wait(trackSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
        AVAssetReader *reader = aTrack ? [AVAssetReader assetReaderWithAsset:asset error:nil] : nil;
        NSDictionary *outSettings = @{
            AVFormatIDKey: @(kAudioFormatLinearPCM),
            AVSampleRateKey: @(kProbeRate),
            AVNumberOfChannelsKey: @1,
            AVLinearPCMBitDepthKey: @32,
            AVLinearPCMIsFloatKey: @YES,
            AVLinearPCMIsNonInterleaved: @NO,
        };
        AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:aTrack outputSettings:outSettings];
        float *ytBuf = calloc(kProbeMaxSamples, sizeof(float));
        uint32_t ytLen = 0;
        if (reader && [reader canAddOutput:output]) {
            [reader addOutput:output];
            [reader startReading];
            while (reader.status == AVAssetReaderStatusReading && ytLen < kProbeMaxSamples) {
                CMSampleBufferRef sb = [output copyNextSampleBuffer];
                if (!sb) break;
                CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb);
                if (bb) {
                    size_t len = 0;
                    char *ptr = NULL;
                    CMBlockBufferGetDataPointer(bb, 0, NULL, &len, &ptr);
                    uint32_t samples = (uint32_t)(len / sizeof(float));
                    uint32_t take = MIN(samples, kProbeMaxSamples - ytLen);
                    if (ptr && take > 0) {
                        memcpy(ytBuf + ytLen, ptr, take * sizeof(float));
                        ytLen += take;
                    }
                }
                CFRelease(sb);
            }
        }
        [NSFileManager.defaultManager removeItemAtPath:tmpPath error:nil];

        NSArray<NSNumber *> *spEnv = onsetEnvelope100Hz(sg_spBuf, sg_spCapFill, sg_spCapRate);
        NSArray<NSNumber *> *ytEnv = onsetEnvelope100Hz(ytBuf, ytLen, kProbeRate);
        free(ytBuf);

        double bestOffset = 0;
        float bestCorr = 0;
        if (spEnv.count > 100 && ytEnv.count > spEnv.count + 20) {
            vDSP_Length n = spEnv.count;
            vDSP_Length m = ytEnv.count;
            vDSP_Length lags = m - n + 1;
            float *a = malloc(n * sizeof(float));
            float *b = malloc(m * sizeof(float));
            float *c = malloc(lags * sizeof(float));
            for (vDSP_Length i = 0; i < n; i++) a[i] = spEnv[i].floatValue;
            for (vDSP_Length i = 0; i < m; i++) b[i] = ytEnv[i].floatValue;
            vDSP_conv(b, 1, a, 1, c, 1, lags, n);

            float aa = 0;
            vDSP_dotpr(a, 1, a, 1, &aa, n);
            double runB = 0;
            for (vDSP_Length i = 0; i < n; i++) runB += (double)b[i] * b[i];
            vDSP_Length bestLag = 0;
            for (vDSP_Length i = 0; i < lags; i++) {
                float norm = (aa > 1e-6f && runB > 1e-6) ? c[i] / sqrtf(aa * (float)runB) : 0;
                if (norm > bestCorr) {
                    bestCorr = norm;
                    bestLag = i;
                }
                if (i + n < m) runB += (double)b[i + n] * b[i + n] - (double)b[i] * b[i];
            }
            free(a); free(b); free(c);
            double ytMatchTime = (double)bestLag / 100.0;
            bestOffset = ytMatchTime - spStartPos;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_correlating = NO;
            if (self->_generation != gen || !self.active) return;
            if (bestCorr >= 0.48f && bestOffset >= -5.0 && bestOffset <= 45.0) {
                self.introOffset = bestOffset;
                self.offsetSynced = YES;
                SGYouTubeSaveOffset(trackURI, vid, bestOffset);
                SGYouTubeLog(@"onset cross-correlation locked %@ intro offset=%.2fs (r=%.2f)", vid, bestOffset, bestCorr);
                double aligned = [self spotifyPositionSeconds] + bestOffset + self.manualNudge;
                [self seekVideoToSeconds:aligned accurate:YES];
                if (self.audioMode == SGYouTubeMVAudioVideo) [self seekAudioToSeconds:aligned completion:nil];
                [self syncVideoTick];
                [self postStateChanged];
            } else {
                SGYouTubeLog(@"onset cross-correlation skipped for %@ (r=%.2f, offset=%.2fs)", vid, bestCorr, bestOffset);
            }
        });
    });
}

@end
