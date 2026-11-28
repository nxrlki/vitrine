// Byte-range DASH sidx HLS & chunked AVAssetResourceLoaderDelegate implementations.
// Avoids googlevideo HTTP 403 on open-ended Range: bytes=0- requests by rewriting reads into
// bounded &range=<start>-<end> subrequests for video (VOD HLS + EXT-X-MAP) and audio (chunked MP4).
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "SGYouTube.h"

static const char *kLoaderAssocKey = "sg_yt_resource_loader";
static const int64_t kChunkSize = 524288; // 512 KB
static const NSUInteger kMaxCachedChunks = 24;

static NSURLSession *loaderSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 12;
        cfg.timeoutIntervalForResource = 30;
        cfg.HTTPShouldSetCookies = NO;
        cfg.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
        cfg.URLCache = nil;
        session = [NSURLSession sessionWithConfiguration:cfg];
    });
    return session;
}

static NSURL *appendRangeParam(NSURL *baseURL, int64_t start, int64_t end) {
    if (!baseURL || end < start || start < 0) return baseURL;
    NSString *abs = baseURL.absoluteString;
    if (!abs.length) return baseURL;
    NSString *sep = [abs containsString:@"?"] ? @"&" : @"?";
    NSString *withRange = [NSString stringWithFormat:@"%@%@range=%lld-%lld", abs, sep, (long long)start, (long long)end];
    return [NSURL URLWithString:withRange] ?: baseURL;
}

static NSURLRequest *requestForRange(NSURL *baseURL, NSString *userAgent, int64_t start, int64_t end) {
    NSURL *u = appendRangeParam(baseURL, start, end);
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u];
    if (userAgent.length) [req setValue:userAgent forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
    return req;
}

static uint16_t readU16BE(const uint8_t *p) {
    return ((uint16_t)p[0] << 8) | (uint16_t)p[1];
}

static uint32_t readU32BE(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static uint64_t readU64BE(const uint8_t *p) {
    return ((uint64_t)readU32BE(p) << 32) | (uint64_t)readU32BE(p + 4);
}

typedef struct {
    int64_t start;
    int64_t end;
    double duration;
} SGYTSidxSegment;

static NSArray<NSValue *> *parseSidxSegments(NSData *data, int64_t indexStart, int64_t indexEnd) {
    if (data.length < 32) return nil;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger len = data.length;
    NSUInteger sidxOffset = NSNotFound;

    if (indexStart >= 0 && (NSUInteger)(indexStart + 32) <= len && memcmp(bytes + indexStart + 4, "sidx", 4) == 0) {
        sidxOffset = (NSUInteger)indexStart;
    } else {
        for (NSUInteger i = 4; i + 28 <= len; i++) {
            if (memcmp(bytes + i, "sidx", 4) == 0) {
                sidxOffset = i - 4;
                break;
            }
        }
    }
    if (sidxOffset == NSNotFound || sidxOffset + 32 > len) return nil;

    uint32_t boxSize = readU32BE(bytes + sidxOffset);
    const uint8_t *box = bytes + sidxOffset;
    NSUInteger avail = MIN((NSUInteger)boxSize, len - sidxOffset);
    if (avail < 32) return nil;

    uint8_t ver = box[8];
    uint32_t timescale = readU32BE(box + 16);
    if (timescale == 0) return nil;

    NSUInteger pos = 20;
    int64_t firstOffset = 0;
    if (ver == 0) {
        if (pos + 8 > avail) return nil;
        firstOffset = (int64_t)readU32BE(box + pos + 4);
        pos += 8;
    } else {
        if (pos + 16 > avail) return nil;
        firstOffset = (int64_t)readU64BE(box + pos + 8);
        pos += 16;
    }
    if (pos + 4 > avail) return nil;
    uint16_t count = readU16BE(box + pos + 2);
    pos += 4;
    if (count == 0) return nil;

    int64_t baseEnd = (indexEnd >= (int64_t)sidxOffset) ? indexEnd : (int64_t)(sidxOffset + boxSize - 1);
    int64_t curOffset = baseEnd + 1 + firstOffset;

    NSMutableArray<NSValue *> *segments = [NSMutableArray arrayWithCapacity:count];
    for (uint16_t i = 0; i < count; i++) {
        if (pos + 12 > avail) break;
        uint32_t w0 = readU32BE(box + pos);
        uint32_t subDur = readU32BE(box + pos + 4);
        pos += 12;
        int64_t segSize = (int64_t)(w0 & 0x7FFFFFFF);
        if (segSize <= 0) continue;
        SGYTSidxSegment seg;
        seg.start = curOffset;
        seg.end = curOffset + segSize - 1;
        seg.duration = (double)subDur / (double)timescale;
        curOffset += segSize;
        [segments addObject:[NSValue valueWithBytes:&seg objCType:@encode(SGYTSidxSegment)]];
    }
    return segments.count ? segments : nil;
}

#pragma mark - HLS VOD Playlist Resource Loader (Video + sidx)

@interface SGYTHLSResourceLoader : NSObject <AVAssetResourceLoaderDelegate>
@property (nonatomic, strong) SGYouTubeStreamVariant *variant;
@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic, strong) dispatch_queue_t queue;
@end

