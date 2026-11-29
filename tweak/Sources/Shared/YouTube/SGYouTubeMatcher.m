#import "Core/SGCore.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "SGYouTube.h"
#import <os/lock.h>

static const NSUInteger kMaxCachedMatches = 400;
static os_unfair_lock sg_cacheLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSDictionary *> *sg_diskCache;
static NSMutableSet<NSString *> *sg_missedURIs;
static BOOL sg_loaded;

static NSString *cacheFilePath(void) {
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject
                     stringByAppendingPathComponent:@"Vitrine/YouTube"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"mv_matches.json"];
}

static void loadCacheLocked(void) {
    if (sg_loaded) return;
    sg_loaded = YES;
    sg_missedURIs = [NSMutableSet set];
    NSData *data = [NSData dataWithContentsOfFile:cacheFilePath()];
    id root = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    sg_diskCache = [root isKindOfClass:NSMutableDictionary.class] ? root
        : [root isKindOfClass:NSDictionary.class] ? [root mutableCopy] : [NSMutableDictionary dictionary];
}

static void persistCacheLocked(void) {
    if (sg_diskCache.count > kMaxCachedMatches) {
        NSArray *keys = sg_diskCache.allKeys;
        for (NSUInteger i = 0; i + kMaxCachedMatches < keys.count; i++) {
            [sg_diskCache removeObjectForKey:keys[i]];
        }
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:sg_diskCache options:0 error:nil];
    if (data) [data writeToFile:cacheFilePath() atomically:YES];
}

static SGYouTubeMatch *matchFromDict(NSString *uri, NSDictionary *d) {
    if (![d isKindOfClass:NSDictionary.class] || ![d[@"videoID"] isKindOfClass:NSString.class]) return nil;
    SGYouTubeMatch *m = [SGYouTubeMatch new];
    m.spotifyTrackURI = uri;
    m.videoID = d[@"videoID"];
    m.title = [d[@"title"] isKindOfClass:NSString.class] ? d[@"title"] : @"";
    m.channelName = [d[@"channel"] isKindOfClass:NSString.class] ? d[@"channel"] : @"";
    NSString *thumb = [d[@"thumb"] isKindOfClass:NSString.class] ? d[@"thumb"] : nil;
    if (thumb.length) m.thumbnailURL = [NSURL URLWithString:thumb];
    m.durationSeconds = [d[@"duration"] doubleValue];
    m.score = [d[@"score"] integerValue];
    m.introOffset = [d[@"offset"] doubleValue];
    m.manual = [d[@"manual"] boolValue];
    return m;
}

static void storeMatch(SGYouTubeMatch *m) {
    if (!m.spotifyTrackURI.length || !m.videoID.length) return;
    os_unfair_lock_lock(&sg_cacheLock);
    loadCacheLocked();
    [sg_missedURIs removeObject:m.spotifyTrackURI];
    sg_diskCache[m.spotifyTrackURI] = @{
        @"videoID": m.videoID,
        @"title": m.title ?: @"",
        @"channel": m.channelName ?: @"",
        @"thumb": m.thumbnailURL.absoluteString ?: @"",
        @"duration": @(m.durationSeconds),
        @"score": @(m.score),
        @"offset": @(m.introOffset),
        @"manual": @(m.manual),
    };
    persistCacheLocked();
    os_unfair_lock_unlock(&sg_cacheLock);
}

SGYouTubeMatch *SGYouTubeCachedMatch(NSString *trackURI) {
    if (!trackURI.length) return nil;
    os_unfair_lock_lock(&sg_cacheLock);
    loadCacheLocked();
    SGYouTubeMatch *m = matchFromDict(trackURI, sg_diskCache[trackURI]);
    os_unfair_lock_unlock(&sg_cacheLock);
    return m;
}

void SGYouTubeSaveManualMatch(NSString *trackURI, SGYouTubeCandidate *candidate) {
    if (!trackURI.length || !candidate.videoID.length) return;
    SGYouTubeMatch *m = [SGYouTubeMatch new];
    m.spotifyTrackURI = trackURI;
    m.videoID = candidate.videoID;
    m.title = candidate.title;
    m.channelName = candidate.channelName;
    m.thumbnailURL = candidate.thumbnailURL;
    m.durationSeconds = candidate.durationSeconds;
    m.score = 100;
    m.introOffset = 0;
    m.manual = YES;
    storeMatch(m);
    SGYouTubeLog(@"saved manual MV match %@ -> %@ (%@)", trackURI, m.videoID, m.title);
}

