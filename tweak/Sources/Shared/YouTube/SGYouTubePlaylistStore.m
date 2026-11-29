// Persistent local store for YouTube tracks saved to Liked Songs or user Spotify playlists.
// Preserves exact position by recording both the adjacent Spotify track URI anchor (`anchorTrackURI`,
// `anchorBefore`) and numeric `positionIndex` fallback so tracks stay in place across reloads.
#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"
#import "SGYouTube.h"

NSString *const SGYouTubeLikedSongsURI = @"spotify:collection:tracks";
NSNotificationName const SGYouTubePlaylistsDidChangeNotification = @"spotifyglass.youtube.playlistsDidChange";

@implementation SGYouTubePlaylistInfo
@end

@implementation SGYouTubePlaylistEntry

- (SGYouTubeCandidate *)asCandidate {
    SGYouTubeCandidate *c = [SGYouTubeCandidate new];
    c.videoID = _videoID;
    c.title = _title;
    c.channelName = _channelName.length ? _channelName : (_artist ?: @"YouTube");
    c.thumbnailURL = _thumbnailURL;
    c.durationSeconds = _durationSeconds;
    return c;
}

- (NSDictionary *)toDictionary {
    return @{
        @"entryID": _entryID ?: @"",
        @"playlistURI": _playlistURI ?: @"",
        @"videoID": _videoID ?: @"",
        @"title": _title ?: @"",
        @"artist": _artist ?: @"",
        @"channelName": _channelName ?: @"",
        @"thumbnailURL": _thumbnailURL.absoluteString ?: @"",
        @"durationSeconds": @(_durationSeconds),
        @"addedAt": @(_addedAt),
        @"positionIndex": @(_positionIndex),
        @"anchorTrackURI": _anchorTrackURI ?: @"",
        @"anchorBefore": @(_anchorBefore),
    };
}

+ (instancetype)fromDictionary:(NSDictionary *)d {
    if (![d isKindOfClass:NSDictionary.class]) return nil;
    NSString *vid = d[@"videoID"];
    NSString *pl = d[@"playlistURI"];
    if (![vid isKindOfClass:NSString.class] || !vid.length || ![pl isKindOfClass:NSString.class] || !pl.length) return nil;
    SGYouTubePlaylistEntry *e = [SGYouTubePlaylistEntry new];
    e.entryID = [d[@"entryID"] isKindOfClass:NSString.class] && [d[@"entryID"] length] ? d[@"entryID"] : NSUUID.UUID.UUIDString;
    e.playlistURI = pl;
    e.videoID = vid;
    e.title = [d[@"title"] isKindOfClass:NSString.class] ? d[@"title"] : vid;
    e.artist = [d[@"artist"] isKindOfClass:NSString.class] ? d[@"artist"] : @"YouTube";
    e.channelName = [d[@"channelName"] isKindOfClass:NSString.class] ? d[@"channelName"] : e.artist;
    NSString *tu = [d[@"thumbnailURL"] isKindOfClass:NSString.class] ? d[@"thumbnailURL"] : nil;
    e.thumbnailURL = tu.length ? [NSURL URLWithString:tu] : nil;
    e.durationSeconds = [d[@"durationSeconds"] respondsToSelector:@selector(doubleValue)] ? [d[@"durationSeconds"] doubleValue] : 0;
    e.addedAt = [d[@"addedAt"] respondsToSelector:@selector(doubleValue)] ? [d[@"addedAt"] doubleValue] : 0;
    e.positionIndex = [d[@"positionIndex"] respondsToSelector:@selector(integerValue)] ? [d[@"positionIndex"] integerValue] : 0;
    NSString *anc = [d[@"anchorTrackURI"] isKindOfClass:NSString.class] ? d[@"anchorTrackURI"] : nil;
    e.anchorTrackURI = anc.length ? anc : nil;
    e.anchorBefore = [d[@"anchorBefore"] respondsToSelector:@selector(boolValue)] ? [d[@"anchorBefore"] boolValue] : NO;
    return e;
}

@end

@implementation SGYouTubePlaylistStore {
    NSMutableDictionary<NSString *, NSMutableArray<SGYouTubePlaylistEntry *> *> *_entriesByPlaylist;
    NSMutableDictionary<NSString *, NSDictionary *> *_knownPlaylists;
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *_trackCache;
    NSMutableDictionary<NSString *, NSNumber *> *_trackCountHints;
    dispatch_queue_t _ioQueue;
    NSString *_filePath;
}

+ (instancetype)shared {
    static SGYouTubePlaylistStore *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [SGYouTubePlaylistStore new]; });
    return inst;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _entriesByPlaylist = [NSMutableDictionary dictionary];
    _knownPlaylists = [NSMutableDictionary dictionary];
    _trackCache = [NSMutableDictionary dictionary];
    _trackCountHints = [NSMutableDictionary dictionary];
    _ioQueue = dispatch_queue_create("com.spotifyglass.yt.playlists", DISPATCH_QUEUE_SERIAL);

    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [docs stringByAppendingPathComponent:@"Vitrine"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    _filePath = [dir stringByAppendingPathComponent:@"youtube_playlists.json"];
    [self loadFromDisk];

    __weak typeof(self) weakSelf = self;
    SGRegisterSpclientJSONTap(^(NSURL *url, NSData *data) {
        [weakSelf harvestPlaylistsFromData:data sourceURL:url];
    });
    return self;
}