@implementation SGYTHLSResourceLoader {
    NSData *_cachedPlaylist;
    BOOL _fetchingPlaylist;
    NSMutableArray<AVAssetResourceLoadingRequest *> *_pendingRequests;
}

- (instancetype)initWithVariant:(SGYouTubeStreamVariant *)variant userAgent:(NSString *)ua {
    if (!(self = [super init])) return nil;
    _variant = variant;
    _userAgent = ua ?: @"";
    _queue = dispatch_queue_create("com.spotifyglass.yt.hls", DISPATCH_QUEUE_SERIAL);
    _pendingRequests = [NSMutableArray array];
    return self;
}

- (void)fulfillRequest:(AVAssetResourceLoadingRequest *)req withPlaylist:(NSData *)data {
    if (req.isCancelled) return;
    if (req.contentInformationRequest) {
        req.contentInformationRequest.contentType = @"public.m3u-playlist";
        req.contentInformationRequest.contentLength = (int64_t)data.length;
        req.contentInformationRequest.byteRangeAccessSupported = YES;
    }
    AVAssetResourceLoadingDataRequest *dr = req.dataRequest;
    if (dr) {
        int64_t start = dr.currentOffset > 0 ? dr.currentOffset : dr.requestedOffset;
        if (start < 0) start = 0;
        if (start < (int64_t)data.length) {
            int64_t avail = (int64_t)data.length - start;
            NSUInteger take = dr.requestsAllDataToEndOfResource
                ? (NSUInteger)avail
                : (NSUInteger)MIN(avail, (int64_t)dr.requestedLength);
            if (take > 0) {
                [dr respondWithData:[data subdataWithRange:NSMakeRange((NSUInteger)start, take)]];
            }
        }
    }
    [req finishLoading];
}

- (void)failAllPendingWithError:(NSError *)error {
    NSArray *pending = [_pendingRequests copy];
    [_pendingRequests removeAllObjects];
    NSError *err = error ?: [NSError errorWithDomain:@"SGYTLoader" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"HLS playlist build failed"}];
    for (AVAssetResourceLoadingRequest *req in pending) {
        if (!req.isCancelled) [req finishLoadingWithError:err];
    }
}

- (NSData *)buildPlaylistFromHeaderData:(NSData *)data {
    NSArray<NSValue *> *segs = parseSidxSegments(data, _variant.indexRangeStart, _variant.indexRangeEnd);
    if (!segs.count) return nil;

    double maxDur = 1.0;
    for (NSValue *val in segs) {
        SGYTSidxSegment seg;
        [val getValue:&seg];
        if (seg.duration > maxDur) maxDur = seg.duration;
    }
    NSInteger targetDur = MAX(1, (NSInteger)ceil(maxDur));
    NSURL *initURL = appendRangeParam(_variant.url, _variant.initRangeStart, _variant.initRangeEnd);
    if (!initURL.absoluteString.length) return nil;

    NSMutableString *m3u8 = [NSMutableString string];
    [m3u8 appendString:@"#EXTM3U\n"];
    [m3u8 appendString:@"#EXT-X-VERSION:7\n"];
    [m3u8 appendFormat:@"#EXT-X-TARGETDURATION:%ld\n", (long)targetDur];
    [m3u8 appendString:@"#EXT-X-PLAYLIST-TYPE:VOD\n"];
    [m3u8 appendString:@"#EXT-X-INDEPENDENT-SEGMENTS\n"];
    [m3u8 appendFormat:@"#EXT-X-MAP:URI=\"%@\"\n", initURL.absoluteString];

    for (NSValue *val in segs) {
        SGYTSidxSegment seg;
        [val getValue:&seg];
        NSURL *segURL = appendRangeParam(_variant.url, seg.start, seg.end);
        [m3u8 appendFormat:@"#EXTINF:%.4f,\n%@\n", MAX(0.01, seg.duration), segURL.absoluteString];
    }
    [m3u8 appendString:@"#EXT-X-ENDLIST\n"];
    return [m3u8 dataUsingEncoding:NSUTF8StringEncoding];
}

