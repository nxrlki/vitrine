#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Player/PlayerState.h"
#import "SGYouTube.h"

#pragma mark - Monospaced In-App Log Viewer (no Mac USB needed)

@interface SGYouTubeLogPage : SGPage
@end

@implementation SGYouTubeLogPage {
    UITextView *_textView;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"YouTube Logs";
    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:@"Copy" style:UIBarButtonItemStylePlain target:self action:@selector(copyLogs)],
        [[UIBarButtonItem alloc] initWithTitle:@"Clear" style:UIBarButtonItemStylePlain target:self action:@selector(clearLogs)],
    ];
    _textView = [[UITextView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 520)];
    _textView.backgroundColor = SGPageBackground();
    _textView.textColor = UIColor.whiteColor;
    _textView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _textView.editable = NO;
    _textView.textContainerInset = UIEdgeInsetsMake(12, 12, 24, 12);
    _textView.text = SGYouTubeFormattedLogs();
    self.tableView.tableHeaderView = _textView;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat h = MAX(420, self.view.bounds.size.height - self.view.safeAreaInsets.top - self.view.safeAreaInsets.bottom - 40);
    if (fabs(_textView.frame.size.height - h) > 1 || fabs(_textView.frame.size.width - self.view.bounds.size.width) > 1) {
        _textView.frame = CGRectMake(0, 0, self.view.bounds.size.width, h);
        self.tableView.tableHeaderView = _textView;
    }
}

- (void)copyLogs {
    UIPasteboard.generalPasteboard.string = SGYouTubeFormattedLogs();
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Copied" message:@"YouTube diagnostic logs copied to clipboard." preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    SGPresentDark(a);
    [self presentViewController:a animated:YES completion:nil];
}

- (void)clearLogs {
    SGYouTubeClearLogs();
    _textView.text = SGYouTubeFormattedLogs();
}

@end

#pragma mark - Settings Page

static void (^sg_openSearchHandler)(UIViewController *presenter);

void SGYouTubeRegisterOpenSearchHandler(void (^handler)(UIViewController *presenter)) {
    sg_openSearchHandler = [handler copy];
}

static NSString *const kQualityNames[] = {@"480p", @"720p", @"1080p", @"Max (1440p / 4K)"};

NSString *SGYouTubeSummary(void) {
    if (!SGEnabled(SGKeyYouTubeEnabled)) return @"Off";
    NSInteger tier = SGInt(SGKeyYouTubeWiFiQuality, SGYouTubeQuality1080p);
    if (tier < 0 || tier > 3) tier = 2;
    return kQualityNames[tier];
}

static void showSimpleAlert(NSString *title, NSString *message) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

static void runExtractorDiagnostic(void) {
    SPTPlayerState *st = SGPlayerState();
    NSString *title = st.track.trackTitle.length ? st.track.trackTitle : @"Idol";
    NSString *artist = st.track.artistName.length ? st.track.artistName : @"YOASOBI";
    NSString *query = [NSString stringWithFormat:@"%@ %@ official music video", artist, title];
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();

    SGYouTubeLog(@"--- diagnostic test: \"%@\" ---", query);
    SGYouTubeSearch(query, 5, ^(NSArray<SGYouTubeCandidate *> *results, NSError *searchErr) {
        if (searchErr || !results.count) {
            showSimpleAlert(@"Extractor Test Failed",
                            [NSString stringWithFormat:@"Search failed for \"%@\": %@\n\nCheck YouTube Logs for details.",
                             query, searchErr.localizedDescription ?: @"No results"]);
            return;
        }
        SGYouTubeCandidate *first = results.firstObject;
        SGYouTubeResolve(first.videoID, ^(SGYouTubeResolvedVideo *resolved, NSError *resErr) {
            if (!resolved || resErr) {
                showSimpleAlert(@"Extractor Resolve Failed",
                                [NSString stringWithFormat:@"Matched: %@ (%@)\nResolve error: %@",
                                 first.title, first.videoID, resErr.localizedDescription ?: @"No streams"]);
                return;
            }
            SGYouTubeStreamVariant *probeVar = nil;
            for (SGYouTubeStreamVariant *v in resolved.videoVariants) {
                if (v.height <= 1080) probeVar = v;
            }
            if (!probeVar) probeVar = resolved.videoVariants.lastObject;

            void (^showSummary)(NSString *probeLine) = ^(NSString *probeLine) {
                double ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;
                NSMutableArray *heights = [NSMutableArray array];
                for (SGYouTubeStreamVariant *v in resolved.videoVariants) [heights addObject:[NSString stringWithFormat:@"%ldp", (long)v.height]];
                NSString *loudText = isnan(resolved.loudnessDB)
                    ? @"N/A (-4.5 dB fallback)"
                    : [NSString stringWithFormat:@"%+.2f dB (-> -%.2f dB gain)", resolved.loudnessDB, fmax(0.0, resolved.loudnessDB)];
                NSString *summary = [NSString stringWithFormat:
                    @"Source: %@\nLatency: %.0f ms\nVideo: %@ (%@)\nChannel: %@\nHeights: %@\nAdaptive Audio: %@\nStream Probe: %@\nLoudness: %@",
                    resolved.extractorSource, ms, resolved.title, resolved.videoID, resolved.channelName,
                    heights.count ? [heights componentsJoinedByString:@", "] : @"HLS only",
                    resolved.audioStream ? @"Yes (M4A)" : @"No",
                    probeLine,
                    loudText];
                showSimpleAlert(@"Extractor Test Passed", summary);
            };

            if (probeVar) {
                SGYouTubeProbeVariant(probeVar, resolved.userAgent, ^(BOOL ok, NSInteger statusCode, NSInteger segmentCount, NSString *detail) {
                    showSummary([NSString stringWithFormat:@"%@ (%@)", ok ? @"OK" : @"FAILED", detail]);
                });
            } else {
                showSummary(@"HLS only");
            }
        });
    });
}