- (void)loadFromDisk {
    NSData *data = [NSData dataWithContentsOfFile:_filePath];
    if (!data.length) return;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![json isKindOfClass:NSDictionary.class]) return;
    NSDictionary *plMap = json[@"playlists"];
    if ([plMap isKindOfClass:NSDictionary.class]) {
        for (NSString *uri in plMap) {
            NSArray *raw = plMap[uri];
            if (![raw isKindOfClass:NSArray.class]) continue;
            NSMutableArray *list = [NSMutableArray array];
            for (NSDictionary *d in raw) {
                SGYouTubePlaylistEntry *e = [SGYouTubePlaylistEntry fromDictionary:d];
                if (e) [list addObject:e];
            }
            if (list.count) _entriesByPlaylist[uri] = list;
        }
    }
    NSDictionary *meta = json[@"meta"];
    if ([meta isKindOfClass:NSDictionary.class]) {
        for (NSString *uri in meta) {
            if ([meta[uri] isKindOfClass:NSDictionary.class]) {
                _knownPlaylists[uri] = meta[uri];
            }
        }
    }
}

- (void)saveToDisk {
    NSMutableDictionary *plMap = [NSMutableDictionary dictionary];
    @synchronized (self) {
        for (NSString *uri in _entriesByPlaylist) {
            NSMutableArray *arr = [NSMutableArray array];
            for (SGYouTubePlaylistEntry *e in _entriesByPlaylist[uri]) {
                [arr addObject:[e toDictionary]];
            }
            plMap[uri] = arr;
        }
        NSDictionary *payload = @{@"playlists": plMap, @"meta": [_knownPlaylists copy]};
        NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:NSJSONWritingPrettyPrinted error:nil];
        NSString *path = _filePath;
        dispatch_async(_ioQueue, ^{
            if (data) [data writeToFile:path atomically:YES];
        });
    }
}

- (void)postChanged {
    dispatch_block_t fire = ^{
        [NSNotificationCenter.defaultCenter postNotificationName:SGYouTubePlaylistsDidChangeNotification object:self];
    };
    if (NSThread.isMainThread) fire();
    else dispatch_async(dispatch_get_main_queue(), fire);
}

- (BOOL)isVideoSavedAnywhere:(NSString *)videoID {
    if (!videoID.length) return NO;
    @synchronized (self) {
        for (NSString *uri in _entriesByPlaylist) {
            for (SGYouTubePlaylistEntry *e in _entriesByPlaylist[uri]) {
                if ([e.videoID isEqualToString:videoID]) return YES;
            }
        }
    }
    return NO;
}

- (BOOL)isVideo:(NSString *)videoID inPlaylist:(NSString *)playlistURI {
    if (!videoID.length || !playlistURI.length) return NO;
    @synchronized (self) {
        for (SGYouTubePlaylistEntry *e in _entriesByPlaylist[playlistURI]) {
            if ([e.videoID isEqualToString:videoID]) return YES;
        }
    }
    return NO;
}

- (NSArray<NSString *> *)playlistURIsContainingVideo:(NSString *)videoID {
    if (!videoID.length) return @[];
    NSMutableArray *out = [NSMutableArray array];
    @synchronized (self) {
        for (NSString *uri in _entriesByPlaylist) {
            for (SGYouTubePlaylistEntry *e in _entriesByPlaylist[uri]) {
                if ([e.videoID isEqualToString:videoID]) {
                    [out addObject:uri];
                    break;
                }
            }
        }
    }
    return out;
}

- (NSArray<SGYouTubePlaylistEntry *> *)entriesForPlaylist:(NSString *)playlistURI {
    if (!playlistURI.length) return @[];
    @synchronized (self) {
        return [_entriesByPlaylist[playlistURI] copy] ?: @[];
    }
}

- (NSString *)nameForPlaylistURI:(NSString *)playlistURI {
    if ([playlistURI isEqualToString:SGYouTubeLikedSongsURI]) return @"Liked Songs";
    @synchronized (self) {
        return _knownPlaylists[playlistURI][@"name"];
    }
}

- (void)noteTrackCount:(NSInteger)count forPlaylist:(NSString *)playlistURI {
    if (!playlistURI.length || count < 0) return;
    @synchronized (self) {
        _trackCountHints[playlistURI] = @(count);
    }
}

- (NSInteger)knownTrackCountForPlaylist:(NSString *)playlistURI {
    if (!playlistURI.length) return 0;
    @synchronized (self) {
        NSArray<NSString *> *cached = _trackCache[playlistURI];
        if (cached.count) return (NSInteger)cached.count;
        return _trackCountHints[playlistURI].integerValue;
    }
}

