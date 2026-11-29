#import "Core/SGCore.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "SGYouTube.h"
#import <JavaScriptCore/JavaScriptCore.h>
#import <Network/Network.h>
#import <os/lock.h>
#import <stdatomic.h>

@implementation SGYouTubeCandidate
@end

@implementation SGYouTubeStreamVariant
@end

@implementation SGYouTubeResolvedVideo
@end

@implementation SGYouTubeMatch
@end

#pragma mark - Ring-Buffered Diagnostics Log (available in release builds too)

static const NSUInteger kMaxLogLines = 300;
static os_unfair_lock sg_ytLogLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSString *> *sg_ytLogs;

void SGYouTubeLog(NSString *format, ...) {
    if (!format) return;
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    SGLog(@"youtube: %@", message);

    static NSDateFormatter *fmt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [NSDateFormatter new];
        fmt.dateFormat = @"HH:mm:ss.SSS";
    });
    NSString *stamp = [fmt stringFromDate:NSDate.date];
    NSString *entry = [NSString stringWithFormat:@"[%@] %@", stamp, message];

    os_unfair_lock_lock(&sg_ytLogLock);
    if (!sg_ytLogs) sg_ytLogs = [NSMutableArray array];
    [sg_ytLogs addObject:entry];
    if (sg_ytLogs.count > kMaxLogLines) [sg_ytLogs removeObjectAtIndex:0];
    os_unfair_lock_unlock(&sg_ytLogLock);
}

NSString *SGYouTubeFormattedLogs(void) {
    os_unfair_lock_lock(&sg_ytLogLock);
    NSString *joined = sg_ytLogs.count ? [sg_ytLogs componentsJoinedByString:@"\n"] : @"(No YouTube logs recorded in this session yet.)";
    os_unfair_lock_unlock(&sg_ytLogLock);
    return joined;
}

void SGYouTubeClearLogs(void) {
    os_unfair_lock_lock(&sg_ytLogLock);
    [sg_ytLogs removeAllObjects];
    os_unfair_lock_unlock(&sg_ytLogLock);
}

#pragma mark - Network Monitoring & Session

static atomic_bool sg_onCellular;
static NSURLSession *sg_ytSession;
static NSMutableDictionary<NSString *, SGYouTubeResolvedVideo *> *sg_resolvedCache;
static NSMutableDictionary<NSString *, NSDictionary *> *sg_playerCipherCache;
static NSString *sg_visitorData;
static os_unfair_lock sg_clientLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock sg_jsLock = OS_UNFAIR_LOCK_INIT;

static void initClientOnce(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 12;
        cfg.timeoutIntervalForResource = 25;
        cfg.HTTPShouldSetCookies = NO;
        cfg.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
        cfg.URLCache = nil;
        sg_ytSession = [NSURLSession sessionWithConfiguration:cfg];
        sg_resolvedCache = [NSMutableDictionary dictionary];
        sg_playerCipherCache = [NSMutableDictionary dictionary];

        nw_path_monitor_t monitor = nw_path_monitor_create();
        nw_path_monitor_set_queue(monitor, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
            BOOL cell = nw_path_uses_interface_type(path, nw_interface_type_cellular) || nw_path_is_expensive(path);
            atomic_store_explicit(&sg_onCellular, cell ? true : false, memory_order_relaxed);
        });
        nw_path_monitor_start(monitor);
    });
}

static NSInteger heightForTier(SGYouTubeQualityTier tier, BOOL cellular) {
    switch (tier) {
        case SGYouTubeQuality480p: return 480;
        case SGYouTubeQuality720p: return 720;
        case SGYouTubeQuality1080p: return 1080;
        case SGYouTubeQualityMax: return cellular ? 1080 : 4320;
    }
    return 720;
}

NSInteger SGYouTubePreferredMaxHeight(void) {
    initClientOnce();
    BOOL cellular = atomic_load_explicit(&sg_onCellular, memory_order_relaxed);
    if (cellular) {
        NSInteger tier = SGInt(SGKeyYouTubeCellularQuality, SGYouTubeQuality720p);
        if (tier > SGYouTubeQuality1080p) tier = SGYouTubeQuality1080p;
        return heightForTier((SGYouTubeQualityTier)tier, YES);
    }
    NSInteger tier = SGInt(SGKeyYouTubeWiFiQuality, SGYouTubeQuality1080p);
    return heightForTier((SGYouTubeQualityTier)tier, NO);
}

#pragma mark - Helpers

static NSError *ytError(NSInteger code, NSString *desc) {
    return [NSError errorWithDomain:@"SGYouTubeError" code:code userInfo:@{NSLocalizedDescriptionKey: desc ?: @"Unknown error"}];
}

static NSString *textOfRuns(id obj) {
    if ([obj isKindOfClass:NSString.class]) return obj;
    if (![obj isKindOfClass:NSDictionary.class]) return nil;
    id simple = obj[@"simpleText"];
    if ([simple isKindOfClass:NSString.class]) return simple;
    id runs = obj[@"runs"];
    if (![runs isKindOfClass:NSArray.class]) return nil;
    NSMutableString *out = [NSMutableString string];
    for (NSDictionary *run in runs) {
        if ([run isKindOfClass:NSDictionary.class] && [run[@"text"] isKindOfClass:NSString.class]) {
            [out appendString:run[@"text"]];
        }
    }
    return out.length ? out : nil;
}

static double parseDurationText(NSString *text) {
    if (!text.length) return 0;
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@":"];
    if (parts.count < 2 || parts.count > 3) return 0;
    double total = 0;
    for (NSString *part in parts) {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!trimmed.length) return 0;
        total = total * 60.0 + trimmed.doubleValue;
    }
    return total;
}

static NSURL *bestThumbnailIn(NSDictionary *thumbContainer) {
    id list = [thumbContainer isKindOfClass:NSDictionary.class] ? thumbContainer[@"thumbnails"] : nil;
    if (![list isKindOfClass:NSArray.class]) return nil;
    NSURL *best = nil;
    NSInteger bestWidth = -1;
    for (NSDictionary *item in list) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *urlStr = [item[@"url"] isKindOfClass:NSString.class] ? item[@"url"] : nil;
        if (!urlStr.length) continue;
        if ([urlStr hasPrefix:@"//"]) urlStr = [@"https:" stringByAppendingString:urlStr];
        NSInteger w = [item[@"width"] respondsToSelector:@selector(integerValue)] ? [item[@"width"] integerValue] : 0;
        if (w >= bestWidth) {
            NSURL *u = [NSURL URLWithString:urlStr];
            if (u) {
                best = u;
                bestWidth = w;
            }
        }
    }
    return best;
}

static void collectVideoRenderers(id node, NSMutableArray<NSDictionary *> *out) {
    if ([node isKindOfClass:NSArray.class]) {
        for (id child in (NSArray *)node) collectVideoRenderers(child, out);
        return;
    }
    if (![node isKindOfClass:NSDictionary.class]) return;
    NSDictionary *dict = (NSDictionary *)node;
    id renderer = dict[@"videoRenderer"];
    if ([renderer isKindOfClass:NSDictionary.class]) {
        [out addObject:renderer];
    }
    for (id key in dict) {
        if ([key isEqualToString:@"videoRenderer"]) continue;
        collectVideoRenderers(dict[key], out);
    }
}

static NSString *customExtractorBaseURL(void) {
    NSString *raw = [SGString(SGKeyYouTubeExtractorURL) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!raw.length) return nil;
    NSURL *u = [NSURL URLWithString:raw];
    if (!u || !([u.scheme.lowercaseString isEqualToString:@"http"] || [u.scheme.lowercaseString isEqualToString:@"https"]) || !u.host.length) {
        return nil;
    }
    while ([raw hasSuffix:@"/"]) raw = [raw substringToIndex:raw.length - 1];
    return raw;
}

static void sendRequest(NSURLRequest *req, void (^done)(NSData *data, NSHTTPURLResponse *resp, NSError *error)) {
    initClientOnce();
    [[sg_ytSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        done(data, http, error);
    }] resume];
}

static void postJSON(NSString *urlString, NSDictionary<NSString *, NSString *> *headers, id bodyObj,
                     void (^done)(id json, NSHTTPURLResponse *resp, NSError *error)) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        done(nil, nil, ytError(-1, @"Invalid URL"));
        return;
    }
    NSData *bodyData = [NSJSONSerialization dataWithJSONObject:bodyObj options:0 error:nil];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.HTTPBody = bodyData;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
        [req setValue:v forHTTPHeaderField:k];
    }];
    sendRequest(req, ^(NSData *data, NSHTTPURLResponse *resp, NSError *error) {
        if (error || !data.length) {
            done(nil, resp, error ?: ytError(resp.statusCode, @"Empty HTTP response"));
            return;
        }
        NSError *jErr = nil;
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jErr];
        done(json, resp, jErr);
    });
}

#pragma mark - InnerTube & Custom Search