- (BOOL)resourceLoader:(AVAssetResourceLoader *)resourceLoader shouldWaitForLoadingOfRequestedResource:(AVAssetResourceLoadingRequest *)loadingRequest {
    if (_cachedPlaylist) {
        [self fulfillRequest:loadingRequest withPlaylist:_cachedPlaylist];
        return YES;
    }
    [_pendingRequests addObject:loadingRequest];
    if (_fetchingPlaylist) return YES;

    _fetchingPlaylist = YES;
    int64_t endByte = MAX(_variant.indexRangeEnd, 4095);
    NSURLRequest *req = requestForRange(_variant.url, _userAgent, 0, endByte);
    [[loaderSession() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil;
        dispatch_async(self->_queue, ^{
            self->_fetchingPlaylist = NO;
            if (err || !data.length || (http && http.statusCode >= 400)) {
                NSInteger code = http ? http.statusCode : -1;
                SGYouTubeLog(@"HLS sidx fetch failed (%ldp, HTTP %ld): %@", (long)self->_variant.height, (long)code, err.localizedDescription ?: @"");
                [self failAllPendingWithError:err ?: [NSError errorWithDomain:@"SGYTLoader" code:code userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"HTTP %ld fetching video index", (long)code]}]];
                return;
            }
            NSData *playlist = [self buildPlaylistFromHeaderData:data];
            if (!playlist) {
                SGYouTubeLog(@"HLS sidx parse failed (%ldp, %lu bytes)", (long)self->_variant.height, (unsigned long)data.length);
                [self failAllPendingWithError:[NSError errorWithDomain:@"SGYTLoader" code:-3 userInfo:@{NSLocalizedDescriptionKey: @"Invalid sidx segment index"}]];
                return;
            }
            self->_cachedPlaylist = playlist;
            NSArray *pending = [self->_pendingRequests copy];
            [self->_pendingRequests removeAllObjects];
            for (AVAssetResourceLoadingRequest *r in pending) {
                [self fulfillRequest:r withPlaylist:playlist];
            }
        });
    }] resume];
    return YES;
}

- (void)resourceLoader:(AVAssetResourceLoader *)resourceLoader didCancelLoadingRequest:(AVAssetResourceLoadingRequest *)loadingRequest {
    [_pendingRequests removeObject:loadingRequest];
}

@end

#pragma mark - Chunked MP4/M4A Byte-Range Resource Loader (Audio Tap & Non-sidx Fallback)

@interface SGYTChunkedResourceLoader : NSObject <AVAssetResourceLoaderDelegate>
@property (nonatomic, strong) SGYouTubeStreamVariant *variant;
@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic, strong) dispatch_queue_t queue;
@end

@implementation SGYTChunkedResourceLoader {
    NSMutableDictionary<NSNumber *, NSData *> *_chunks;
    NSMutableArray<NSNumber *> *_lruOrder;
    NSMutableDictionary<NSNumber *, NSMutableArray<void (^)(NSData *, NSError *)> *> *_inflight;
    NSMutableSet<AVAssetResourceLoadingRequest *> *_activeRequests;
    int64_t _knownLength;
}