- (void)noteKnownPlaylistURI:(NSString *)uri name:(NSString *)name imageURL:(NSURL *)imageURL {
    if (!uri.length || [uri isEqualToString:SGYouTubeLikedSongsURI]) return;
    BOOL changed = NO;
    @synchronized (self) {
        NSDictionary *prev = _knownPlaylists[uri];
        NSMutableDictionary *d = [prev mutableCopy] ?: [NSMutableDictionary dictionary];
        if (name.length && ![prev[@"name"] isEqualToString:name]) { d[@"name"] = name; changed = YES; }
        if (imageURL.absoluteString.length && ![prev[@"imageURL"] isEqualToString:imageURL.absoluteString]) {
            d[@"imageURL"] = imageURL.absoluteString;
            changed = YES;
        }
        if (!prev) changed = YES;
        _knownPlaylists[uri] = d;
    }
    if (changed) [self saveToDisk];
}

- (NSArray<NSString *> *)cachedSpotifyTracksForPlaylist:(NSString *)playlistURI {
    if (!playlistURI.length) return nil;
    @synchronized (self) {
        return _trackCache[playlistURI];
    }
}

- (void)resolveSpotifyTracksForPlaylist:(NSString *)playlistURI completion:(void (^)(NSArray<NSString *> *))completion {
    if (!playlistURI.length || [playlistURI isEqualToString:SGYouTubeLikedSongsURI]) {
        NSArray *cached = [self cachedSpotifyTracksForPlaylist:playlistURI] ?: @[];
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(cached); });
        return;
    }
    NSDictionary<NSString *, NSString *> *headers = SGCurrentSpclientHeaders();
    if (!headers.count) {
        NSArray *cached = [self cachedSpotifyTracksForPlaylist:playlistURI] ?: @[];
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(cached); });
        return;
    }
    __weak typeof(self) weakSelf = self;
    NSMutableArray<NSString *> *collected = [NSMutableArray array];
    __block void (^fetchPage)(NSString *);
    fetchPage = ^(NSString *address) {
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address]];
        req.timeoutInterval = 8;
        req.allHTTPHeaderFields = headers;
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            typeof(self) sc = weakSelf;
            if (!sc) { fetchPage = nil; return; }
            NSInteger status = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
            id json = (status == 200 && data.length) ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if (![json isKindOfClass:NSDictionary.class]) {
                fetchPage = nil;
                NSArray *fallback = [sc cachedSpotifyTracksForPlaylist:playlistURI] ?: @[];
                if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(fallback); });
                return;
            }
            NSString *nextURL = nil;
            id pages = json[@"pages"];
            if ([pages isKindOfClass:NSArray.class]) {
                for (id page in pages) {
                    if (![page isKindOfClass:NSDictionary.class]) continue;
                    id nxt = page[@"next_page_url"];
                    if ([nxt isKindOfClass:NSString.class] && [nxt length]) nextURL = nxt;
                    id tracks = page[@"tracks"];
                    if (![tracks isKindOfClass:NSArray.class]) continue;
                    for (id item in tracks) {
                        if (![item isKindOfClass:NSDictionary.class]) continue;
                        NSString *tURI = item[@"uri"];
                        if ([tURI isKindOfClass:NSString.class] && [tURI hasPrefix:@"spotify:track:"]) {
                            [collected addObject:tURI];
                        }
                    }
                }
            }
            if (nextURL.length && collected.count < 2000) {
                fetchPage(nextURL);
            } else {
                fetchPage = nil;
                @synchronized (sc) {
                    sc->_trackCache[playlistURI] = [collected copy];
                }
                if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion([collected copy]); });
            }
        }] resume];
    };
    fetchPage([@"https://spclient.wg.spotify.com/context-resolve/v1/" stringByAppendingString:playlistURI]);
}