static NSArray<SGYouTubeCandidate *> *parseInnerTubeSearch(NSDictionary *root, NSUInteger limit) {
    NSString *visitor = [root valueForKeyPath:@"responseContext.visitorData"];
    if ([visitor isKindOfClass:NSString.class] && visitor.length) {
        os_unfair_lock_lock(&sg_clientLock);
        sg_visitorData = visitor;
        os_unfair_lock_unlock(&sg_clientLock);
    }
    NSMutableArray<NSDictionary *> *renderers = [NSMutableArray array];
    collectVideoRenderers(root[@"contents"], renderers);
    NSMutableArray<SGYouTubeCandidate *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSDictionary *r in renderers) {
        NSString *vid = [r[@"videoId"] isKindOfClass:NSString.class] ? r[@"videoId"] : nil;
        if (vid.length != 11 || [seen containsObject:vid]) continue;
        double duration = parseDurationText(textOfRuns(r[@"lengthText"]));
        if (duration <= 0) continue;
        [seen addObject:vid];

        SGYouTubeCandidate *c = [SGYouTubeCandidate new];
        c.videoID = vid;
        c.title = textOfRuns(r[@"title"]) ?: @"";
        c.channelName = textOfRuns(r[@"ownerText"]) ?: textOfRuns(r[@"longBylineText"]) ?: @"";
        c.durationSeconds = duration;
        c.thumbnailURL = bestThumbnailIn(r[@"thumbnail"]) ?: [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vid]];

        NSArray *runs = [r[@"ownerText"][@"runs"] isKindOfClass:NSArray.class] ? r[@"ownerText"][@"runs"] : nil;
        NSDictionary *firstRun = [runs.firstObject isKindOfClass:NSDictionary.class] ? runs.firstObject : nil;
        NSString *browseID = [firstRun valueForKeyPath:@"navigationEndpoint.browseEndpoint.browseId"];
        if ([browseID isKindOfClass:NSString.class]) c.channelID = browseID;

        BOOL official = NO;
        NSArray *badges = [r[@"ownerBadges"] isKindOfClass:NSArray.class] ? r[@"ownerBadges"] : nil;
        for (NSDictionary *b in badges) {
            NSString *style = [b valueForKeyPath:@"metadataBadgeRenderer.style"];
            if ([style isKindOfClass:NSString.class] &&
                ([style containsString:@"ARTIST"] || [style containsString:@"VERIFIED"])) {
                official = YES;
                break;
            }
        }
        if ([c.channelName hasSuffix:@" - Topic"] || [c.channelName.lowercaseString hasSuffix:@"vevo"]) official = YES;
        c.officialChannel = official;

        [out addObject:c];
        if (out.count >= limit) break;
    }
    return out;
}

static NSArray<SGYouTubeCandidate *> *parseCustomSearch(id root, NSUInteger limit) {
    NSArray *items = [root isKindOfClass:NSArray.class] ? root
        : [root isKindOfClass:NSDictionary.class] ? ([root[@"items"] isKindOfClass:NSArray.class] ? root[@"items"] : root[@"results"])
        : nil;
    if (![items isKindOfClass:NSArray.class]) return nil;
    NSMutableArray<SGYouTubeCandidate *> *out = [NSMutableArray array];
    for (NSDictionary *item in items) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *vid = [item[@"videoId"] isKindOfClass:NSString.class] ? item[@"videoId"] : nil;
        if (!vid.length && [item[@"url"] isKindOfClass:NSString.class]) {
            NSString *u = item[@"url"];
            NSRange vRange = [u rangeOfString:@"v="];
            if (vRange.location != NSNotFound && u.length >= NSMaxRange(vRange) + 11) {
                vid = [u substringWithRange:NSMakeRange(NSMaxRange(vRange), 11)];
            }
        }
        if (!vid.length && [item[@"id"] isKindOfClass:NSString.class]) vid = item[@"id"];
        if (vid.length != 11) continue;
        double dur = [item[@"duration"] respondsToSelector:@selector(doubleValue)] ? [item[@"duration"] doubleValue]
            : [item[@"lengthSeconds"] respondsToSelector:@selector(doubleValue)] ? [item[@"lengthSeconds"] doubleValue] : 0;
        if (dur <= 0) continue;

        SGYouTubeCandidate *c = [SGYouTubeCandidate new];
        c.videoID = vid;
        c.title = [item[@"title"] isKindOfClass:NSString.class] ? item[@"title"] : @"";
        c.channelName = [item[@"uploaderName"] isKindOfClass:NSString.class] ? item[@"uploaderName"]
            : [item[@"author"] isKindOfClass:NSString.class] ? item[@"author"]
            : [item[@"uploader"] isKindOfClass:NSString.class] ? item[@"uploader"] : @"";
        c.durationSeconds = dur;
        c.officialChannel = [item[@"uploaderVerified"] respondsToSelector:@selector(boolValue)] && [item[@"uploaderVerified"] boolValue];
        NSString *thumb = [item[@"thumbnail"] isKindOfClass:NSString.class] ? item[@"thumbnail"] : nil;
        c.thumbnailURL = thumb.length ? [NSURL URLWithString:thumb] : [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vid]];
        [out addObject:c];
        if (out.count >= limit) break;
    }
    return out.count ? out : nil;
}

void SGYouTubeSearch(NSString *query, NSUInteger limit,
                     void (^completion)(NSArray<SGYouTubeCandidate *> *results, NSError *error)) {
    if (!query.length) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], ytError(-1, @"Empty query")); });
        return;
    }
    NSUInteger maxResults = limit ? limit : 10;
    NSString *customBase = customExtractorBaseURL();

    void (^runInnerTube)(void) = ^{
        NSDictionary *body = @{
            @"context": @{
                @"client": @{
                    @"clientName": @"WEB",
                    @"clientVersion": @"2.20260401.01.00",
                    @"hl": @"en",
                    @"gl": @"US",
                }
            },
            @"query": query,
            @"params": @"EgIQAQ%3D%3D",
        };
        NSDictionary *headers = @{
            @"User-Agent": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36",
            @"X-YouTube-Client-Name": @"1",
            @"X-YouTube-Client-Version": @"2.20260401.01.00",
        };
        postJSON(@"https://www.youtube.com/youtubei/v1/search?prettyPrint=false", headers, body, ^(id json, NSHTTPURLResponse *resp, NSError *error) {
            if (![json isKindOfClass:NSDictionary.class] || error) {
                SGYouTubeLog(@"search failed for \"%@\": HTTP %ld %@", query, (long)resp.statusCode, error.localizedDescription ?: @"invalid JSON");
                dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], error ?: ytError(resp.statusCode, @"Search failed")); });
                return;
            }
            NSArray<SGYouTubeCandidate *> *results = parseInnerTubeSearch(json, maxResults);
            SGYouTubeLog(@"search \"%@\" -> %lu candidates (InnerTube)", query, (unsigned long)results.count);
            dispatch_async(dispatch_get_main_queue(), ^{ completion(results, nil); });
        });
    };

    if (!customBase) {
        runInnerTube();
        return;
    }

    NSString *encoded = [query stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet] ?: @"";
    NSString *searchURL = [NSString stringWithFormat:@"%@/search?q=%@&filter=videos", customBase, encoded];
    NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:searchURL]];
    sendRequest(req, ^(NSData *data, NSHTTPURLResponse *resp, NSError *error) {
        id json = (!error && resp.statusCode < 400 && data.length) ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSArray<SGYouTubeCandidate *> *results = parseCustomSearch(json, maxResults);
        if (results.count) {
            SGYouTubeLog(@"search \"%@\" -> %lu candidates (custom extractor)", query, (unsigned long)results.count);
            dispatch_async(dispatch_get_main_queue(), ^{ completion(results, nil); });
            return;
        }
        SGYouTubeLog(@"custom search failed (%ld), falling back to InnerTube", (long)resp.statusCode);
        runInnerTube();
    });
}

#pragma mark - JavaScriptCore base.js Cipher & n-Param Decipher

static NSString *firstCapture(NSString *pattern, NSString *text) {
    if (!text.length) return nil;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!m || m.numberOfRanges < 2) return nil;
    NSRange r = [m rangeAtIndex:1];
    return r.location != NSNotFound ? [text substringWithRange:r] : nil;
}

static NSString *balancedBraceBlockFrom(NSString *js, NSUInteger openBraceIndex) {
    if (openBraceIndex >= js.length || [js characterAtIndex:openBraceIndex] != '{') return nil;
    NSInteger depth = 0;
    BOOL inSingle = NO, inDouble = NO, inRegex = NO, escaped = NO;
    unichar prevNonSpace = '{';
    for (NSUInteger i = openBraceIndex; i < js.length; i++) {
        unichar c = [js characterAtIndex:i];
        if (escaped) { escaped = NO; continue; }
        if (c == '\\' && (inSingle || inDouble || inRegex)) { escaped = YES; continue; }
        if (inSingle) { if (c == '\'') inSingle = NO; continue; }
        if (inDouble) { if (c == '"') inDouble = NO; continue; }
        if (inRegex) { if (c == '/') inRegex = NO; continue; }
        if (c == '\'') { inSingle = YES; continue; }
        if (c == '"') { inDouble = YES; continue; }
        if (c == '/' && (prevNonSpace == '=' || prevNonSpace == '(' || prevNonSpace == ',' || prevNonSpace == ':' || prevNonSpace == '[' || prevNonSpace == '!' || prevNonSpace == '?' || prevNonSpace == ';')) {
            inRegex = YES;
            continue;
        }
        if (c == '{') depth++;
        else if (c == '}') {
            depth--;
            if (depth == 0) return [js substringWithRange:NSMakeRange(openBraceIndex, i - openBraceIndex + 1)];
        }
        if (c != ' ' && c != '\t' && c != '\n' && c != '\r') prevNonSpace = c;
    }
    return nil;
}