- (instancetype)initWithVariant:(SGYouTubeStreamVariant *)variant userAgent:(NSString *)ua {
    if (!(self = [super init])) return nil;
    _variant = variant;
    _userAgent = ua ?: @"";
    _knownLength = variant.contentLength;
    _queue = dispatch_queue_create("com.spotifyglass.yt.chunked", DISPATCH_QUEUE_SERIAL);
    _chunks = [NSMutableDictionary dictionary];
    _lruOrder = [NSMutableArray array];
    _inflight = [NSMutableDictionary dictionary];
    _activeRequests = [NSMutableSet set];
    return self;
}

- (void)fetchChunkIndex:(int64_t)chunkIdx completion:(void (^)(NSData *chunk, NSError *err))done {
    NSNumber *key = @(chunkIdx);
    NSData *cached = _chunks[key];
    if (cached) {
        [_lruOrder removeObject:key];
        [_lruOrder addObject:key];
        done(cached, nil);
        return;
    }

    NSMutableArray *waiters = _inflight[key];
    if (waiters) {
        [waiters addObject:[done copy]];
        return;
    }

    waiters = [NSMutableArray arrayWithObject:[done copy]];
    _inflight[key] = waiters;

    int64_t start = chunkIdx * kChunkSize;
    int64_t end = start + kChunkSize - 1;
    if (_knownLength > 0 && end >= _knownLength) end = _knownLength - 1;

    NSURLRequest *req = requestForRange(_variant.url, _userAgent, start, end);
    [[loaderSession() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil;
        dispatch_async(self->_queue, ^{
            NSArray<void (^)(NSData *, NSError *)> *cbs = self->_inflight[key];
            [self->_inflight removeObjectForKey:key];

            if (err || !data.length || (http && http.statusCode >= 400)) {
                NSInteger code = http ? http.statusCode : -1;
                NSError *outErr = err ?: [NSError errorWithDomain:@"SGYTLoader" code:code userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"HTTP %ld loading audio/video range", (long)code]}];
                SGYouTubeLog(@"chunk fetch failed (itag=%ld chunk=%lld HTTP %ld): %@",
                             (long)self->_variant.itag, (long long)chunkIdx, (long)code, outErr.localizedDescription ?: @"");
                for (void (^cb)(NSData *, NSError *) in cbs) cb(nil, outErr);
                return;
            }

            if (self->_knownLength <= 0 && http) {
                NSString *cr = http.allHeaderFields[@"Content-Range"] ?: http.allHeaderFields[@"content-range"];
                NSRange slash = [cr rangeOfString:@"/"];
                if (slash.location != NSNotFound) {
                    int64_t total = [[cr substringFromIndex:slash.location + 1] longLongValue];
                    if (total > 0) self->_knownLength = total;
                }
            }

            if (self->_lruOrder.count >= kMaxCachedChunks) {
                NSNumber *evict = self->_lruOrder.firstObject;
                if (evict) {
                    [self->_chunks removeObjectForKey:evict];
                    [self->_lruOrder removeObjectAtIndex:0];
                }
            }
            self->_chunks[key] = data;
            [self->_lruOrder addObject:key];
            for (void (^cb)(NSData *, NSError *) in cbs) cb(data, nil);
        });
    }] resume];
}