- (void)addCandidate:(SGYouTubeCandidate *)candidate
          toPlaylist:(NSString *)playlistURI
        playlistName:(NSString *)name
               atTop:(BOOL)atTop
          completion:(void (^)(BOOL))done {
    if (!candidate.videoID.length || !playlistURI.length) {
        if (done) done(NO);
        return;
    }
    if (name.length) [self noteKnownPlaylistURI:playlistURI name:name imageURL:nil];

    if ([self isVideo:candidate.videoID inPlaylist:playlistURI]) {
        [self postChanged];
        if (done) done(YES);
        return;
    }

    NSArray<NSString *> *cachedTracks = [self cachedSpotifyTracksForPlaylist:playlistURI] ?: @[];
    NSInteger countHint = [self knownTrackCountForPlaylist:playlistURI];

    NSString *parsedTitle = nil, *parsedArtist = nil;
    SGYouTubeParseTitleAndArtist(candidate.title ?: candidate.videoID, candidate.channelName ?: @"YouTube", &parsedTitle, &parsedArtist);

    SGYouTubePlaylistEntry *entry = [SGYouTubePlaylistEntry new];
    entry.entryID = NSUUID.UUID.UUIDString;
    entry.playlistURI = playlistURI;
    entry.videoID = candidate.videoID;
    entry.title = parsedTitle ?: candidate.title;
    entry.artist = parsedArtist ?: candidate.channelName;
    entry.channelName = candidate.channelName ?: entry.artist;
    entry.thumbnailURL = candidate.thumbnailURL ?: [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", candidate.videoID]];
    entry.durationSeconds = candidate.durationSeconds;
    entry.addedAt = NSDate.date.timeIntervalSince1970;

    if (atTop) {
        entry.positionIndex = 0;
        entry.anchorTrackURI = cachedTracks.firstObject;
        entry.anchorBefore = YES;
    } else {
        entry.positionIndex = cachedTracks.count ? (NSInteger)cachedTracks.count : MAX(0, countHint);
        entry.anchorTrackURI = cachedTracks.lastObject;
        entry.anchorBefore = NO;
    }

    @synchronized (self) {
        NSMutableArray *arr = _entriesByPlaylist[playlistURI];
        if (!arr) {
            arr = [NSMutableArray array];
            _entriesByPlaylist[playlistURI] = arr;
        }
        if (atTop) [arr insertObject:entry atIndex:0];
        else [arr addObject:entry];
    }
    [self saveToDisk];
    [self postChanged];
    if (done) done(YES);

    // Backfill track URI anchor in background when appending if we don't have cached Spotify tracks yet.
    if (!atTop && !cachedTracks.count && ![playlistURI isEqualToString:SGYouTubeLikedSongsURI]) {
        __weak typeof(self) weakSelf = self;
        [self resolveSpotifyTracksForPlaylist:playlistURI completion:^(NSArray<NSString *> *trackURIs) {
            typeof(self) sc = weakSelf;
            if (!sc || !trackURIs.count) return;
            BOOL updated = NO;
            @synchronized (sc) {
                for (SGYouTubePlaylistEntry *e in sc->_entriesByPlaylist[playlistURI]) {
                    if ([e.entryID isEqualToString:entry.entryID] && !e.anchorTrackURI.length) {
                        e.positionIndex = (NSInteger)trackURIs.count;
                        e.anchorTrackURI = trackURIs.lastObject;
                        e.anchorBefore = NO;
                        updated = YES;
                        break;
                    }
                }
            }
            if (updated) {
                [sc saveToDisk];
                [sc postChanged];
            }
        }];
    }
}

- (void)removeEntryWithID:(NSString *)entryID fromPlaylist:(NSString *)playlistURI {
    if (!entryID.length || !playlistURI.length) return;
    BOOL removed = NO;
    @synchronized (self) {
        NSMutableArray<SGYouTubePlaylistEntry *> *arr = _entriesByPlaylist[playlistURI];
        for (NSUInteger i = 0; i < arr.count; i++) {
            if ([arr[i].entryID isEqualToString:entryID]) {
                [arr removeObjectAtIndex:i];
                removed = YES;
                break;
            }
        }
        if (arr.count == 0) [_entriesByPlaylist removeObjectForKey:playlistURI];
    }
    if (removed) {
        [self saveToDisk];
        [self postChanged];
    }
}

- (void)removeVideo:(NSString *)videoID fromPlaylist:(NSString *)playlistURI {
    if (!videoID.length || !playlistURI.length) return;
    BOOL removed = NO;
    @synchronized (self) {
        NSMutableArray<SGYouTubePlaylistEntry *> *arr = _entriesByPlaylist[playlistURI];
        for (NSInteger i = (NSInteger)arr.count - 1; i >= 0; i--) {
            if ([arr[(NSUInteger)i].videoID isEqualToString:videoID]) {
                [arr removeObjectAtIndex:(NSUInteger)i];
                removed = YES;
            }
        }
        if (arr.count == 0) [_entriesByPlaylist removeObjectForKey:playlistURI];
    }
    if (removed) {
        [self saveToDisk];
        [self postChanged];
    }
}

- (void)updateAnchorForEntry:(SGYouTubePlaylistEntry *)entry inSpotifyTracks:(NSArray<NSString *> *)tracks toSpotifyPos:(NSInteger)spPos {
    NSInteger clamped = MAX(0, MIN((NSInteger)tracks.count, spPos));
    entry.positionIndex = clamped;
    if (tracks.count == 0) {
        entry.anchorTrackURI = nil;
        entry.anchorBefore = NO;
    } else if (clamped == 0) {
        entry.anchorTrackURI = tracks.firstObject;
        entry.anchorBefore = YES;
    } else {
        entry.anchorTrackURI = tracks[(NSUInteger)(clamped - 1)];
        entry.anchorBefore = NO;
    }
}

- (void)moveEntryWithID:(NSString *)entryID inPlaylist:(NSString *)playlistURI delta:(NSInteger)delta {
    if (!entryID.length || !playlistURI.length || delta == 0) return;
    NSArray<NSString *> *tracks = [self cachedSpotifyTracksForPlaylist:playlistURI] ?: @[];
    NSInteger countHint = [self knownTrackCountForPlaylist:playlistURI];
    NSInteger effectiveCount = tracks.count ? (NSInteger)tracks.count : countHint;
    BOOL changed = NO;
    @synchronized (self) {
        NSMutableArray<SGYouTubePlaylistEntry *> *arr = _entriesByPlaylist[playlistURI];
        NSUInteger idx = [arr indexOfObjectPassingTest:^BOOL(SGYouTubePlaylistEntry *e, NSUInteger i, BOOL *stop) {
            return [e.entryID isEqualToString:entryID];
        }];
        if (idx != NSNotFound) {
            SGYouTubePlaylistEntry *entry = arr[idx];
            NSInteger curPos = entry.positionIndex;
            if (entry.anchorTrackURI) {
                NSUInteger ai = [tracks indexOfObject:entry.anchorTrackURI];
                if (ai != NSNotFound) curPos = entry.anchorBefore ? (NSInteger)ai : (NSInteger)ai + 1;
            }
            NSInteger nextPos = MAX(0, MIN(effectiveCount, curPos + delta));
            if (tracks.count) {
                [self updateAnchorForEntry:entry inSpotifyTracks:tracks toSpotifyPos:nextPos];
            } else {
                entry.positionIndex = nextPos;
                entry.anchorTrackURI = nil;
                entry.anchorBefore = (nextPos == 0);
            }
            NSInteger targetIdx = (NSInteger)idx + delta;
            if (targetIdx >= 0 && targetIdx < (NSInteger)arr.count) {
                [arr exchangeObjectAtIndex:idx withObjectAtIndex:(NSUInteger)targetIdx];
            }
            changed = YES;
        }
    }
    if (changed) {
        [self saveToDisk];
        [self postChanged];
    }
}

- (void)moveEntryWithID:(NSString *)entryID inPlaylist:(NSString *)playlistURI toExtreme:(BOOL)toTop {
    if (!entryID.length || !playlistURI.length) return;
    NSArray<NSString *> *tracks = [self cachedSpotifyTracksForPlaylist:playlistURI] ?: @[];
    NSInteger effectiveCount = tracks.count ? (NSInteger)tracks.count : [self knownTrackCountForPlaylist:playlistURI];
    BOOL changed = NO;
    @synchronized (self) {
        NSMutableArray<SGYouTubePlaylistEntry *> *arr = _entriesByPlaylist[playlistURI];
        NSUInteger idx = [arr indexOfObjectPassingTest:^BOOL(SGYouTubePlaylistEntry *e, NSUInteger i, BOOL *stop) {
            return [e.entryID isEqualToString:entryID];
        }];
        if (idx != NSNotFound) {
            SGYouTubePlaylistEntry *entry = arr[idx];
            NSInteger pos = toTop ? 0 : effectiveCount;
            if (tracks.count) {
                [self updateAnchorForEntry:entry inSpotifyTracks:tracks toSpotifyPos:pos];
            } else {
                entry.positionIndex = pos;
                entry.anchorTrackURI = nil;
                entry.anchorBefore = toTop;
            }
            [arr removeObjectAtIndex:idx];
            if (toTop) [arr insertObject:entry atIndex:0];
            else [arr addObject:entry];
            changed = YES;
        }
    }
    if (changed) {
        [self saveToDisk];
        [self postChanged];
    }
}

static NSURL *imageURLFromDictionary(NSDictionary *dict) {
    NSArray *imgs = [dict[@"images"] isKindOfClass:NSArray.class] ? dict[@"images"] : nil;
    if ([imgs.firstObject isKindOfClass:NSDictionary.class]) {
        NSString *u = imgs.firstObject[@"url"];
        if ([u isKindOfClass:NSString.class] && u.length) return [NSURL URLWithString:u];
    }
    if ([dict[@"images"] isKindOfClass:NSDictionary.class]) {
        NSArray *items = [dict[@"images"][@"items"] isKindOfClass:NSArray.class] ? dict[@"images"][@"items"] : nil;
        if ([items.firstObject isKindOfClass:NSDictionary.class]) {
            NSArray *sources = [items.firstObject[@"sources"] isKindOfClass:NSArray.class] ? items.firstObject[@"sources"] : nil;
            if ([sources.firstObject isKindOfClass:NSDictionary.class]) {
                NSString *u = sources.firstObject[@"url"];
                if ([u isKindOfClass:NSString.class] && u.length) return [NSURL URLWithString:u];
            }
        }
    }
    NSString *direct = [dict[@"image_url"] isKindOfClass:NSString.class] ? dict[@"image_url"] : nil;
    return direct.length ? [NSURL URLWithString:direct] : nil;
}

static BOOL collectPlaylistsFromJSON(id node,
                                     SGYouTubePlaylistStore *store,
                                     NSMutableDictionary<NSString *, SGYouTubePlaylistInfo *> *byURI,
                                     NSMutableArray<SGYouTubePlaylistInfo *> *outList) {
    BOOL learnedAny = NO;
    if ([node isKindOfClass:NSArray.class]) {
        for (id child in (NSArray *)node) {
            if (collectPlaylistsFromJSON(child, store, byURI, outList)) learnedAny = YES;
        }
        return learnedAny;
    }
    if (![node isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *dict = (NSDictionary *)node;
    NSDictionary *dataDict = [dict[@"data"] isKindOfClass:NSDictionary.class] ? dict[@"data"] : nil;
    NSDictionary *attrsDict = [dict[@"attributes"] isKindOfClass:NSDictionary.class] ? dict[@"attributes"] : nil;

    NSString *uri = [dict[@"uri"] isKindOfClass:NSString.class] ? dict[@"uri"]
        : [dict[@"_uri"] isKindOfClass:NSString.class] ? dict[@"_uri"]
        : [dataDict[@"uri"] isKindOfClass:NSString.class] ? dataDict[@"uri"]
        : nil;
    if ([uri hasPrefix:@"https://open.spotify.com/playlist/"]) {
        NSString *tail = [uri substringFromIndex:@"https://open.spotify.com/playlist/".length];
        NSString *pid = [[tail componentsSeparatedByString:@"?"] firstObject];
        if (pid.length) uri = [@"spotify:playlist:" stringByAppendingString:pid];
    }

    NSString *name = [dict[@"name"] isKindOfClass:NSString.class] ? dict[@"name"]
        : [dataDict[@"name"] isKindOfClass:NSString.class] ? dataDict[@"name"]
        : [attrsDict[@"name"] isKindOfClass:NSString.class] ? attrsDict[@"name"]
        : nil;

    if ([uri hasPrefix:@"spotify:playlist:"] && name.length) {
        BOOL wasNew = ([store nameForPlaylistURI:uri].length == 0);
        SGYouTubePlaylistInfo *info = byURI ? byURI[uri] : nil;
        if (!info) info = [SGYouTubePlaylistInfo new];
        info.uri = uri;
        info.name = name;
        NSDictionary *metaSrc = dataDict ?: dict;
        if ([metaSrc[@"owner"] isKindOfClass:NSDictionary.class]) {
            info.ownerName = metaSrc[@"owner"][@"display_name"] ?: metaSrc[@"owner"][@"name"];
        } else if ([metaSrc[@"ownerV2"] isKindOfClass:NSDictionary.class] && [metaSrc[@"ownerV2"][@"data"] isKindOfClass:NSDictionary.class]) {
            info.ownerName = metaSrc[@"ownerV2"][@"data"][@"name"];
        } else if ([dict[@"owner_name"] isKindOfClass:NSString.class]) {
            info.ownerName = dict[@"owner_name"];
        }
        if ([metaSrc[@"tracks"] isKindOfClass:NSDictionary.class]) {
            info.spotifyTrackCount = [metaSrc[@"tracks"][@"total"] integerValue];
        } else if ([dict[@"total_length"] respondsToSelector:@selector(integerValue)]) {
            info.spotifyTrackCount = [dict[@"total_length"] integerValue];
        } else if ([attrsDict[@"length"] respondsToSelector:@selector(integerValue)]) {
            info.spotifyTrackCount = [attrsDict[@"length"] integerValue];
        }
        info.imageURL = imageURLFromDictionary(metaSrc) ?: imageURLFromDictionary(dict);
        [store noteKnownPlaylistURI:uri name:name imageURL:info.imageURL];
        if (wasNew) learnedAny = YES;
        if (byURI && outList && !byURI[uri]) {
            byURI[uri] = info;
            [outList addObject:info];
        }
    }
    for (id val in dict.allValues) {
        if ([val isKindOfClass:NSArray.class] || [val isKindOfClass:NSDictionary.class]) {
            if (collectPlaylistsFromJSON(val, store, byURI, outList)) learnedAny = YES;
        }
    }
    return learnedAny;
}

- (void)harvestPlaylistsFromData:(NSData *)data sourceURL:(NSURL *)url {
    if (!data.length || data.length > 2 * 1024 * 1024) return;
    uint8_t first = 0;
    [data getBytes:&first length:1];
    if (first != 0x7B && first != 0x5B) return; // JSON object '{' or array '['
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (!json) return;
    if (collectPlaylistsFromJSON(json, self, nil, nil)) {
        SGYouTubeLog(@"harvested Spotify playlists from %@", url.path ?: @"spclient");
        [self postChanged];
    }
}

- (NSMutableArray<SGYouTubePlaylistInfo *> *)buildBasePlaylistList:(NSMutableDictionary<NSString *, SGYouTubePlaylistInfo *> **)outByURI {
    NSMutableArray<SGYouTubePlaylistInfo *> *baseList = [NSMutableArray array];
    NSMutableDictionary<NSString *, SGYouTubePlaylistInfo *> *byURI = [NSMutableDictionary dictionary];

    SGYouTubePlaylistInfo *liked = [SGYouTubePlaylistInfo new];
    liked.uri = SGYouTubeLikedSongsURI;
    liked.name = @"Liked Songs";
    liked.ownerName = @"Saved Music";
    liked.isLikedSongs = YES;
    liked.spotifyTrackCount = [self knownTrackCountForPlaylist:SGYouTubeLikedSongsURI];
    [baseList addObject:liked];
    byURI[liked.uri] = liked;

    @synchronized (self) {
        for (NSString *uri in _knownPlaylists) {
            if ([uri isEqualToString:SGYouTubeLikedSongsURI]) continue;
            NSDictionary *d = _knownPlaylists[uri];
            SGYouTubePlaylistInfo *info = [SGYouTubePlaylistInfo new];
            info.uri = uri;
            info.name = d[@"name"] ?: @"Playlist";
            NSString *img = d[@"imageURL"];
            info.imageURL = img.length ? [NSURL URLWithString:img] : nil;
            info.spotifyTrackCount = [self knownTrackCountForPlaylist:uri];
            byURI[uri] = info;
            [baseList addObject:info];
        }
        for (NSString *uri in _entriesByPlaylist) {
            if (byURI[uri]) continue;
            SGYouTubePlaylistInfo *info = [SGYouTubePlaylistInfo new];
            info.uri = uri;
            info.name = [self nameForPlaylistURI:uri] ?: @"Playlist";
            info.spotifyTrackCount = [self knownTrackCountForPlaylist:uri];
            byURI[uri] = info;
            [baseList addObject:info];
        }
    }
    if (outByURI) *outByURI = byURI;
    return baseList;
}

- (NSArray<SGYouTubePlaylistInfo *> *)knownPlaylistListSync {
    return [[self buildBasePlaylistList:NULL] copy];
}

static NSString *normalizePlaylistURI(NSString *input) {
    NSString *trimmed = [input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return nil;
    if ([trimmed hasPrefix:@"spotify:playlist:"]) {
        NSString *pid = [[trimmed substringFromIndex:@"spotify:playlist:".length] componentsSeparatedByString:@"?"].firstObject;
        return pid.length ? [@"spotify:playlist:" stringByAppendingString:pid] : nil;
    }
    NSRange plRange = [trimmed rangeOfString:@"/playlist/"];
    if (plRange.location != NSNotFound) {
        NSString *rest = [trimmed substringFromIndex:NSMaxRange(plRange)];
        NSString *pid = [[rest componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/?#&"]] firstObject];
        if (pid.length >= 16) return [@"spotify:playlist:" stringByAppendingString:pid];
    }
    return nil;
}

- (void)addPlaylistByLinkOrURI:(NSString *)input
                    completion:(void (^)(SGYouTubePlaylistInfo *info, NSString *errorMessage))completion {
    NSString *uri = normalizePlaylistURI(input);
    if (!uri.length) {
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, @"Paste a Spotify playlist link or spotify:playlist: URI."); });
        return;
    }
    NSDictionary<NSString *, NSString *> *headers = SGCurrentSpclientHeaders();
    if (!headers.count) {
        [self noteKnownPlaylistURI:uri name:@"Spotify Playlist" imageURL:nil];
        [self postChanged];
        SGYouTubePlaylistInfo *info = [SGYouTubePlaylistInfo new];
        info.uri = uri;
        info.name = [self nameForPlaylistURI:uri] ?: @"Spotify Playlist";
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(info, nil); });
        return;
    }
    __weak typeof(self) weakSelf = self;
    NSString *addr = [@"https://spclient.wg.spotify.com/context-resolve/v1/" stringByAppendingString:uri];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:addr]];
    req.timeoutInterval = 5.0;
    req.allHTTPHeaderFields = headers;
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        typeof(self) sc = weakSelf;
        if (!sc) return;
        NSString *resolvedName = nil;
        NSURL *resolvedImg = nil;
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if ([json isKindOfClass:NSDictionary.class]) {
            NSDictionary *md = [json[@"metadata"] isKindOfClass:NSDictionary.class] ? json[@"metadata"] : json;
            if ([md[@"name"] isKindOfClass:NSString.class] && [md[@"name"] length]) resolvedName = md[@"name"];
            else if ([md[@"title"] isKindOfClass:NSString.class] && [md[@"title"] length]) resolvedName = md[@"title"];
            resolvedImg = imageURLFromDictionary(md);
        }
        if (!resolvedName.length) resolvedName = [sc nameForPlaylistURI:uri] ?: @"Spotify Playlist";
        [sc noteKnownPlaylistURI:uri name:resolvedName imageURL:resolvedImg];
        [sc postChanged];
        SGYouTubePlaylistInfo *info = [SGYouTubePlaylistInfo new];
        info.uri = uri;
        info.name = resolvedName;
        info.imageURL = resolvedImg;
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(info, nil); });
    }] resume];
}