static NSDictionary *parseCipherFromBaseJS(NSString *js) {
    if (!js.length) return nil;
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    NSString *sts = firstCapture(@"signatureTimestamp:(\\d+)", js);
    if (sts.length) out[@"sts"] = @(sts.integerValue);

    // 2026+ YouTube base.js: call the internal URL builder (sets "alr":"yes" and deciphers s/n in-place)
    // inside a lightweight JSContext shim with the full base.js player bundle evaluated once per version.
    NSString *fnName = firstCapture(@"([A-Za-z0-9_$]+)=function\\([a-z],[a-z]=\"\"(?:,[a-z]=\"\")?\\)\\{[a-z]=new (?:g\\.)?[A-Za-z0-9_$]+\\([a-z],(?:!0|true)\\);[a-z]\\.set\\(\"alr\",\"yes\"\\)", js);
    NSRange endRange = [js rangeOfString:@"})(_yt_player)" options:NSBackwardsSearch];
    if (fnName.length && endRange.location != NSNotFound) {
        NSString *shim =
            @"globalThis.XMLHttpRequest=function(){};globalThis.XMLHttpRequest.prototype={};"
             "globalThis.location={hash:'',host:'www.youtube.com',hostname:'www.youtube.com',href:'https://www.youtube.com/watch?v=v',origin:'https://www.youtube.com',pathname:'/watch',port:'',protocol:'https:',search:'?v=v'};"
             "globalThis.document={createElement:function(){return{};},body:{},documentElement:{},addEventListener:function(){},currentScript:null};"
             "globalThis.navigator={userAgent:'Mozilla/5.0'};"
             "globalThis.self=globalThis;globalThis.window=globalThis;globalThis.window.location=globalThis.location;\n";
        NSString *exportHook = [NSString stringWithFormat:
            @";globalThis.__sgSolveURL=function(rawUrl,sp,sig){"
             "var u=%@(rawUrl,sp||'sig',sig?encodeURIComponent(sig):'');"
             "var p=Object.getPrototypeOf(u);"
             "var ks=Object.getOwnPropertyNames(p);"
             "for(var i=0;i<ks.length;i++){"
             "var k=ks[i];"
             "if(k!=='constructor'&&k!=='set'&&k!=='get'&&k!=='clone'&&typeof u[k]==='function'){"
             "var b=u[k]();"
             "if(typeof b==='string'&&b.indexOf('http')===0)return b;"
             "}}return null;};",
            fnName];
        NSMutableString *patched = [NSMutableString stringWithCapacity:shim.length + js.length + exportHook.length + 16];
        [patched appendString:shim];
        [patched appendString:[js substringToIndex:endRange.location]];
        [patched appendString:exportHook];
        [patched appendString:[js substringFromIndex:endRange.location]];

        JSContext *ctx = [JSContext new];
        ctx.exceptionHandler = ^(JSContext *context, JSValue *exception) {
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                SGYouTubeLog(@"base.js JSContext warning: %@", exception);
            });
        };
        [ctx evaluateScript:patched];
        JSValue *solver = ctx[@"__sgSolveURL"];
        if (solver && !solver.isUndefined && !solver.isNull) {
            out[@"solverCtx"] = ctx;
            SGYouTubeLog(@"base.js solver ready (fn=%@, sts=%@)", fnName, out[@"sts"] ?: @0);
            return out;
        }
    }

    // Legacy regex fallback
    NSString *sigName = firstCapture(@"\\b([a-zA-Z0-9$]{2,})\\s*=\\s*function\\(a\\)\\{a=a\\.split\\([\"']{2}\\);", js)
        ?: firstCapture(@"function\\s+([a-zA-Z0-9$]{2,})\\(a\\)\\{a=a\\.split\\([\"']{2}\\);", js);
    if (sigName.length) {
        NSString *escapedName = [NSRegularExpression escapedPatternForString:sigName];
        NSString *sigDefPattern = [NSString stringWithFormat:@"(?:%@\\s*=\\s*function|function\\s+%@)\\(a\\)\\{", escapedName, escapedName];
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:sigDefPattern options:0 error:nil];
        NSTextCheckingResult *m = [re firstMatchInString:js options:0 range:NSMakeRange(0, js.length)];
        if (m) {
            NSString *sigBody = balancedBraceBlockFrom(js, NSMaxRange(m.range) - 1);
            if (sigBody.length) {
                NSString *helperName = firstCapture(@"([a-zA-Z0-9$]{2,})\\.[a-zA-Z0-9$]{2,}\\(a,", sigBody);
                NSString *helperScript = @"";
                if (helperName.length) {
                    NSString *eh = [NSRegularExpression escapedPatternForString:helperName];
                    NSString *hPattern = [NSString stringWithFormat:@"var\\s+%@\\s*=\\s*\\{", eh];
                    NSRegularExpression *hRe = [NSRegularExpression regularExpressionWithPattern:hPattern options:0 error:nil];
                    NSTextCheckingResult *hm = [hRe firstMatchInString:js options:0 range:NSMakeRange(0, js.length)];
                    if (hm) {
                        NSString *hBody = balancedBraceBlockFrom(js, NSMaxRange(hm.range) - 1);
                        if (hBody.length) helperScript = [NSString stringWithFormat:@"var %@=%@;", helperName, hBody];
                    }
                }
                out[@"sigScript"] = [NSString stringWithFormat:@"%@ function __sgSig(a)%@", helperScript, sigBody];
            }
        }
    }

    NSString *nName = firstCapture(@"\\.get\\(\"n\"\\)\\)&&\\(b=([a-zA-Z0-9$]+)(?:\\[\\d+\\])?\\(b\\)", js);
    NSString *nIdx = firstCapture(@"\\.get\\(\"n\"\\)\\)&&\\(b=[a-zA-Z0-9$]+\\[(\\d+)\\]\\(b\\)", js);
    if (nName.length) {
        NSString *targetFunc = nName;
        if (nIdx.length) {
            NSString *arrPat = [NSString stringWithFormat:@"var\\s+%@\\s*=\\s*\\[([a-zA-Z0-9$,\\s]+)\\]",
                                [NSRegularExpression escapedPatternForString:nName]];
            NSString *arrInner = firstCapture(arrPat, js);
            NSArray<NSString *> *elems = [arrInner componentsSeparatedByString:@","];
            NSInteger idx = nIdx.integerValue;
            if (idx >= 0 && idx < (NSInteger)elems.count) {
                targetFunc = [elems[(NSUInteger)idx] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            }
        }
        if (targetFunc.length) {
            NSString *et = [NSRegularExpression escapedPatternForString:targetFunc];
            NSString *nPat = [NSString stringWithFormat:@"(?:%@\\s*=\\s*function|function\\s+%@)\\(([a-zA-Z0-9$]+)\\)\\{", et, et];
            NSRegularExpression *nRe = [NSRegularExpression regularExpressionWithPattern:nPat options:0 error:nil];
            NSTextCheckingResult *nm = [nRe firstMatchInString:js options:0 range:NSMakeRange(0, js.length)];
            if (nm) {
                NSString *arg = [js substringWithRange:[nm rangeAtIndex:1]];
                NSString *nBody = balancedBraceBlockFrom(js, NSMaxRange(nm.range) - 1);
                if (nBody.length && nBody.length < 32768) {
                    out[@"nScript"] = [NSString stringWithFormat:@"function __sgN(%@)%@", arg, nBody];
                }
            }
        }
    }
    return (out[@"sigScript"] || out[@"nScript"] || out[@"solverCtx"]) ? out : nil;
}

static void fetchCipherForVideo(NSString *videoID, void (^done)(NSDictionary *cipher)) {
    NSString *embedURL = [NSString stringWithFormat:@"https://www.youtube.com/embed/%@", videoID];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:embedURL]];
    [req setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36"
       forHTTPHeaderField:@"User-Agent"];
    sendRequest(req, ^(NSData *data, NSHTTPURLResponse *resp, NSError *error) {
        NSString *html = data.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        NSString *vis = firstCapture(@"\"VISITOR_DATA\":\"([^\"]+)\"", html);
        if (vis.length) {
            os_unfair_lock_lock(&sg_clientLock);
            if (!sg_visitorData.length) sg_visitorData = vis;
            os_unfair_lock_unlock(&sg_clientLock);
        }
        NSString *playerPath = firstCapture(@"(/s/player/[A-Za-z0-9_-]+/[^\"']+?base\\.js)", html)
            ?: firstCapture(@"(/s/player/[A-Za-z0-9_-]+/(?:player_ias[^\"']*|base)\\.js)", html);
        if (!playerPath.length) { done(nil); return; }

        os_unfair_lock_lock(&sg_clientLock);
        NSDictionary *cached = sg_playerCipherCache[playerPath];
        os_unfair_lock_unlock(&sg_clientLock);
        if (cached) { done(cached); return; }

        NSString *jsURL = [@"https://www.youtube.com" stringByAppendingString:playerPath];
        sendRequest([NSURLRequest requestWithURL:[NSURL URLWithString:jsURL]], ^(NSData *jsData, NSHTTPURLResponse *jsResp, NSError *jsErr) {
            NSString *js = jsData.length ? [[NSString alloc] initWithData:jsData encoding:NSUTF8StringEncoding] : nil;
            NSDictionary *parsed = parseCipherFromBaseJS(js);
            if (parsed) {
                os_unfair_lock_lock(&sg_clientLock);
                sg_playerCipherCache[playerPath] = parsed;
                os_unfair_lock_unlock(&sg_clientLock);
            }
            done(parsed);
        });
    });
}