- (void)pumpRequest:(AVAssetResourceLoadingRequest *)req endOffset:(int64_t)targetEnd {
    if (req.isCancelled || ![_activeRequests containsObject:req]) {
        [_activeRequests removeObject:req];
        return;
    }
    AVAssetResourceLoadingDataRequest *dr = req.dataRequest;
    if (!dr) {
        [_activeRequests removeObject:req];
        [req finishLoading];
        return;
    }

    int64_t cur = dr.currentOffset > 0 ? dr.currentOffset : dr.requestedOffset;
    if (cur < 0) cur = 0;
    if (_knownLength > 0 && targetEnd > _knownLength) targetEnd = _knownLength;
    if (cur >= targetEnd) {
        [_activeRequests removeObject:req];
        [req finishLoading];
        return;
    }

    int64_t chunkIdx = cur / kChunkSize;
    int64_t chunkBase = chunkIdx * kChunkSize;
    [self fetchChunkIndex:chunkIdx completion:^(NSData *chunk, NSError *err) {
        if (req.isCancelled || ![self->_activeRequests containsObject:req]) {
            [self->_activeRequests removeObject:req];
            return;
        }
        if (err || !chunk.length) {
            [self->_activeRequests removeObject:req];
            [req finishLoadingWithError:err ?: [NSError errorWithDomain:@"SGYTLoader" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"Empty chunk"}]];
            return;
        }

        int64_t offsetInChunk = cur - chunkBase;
        if (offsetInChunk < 0 || offsetInChunk >= (int64_t)chunk.length) {
            [self->_activeRequests removeObject:req];
            [req finishLoading];
            return;
        }
        int64_t remainingWanted = targetEnd - cur;
        int64_t availableInChunk = (int64_t)chunk.length - offsetInChunk;
        NSUInteger take = (NSUInteger)MIN(remainingWanted, availableInChunk);
        if (take > 0) {
            [dr respondWithData:[chunk subdataWithRange:NSMakeRange((NSUInteger)offsetInChunk, take)]];
        }
        int64_t nextOffset = cur + (int64_t)take;
        if (nextOffset >= targetEnd || (int64_t)chunk.length < kChunkSize) {
            [self->_activeRequests removeObject:req];
            [req finishLoading];
            return;
        }
        [self pumpRequest:req endOffset:targetEnd];
    }];
}

- (BOOL)resourceLoader:(AVAssetResourceLoader *)resourceLoader shouldWaitForLoadingOfRequestedResource:(AVAssetResourceLoadingRequest *)loadingRequest {
    [_activeRequests addObject:loadingRequest];

    void (^proceed)(void) = ^{
        if (loadingRequest.isCancelled || ![self->_activeRequests containsObject:loadingRequest]) {
            [self->_activeRequests removeObject:loadingRequest];
            return;
        }
        if (loadingRequest.contentInformationRequest) {
            loadingRequest.contentInformationRequest.contentType = self->_variant.audioOnly ? @"com.apple.m4a-audio" : @"public.mpeg-4";
            loadingRequest.contentInformationRequest.contentLength = self->_knownLength;
            loadingRequest.contentInformationRequest.byteRangeAccessSupported = YES;
        }
        AVAssetResourceLoadingDataRequest *dr = loadingRequest.dataRequest;
        if (!dr) {
            [self->_activeRequests removeObject:loadingRequest];
            [loadingRequest finishLoading];
            return;
        }
        int64_t reqStart = dr.currentOffset > 0 ? dr.currentOffset : dr.requestedOffset;
        int64_t reqEnd = dr.requestsAllDataToEndOfResource
            ? self->_knownLength
            : (reqStart + (int64_t)dr.requestedLength);
        [self pumpRequest:loadingRequest endOffset:reqEnd];
    };

    if (_knownLength > 0) {
        proceed();
    } else {
        [self fetchChunkIndex:0 completion:^(NSData *chunk, NSError *err) {
            if (err || self->_knownLength <= 0) {
                [self->_activeRequests removeObject:loadingRequest];
                if (!loadingRequest.isCancelled) {
                    [loadingRequest finishLoadingWithError:err ?: [NSError errorWithDomain:@"SGYTLoader" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"Unknown media length"}]];
                }
                return;
            }
            proceed();
        }];
    }
    return YES;
}

- (void)resourceLoader:(AVAssetResourceLoader *)resourceLoader didCancelLoadingRequest:(AVAssetResourceLoadingRequest *)loadingRequest {
    [_activeRequests removeObject:loadingRequest];
}

@end

#pragma mark - Public Asset Factory & Probe