void SGYouTubeSaveOffset(NSString *trackURI, NSString *videoID, double offsetSeconds) {
    if (!trackURI.length || !videoID.length) return;
    os_unfair_lock_lock(&sg_cacheLock);
    loadCacheLocked();
    NSMutableDictionary *entry = [sg_diskCache[trackURI] isKindOfClass:NSDictionary.class]
        ? [sg_diskCache[trackURI] mutableCopy] : nil;
    if (entry && [entry[@"videoID"] isEqualToString:videoID]) {
        entry[@"offset"] = @(offsetSeconds);
        sg_diskCache[trackURI] = entry;
        persistCacheLocked();
    }
    os_unfair_lock_unlock(&sg_cacheLock);
}

void SGYouTubeClearCache(void) {
    os_unfair_lock_lock(&sg_cacheLock);
    loadCacheLocked();
    [sg_diskCache removeAllObjects];
    [sg_missedURIs removeAllObjects];
    [NSFileManager.defaultManager removeItemAtPath:cacheFilePath() error:nil];
    os_unfair_lock_unlock(&sg_cacheLock);
    SGYouTubeLog(@"cleared MV match cache");
}

NSString *SGYouTubeLookupSpotifyTrackIDForVideo(NSString *videoID) {
    if (!videoID.length) return nil;
    NSString *foundTrackID = nil;
    os_unfair_lock_lock(&sg_cacheLock);
    loadCacheLocked();
    for (NSString *uri in sg_diskCache) {
        NSDictionary *d = sg_diskCache[uri];
        if (![d isKindOfClass:NSDictionary.class]) continue;
        if (![d[@"videoID"] isEqualToString:videoID]) continue;
        if ([uri hasPrefix:@"spotify:track:"] && uri.length > @"spotify:track:".length) {
            NSString *tid = [uri substringFromIndex:@"spotify:track:".length];
            if (tid.length == 22) {
                foundTrackID = tid;
                break;
            }
        }
    }
    os_unfair_lock_unlock(&sg_cacheLock);
    return foundTrackID;
}

#pragma mark - Scoring & Normalization