static NSURL *decipherStreamURL(NSDictionary *format, NSDictionary *cipher, JSContext *jsCtx) {
    NSString *rawURL = [format[@"url"] isKindOfClass:NSString.class] ? format[@"url"] : nil;
    NSString *sigCipher = [format[@"signatureCipher"] isKindOfClass:NSString.class] ? format[@"signatureCipher"]
        : [format[@"cipher"] isKindOfClass:NSString.class] ? format[@"cipher"] : nil;

    JSContext *solverCtx = [cipher[@"solverCtx"] isKindOfClass:JSContext.class] ? cipher[@"solverCtx"] : nil;
    if (solverCtx) {
        NSString *uVal = rawURL;
        NSString *sVal = @"";
        NSString *spVal = @"sig";
        if (!uVal.length && sigCipher.length) {
            NSURLComponents *qp = [NSURLComponents new];
            qp.percentEncodedQuery = sigCipher;
            for (NSURLQueryItem *item in qp.queryItems) {
                if ([item.name isEqualToString:@"url"]) uVal = item.value;
                else if ([item.name isEqualToString:@"s"]) sVal = item.value;
                else if ([item.name isEqualToString:@"sp"] && item.value.length) spVal = item.value;
            }
        }
        if (!uVal.length) return nil;
        os_unfair_lock_lock(&sg_jsLock);
        JSValue *fn = solverCtx[@"__sgSolveURL"];
        JSValue *res = [fn callWithArguments:@[uVal, spVal ?: @"sig", sVal ?: @""]];
        NSString *solved = [res isString] ? [res toString] : nil;
        os_unfair_lock_unlock(&sg_jsLock);
        return solved.length ? [NSURL URLWithString:solved] : nil;
    }

    if (!rawURL.length && sigCipher.length) {
        NSURLComponents *qp = [NSURLComponents new];
        qp.percentEncodedQuery = sigCipher;
        NSString *sVal = nil, *spVal = @"sig", *uVal = nil;
        for (NSURLQueryItem *item in qp.queryItems) {
            if ([item.name isEqualToString:@"url"]) uVal = item.value;
            else if ([item.name isEqualToString:@"s"]) sVal = item.value;
            else if ([item.name isEqualToString:@"sp"] && item.value.length) spVal = item.value;
        }
        if (!uVal.length) return nil;
        if (sVal.length) {
            NSString *sigScript = cipher[@"sigScript"];
            if (!sigScript.length || !jsCtx) return nil;
            [jsCtx evaluateScript:sigScript];
            JSValue *fn = jsCtx[@"__sgSig"];
            JSValue *res = [fn callWithArguments:@[sVal]];
            NSString *dec = [res isString] ? [res toString] : nil;
            if (!dec.length) return nil;
            NSURLComponents *uc = [NSURLComponents componentsWithString:uVal];
            NSMutableArray<NSURLQueryItem *> *items = [uc.queryItems mutableCopy] ?: [NSMutableArray array];
            [items addObject:[NSURLQueryItem queryItemWithName:spVal value:dec]];
            uc.queryItems = items;
            rawURL = uc.URL.absoluteString;
        } else {
            rawURL = uVal;
        }
    }
    if (!rawURL.length) return nil;

    NSURLComponents *uc = [NSURLComponents componentsWithString:rawURL];
    if (!uc) return nil;
    NSString *nScript = cipher[@"nScript"];
    if (nScript.length && jsCtx) {
        NSMutableArray<NSURLQueryItem *> *items = [uc.queryItems mutableCopy] ?: [NSMutableArray array];
        for (NSUInteger i = 0; i < items.count; i++) {
            if (![items[i].name isEqualToString:@"n"] || !items[i].value.length) continue;
            [jsCtx evaluateScript:nScript];
            JSValue *fn = jsCtx[@"__sgN"];
            JSValue *res = [fn callWithArguments:@[items[i].value]];
            NSString *newN = [res isString] ? [res toString] : nil;
            if (newN.length && ![newN hasPrefix:@"enhanced_except_"]) {
                items[i] = [NSURLQueryItem queryItemWithName:@"n" value:newN];
                uc.queryItems = items;
            }
            break;
        }
    }
    return uc.URL;
}

#pragma mark - Stream Variant Parsing & Resolution

static BOOL isHardwareFriendlyVideoMime(NSString *mime) {
    NSString *lower = mime.lowercaseString;
    if (![lower hasPrefix:@"video/mp4"]) return NO;
    if ([lower containsString:@"vp09"] || [lower containsString:@"vp9"] || [lower containsString:@"vp8"]) return NO;
    return YES;
}

static NSString *codecsInMime(NSString *mime) {
    NSRange start = [mime rangeOfString:@"codecs=\""];
    if (start.location == NSNotFound) return @"";
    NSRange end = [mime rangeOfString:@"\"" options:0 range:NSMakeRange(NSMaxRange(start), mime.length - NSMaxRange(start))];
    if (end.location == NSNotFound) return @"";
    return [mime substringWithRange:NSMakeRange(NSMaxRange(start), end.location - NSMaxRange(start))];
}