- (SGYouTubePlaylistInfo *)createLocalPlaylistNamed:(NSString *)name {
    NSString *clean = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!clean.length) return nil;
    NSString *uri = [@"spotify:vitrine:playlist:" stringByAppendingString:NSUUID.UUID.UUIDString];
    [self noteKnownPlaylistURI:uri name:clean imageURL:nil];
    [self postChanged];
    SGYouTubePlaylistInfo *info = [SGYouTubePlaylistInfo new];
    info.uri = uri;
    info.name = clean;
    return info;
}

- (void)fetchSpclientPlaylistsForUsername:(NSString *)username
                                  headers:(NSDictionary<NSString *, NSString *> *)headers
                                   byURI:(NSMutableDictionary<NSString *, SGYouTubePlaylistInfo *> *)byURI
                                baseList:(NSMutableArray<SGYouTubePlaylistInfo *> *)baseList
                              completion:(void (^)(NSArray<SGYouTubePlaylistInfo *> *))completion {
    if (!username.length || !headers.count) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion([baseList copy]); });
        return;
    }
    NSString *esc = [username stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: username;
    NSArray<NSString *> *urls = @[
        [NSString stringWithFormat:@"https://spclient.wg.spotify.com/playlist/v2/user/%@/rootlist?decorate=attributes&market=from_token", esc],
        [NSString stringWithFormat:@"https://spclient.wg.spotify.com/user-profile-view/v3/profile/%@?playlist_limit=50", esc],
    ];
    dispatch_group_t grp = dispatch_group_create();
    __weak typeof(self) weakSelf = self;
    for (NSString *addr in urls) {
        dispatch_group_enter(grp);
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:addr]];
        req.timeoutInterval = 5.0;
        req.allHTTPHeaderFields = headers;
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            typeof(self) sc = weakSelf;
            NSInteger st = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 0;
            id j = (st == 200 && d.length) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            if (sc && j) {
                @synchronized (baseList) {
                    collectPlaylistsFromJSON(j, sc, byURI, baseList);
                }
            }
            SGYouTubeLog(@"playlist discovery spclient %@ -> HTTP %ld (%lu bytes)", req.URL.path, (long)st, (unsigned long)d.length);
            dispatch_group_leave(grp);
        }] resume];
    }
    dispatch_group_notify(grp, dispatch_get_main_queue(), ^{
        completion([baseList copy]);
    });
}