static void editCustomExtractorURL(SGModPage *__weak weakPage) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Custom Extractor URL"
        message:@"Optional Piped, Invidious, or yt-dlp JSON server base URL (e.g. https://pipedapi.example.com). Leave empty to use built-in on-device InnerTube extraction."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"https://your-extractor.example.com";
        tf.text = SGString(SGKeyYouTubeExtractorURL) ?: @"";
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Use Built-in" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:SGKeyYouTubeExtractorURL];
        SGPrefsChanged();
        [weakPage.tableView reloadData];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *val = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (val.length) [NSUserDefaults.standardUserDefaults setObject:val forKey:SGKeyYouTubeExtractorURL];
        else [NSUserDefaults.standardUserDefaults removeObjectForKey:SGKeyYouTubeExtractorURL];
        SGPrefsChanged();
        [weakPage.tableView reloadData];
    }]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

UIViewController *SGYouTubeSettingsPage(void) {
    __block __weak SGModPage *weakPage = nil;

    SGModRow *enabled = SGSwitchRow(@"YouTube Music Videos", @"Show Canvas / Video switch on Spotify tracks", SGKeyYouTubeEnabled);
    SGModRow *autoMatch = SGSwitchRow(@"Auto-match playing tracks", @"Verify official YouTube MVs automatically", SGKeyYouTubeAutoMatch);
    autoMatch.waitsOn = SGKeyYouTubeEnabled;
    SGModRow *autoplay = SGSwitchRow(@"Autoplay related tracks", @"Continue with YouTube Music Radio when queue ends", SGKeyYouTubeAutoplay);
    autoplay.waitsOn = SGKeyYouTubeEnabled;

    SGModRow *searchNow = SGActionRow(@"Search & play YouTube…", @"Stream any YouTube MV or cover through Vitrine DSP", ^{
        if (!SGEnabled(SGKeyYouTubeEnabled)) {
            showSimpleAlert(@"YouTube Disabled", @"Enable YouTube Music Videos above to search and stream YouTube tracks.");
            return;
        }
        if (sg_openSearchHandler) {
            sg_openSearchHandler(weakPage ?: SGTopController());
        } else {
            showSimpleAlert(@"Redesigned UI Required", @"The standalone YouTube player and search interface require Vitrine Redesigned UI.");
        }
    });

    SGModRow *wifiQ = SGChoiceRow(@"Wi-Fi quality", nil, SGKeyYouTubeWiFiQuality,
                                  @[@"480p", @"720p", @"1080p", @"Max (1440p / 4K)"], SGYouTubeQuality1080p);
    wifiQ.waitsOn = SGKeyYouTubeEnabled;

    SGModRow *cellQ = SGChoiceRow(@"Cellular quality", nil, SGKeyYouTubeCellularQuality,
                                  @[@"480p", @"720p", @"1080p"], SGYouTubeQuality720p);
    cellQ.waitsOn = SGKeyYouTubeEnabled;

    SGModRow *audioMode = SGChoiceRow(@"Default MV audio", nil, SGKeyYouTubeAudioMode,
                                      @[@"Spotify track audio (synced)", @"YouTube video audio (normalized)"], SGYouTubeMVAudioTrack);
    audioMode.waitsOn = SGKeyYouTubeEnabled;

    SGModRow *customURL = SGStatActionRow(@"Custom extractor URL", @"Optional Piped / yt-dlp JSON fallback", ^NSString *{
        NSString *raw = SGString(SGKeyYouTubeExtractorURL);
        NSURL *u = raw.length ? [NSURL URLWithString:raw] : nil;
        return u.host.length ? u.host : @"Built-in";
    }, ^{
        editCustomExtractorURL(weakPage);
    });

    SGModRow *testBtn = SGActionRow(@"Test extractor now", @"Search & resolve current track (or YOASOBI Idol)", ^{
        runExtractorDiagnostic();
    });
    SGModRow *logsRow = SGPageRow(@"YouTube logs", ^UIViewController *{ return [SGYouTubeLogPage new]; });
    SGModRow *clearCache = SGActionRow(@"Clear matched video cache", @"Re-match tracks and re-calibrate offsets", ^{
        SGYouTubeClearCache();
        showSimpleAlert(@"Cache Cleared", @"All cached YouTube MV matches and sync offsets have been cleared.");
    });

    SGModPage *page = [[SGModPage alloc] initWithTitle:@"YouTube & Music Videos"
        intro:@"Plays verified YouTube Music Videos on Spotify Free and lets you search and stream any YouTube track standalone with loudness normalization and Audio Effects."
        sections:@[
            SGSection(nil, @[enabled, autoMatch, autoplay, searchNow]),
            SGNotedSection(@"Playback & Quality", @[wifiQ, cellQ, audioMode],
                           @"Track audio mode uses onset cross-correlation to align cinematic MV intros. Standalone & Video audio apply YouTube's loudnessDb gain before Audio Effects DSP."),
            SGNotedSection(@"Extraction", @[customURL],
                           @"Built-in InnerTube + JavaScriptCore decipher runs on-device with no server required. Add a personal Piped or yt-dlp endpoint only as a fallback."),
            SGSection(@"Diagnostics", @[testBtn, logsRow, clearCache]),
        ]
        footer:nil];
    weakPage = page;
    return page;
}