static SGYouTubeResolvedVideo *buildResolvedFromInnerTube(NSString *videoID, NSDictionary *root, NSString *userAgent,
                                                          NSString *sourceName, NSDictionary *cipher) {
    NSString *status = [root valueForKeyPath:@"playabilityStatus.status"];
    if (![status isEqualToString:@"OK"]) return nil;
    NSDictionary *streaming = [root[@"streamingData"] isKindOfClass:NSDictionary.class] ? root[@"streamingData"] : nil;
    if (!streaming) return nil;

    JSContext *jsCtx = (cipher && !cipher[@"solverCtx"]) ? [JSContext new] : nil;
    if (jsCtx) [jsCtx evaluateScript:@"var window=this,document={},navigator={userAgent:''};"];

    NSMutableArray<NSDictionary *> *allFormats = [NSMutableArray array];
    if ([streaming[@"adaptiveFormats"] isKindOfClass:NSArray.class]) [allFormats addObjectsFromArray:streaming[@"adaptiveFormats"]];
    if ([streaming[@"formats"] isKindOfClass:NSArray.class]) [allFormats addObjectsFromArray:streaming[@"formats"]];

    NSMutableDictionary<NSNumber *, SGYouTubeStreamVariant *> *bestByHeight = [NSMutableDictionary dictionary];
    SGYouTubeStreamVariant *bestAudio = nil;
    SGYouTubeStreamVariant *lowAudio = nil;
    double fmtLoudnessDB = NAN;

    for (NSDictionary *f in allFormats) {
        if (![f isKindOfClass:NSDictionary.class]) continue;
        NSString *mime = [f[@"mimeType"] isKindOfClass:NSString.class] ? f[@"mimeType"] : @"";
        NSURL *url = decipherStreamURL(f, cipher, jsCtx);
        if (!url) continue;

        NSInteger itag = [f[@"itag"] respondsToSelector:@selector(integerValue)] ? [f[@"itag"] integerValue] : 0;
        NSInteger bitrate = [f[@"bitrate"] respondsToSelector:@selector(integerValue)] ? [f[@"bitrate"] integerValue] : 0;
        NSInteger width = [f[@"width"] respondsToSelector:@selector(integerValue)] ? [f[@"width"] integerValue] : 0;
        NSInteger height = [f[@"height"] respondsToSelector:@selector(integerValue)] ? [f[@"height"] integerValue] : 0;
        NSInteger fps = [f[@"fps"] respondsToSelector:@selector(integerValue)] ? [f[@"fps"] integerValue] : 30;
        int64_t contentLen = [f[@"contentLength"] respondsToSelector:@selector(longLongValue)] ? [f[@"contentLength"] longLongValue] : 0;
        NSDictionary *initRange = [f[@"initRange"] isKindOfClass:NSDictionary.class] ? f[@"initRange"] : nil;
        NSDictionary *indexRange = [f[@"indexRange"] isKindOfClass:NSDictionary.class] ? f[@"indexRange"] : nil;
        int64_t initS = [initRange[@"start"] respondsToSelector:@selector(longLongValue)] ? [initRange[@"start"] longLongValue] : 0;
        int64_t initE = [initRange[@"end"] respondsToSelector:@selector(longLongValue)] ? [initRange[@"end"] longLongValue] : 0;
        int64_t idxS = [indexRange[@"start"] respondsToSelector:@selector(longLongValue)] ? [indexRange[@"start"] longLongValue] : 0;
        int64_t idxE = [indexRange[@"end"] respondsToSelector:@selector(longLongValue)] ? [indexRange[@"end"] longLongValue] : 0;

        if ([mime.lowercaseString hasPrefix:@"audio/mp4"]) {
            if (isnan(fmtLoudnessDB) && [f[@"loudnessDb"] respondsToSelector:@selector(doubleValue)]) {
                fmtLoudnessDB = [f[@"loudnessDb"] doubleValue];
            }
            SGYouTubeStreamVariant *v = [SGYouTubeStreamVariant new];
            v.itag = itag;
            v.bitrate = bitrate;
            v.mimeType = mime;
            v.codecs = codecsInMime(mime);
            v.url = url;
            v.audioOnly = YES;
            v.contentLength = contentLen;
            v.initRangeStart = initS;
            v.initRangeEnd = initE;
            v.indexRangeStart = idxS;
            v.indexRangeEnd = idxE;
            if (!bestAudio || v.bitrate > bestAudio.bitrate) bestAudio = v;
            if (!lowAudio || (v.bitrate > 0 && v.bitrate < lowAudio.bitrate)) lowAudio = v;
        } else if (height >= 360 && isHardwareFriendlyVideoMime(mime)) {
            NSString *proj = [f[@"projectionType"] isKindOfClass:NSString.class] ? f[@"projectionType"] : @"";
            if ([proj isEqualToString:@"MESH"] || [proj isEqualToString:@"EQUIRECTANGULAR"]) continue;

            SGYouTubeStreamVariant *v = [SGYouTubeStreamVariant new];
            v.itag = itag;
            v.width = width;
            v.height = height;
            v.fps = fps;
            v.bitrate = bitrate;
            v.mimeType = mime;
            v.codecs = codecsInMime(mime);
            v.url = url;
            v.muxed = ![streaming[@"adaptiveFormats"] containsObject:f];
            v.contentLength = contentLen;
            v.initRangeStart = initS;
            v.initRangeEnd = initE;
            v.indexRangeStart = idxS;
            v.indexRangeEnd = idxE;

            SGYouTubeStreamVariant *prev = bestByHeight[@(height)];
            BOOL vAvc = [v.codecs hasPrefix:@"avc1"];
            BOOL pAvc = [prev.codecs hasPrefix:@"avc1"];
            BOOL replace = !prev;
            if (!replace && height <= 1080 && vAvc != pAvc) {
                replace = vAvc;
            } else if (!replace) {
                replace = (v.fps > prev.fps) || (v.fps == prev.fps && v.bitrate > prev.bitrate);
            }
            if (replace) bestByHeight[@(height)] = v;
        }
    }

    NSString *hlsStr = [streaming[@"hlsManifestUrl"] isKindOfClass:NSString.class] ? streaming[@"hlsManifestUrl"] : nil;
    NSURL *hlsURL = hlsStr.length ? [NSURL URLWithString:hlsStr] : nil;
    if (!bestByHeight.count && !hlsURL) return nil;

    NSArray<SGYouTubeStreamVariant *> *sortedVideos = [bestByHeight.allValues sortedArrayUsingComparator:^NSComparisonResult(SGYouTubeStreamVariant *a, SGYouTubeStreamVariant *b) {
        if (a.height != b.height) return a.height < b.height ? NSOrderedAscending : NSOrderedDescending;
        return a.bitrate < b.bitrate ? NSOrderedAscending : NSOrderedDescending;
    }];

    SGYouTubeResolvedVideo *res = [SGYouTubeResolvedVideo new];
    res.videoID = videoID;
    res.title = [root valueForKeyPath:@"videoDetails.title"] ?: @"";
    res.channelName = [root valueForKeyPath:@"videoDetails.author"] ?: @"";
    res.channelID = [root valueForKeyPath:@"videoDetails.channelId"] ?: @"";
    res.durationSeconds = [[root valueForKeyPath:@"videoDetails.lengthSeconds"] doubleValue];
    res.thumbnailURL = bestThumbnailIn([root valueForKeyPath:@"videoDetails.thumbnail"])
        ?: [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", videoID]];

    NSDictionary *ac = [root valueForKeyPath:@"playerConfig.audioConfig"];
    if ([ac isKindOfClass:NSDictionary.class]) {
        id absLkfs = ac[@"trackAbsoluteLoudnessLkfs"];
        id tgtLkfs = ac[@"loudnessTargetLkfs"];
        id ldb = ac[@"loudnessDb"];
        id pLdb = ac[@"perceptualLoudnessDb"];
        if ([absLkfs respondsToSelector:@selector(doubleValue)] && [tgtLkfs respondsToSelector:@selector(doubleValue)]) {
            res.loudnessDB = [absLkfs doubleValue] - [tgtLkfs doubleValue];
        } else if ([ldb respondsToSelector:@selector(doubleValue)]) {
            res.loudnessDB = [ldb doubleValue];
        } else if ([pLdb respondsToSelector:@selector(doubleValue)]) {
            double p = [pLdb doubleValue];
            res.loudnessDB = (p < 0.0) ? (p + 14.0) : p;
        } else {
            res.loudnessDB = fmtLoudnessDB;
        }
    } else {
        res.loudnessDB = fmtLoudnessDB;
    }
    res.hlsURL = hlsURL;
    res.videoVariants = sortedVideos;
    res.audioStream = bestAudio;
    res.lowAudioStream = lowAudio ?: bestAudio;
    res.userAgent = userAgent;
    res.extractorSource = sourceName;
    res.resolvedAt = CFAbsoluteTimeGetCurrent();
    return res;
}

static SGYouTubeResolvedVideo *buildResolvedFromCustomJSON(NSString *videoID, NSDictionary *root) {
    if (![root isKindOfClass:NSDictionary.class]) return nil;
    NSMutableDictionary<NSNumber *, SGYouTubeStreamVariant *> *bestByHeight = [NSMutableDictionary dictionary];
    SGYouTubeStreamVariant *bestAudio = nil;
    SGYouTubeStreamVariant *lowAudio = nil;

    NSArray *videoStreams = [root[@"videoStreams"] isKindOfClass:NSArray.class] ? root[@"videoStreams"] : nil;
    NSArray *audioStreams = [root[@"audioStreams"] isKindOfClass:NSArray.class] ? root[@"audioStreams"] : nil;
    NSArray *ytdlpFormats = [root[@"formats"] isKindOfClass:NSArray.class] ? root[@"formats"] : nil;

    for (NSDictionary *vs in videoStreams ?: @[]) {
        if (![vs isKindOfClass:NSDictionary.class]) continue;
        NSString *urlStr = [vs[@"url"] isKindOfClass:NSString.class] ? vs[@"url"] : nil;
        NSString *mime = [vs[@"mimeType"] isKindOfClass:NSString.class] ? vs[@"mimeType"] : @"video/mp4";
        NSInteger h = [vs[@"height"] respondsToSelector:@selector(integerValue)] ? [vs[@"height"] integerValue] : 0;
        if (!urlStr.length || h < 360 || !isHardwareFriendlyVideoMime(mime)) continue;
        SGYouTubeStreamVariant *v = [SGYouTubeStreamVariant new];
        v.itag = [vs[@"itag"] integerValue];
        v.height = h;
        v.fps = [vs[@"fps"] integerValue] ?: 30;
        v.bitrate = [vs[@"bitrate"] integerValue];
        v.mimeType = mime;
        v.url = [NSURL URLWithString:urlStr];
        v.muxed = ![vs[@"videoOnly"] boolValue];
        SGYouTubeStreamVariant *prev = bestByHeight[@(h)];
        if (!prev || v.bitrate > prev.bitrate) bestByHeight[@(h)] = v;
    }
    for (NSDictionary *as in audioStreams ?: @[]) {
        if (![as isKindOfClass:NSDictionary.class]) continue;
        NSString *urlStr = [as[@"url"] isKindOfClass:NSString.class] ? as[@"url"] : nil;
        NSString *mime = [as[@"mimeType"] isKindOfClass:NSString.class] ? as[@"mimeType"] : @"";
        if (!urlStr.length || ![mime.lowercaseString hasPrefix:@"audio/mp4"]) continue;
        SGYouTubeStreamVariant *v = [SGYouTubeStreamVariant new];
        v.itag = [as[@"itag"] integerValue];
        v.bitrate = [as[@"bitrate"] integerValue];
        v.mimeType = mime;
        v.url = [NSURL URLWithString:urlStr];
        v.audioOnly = YES;
        if (!bestAudio || v.bitrate > bestAudio.bitrate) bestAudio = v;
        if (!lowAudio || (v.bitrate > 0 && v.bitrate < lowAudio.bitrate)) lowAudio = v;
    }
    for (NSDictionary *fmt in ytdlpFormats ?: @[]) {
        if (![fmt isKindOfClass:NSDictionary.class]) continue;
        NSString *urlStr = [fmt[@"url"] isKindOfClass:NSString.class] ? fmt[@"url"] : nil;
        NSString *ext = [fmt[@"ext"] isKindOfClass:NSString.class] ? fmt[@"ext"] : @"";
        NSString *vcodec = [fmt[@"vcodec"] isKindOfClass:NSString.class] ? fmt[@"vcodec"] : @"none";
        NSString *acodec = [fmt[@"acodec"] isKindOfClass:NSString.class] ? fmt[@"acodec"] : @"none";
        if (!urlStr.length) continue;
        if ([vcodec isEqualToString:@"none"] && ![acodec isEqualToString:@"none"] && ([ext isEqualToString:@"m4a"] || [acodec hasPrefix:@"mp4a"])) {
            SGYouTubeStreamVariant *v = [SGYouTubeStreamVariant new];
            v.bitrate = (NSInteger)([fmt[@"abr"] doubleValue] * 1000.0);
            v.url = [NSURL URLWithString:urlStr];
            v.audioOnly = YES;
            v.mimeType = @"audio/mp4";
            if (!bestAudio || v.bitrate > bestAudio.bitrate) bestAudio = v;
            if (!lowAudio || (v.bitrate > 0 && v.bitrate < lowAudio.bitrate)) lowAudio = v;
        } else if (![vcodec isEqualToString:@"none"] && [ext isEqualToString:@"mp4"]) {
            NSInteger h = [fmt[@"height"] integerValue];
            if (h < 360) continue;
            SGYouTubeStreamVariant *v = [SGYouTubeStreamVariant new];
            v.height = h;
            v.fps = [fmt[@"fps"] integerValue] ?: 30;
            v.bitrate = (NSInteger)([fmt[@"tbr"] doubleValue] * 1000.0);
            v.url = [NSURL URLWithString:urlStr];
            v.mimeType = @"video/mp4";
            v.muxed = ![acodec isEqualToString:@"none"];
            SGYouTubeStreamVariant *prev = bestByHeight[@(h)];
            if (!prev || v.bitrate > prev.bitrate) bestByHeight[@(h)] = v;
        }
    }

    NSString *hlsStr = [root[@"hls"] isKindOfClass:NSString.class] ? root[@"hls"]
        : [root[@"manifest_url"] isKindOfClass:NSString.class] ? root[@"manifest_url"] : nil;
    NSURL *hlsURL = hlsStr.length ? [NSURL URLWithString:hlsStr] : nil;
    if (!bestByHeight.count && !hlsURL) return nil;

    SGYouTubeResolvedVideo *res = [SGYouTubeResolvedVideo new];
    res.videoID = videoID;
    res.title = [root[@"title"] isKindOfClass:NSString.class] ? root[@"title"] : @"";
    res.channelName = [root[@"uploader"] isKindOfClass:NSString.class] ? root[@"uploader"]
        : [root[@"author"] isKindOfClass:NSString.class] ? root[@"author"] : @"";
    res.durationSeconds = [root[@"duration"] respondsToSelector:@selector(doubleValue)] ? [root[@"duration"] doubleValue] : 0;
    id ldb = root[@"loudness_db"] ?: root[@"loudnessDb"];
    res.loudnessDB = [ldb respondsToSelector:@selector(doubleValue)] ? [ldb doubleValue] : NAN;
    res.hlsURL = hlsURL;
    res.videoVariants = [bestByHeight.allValues sortedArrayUsingComparator:^NSComparisonResult(SGYouTubeStreamVariant *a, SGYouTubeStreamVariant *b) {
        return a.height < b.height ? NSOrderedAscending : a.height > b.height ? NSOrderedDescending : NSOrderedSame;
    }];
    res.audioStream = bestAudio;
    res.lowAudioStream = lowAudio ?: bestAudio;
    res.userAgent = @"Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148";
    res.extractorSource = @"Custom Extractor";
    res.resolvedAt = CFAbsoluteTimeGetCurrent();
    return res;
}

static void ensureVisitorData(void (^done)(NSString *visitor)) {
    os_unfair_lock_lock(&sg_clientLock);
    NSString *cached = sg_visitorData;
    os_unfair_lock_unlock(&sg_clientLock);
    if (cached.length) {
        done(cached);
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://www.youtube.com/sw.js_data"]];
    [req setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36"
       forHTTPHeaderField:@"User-Agent"];
    sendRequest(req, ^(NSData *data, NSHTTPURLResponse *resp, NSError *error) {
        NSString *raw = data.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        NSString *vis = firstCapture(@"\"(Cgt[A-Za-z0-9_%-]+)\"", raw);
        if (vis.length) {
            os_unfair_lock_lock(&sg_clientLock);
            if (!sg_visitorData.length) sg_visitorData = vis;
            os_unfair_lock_unlock(&sg_clientLock);
        }
        done(vis);
    });
}

static void tryInnerTubeProfiles(NSString *videoID, NSUInteger index, void (^done)(SGYouTubeResolvedVideo *res, NSError *err)) {
    NSArray<NSDictionary *> *profiles = @[
        @{
            @"label": @"InnerTube VISIONOS",
            @"idHeader": @"101",
            @"ua": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            @"client": @{
                @"clientName": @"VISIONOS",
                @"clientVersion": @"1.02",
                @"deviceMake": @"Apple",
                @"deviceModel": @"RealityDevice17,1",
                @"osName": @"visionOS",
                @"osVersion": @"26.5.23O471",
                @"hl": @"en",
                @"gl": @"US",
            },
        },
        @{
            @"label": @"InnerTube IOS_PRODUCER",
            @"idHeader": @"92",
            @"ua": @"com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            @"client": @{
                @"clientName": @"IOS_PRODUCER",
                @"clientVersion": @"0.147.945",
                @"deviceMake": @"Apple",
                @"deviceModel": @"iPhone16,2",
                @"osName": @"iPhone",
                @"osVersion": @"18.3.2.22D82",
                @"hl": @"en",
                @"gl": @"US",
            },
        },
        @{
            @"label": @"InnerTube TVHTML5+JS",
            @"idHeader": @"7",
            @"ua": @"Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)",
            @"needsCipher": @YES,
            @"client": @{
                @"clientName": @"TVHTML5",
                @"clientVersion": @"7.20260707.07.00",
                @"hl": @"en",
                @"gl": @"US",
            },
        },
    ];

    if (index >= profiles.count) {
        done(nil, ytError(-2, @"All YouTube extractor profiles failed for this video"));
        return;
    }

    NSDictionary *profile = profiles[index];
    BOOL needsCipher = [profile[@"needsCipher"] boolValue];

    void (^dispatchProfile)(NSString *visitor, NSDictionary *cipher) = ^(NSString *visitor, NSDictionary *cipher) {
        NSMutableDictionary *context = [NSMutableDictionary dictionary];
        NSMutableDictionary *clientDict = [profile[@"client"] mutableCopy];
        if (visitor.length) clientDict[@"visitorData"] = visitor;
        context[@"client"] = clientDict;
        if (profile[@"thirdParty"]) context[@"thirdParty"] = profile[@"thirdParty"];

        NSMutableDictionary *body = [@{
            @"context": context,
            @"videoId": videoID,
            @"contentCheckOk": @YES,
            @"racyCheckOk": @YES,
        } mutableCopy];
        NSInteger sts = [cipher[@"sts"] integerValue];
        if (sts > 0) {
            body[@"playbackContext"] = @{
                @"contentPlaybackContext": @{
                    @"signatureTimestamp": @(sts),
                    @"html5Preference": @"HTML5_PREF_WANTS",
                }
            };
        }
        NSMutableDictionary *headers = [@{
            @"User-Agent": profile[@"ua"],
            @"X-YouTube-Client-Name": profile[@"idHeader"],
            @"X-YouTube-Client-Version": clientDict[@"clientVersion"],
        } mutableCopy];
        if (visitor.length) headers[@"X-Goog-Visitor-Id"] = visitor;

        postJSON(@"https://www.youtube.com/youtubei/v1/player?prettyPrint=false", headers, body, ^(id json, NSHTTPURLResponse *resp, NSError *error) {
            if (![json isKindOfClass:NSDictionary.class] || error) {
                SGYouTubeLog(@"%@ failed for %@: HTTP %ld %@", profile[@"label"], videoID, (long)resp.statusCode, error.localizedDescription ?: @"");
                tryInnerTubeProfiles(videoID, index + 1, done);
                return;
            }
            NSString *status = [json valueForKeyPath:@"playabilityStatus.status"];
            if (![status isEqualToString:@"OK"]) {
                NSString *reason = [json valueForKeyPath:@"playabilityStatus.reason"] ?: status;
                SGYouTubeLog(@"%@ status=%@ (%@) for %@", profile[@"label"], status, reason, videoID);
                tryInnerTubeProfiles(videoID, index + 1, done);
                return;
            }
            SGYouTubeResolvedVideo *res = buildResolvedFromInnerTube(videoID, json, profile[@"ua"], profile[@"label"], cipher);
            if (res) done(res, nil);
            else {
                SGYouTubeLog(@"%@ returned no usable iOS streams for %@", profile[@"label"], videoID);
                tryInnerTubeProfiles(videoID, index + 1, done);
            }
        });
    };

    ensureVisitorData(^(NSString *visitor) {
        if (needsCipher) {
            fetchCipherForVideo(videoID, ^(NSDictionary *cipher) {
                os_unfair_lock_lock(&sg_clientLock);
                NSString *v = sg_visitorData ?: visitor;
                os_unfair_lock_unlock(&sg_clientLock);
                dispatchProfile(v, cipher);
            });
        } else {
            dispatchProfile(visitor, nil);
        }
    });
}

void SGYouTubeInvalidateCacheForVideo(NSString *videoID) {
    if (!videoID.length) return;
    initClientOnce();
    os_unfair_lock_lock(&sg_clientLock);
    [sg_resolvedCache removeObjectForKey:videoID];
    os_unfair_lock_unlock(&sg_clientLock);
}

static void collectRadioRenderers(id node, NSMutableArray<NSDictionary *> *out) {
    if ([node isKindOfClass:NSArray.class]) {
        for (id child in (NSArray *)node) collectRadioRenderers(child, out);
        return;
    }
    if (![node isKindOfClass:NSDictionary.class]) return;
    NSDictionary *dict = (NSDictionary *)node;
    id renderer = dict[@"playlistPanelVideoRenderer"];
    if ([renderer isKindOfClass:NSDictionary.class]) {
        [out addObject:renderer];
    }
    for (id key in dict) {
        if ([key isEqualToString:@"playlistPanelVideoRenderer"]) continue;
        collectRadioRenderers(dict[key], out);
    }
}

static NSArray<SGYouTubeCandidate *> *parseInnerTubeRadio(NSDictionary *root, NSString *seedVideoID, NSUInteger limit) {
    NSMutableArray<NSDictionary *> *renderers = [NSMutableArray array];
    collectRadioRenderers(root, renderers);
    NSMutableArray<SGYouTubeCandidate *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    if (seedVideoID.length) [seen addObject:seedVideoID];
    for (NSDictionary *r in renderers) {
        NSString *vid = [r[@"videoId"] isKindOfClass:NSString.class] ? r[@"videoId"] : nil;
        if (vid.length != 11 || [seen containsObject:vid]) continue;
        [seen addObject:vid];

        SGYouTubeCandidate *c = [SGYouTubeCandidate new];
        c.videoID = vid;
        c.title = textOfRuns(r[@"title"]) ?: vid;
        c.channelName = textOfRuns(r[@"shortBylineText"]) ?: textOfRuns(r[@"longBylineText"]) ?: @"YouTube Music";
        c.durationSeconds = parseDurationText(textOfRuns(r[@"lengthText"]));
        c.thumbnailURL = bestThumbnailIn(r[@"thumbnail"])
            ?: [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vid]];

        NSArray *runs = [r[@"shortBylineText"][@"runs"] isKindOfClass:NSArray.class] ? r[@"shortBylineText"][@"runs"] : nil;
        NSDictionary *firstRun = [runs.firstObject isKindOfClass:NSDictionary.class] ? runs.firstObject : nil;
        NSString *browseID = [firstRun valueForKeyPath:@"navigationEndpoint.browseEndpoint.browseId"];
        if ([browseID isKindOfClass:NSString.class]) c.channelID = browseID;

        [out addObject:c];
        if (out.count >= limit) break;
    }
    return out;
}