- (void)fetchUserPlaylists:(void (^)(NSArray<SGYouTubePlaylistInfo *> *))completion {
    if (!completion) return;
    NSMutableDictionary<NSString *, SGYouTubePlaylistInfo *> *byURI = nil;
    NSMutableArray<SGYouTubePlaylistInfo *> *baseList = [self buildBasePlaylistList:&byURI];
    NSDictionary<NSString *, NSString *> *headers = SGCurrentSpclientHeaders();
    NSString *auth = headers[@"authorization"];
    if (!auth.length) {
        SGYouTubeLog(@"playlist discovery: no spclient auth headers yet, returning %lu known", (unsigned long)baseList.count);
        dispatch_async(dispatch_get_main_queue(), ^{ completion([baseList copy]); });
        return;
    }

    __weak typeof(self) weakSelf = self;
    void (^runSpclientFallback)(void) = ^{
        typeof(self) sc = weakSelf;
        if (!sc) return;
        NSString *uname = SGCurrentSpclientUsername();
        if (uname.length) {
            [sc fetchSpclientPlaylistsForUsername:uname headers:headers byURI:byURI baseList:baseList completion:completion];
            return;
        }
        NSMutableURLRequest *meReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.spotify.com/v1/me"]];
        meReq.timeoutInterval = 4.0;
        [meReq setValue:auth forHTTPHeaderField:@"Authorization"];
        if (headers[@"client-token"].length) [meReq setValue:headers[@"client-token"] forHTTPHeaderField:@"client-token"];
        if (headers[@"user-agent"].length) [meReq setValue:headers[@"user-agent"] forHTTPHeaderField:@"User-Agent"];
        [meReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [[NSURLSession.sharedSession dataTaskWithRequest:meReq completionHandler:^(NSData *md, NSURLResponse *mr, NSError *me) {
            NSInteger ms = [mr isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)mr).statusCode : 0;
            id mj = (ms == 200 && md.length) ? [NSJSONSerialization JSONObjectWithData:md options:0 error:nil] : nil;
            NSString *resolvedUser = [mj isKindOfClass:NSDictionary.class] && [mj[@"id"] isKindOfClass:NSString.class] ? mj[@"id"] : nil;
            SGYouTubeLog(@"playlist discovery /v1/me -> HTTP %ld (user=%@)", (long)ms, resolvedUser ?: @"none");
            [sc fetchSpclientPlaylistsForUsername:resolvedUser headers:headers byURI:byURI baseList:baseList completion:completion];
        }] resume];
    };

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.spotify.com/v1/me/playlists?limit=50"]];
    req.timeoutInterval = 5.0;
    [req setValue:auth forHTTPHeaderField:@"Authorization"];
    if (headers[@"client-token"].length) [req setValue:headers[@"client-token"] forHTTPHeaderField:@"client-token"];
    if (headers[@"user-agent"].length) [req setValue:headers[@"user-agent"] forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        typeof(self) sc = weakSelf;
        if (!sc) return;
        NSInteger status = [resp isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        id json = (status == 200 && data.length) ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSArray *items = [json isKindOfClass:NSDictionary.class] ? json[@"items"] : nil;
        SGYouTubeLog(@"playlist discovery /v1/me/playlists -> HTTP %ld (%lu items)", (long)status, (unsigned long)([items isKindOfClass:NSArray.class] ? items.count : 0));
        if ([items isKindOfClass:NSArray.class] && items.count) {
            @synchronized (baseList) {
                collectPlaylistsFromJSON(items, sc, byURI, baseList);
            }
            dispatch_async(dispatch_get_main_queue(), ^{ completion([baseList copy]); });
        } else {
            runSpclientFallback();
        }
    }] resume];
}

@end