NSString *SGYouTubeCleanQueryTitle(NSString *rawTitle) {
    NSString *clean = SGLyricsBareTitle(rawTitle ?: @"");
    static NSRegularExpression *brackets;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        brackets = [NSRegularExpression regularExpressionWithPattern:@"【[^】]*】|\\[[^\\]]*\\]|\\([^)]*(?:official|mv|pv|music\\s*video|lyric|audio|4k|hd|remaster)[^)]*\\)"
                                                            options:NSRegularExpressionCaseInsensitive error:nil];
    });
    clean = [brackets stringByReplacingMatchesInString:clean options:0 range:NSMakeRange(0, clean.length) withTemplate:@""];
    return [clean stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static NSString *stripMVNoise(NSString *ytTitle) {
    NSString *s = ytTitle ?: @"";
    static NSRegularExpression *noise;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        noise = [NSRegularExpression regularExpressionWithPattern:
                 @"【[^】]*】|\\[(?:official|mv|pv|music\\s*video|hd|4k|lyric|audio)[^\\]]*\\]|\\((?:official\\s*(?:music\\s*)?video|mv|pv|music\\s*video|official\\s*audio|lyric\\s*video|hd|4k)\\)|\\bofficial\\s+(?:music\\s+)?video\\b|\\bmusic\\s+video\\b"
                 options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return [noise stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@" "];
}

static NSInteger scoreCandidate(SGYouTubeCandidate *c, NSString *spTitle, NSString *spArtist, double spDuration) {
    if (c.durationSeconds < 45 || (spDuration > 30 && fabs(c.durationSeconds - spDuration) > 75)) return -100;

    NSString *rawYT = c.title.lowercaseString;
    NSString *rawSP = spTitle.lowercaseString;
    NSArray<NSString *> *badTokens = @[
        @"cover", @"歌ってみた", @"nightcore", @"sped up", @"slowed", @"1 hour", @"10 hours",
        @"karaoke", @"off vocal", @"instrumental", @"teaser", @"trailer", @"#shorts", @"shorts",
        @"reaction", @"tutorial", @"piano ver", @"live at", @"live from", @"fancam", @"8d audio"
    ];
    for (NSString *tok in badTokens) {
        if ([rawYT containsString:tok] && ![rawSP containsString:tok]) return -100;
    }

    NSString *cleanSP = SGLyricsFoldedText(SGLyricsBareTitle(spTitle));
    NSString *cleanYT = SGLyricsFoldedText(stripMVNoise(c.title));
    NSString *leadSP = SGLyricsFoldedText(SGLyricsLeadArtist(spArtist));
    NSString *chanYT = SGLyricsFoldedText(c.channelName);

    NSInteger score = 0;

    // Title agreement
    if (cleanSP.length && cleanYT.length) {
        if ([cleanYT isEqualToString:cleanSP]) score += 35;
        else if ([cleanYT containsString:cleanSP]) score += 28;
        else {
            // Check word overlap when YT title splits Japanese / English with '/'
            NSArray<NSString *> *words = [cleanSP componentsSeparatedByString:@" "];
            NSUInteger hits = 0;
            for (NSString *w in words) if (w.length > 1 && [cleanYT containsString:w]) hits++;
            if (words.count && hits == words.count) score += 24;
            else if (words.count && (double)hits / words.count >= 0.6) score += 12;
            else return -50;
        }
    }

    // Channel / Artist authority
    BOOL artistInTitle = leadSP.length > 1 && [cleanYT containsString:leadSP];
    BOOL artistInChannel = leadSP.length > 1 && ([chanYT containsString:leadSP] || [leadSP containsString:chanYT]);
    if (c.officialChannel) score += 20;
    if (artistInChannel) score += 25;
    else if (artistInTitle) score += 15;
    else if (!c.officialChannel) score -= 20;

    // Prefer actual Music Videos over static " - Topic" auto-generated album art tracks
    if ([c.channelName hasSuffix:@" - Topic"]) {
        score -= 25;
    } else if ([rawYT containsString:@"official music video"] || [rawYT containsString:@"music video"] || [rawYT containsString:@"official video"]) {
        score += 18;
    } else if ([rawYT containsString:@"mv"] || [rawYT containsString:@"pv"] || [rawYT containsString:@"official"]) {
        score += 10;
    }

    // Duration proximity
    if (spDuration > 0) {
        double diff = fabs(c.durationSeconds - spDuration);
        if (diff <= 4.0) score += 25;
        else if (diff <= 18.0) score += 15; // typical MV intro/credits
        else if (diff <= 45.0) score += 5;
        else score -= 15;
    }

    return score;
}

void SGYouTubeMatchTrack(NSString *trackURI, NSString *title, NSString *artist, double durationSeconds,
                         void (^completion)(SGYouTubeMatch *match)) {
    if (!trackURI.length || !title.length || !artist.length) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return;
    }
    os_unfair_lock_lock(&sg_cacheLock);
    loadCacheLocked();
    SGYouTubeMatch *cached = matchFromDict(trackURI, sg_diskCache[trackURI]);
    BOOL missed = [sg_missedURIs containsObject:trackURI];
    os_unfair_lock_unlock(&sg_cacheLock);

    if (cached) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(cached); });
        return;
    }
    if (missed) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return;
    }

    NSString *lead = SGLyricsLeadArtist(artist);
    NSString *bare = SGLyricsBareTitle(title);
    NSString *query = [NSString stringWithFormat:@"%@ %@ official music video", lead.length ? lead : artist, bare.length ? bare : title];

    SGYouTubeSearch(query, 8, ^(NSArray<SGYouTubeCandidate *> *results, NSError *error) {
        SGYouTubeCandidate *best = nil;
        NSInteger bestScore = 54; // minimum threshold = 55
        for (SGYouTubeCandidate *c in results) {
            c.matchScore = scoreCandidate(c, title, artist, durationSeconds);
            if (c.matchScore > bestScore) {
                bestScore = c.matchScore;
                best = c;
            }
        }
        if (!best) {
            os_unfair_lock_lock(&sg_cacheLock);
            loadCacheLocked();
            [sg_missedURIs addObject:trackURI];
            os_unfair_lock_unlock(&sg_cacheLock);
            SGYouTubeLog(@"no MV match >=55 for \"%@\" by \"%@\"", title, artist);
            completion(nil);
            return;
        }
        SGYouTubeMatch *m = [SGYouTubeMatch new];
        m.spotifyTrackURI = trackURI;
        m.videoID = best.videoID;
        m.title = best.title;
        m.channelName = best.channelName;
        m.thumbnailURL = best.thumbnailURL;
        m.durationSeconds = best.durationSeconds;
        m.score = bestScore;
        m.introOffset = 0;
        m.manual = NO;
        storeMatch(m);
        SGYouTubeLog(@"matched \"%@\" by \"%@\" -> %@ (score %ld, %.0fs vs %.0fs)",
                     title, artist, m.videoID, (long)bestScore, m.durationSeconds, durationSeconds);
        completion(m);
    });
}