void SGYouTubeFetchRadio(NSString *videoID, NSUInteger limit,
                         void (^completion)(NSArray<SGYouTubeCandidate *> *tracks, NSError *error)) {
    if (videoID.length != 11) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], ytError(-1, @"Invalid seed video ID")); });
        return;
    }
    NSUInteger maxResults = limit ? limit : 25;
    NSDictionary *body = @{
        @"videoId": videoID,
        @"playlistId": [@"RDAMVM" stringByAppendingString:videoID],
        @"context": @{
            @"client": @{
                @"clientName": @"WEB_REMIX",
                @"clientVersion": @"1.20260707.12.00",
                @"hl": @"en",
                @"gl": @"US",
            }
        },
    };
    NSDictionary *headers = @{
        @"User-Agent": @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36",
        @"X-YouTube-Client-Name": @"67",
        @"X-YouTube-Client-Version": @"1.20260707.12.00",
        @"Origin": @"https://music.youtube.com",
    };
    postJSON(@"https://music.youtube.com/youtubei/v1/next?prettyPrint=false", headers, body, ^(id json, NSHTTPURLResponse *resp, NSError *error) {
        if (![json isKindOfClass:NSDictionary.class] || error) {
            SGYouTubeLog(@"radio fetch failed for %@: HTTP %ld %@", videoID, (long)resp.statusCode, error.localizedDescription ?: @"");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], error ?: ytError(resp.statusCode, @"Radio fetch failed")); });
            return;
        }
        NSArray<SGYouTubeCandidate *> *tracks = parseInnerTubeRadio(json, videoID, maxResults);
        SGYouTubeLog(@"radio RDAMVM%@ -> %lu tracks", videoID, (unsigned long)tracks.count);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(tracks, nil); });
    });
}