AVURLAsset *SGYouTubeAssetForVariant(SGYouTubeStreamVariant *variant, NSString *userAgent) {
    if (!variant.url) return nil;
    NSDictionary *opts = userAgent.length
        ? @{@"AVURLAssetHTTPHeaderFieldsKey": @{@"User-Agent": userAgent}}
        : nil;
    if (!variant.audioOnly && variant.indexRangeEnd > variant.indexRangeStart && variant.initRangeEnd >= variant.initRangeStart) {
        NSString *schemeURL = [NSString stringWithFormat:@"sgyt-hls://video/%ld/playlist.m3u8", (long)variant.itag];
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL URLWithString:schemeURL] options:opts];
        SGYTHLSResourceLoader *loader = [[SGYTHLSResourceLoader alloc] initWithVariant:variant userAgent:userAgent];
        [asset.resourceLoader setDelegate:loader queue:loader.queue];
        objc_setAssociatedObject(asset, kLoaderAssocKey, loader, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return asset;
    }

    NSString *ext = variant.audioOnly ? @"m4a" : @"mp4";
    NSString *schemeURL = [NSString stringWithFormat:@"sgyt-media://stream/%ld.%@", (long)variant.itag, ext];
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL URLWithString:schemeURL] options:opts];
    SGYTChunkedResourceLoader *loader = [[SGYTChunkedResourceLoader alloc] initWithVariant:variant userAgent:userAgent];
    [asset.resourceLoader setDelegate:loader queue:loader.queue];
    objc_setAssociatedObject(asset, kLoaderAssocKey, loader, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return asset;
}

void SGYouTubeProbeVariant(SGYouTubeStreamVariant *variant, NSString *userAgent,
                           void (^completion)(BOOL ok, NSInteger statusCode, NSInteger segmentCount, NSString *detail)) {
    if (!variant.url) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, -1, 0, @"Missing stream URL"); });
        return;
    }
    int64_t endByte = variant.indexRangeEnd > variant.indexRangeStart ? variant.indexRangeEnd : 16383;
    NSURLRequest *req = requestForRange(variant.url, userAgent, 0, endByte);
    [[loaderSession() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil;
        NSInteger code = http ? http.statusCode : -1;
        if (err || !data.length || code >= 400) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, code, 0, err.localizedDescription ?: [NSString stringWithFormat:@"HTTP %ld", (long)code]);
            });
            return;
        }
        NSArray<NSValue *> *segs = parseSidxSegments(data, variant.indexRangeStart, variant.indexRangeEnd);
        if (!segs.count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(YES, code, 0, [NSString stringWithFormat:@"HTTP %ld (%lu bytes, no sidx)", (long)code, (unsigned long)data.length]);
            });
            return;
        }
        SGYTSidxSegment seg0;
        [segs.firstObject getValue:&seg0];
        SGYTSidxSegment segLast;
        [segs.lastObject getValue:&segLast];

        int64_t probeEnd = MIN(seg0.end, seg0.start + 1023);
        NSURLRequest *segReq = requestForRange(variant.url, userAgent, seg0.start, probeEnd);
        [[loaderSession() dataTaskWithRequest:segReq completionHandler:^(NSData *sData, NSURLResponse *sResp, NSError *sErr) {
            NSHTTPURLResponse *sHttp = [sResp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)sResp : nil;
            NSInteger sCode = sHttp ? sHttp.statusCode : -1;
            BOOL ok0 = !sErr && sData.length > 0 && sCode >= 200 && sCode < 300;
            if (!ok0) {
                NSString *failDetail = sErr.localizedDescription ?: [NSString stringWithFormat:@"Segment 0 HTTP %ld", (long)sCode];
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(NO, sCode, (NSInteger)segs.count, failDetail);
                });
                return;
            }
            int64_t tailStart = MAX(segLast.start, segLast.end - 1023);
            NSURLRequest *tailReq = requestForRange(variant.url, userAgent, tailStart, segLast.end);
            [[loaderSession() dataTaskWithRequest:tailReq completionHandler:^(NSData *tData, NSURLResponse *tResp, NSError *tErr) {
                NSHTTPURLResponse *tHttp = [tResp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)tResp : nil;
                NSInteger tCode = tHttp ? tHttp.statusCode : -1;
                BOOL okTail = !tErr && tData.length > 0 && tCode >= 200 && tCode < 300;
                NSString *detail = okTail
                    ? [NSString stringWithFormat:@"%lu segs, head %ld / tail %ld", (unsigned long)segs.count, (long)sCode, (long)tCode]
                    : (tErr.localizedDescription ?: [NSString stringWithFormat:@"Tail seg HTTP %ld (head %ld)", (long)tCode, (long)sCode]);
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(okTail, okTail ? tCode : sCode, (NSInteger)segs.count, detail);
                });
            }] resume];
        }] resume];
    }] resume];
}