void SGYouTubeResolve(NSString *videoID,
                      void (^completion)(SGYouTubeResolvedVideo *resolved, NSError *error)) {
    if (videoID.length != 11) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, ytError(-1, @"Invalid YouTube video ID")); });
        return;
    }
    initClientOnce();
    os_unfair_lock_lock(&sg_clientLock);
    SGYouTubeResolvedVideo *cached = sg_resolvedCache[videoID];
    os_unfair_lock_unlock(&sg_clientLock);
    if (cached && CFAbsoluteTimeGetCurrent() - cached.resolvedAt < 1200) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(cached, nil); });
        return;
    }

    void (^finish)(SGYouTubeResolvedVideo *, NSError *) = ^(SGYouTubeResolvedVideo *res, NSError *err) {
        if (res) {
            os_unfair_lock_lock(&sg_clientLock);
            if (sg_resolvedCache.count > 30) [sg_resolvedCache removeAllObjects];
            sg_resolvedCache[videoID] = res;
            os_unfair_lock_unlock(&sg_clientLock);
            NSMutableArray *heights = [NSMutableArray array];
            for (SGYouTubeStreamVariant *v in res.videoVariants) [heights addObject:@(v.height)];
            SGYouTubeLog(@"resolved %@ via %@: %@ (heights=%@, audio=%d, hls=%d, loudness=%.1f dB)",
                         videoID, res.extractorSource, res.title,
                         [heights componentsJoinedByString:@"/"],
                         res.audioStream != nil, res.hlsURL != nil,
                         isnan(res.loudnessDB) ? -99.0 : res.loudnessDB);
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(res, err); });
    };

    NSString *customBase = customExtractorBaseURL();
    if (!customBase) {
        tryInnerTubeProfiles(videoID, 0, finish);
        return;
    }

    NSString *urlStr = [NSString stringWithFormat:@"%@/streams/%@", customBase, videoID];
    sendRequest([NSURLRequest requestWithURL:[NSURL URLWithString:urlStr]], ^(NSData *data, NSHTTPURLResponse *resp, NSError *error) {
        id json = (!error && resp.statusCode < 400 && data.length) ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        SGYouTubeResolvedVideo *res = buildResolvedFromCustomJSON(videoID, json);
        if (res) {
            finish(res, nil);
            return;
        }
        SGYouTubeLog(@"custom resolve failed for %@ (%ld), falling back to InnerTube", videoID, (long)resp.statusCode);
        tryInnerTubeProfiles(videoID, 0, finish);
    });
}

#pragma mark - Track Title / Artist Extraction & Clean Artwork

static NSString *cleanChannelArtist(NSString *channel) {
    if (!channel.length) return @"";
    NSString *s = [channel stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    for (NSString *suffix in @[@" - Topic", @" Official Channel", @" Official", @"VEVO"]) {
        NSRange r = [s rangeOfString:suffix options:NSCaseInsensitiveSearch | NSBackwardsSearch];
        if (r.location != NSNotFound && NSMaxRange(r) == s.length && r.location > 1) {
            s = [[s substringToIndex:r.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        }
    }
    return s;
}

static NSString *stripBracketNoise(NSString *raw) {
    if (!raw.length) return @"";
    static NSRegularExpression *re;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:
              @"\\[(?:Official|MV|PV|Music\\s*Video|Official\\s*(?:Music\\s*)?Video|Official\\s*Audio|Lyric(?:s)?(?:\\s*Video)?|4K|HD)[^\\]]*\\]|"
              @"\\((?:Official|MV|PV|Music\\s*Video|Official\\s*(?:Music\\s*)?Video|Official\\s*Audio|Lyric(?:s)?(?:\\s*Video)?|4K|HD)[^)]*\\)|"
              @"【(?:Official|MV|PV|Music\\s*Video|Official\\s*(?:Music\\s*)?Video|Official\\s*Audio|Lyric(?:s)?|4K|HD|オリジナル(?:MV)?|歌ってみた|Full)[^】]*】"
              options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSString *s = [re stringByReplacingMatchesInString:raw options:0 range:NSMakeRange(0, raw.length) withTemplate:@""];
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static BOOL isYTNoiseTag(NSString *s) {
    NSString *low = [[s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if (!low.length) return YES;
    static NSSet<NSString *> *exactTags;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        exactTags = [NSSet setWithArray:@[
            @"mv", @"pv", @"official", @"official mv", @"official pv", @"official video",
            @"official music video", @"official audio", @"official lyric video", @"music video",
            @"lyric video", @"lyrics", @"audio", @"4k", @"hd", @"hq", @"full", @"short",
            @"tv size", @"live", @"cover", @"sub", @"eng", @"jp", @"original",
            @"オリジナル", @"歌ってみた"
        ]];
    });
    if ([exactTags containsObject:low]) return YES;
    for (NSString *kw in @[@"official music video", @"official video", @"official mv", @"official audio", @"music video", @"lyric video"]) {
        if ([low containsString:kw]) return YES;
    }
    return NO;
}

static BOOL isYTPipeMetaSuffix(NSString *s) {
    NSString *low = [[s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if (isYTNoiseTag(low)) return YES;
    for (NSString *kw in @[@"official", @"music video", @"lyric", @"mv", @"pv", @"audio", @"anime", @"theme", @"opening", @"ending", @"ost", @"live", @"cover", @"ver."]) {
        if ([low containsString:kw]) return YES;
    }
    return NO;
}

static BOOL ytTextMatchesArtist(NSString *candidate, NSString *fallbackArtist) {
    if (!candidate.length || !fallbackArtist.length) return NO;
    NSString *fc = SGLyricsFoldedText(candidate);
    NSString *fa = SGLyricsFoldedText(fallbackArtist);
    if (fc.length < 2 || fa.length < 2) return NO;
    return [fc isEqualToString:fa] || [fc containsString:fa] || [fa containsString:fc];
}

void SGYouTubeParseTitleAndArtist(NSString *rawTitle, NSString *channelName, NSString **outTitle, NSString **outArtist) {
    NSString *raw = stripBracketNoise([rawTitle stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"");
    NSString *fallbackArtist = cleanChannelArtist(channelName);
    NSString *artist = nil;
    NSString *title = nil;

    // 1. 【Artist】Title or Artist「Title」 / 『Title』
    NSRange jpQuoteOpen = [raw rangeOfString:@"「"];
    NSRange jpQuoteClose = jpQuoteOpen.location != NSNotFound ? [raw rangeOfString:@"」" options:0 range:NSMakeRange(NSMaxRange(jpQuoteOpen), raw.length - NSMaxRange(jpQuoteOpen))] : NSMakeRange(NSNotFound, 0);
    if (jpQuoteOpen.location == NSNotFound) {
        jpQuoteOpen = [raw rangeOfString:@"『"];
        jpQuoteClose = jpQuoteOpen.location != NSNotFound ? [raw rangeOfString:@"』" options:0 range:NSMakeRange(NSMaxRange(jpQuoteOpen), raw.length - NSMaxRange(jpQuoteOpen))] : NSMakeRange(NSNotFound, 0);
    }
    NSRange bracketOpen = [raw rangeOfString:@"【"];
    NSRange bracketClose = bracketOpen.location == 0 ? [raw rangeOfString:@"】"] : NSMakeRange(NSNotFound, 0);

    if (jpQuoteOpen.location != NSNotFound && jpQuoteClose.location != NSNotFound && jpQuoteClose.location > NSMaxRange(jpQuoteOpen)) {
        NSString *inner = [raw substringWithRange:NSMakeRange(NSMaxRange(jpQuoteOpen), jpQuoteClose.location - NSMaxRange(jpQuoteOpen))];
        if (!isYTNoiseTag(inner)) {
            title = inner;
            NSString *prefix = [[raw substringToIndex:jpQuoteOpen.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            prefix = [prefix stringByReplacingOccurrencesOfString:@"【" withString:@""];
            prefix = [prefix stringByReplacingOccurrencesOfString:@"】" withString:@""];
            prefix = [prefix stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (prefix.length && !isYTNoiseTag(prefix)) artist = prefix;
        }
    } else if (bracketOpen.location == 0 && bracketClose.location != NSNotFound && NSMaxRange(bracketClose) < raw.length) {
        NSString *prefix = [[raw substringWithRange:NSMakeRange(1, bracketClose.location - 1)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *rest = [[raw substringFromIndex:NSMaxRange(bracketClose)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!isYTNoiseTag(prefix) && rest.length) {
            artist = prefix;
            title = rest;
        } else if (rest.length) {
            title = rest;
        }
    }

    // 2. Clean trailing "| Official Video" / "- Official MV" tags and resolve "Artist - Title" vs "Title - Artist"
    if (!title.length) {
        NSString *cleaned = raw;
        NSRange pipeRange = [cleaned rangeOfString:@" | "];
        if (pipeRange.location != NSNotFound && pipeRange.location > 0 && NSMaxRange(pipeRange) < cleaned.length) {
            NSString *pLeft = [[cleaned substringToIndex:pipeRange.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            NSString *pRight = [[cleaned substringFromIndex:NSMaxRange(pipeRange)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (ytTextMatchesArtist(pRight, fallbackArtist) && !ytTextMatchesArtist(pLeft, fallbackArtist)) {
                title = pLeft;
                artist = pRight;
            } else if (ytTextMatchesArtist(pLeft, fallbackArtist) && !ytTextMatchesArtist(pRight, fallbackArtist) && !isYTPipeMetaSuffix(pRight)) {
                artist = pLeft;
                title = pRight;
            } else if (isYTPipeMetaSuffix(pRight)) {
                cleaned = pLeft;
            }
        }
        if (!title.length) {
            for (NSString *sep in @[@" - ", @" – ", @" — ", @" / "]) {
                NSRange r = [cleaned rangeOfString:sep];
                if (r.location == NSNotFound || r.location == 0 || NSMaxRange(r) >= cleaned.length) continue;
                NSString *lhs = [[cleaned substringToIndex:r.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                NSString *rhs = [[cleaned substringFromIndex:NSMaxRange(r)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (!lhs.length || !rhs.length) continue;

                BOOL lhsIsChannel = ytTextMatchesArtist(lhs, fallbackArtist);
                BOOL rhsIsChannel = ytTextMatchesArtist(rhs, fallbackArtist);
                if (rhsIsChannel && !lhsIsChannel) {
                    title = lhs;
                    artist = rhs;
                } else if (lhsIsChannel && !rhsIsChannel) {
                    artist = lhs;
                    title = rhs;
                } else if (isYTNoiseTag(rhs)) {
                    title = lhs;
                } else if ([sep isEqualToString:@" / "]) {
                    NSString *rhsLow = rhs.lowercaseString;
                    if ([rhsLow containsString:@"feat"] || [rhsLow containsString:@"cv"] || [rhsLow containsString:@"vocal"] || [rhsLow containsString:@"cover"]) {
                        title = lhs;
                        artist = rhs;
                    } else {
                        title = cleaned;
                    }
                } else {
                    artist = lhs;
                    title = rhs;
                }
                break;
            }
        }
        if (!title.length) title = cleaned.length ? cleaned : raw;
    } else {
        title = stripBracketNoise(title);
    }

    title = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!artist.length || isYTNoiseTag(artist)) artist = fallbackArtist;
    if (outTitle) *outTitle = title.length ? title : (rawTitle ?: @"");
    if (outArtist) *outArtist = artist.length ? artist : @"YouTube";
}

static UIImage *cropBlackBarsIfLetterboxed(UIImage *img) {
    CGImageRef cg = img.CGImage;
    if (!cg) return img;
    size_t w = CGImageGetWidth(cg);
    size_t h = CGImageGetHeight(cg);
    if (w < 64 || h < 64) return img;
    double aspect = (double)w / (double)h;
    if (aspect > 1.48) return img; // already 16:9 or wider (maxresdefault)

    // 4:3 hqdefault/sddefault carries 12.5% black bars top & bottom for 16:9 videos.
    size_t cropH = (size_t)llround((double)w * 9.0 / 16.0);
    if (cropH >= h || cropH < 32) return img;
    size_t y = (h - cropH) / 2;

    // Sample top-middle pixel to verify bar is dark before cropping.
    uint8_t px[4] = {0};
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, 1, 1, 8, 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    BOOL darkBar = YES;
    if (ctx) {
        CGContextDrawImage(ctx, CGRectMake(-(CGFloat)(w / 2), -(CGFloat)(h - 4), (CGFloat)w, (CGFloat)h), cg);
        CGContextRelease(ctx);
        darkBar = (px[0] < 24 && px[1] < 24 && px[2] < 24);
    }
    if (!darkBar) return img;

    CGImageRef cropped = CGImageCreateWithImageInRect(cg, CGRectMake(0, y, w, cropH));
    if (!cropped) return img;
    UIImage *out = [UIImage imageWithCGImage:cropped scale:img.scale orientation:img.imageOrientation];
    CGImageRelease(cropped);
    return out ?: img;
}

void SGYouTubeFetchBestArtwork(NSString *videoID, NSURL *fallbackURL, void (^done)(UIImage *image)) {
    if (!done) return;
    if (!videoID.length && !fallbackURL) {
        dispatch_async(dispatch_get_main_queue(), ^{ done(nil); });
        return;
    }
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    if (videoID.length == 11) {
        [urls addObject:[NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/maxresdefault.jpg", videoID]]];
        [urls addObject:[NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/sddefault.jpg", videoID]]];
    }
    if (fallbackURL && ![urls containsObject:fallbackURL]) [urls addObject:fallbackURL];

    __block void (^tryIndex)(NSUInteger) = nil;
    __block __weak void (^weakTry)(NSUInteger) = nil;
    void (^step)(NSUInteger) = ^(NSUInteger idx) {
        if (idx >= urls.count) {
            dispatch_async(dispatch_get_main_queue(), ^{ done(nil); });
            return;
        }
        sendRequest([NSURLRequest requestWithURL:urls[idx]], ^(NSData *data, NSHTTPURLResponse *resp, NSError *err) {
            if (!err && resp.statusCode < 400 && data.length > 1000) {
                UIImage *img = [UIImage imageWithData:data];
                if (img && img.size.width > 120 && img.size.height > 90) {
                    UIImage *clean = cropBlackBarsIfLetterboxed(img);
                    dispatch_async(dispatch_get_main_queue(), ^{ done(clean); });
                    tryIndex = nil;
                    return;
                }
            }
            void (^next)(NSUInteger) = weakTry;
            if (next) next(idx + 1);
            else dispatch_async(dispatch_get_main_queue(), ^{ done(nil); });
        });
    };
    tryIndex = [step copy];
    weakTry = tryIndex;
    tryIndex(0);
}
