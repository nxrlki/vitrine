// Hybrid YouTube Liquid Glass Mini-Player Card, Full Player (Video / Cover / Lyrics) & Queue Sheet.
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Redesigned/Player/Player.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/YouTube/SGYouTube.h"
#import "SGRYouTubeMV.h"

static const void *kBarCardKey = &kBarCardKey;
static const void *kBarGlassKey = &kBarGlassKey;
static const void *kBarFilmKey = &kBarFilmKey;
static const void *kPlayerGlassKey = &kPlayerGlassKey;

static NSString *ytFormatMMSS(double seconds) {
    if (!isfinite(seconds) || seconds < 0) seconds = 0;
    NSInteger total = (NSInteger)llround(seconds);
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(total / 60), (long)(total % 60)];
}

static void ytLoadThumbInto(UIImageView *iv, NSURL *url, NSString *vid) {
    if (!iv) return;
    if (!url || !vid.length) {
        iv.image = nil;
        return;
    }
    objc_setAssociatedObject(iv, @selector(setImage:), vid, OBJC_ASSOCIATION_COPY_NONATOMIC);
    __weak UIImageView *weakIV = iv;
    [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!data.length) return;
        UIImage *img = [UIImage imageWithData:data];
        if (!img) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIImageView *strongIV = weakIV;
            if (!strongIV) return;
            NSString *expected = objc_getAssociatedObject(strongIV, @selector(setImage:));
            if ([expected isEqualToString:vid]) strongIV.image = img;
        });
    }] resume];
}

static UIButton *makeWhiteSymbolButton(NSString *symbol, CGFloat pointSize, NSString *a11yLabel) {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.baseForegroundColor = UIColor.whiteColor;
    cfg.contentInsets = NSDirectionalEdgeInsetsZero;
    cfg.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightSemibold];
    cfg.image = [UIImage systemImageNamed:symbol];
    UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    b.accessibilityLabel = a11yLabel;
    return b;
}

static void updateSymbolButton(UIButton *b, NSString *symbol, CGFloat pointSize, UIColor *color) {
    UIButtonConfiguration *cfg = [b.configuration copy] ?: [UIButtonConfiguration plainButtonConfiguration];
    cfg.baseForegroundColor = color ?: UIColor.whiteColor;
    cfg.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightSemibold];
    cfg.image = [UIImage systemImageNamed:symbol];
    b.configuration = cfg;
}

#pragma mark - Mini-Player Card Overlay (NowPlayingBar replacement while YouTube Transport runs)

@interface SGRYouTubeBarCard : UIView
- (void)syncWithTransport;
@end

@implementation SGRYouTubeBarCard {
    UIImageView *_artwork;
    SGMarqueeLabel *_titleLabel;
    SGMarqueeLabel *_artistLabel;
    UIButton *_playBtn;
    UIButton *_nextBtn;
    UIView *_progressTrack;
    UIView *_progressFill;
    NSTimer *_timer;
    NSString *_loadedVID;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.layer.cornerRadius = 24;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.clipsToBounds = YES;

    _artwork = [UIImageView new];
    _artwork.contentMode = UIViewContentModeScaleAspectFill;
    _artwork.clipsToBounds = YES;
    _artwork.layer.cornerRadius = 20;
    _artwork.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    [self addSubview:_artwork];

    _titleLabel = [SGMarqueeLabel new];
    _titleLabel.font = SGRFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryLarge);
    _titleLabel.textColor = SGRPrimary();
    [self addSubview:_titleLabel];

    _artistLabel = [SGMarqueeLabel new];
    _artistLabel.font = SGRFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryLarge);
    _artistLabel.textColor = SGRSecondary();
    [self addSubview:_artistLabel];

    _playBtn = makeWhiteSymbolButton(@"play.fill", 17, @"Play or Pause");
    [_playBtn addTarget:self action:@selector(playTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_playBtn];

    _nextBtn = makeWhiteSymbolButton(@"forward.fill", 15, @"Next Video");
    [_nextBtn addTarget:self action:@selector(nextTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_nextBtn];

    _progressTrack = [UIView new];
    _progressTrack.backgroundColor = [UIColor colorWithWhite:1 alpha:0.16];
    _progressTrack.layer.cornerRadius = 1;
    _progressTrack.clipsToBounds = YES;
    [self addSubview:_progressTrack];

    _progressFill = [UIView new];
    _progressFill.backgroundColor = UIColor.whiteColor;
    [_progressTrack addSubview:_progressFill];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openPlayer)];
    [self addGestureRecognizer:tap];

    UISwipeGestureRecognizer *left = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(nextTapped)];
    left.direction = UISwipeGestureRecognizerDirectionLeft;
    [self addGestureRecognizer:left];

    UISwipeGestureRecognizer *right = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(prevTapped)];
    right.direction = UISwipeGestureRecognizerDirectionRight;
    [self addGestureRecognizer:right];

    __weak SGRYouTubeBarCard *weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        [weakSelf updateProgress];
    }];
    [self syncWithTransport];
    return self;
}

- (void)dealloc {
    [_timer invalidate];
}

- (void)playTapped {
    [[SGYouTubeTransport shared] togglePlayPause];
}

- (void)nextTapped {
    [[SGYouTubeTransport shared] skipNext];
}

- (void)prevTapped {
    [[SGYouTubeTransport shared] skipPrevious];
}

- (void)openPlayer {
    SGRPresentYouTubeFullPlayer();
}

- (void)syncWithTransport {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    SGYouTubeCandidate *c = xt.currentTrack;
    if (!c) return;
    if (![_loadedVID isEqualToString:c.videoID]) {
        _loadedVID = [c.videoID copy];
        ytLoadThumbInto(_artwork, c.thumbnailURL, c.videoID);
    }
    _titleLabel.text = c.title ?: @"YouTube";
    _artistLabel.text = c.channelName ?: @"YouTube";
    updateSymbolButton(_playBtn, [xt isPaused] ? @"play.fill" : @"pause.fill", 17, UIColor.whiteColor);
    [self updateProgress];
    [self setNeedsLayout];
}

- (void)updateProgress {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    if (!xt.active || self.hidden) return;
    double dur = [xt durationSeconds];
    double pos = [xt currentTimeSeconds];
    CGFloat frac = dur > 0 ? (CGFloat)fmin(1.0, fmax(0.0, pos / dur)) : 0;
    CGRect tb = _progressTrack.bounds;
    _progressFill.frame = CGRectMake(0, 0, tb.size.width * frac, tb.size.height);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    CGFloat h = b.size.height;
    CGFloat w = b.size.width;
    BOOL narrow = w < 260.0;

    _artwork.frame = CGRectMake(8, floor((h - 40.0) * 0.5), 40, 40);

    CGFloat btnW = 36;
    CGFloat rightEdge = w - 6;
    _nextBtn.hidden = narrow;
    if (!narrow) {
        _nextBtn.frame = CGRectMake(rightEdge - btnW, floor((h - 36) * 0.5), btnW, 36);
        rightEdge = CGRectGetMinX(_nextBtn.frame) - 2;
    }
    _playBtn.frame = CGRectMake(rightEdge - btnW, floor((h - 36) * 0.5), btnW, 36);
    rightEdge = CGRectGetMinX(_playBtn.frame) - 6;

    CGFloat textX = CGRectGetMaxX(_artwork.frame) + 10;
    CGFloat textW = MAX(20, rightEdge - textX);
    if (narrow) {
        _artistLabel.hidden = YES;
        _titleLabel.frame = CGRectMake(textX, floor((h - 20) * 0.5), textW, 20);
    } else {
        _artistLabel.hidden = NO;
        _titleLabel.frame = CGRectMake(textX, 9, textW, 19);
        _artistLabel.frame = CGRectMake(textX, 29, textW, 16);
    }
    _progressTrack.frame = CGRectMake(52, h - 5, MAX(40, w - 104), 2);
    [self updateProgress];
}

@end

#pragma mark - Queue & Radio Sheet Controller

@interface SGRYouTubeQueueCell : UITableViewCell
@property (nonatomic, copy) NSString *representedVID;
@end

@implementation SGRYouTubeQueueCell
@end

@interface SGRYouTubeQueueController : UITableViewController
@end

@implementation SGRYouTubeQueueController {
    id _observer;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.title = @"Up Next & Radio";
    self.view.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1.0];
    self.tableView.backgroundColor = self.view.backgroundColor;
    self.tableView.separatorColor = [UIColor colorWithWhite:1 alpha:0.10];
    self.tableView.rowHeight = 64.0;

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                           target:self
                                                                                           action:@selector(closeTapped)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Clear Queue"
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:@selector(clearTapped)];
    __weak SGRYouTubeQueueController *weakSelf = self;
    _observer = [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubeTransportStateDidChangeNotification object:nil queue:nil
                                                              usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.navigationItem.rightBarButtonItem.enabled = ([SGYouTubeTransport shared].userQueue.count > 0);
            [weakSelf.tableView reloadData];
        });
    }];
    self.navigationItem.rightBarButtonItem.enabled = ([SGYouTubeTransport shared].userQueue.count > 0);
}

- (void)dealloc {
    if (_observer) [NSNotificationCenter.defaultCenter removeObserver:_observer];
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)clearTapped {
    [[SGYouTubeTransport shared] clearUserQueue];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    if (section == 0) return xt.currentTrack ? @"Now Playing" : nil;
    if (section == 1) return xt.userQueue.count ? @"Up Next (Queued)" : nil;
    return xt.radioQueue.count ? @"Autoplay Radio" : nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    if (section == 0) return xt.currentTrack ? 1 : 0;
    if (section == 1) return xt.userQueue.count;
    return xt.radioQueue.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    SGRYouTubeQueueCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ytQueueCell"];
    if (!cell) {
        cell = [[SGRYouTubeQueueCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ytQueueCell"];
        cell.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
    }
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    SGYouTubeCandidate *c = indexPath.section == 0 ? xt.currentTrack
        : indexPath.section == 1 ? xt.userQueue[indexPath.row]
        : xt.radioQueue[indexPath.row];
    cell.representedVID = c.videoID;

    NSString *dur = c.durationSeconds > 0 ? ytFormatMMSS(c.durationSeconds) : @"YouTube";
    UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
    cfg.text = c.title ?: c.videoID;
    cfg.secondaryText = [NSString stringWithFormat:@"%@ · %@", c.channelName ?: @"YouTube", dur];
    cfg.textProperties.numberOfLines = 1;
    cfg.textProperties.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
    cfg.textProperties.color = indexPath.section == 0 ? (SGRAccentColor() ?: UIColor.systemGreenColor) : UIColor.labelColor;
    cfg.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    cfg.image = [UIImage systemImageNamed:@"play.rectangle.fill"];
    cfg.imageProperties.maximumSize = CGSizeMake(64, 40);
    cfg.imageProperties.cornerRadius = 6;
    cell.contentConfiguration = cfg;

    if (c.thumbnailURL) {
        NSString *vid = c.videoID;
        __weak SGRYouTubeQueueCell *weakCell = cell;
        [[NSURLSession.sharedSession dataTaskWithURL:c.thumbnailURL completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (!data.length) return;
            UIImage *img = [UIImage imageWithData:data];
            if (!img) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SGRYouTubeQueueCell *sc = weakCell;
                if (!sc || ![sc.representedVID isEqualToString:vid]) return;
                UIListContentConfiguration *u = (UIListContentConfiguration *)sc.contentConfiguration;
                if ([u isKindOfClass:UIListContentConfiguration.class]) {
                    u.image = img;
                    sc.contentConfiguration = u;
                }
            });
        }] resume];
    }
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 1;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete && indexPath.section == 1) {
        [[SGYouTubeTransport shared] removeUserQueueItemAtIndex:(NSUInteger)indexPath.row];
    }
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        [[SGYouTubeTransport shared] playFromQueueAtIndex:(NSUInteger)indexPath.row inRadio:NO];
    } else if (indexPath.section == 2) {
        [[SGYouTubeTransport shared] playFromQueueAtIndex:(NSUInteger)indexPath.row inRadio:YES];
    }
}

@end

void SGRPresentYouTubeQueueSheet(UIViewController *presenter) {
    UIViewController *top = presenter;
    if (!top) {
        top = SGTopController();
        while (top.presentedViewController) top = top.presentedViewController;
    }
    if (!top) return;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[SGRYouTubeQueueController new]];
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    SGPresentDark(nav);
    [top presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Standalone Lyrics Pane (SGLyricsFetch Waterfall for Vocaloid / J-POP / Covers)

@interface SGRYTLyricsRowCell : UITableViewCell
@end
@implementation SGRYTLyricsRowCell
@end

typedef NS_ENUM(NSInteger, SGRYTPlayerDisplay) {
    SGRYTPlayerDisplayVideo = 0,
    SGRYTPlayerDisplayCover = 1,
    SGRYTPlayerDisplayLyrics = 2,
};

#pragma mark - Fullscreen Liquid Glass YouTube Player Controller

@interface SGRYouTubePlayerController : UIViewController <UITableViewDataSource, UITableViewDelegate>
@end

static __weak SGRYouTubePlayerController *sg_fullPlayer;

@implementation SGRYouTubePlayerController {
    UIView *_sheet;
    SGRArtworkField *_field;

    UIButton *_closeBtn;
    UILabel *_headerBadge;
    UIButton *_moreBtn;

    SGRVideoSurfaceView *_videoSurface;
    UIView *_coverContainer;
    UIImageView *_coverArtwork;
    UIButton *_switchVideoPill;

    UIView *_lyricsContainer;
    UIImageView *_lyricsMiniThumb;
    UILabel *_lyricsTrackTitle;
    UILabel *_lyricsStatusLabel;
    UITableView *_lyricsTable;
    UIButton *_lyricsBackPill;

    SGMarqueeLabel *_titleLabel;
    SGMarqueeLabel *_artistLabel;
    UISlider *_scrubber;
    UILabel *_elapsedLabel;
    UILabel *_remainingLabel;

    UIButton *_repeatBtn;
    UIButton *_prevBtn;
    UIButton *_playBtn;
    UIButton *_nextBtn;
    UIButton *_radioBtn;

    UIButton *_footerLyricsBtn;
    UIButton *_footerFullscreenBtn;
    UIButton *_footerQueueBtn;
    UILabel *_queueBadge;

    SGRYTPlayerDisplay _displayMode;
    BOOL _draggingScrubber;
    BOOL _coverPausedScale;
    NSString *_loadedArtVID;

    NSArray<SGKaraokeLine *> *_lyricLines;
    NSArray<NSString *> *_plainLyricLines;
    NSString *_lyricProvider;
    NSString *_lyricsLoadedVID;
    NSInteger _activeLyricRow;
    BOOL _lyricsLoading;

    CADisplayLink *_displayLink;
    id _observer;
    UIViewController *_sourceHost;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = UIColor.clearColor;

    _sheet = [UIView new];
    _sheet.backgroundColor = UIColor.blackColor;
    _sheet.layer.cornerCurve = kCACornerCurveContinuous;
    _sheet.clipsToBounds = YES;
    [self.view addSubview:_sheet];

    _field = [[SGRArtworkField alloc] initWithFrame:UIScreen.mainScreen.bounds];
    _field.showsBackdrop = YES;
    SGRPlayerBackgroundKind bg = SGRPlayerBackground();
    _field.flows = (bg == SGRPlayerBackgroundColours);
    _field.fluid = (bg >= SGRPlayerBackgroundFluid);
    [_sheet addSubview:_field];

    _closeBtn = makeWhiteSymbolButton(@"chevron.down", 16, @"Minimize Player");
    _closeBtn.bounds = CGRectMake(0, 0, SGRGlassCircleSize, SGRGlassCircleSize);
    SGRGlassInside(_closeBtn, kPlayerGlassKey, SGRGlassCircleSize);
    [_closeBtn addTarget:self action:@selector(dismissSelf) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_closeBtn];

    _headerBadge = [UILabel new];
    _headerBadge.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    _headerBadge.textColor = [UIColor colorWithWhite:1 alpha:0.82];
    _headerBadge.textAlignment = NSTextAlignmentCenter;
    _headerBadge.text = @"YouTube";
    [_sheet addSubview:_headerBadge];

    _moreBtn = makeWhiteSymbolButton(@"ellipsis", 16, @"More Options");
    _moreBtn.bounds = CGRectMake(0, 0, SGRGlassCircleSize, SGRGlassCircleSize);
    SGRGlassInside(_moreBtn, kPlayerGlassKey, SGRGlassCircleSize);
    _moreBtn.showsMenuAsPrimaryAction = YES;
    [_sheet addSubview:_moreBtn];

    // 1. Video surface (default)
    _videoSurface = [[SGRVideoSurfaceView alloc] initWithFrame:CGRectZero];
    _videoSurface.standaloneMode = YES;
    __weak SGRYouTubePlayerController *weakSelf = self;
    _videoSurface.onClose = ^{
        [weakSelf setDisplayMode:SGRYTPlayerDisplayCover animated:YES];
    };
    _videoSurface.onOpenPicker = ^(UIView *src) {
        SGRPresentYouTubeQueueSheet(weakSelf);
    };
    [_sheet addSubview:_videoSurface];

    // 2. Artwork cover card mode
    _coverContainer = [UIView new];
    _coverContainer.hidden = YES;
    _coverContainer.alpha = 0;
    [_sheet addSubview:_coverContainer];

    _coverArtwork = [UIImageView new];
    _coverArtwork.contentMode = UIViewContentModeScaleAspectFill;
    _coverArtwork.clipsToBounds = YES;
    _coverArtwork.layer.cornerRadius = SGRRadiusArtwork;
    _coverArtwork.layer.cornerCurve = kCACornerCurveContinuous;
    _coverArtwork.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
    [_coverContainer addSubview:_coverArtwork];
    SGRShadowPlate *plate = SGRShadowPlateIn(_coverContainer, kPlayerGlassKey);
    plate.cornerRadius = SGRRadiusArtwork;

    UIButtonConfiguration *vpCfg = [UIButtonConfiguration plainButtonConfiguration];
    vpCfg.baseForegroundColor = UIColor.whiteColor;
    vpCfg.image = [UIImage systemImageNamed:@"play.rectangle.fill"];
    vpCfg.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold];
    vpCfg.title = @"Video";
    vpCfg.imagePadding = 6;
    vpCfg.contentInsets = NSDirectionalEdgeInsetsMake(0, 12, 0, 12);
    _switchVideoPill = [UIButton buttonWithConfiguration:vpCfg primaryAction:nil];
    [_switchVideoPill sizeToFit];
    _switchVideoPill.bounds = CGRectMake(0, 0, ceil(_switchVideoPill.bounds.size.width) + 6, 32);
    SGRGlassCapsuleInside(_switchVideoPill, kPlayerGlassKey, _switchVideoPill.bounds.size, NO);
    [_switchVideoPill addTarget:self action:@selector(switchToVideoMode) forControlEvents:UIControlEventTouchUpInside];
    [_coverContainer addSubview:_switchVideoPill];

    // 3. Lyrics mode
    _lyricsContainer = [UIView new];
    _lyricsContainer.hidden = YES;
    _lyricsContainer.alpha = 0;
    [_sheet addSubview:_lyricsContainer];

    _lyricsMiniThumb = [UIImageView new];
    _lyricsMiniThumb.contentMode = UIViewContentModeScaleAspectFill;
    _lyricsMiniThumb.clipsToBounds = YES;
    _lyricsMiniThumb.layer.cornerRadius = 8;
    _lyricsMiniThumb.layer.cornerCurve = kCACornerCurveContinuous;
    [_lyricsContainer addSubview:_lyricsMiniThumb];

    _lyricsTrackTitle = [UILabel new];
    _lyricsTrackTitle.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    _lyricsTrackTitle.textColor = UIColor.whiteColor;
    _lyricsTrackTitle.numberOfLines = 2;
    [_lyricsContainer addSubview:_lyricsTrackTitle];

    UIButtonConfiguration *lbCfg = [UIButtonConfiguration plainButtonConfiguration];
    lbCfg.baseForegroundColor = UIColor.whiteColor;
    lbCfg.image = [UIImage systemImageNamed:@"play.rectangle.fill"];
    lbCfg.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightSemibold];
    lbCfg.title = @"Video";
    lbCfg.imagePadding = 4;
    lbCfg.contentInsets = NSDirectionalEdgeInsetsMake(0, 10, 0, 10);
    _lyricsBackPill = [UIButton buttonWithConfiguration:lbCfg primaryAction:nil];
    [_lyricsBackPill sizeToFit];
    _lyricsBackPill.bounds = CGRectMake(0, 0, ceil(_lyricsBackPill.bounds.size.width) + 4, 28);
    SGRGlassCapsuleInside(_lyricsBackPill, kPlayerGlassKey, _lyricsBackPill.bounds.size, NO);
    [_lyricsBackPill addTarget:self action:@selector(switchToVideoMode) forControlEvents:UIControlEventTouchUpInside];
    [_lyricsContainer addSubview:_lyricsBackPill];

    _lyricsTable = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _lyricsTable.dataSource = self;
    _lyricsTable.delegate = self;
    _lyricsTable.backgroundColor = UIColor.clearColor;
    _lyricsTable.separatorStyle = UITableViewCellSeparatorStyleNone;
    _lyricsTable.showsVerticalScrollIndicator = NO;
    _lyricsTable.estimatedRowHeight = 44;
    _lyricsTable.rowHeight = UITableViewAutomaticDimension;
    [_lyricsContainer addSubview:_lyricsTable];

    _lyricsStatusLabel = [UILabel new];
    _lyricsStatusLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    _lyricsStatusLabel.textColor = SGRSecondary();
    _lyricsStatusLabel.textAlignment = NSTextAlignmentCenter;
    _lyricsStatusLabel.numberOfLines = 3;
    [_lyricsContainer addSubview:_lyricsStatusLabel];

    // Bottom info & controls
    _titleLabel = [SGMarqueeLabel new];
    _titleLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    _titleLabel.textColor = SGRPrimary();
    [_sheet addSubview:_titleLabel];

    _artistLabel = [SGMarqueeLabel new];
    _artistLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    _artistLabel.textColor = SGRSecondary();
    [_sheet addSubview:_artistLabel];

    _scrubber = [UISlider new];
    _scrubber.minimumTrackTintColor = UIColor.whiteColor;
    _scrubber.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.25];
    [_scrubber addTarget:self action:@selector(scrubberDown) forControlEvents:UIControlEventTouchDown];
    [_scrubber addTarget:self action:@selector(scrubberChanged) forControlEvents:UIControlEventValueChanged];
    [_scrubber addTarget:self action:@selector(scrubberUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [_sheet addSubview:_scrubber];

    _elapsedLabel = [UILabel new];
    _elapsedLabel.font = SGRMonospacedDigitsFont([UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]);
    _elapsedLabel.textColor = SGRSecondary();
    [_sheet addSubview:_elapsedLabel];

    _remainingLabel = [UILabel new];
    _remainingLabel.font = SGRMonospacedDigitsFont([UIFont systemFontOfSize:12 weight:UIFontWeightSemibold]);
    _remainingLabel.textColor = SGRSecondary();
    _remainingLabel.textAlignment = NSTextAlignmentRight;
    [_sheet addSubview:_remainingLabel];

    _repeatBtn = makeWhiteSymbolButton(@"repeat.1", 18, @"Repeat One");
    [_repeatBtn addTarget:self action:@selector(repeatTapped) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_repeatBtn];

    _prevBtn = makeWhiteSymbolButton(@"backward.fill", 24, @"Previous");
    [_prevBtn addTarget:self action:@selector(prevTapped) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_prevBtn];

    _playBtn = makeWhiteSymbolButton(@"pause.fill", 36, @"Play or Pause");
    [_playBtn addTarget:self action:@selector(playTapped) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_playBtn];

    _nextBtn = makeWhiteSymbolButton(@"forward.fill", 24, @"Next");
    [_nextBtn addTarget:self action:@selector(nextTapped) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_nextBtn];

    _radioBtn = makeWhiteSymbolButton(@"infinity", 18, @"Autoplay Radio");
    [_radioBtn addTarget:self action:@selector(radioTapped) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_radioBtn];

    _footerLyricsBtn = makeWhiteSymbolButton(@"quote.bubble", 19, @"Lyrics");
    [_footerLyricsBtn addTarget:self action:@selector(lyricsTapped) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_footerLyricsBtn];

    _footerFullscreenBtn = makeWhiteSymbolButton(@"arrow.up.left.and.arrow.down.right", 18, @"Fullscreen Video");
    [_footerFullscreenBtn addTarget:self action:@selector(fullscreenTapped) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_footerFullscreenBtn];

    _footerQueueBtn = makeWhiteSymbolButton(@"list.bullet", 19, @"Queue");
    [_footerQueueBtn addTarget:self action:@selector(queueTapped) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_footerQueueBtn];

    _queueBadge = [UILabel new];
    _queueBadge.font = [UIFont systemFontOfSize:10 weight:UIFontWeightBold];
    _queueBadge.textColor = UIColor.blackColor;
    _queueBadge.backgroundColor = UIColor.whiteColor;
    _queueBadge.textAlignment = NSTextAlignmentCenter;
    _queueBadge.layer.cornerRadius = 7;
    _queueBadge.clipsToBounds = YES;
    _queueBadge.hidden = YES;
    [_footerQueueBtn addSubview:_queueBadge];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDismissPan:)];
    [_sheet addGestureRecognizer:pan];

    __weak SGRYouTubePlayerController *weakSelf2 = self;
    _observer = [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubeTransportStateDidChangeNotification object:nil queue:nil
                                                              usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf2 syncUI]; });
    }];

    _activeLyricRow = -1;
    _displayMode = SGRYTPlayerDisplayVideo;
    [SGYouTubeTransport shared].videoSurfaceVisible = YES;
    [self syncUI];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [SGYouTubeTransport shared].videoSurfaceVisible = (_displayMode == SGRYTPlayerDisplayVideo);
    if (!_displayLink) {
        _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
        _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(80, 120, 120);
        [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (!self.beingDismissed && self.presentingViewController) return;
    [_displayLink invalidate];
    _displayLink = nil;
    [SGYouTubeTransport shared].videoSurfaceVisible = NO;
}

- (void)dealloc {
    [_displayLink invalidate];
    if (_observer) [NSNotificationCenter.defaultCenter removeObserver:_observer];
}

- (void)dismissSelf {
    [_displayLink invalidate];
    _displayLink = nil;
    [SGYouTubeTransport shared].videoSurfaceVisible = NO;
    [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:1.0 initialSpringVelocity:0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
        self->_sheet.transform = CGAffineTransformMakeTranslation(0, self.view.bounds.size.height);
    } completion:^(BOOL finished) {
        [self dismissViewControllerAnimated:NO completion:nil];
    }];
}

- (void)handleDismissPan:(UIPanGestureRecognizer *)pan {
    CGPoint tr = [pan translationInView:self.view];
    CGPoint vel = [pan velocityInView:self.view];
    if (pan.state == UIGestureRecognizerStateChanged) {
        CGFloat dy = tr.y < 0 ? tr.y * 0.15 : tr.y;
        CGFloat prog = MAX(0, MIN(1, dy / 320.0));
        _sheet.transform = CGAffineTransformMakeTranslation(0, dy);
        _sheet.layer.cornerRadius = dy > 0 ? 44.0 * MAX(0.25, prog) : 0;
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        if (pan.state == UIGestureRecognizerStateEnded && (tr.y > 140 || vel.y > 900)) {
            [self dismissSelf];
        } else {
            SGRAnimate(SGRMotionLayout, ^{
                self->_sheet.transform = CGAffineTransformIdentity;
                self->_sheet.layer.cornerRadius = 0;
            }, nil);
        }
    }
}

- (void)switchToVideoMode {
    [self setDisplayMode:SGRYTPlayerDisplayVideo animated:YES];
}

- (void)setDisplayMode:(SGRYTPlayerDisplay)mode animated:(BOOL)animated {
    _displayMode = mode;
    [SGYouTubeTransport shared].videoSurfaceVisible = (mode == SGRYTPlayerDisplayVideo);
    BOOL showVideo = (mode == SGRYTPlayerDisplayVideo);
    BOOL showCover = (mode == SGRYTPlayerDisplayCover);
    BOOL showLyrics = (mode == SGRYTPlayerDisplayLyrics);
    if (showVideo) _videoSurface.hidden = NO;
    if (showCover) _coverContainer.hidden = NO;
    if (showLyrics) {
        _lyricsContainer.hidden = NO;
        [self loadLyricsIfNeeded];
    }
    void (^apply)(void) = ^{
        self->_videoSurface.alpha = showVideo ? 1 : 0;
        self->_coverContainer.alpha = showCover ? 1 : 0;
        self->_lyricsContainer.alpha = showLyrics ? 1 : 0;
    };
    void (^done)(BOOL) = ^(BOOL finished) {
        self->_videoSurface.hidden = !showVideo;
        self->_coverContainer.hidden = !showCover;
        self->_lyricsContainer.hidden = !showLyrics;
    };
    if (animated && self.view.window) {
        SGRAnimate(SGRMotionFade, apply, done);
    } else {
        apply();
        done(YES);
    }
    [self syncUI];
}

- (UIMenu *)buildMoreMenu {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    NSMutableArray<UIAction *> *qActions = [NSMutableArray array];
    NSArray<NSNumber *> *heights = xt.availableHeights.count ? xt.availableHeights : @[@480, @720, @1080];
    for (NSNumber *h in heights) {
        NSInteger val = h.integerValue;
        UIAction *a = [UIAction actionWithTitle:[NSString stringWithFormat:@"%ldp", (long)val] image:nil identifier:nil handler:^(UIAction *action) {
            [xt selectHeight:val];
        }];
        if (xt.activeHeight == val) a.state = UIMenuElementStateOn;
        [qActions addObject:a];
    }
    UIMenu *qMenu = [UIMenu menuWithTitle:@"Video Quality" image:[UIImage systemImageNamed:@"sparkles.tv"] identifier:nil options:0 children:qActions];

    NSMutableArray<UIAction *> *sActions = [NSMutableArray array];
    for (NSNumber *sp in @[@0.75, @1.0, @1.25, @1.5]) {
        float rate = sp.floatValue;
        UIAction *a = [UIAction actionWithTitle:[NSString stringWithFormat:@"%.2g×", rate] image:nil identifier:nil handler:^(UIAction *action) {
            xt.playbackRate = rate;
        }];
        if (fabsf(xt.playbackRate - rate) < 0.02f) a.state = UIMenuElementStateOn;
        [sActions addObject:a];
    }
    UIMenu *sMenu = [UIMenu menuWithTitle:@"Playback Speed" image:[UIImage systemImageNamed:@"speedometer"] identifier:nil options:0 children:sActions];

    UIAction *queueAct = [UIAction actionWithTitle:@"Up Next & Radio…" image:[UIImage systemImageNamed:@"list.bullet"] identifier:nil handler:^(UIAction *action) {
        SGRPresentYouTubeQueueSheet(self);
    }];
    UIAction *searchAct = [UIAction actionWithTitle:@"Search YouTube…" image:[UIImage systemImageNamed:@"magnifyingglass"] identifier:nil handler:^(UIAction *action) {
        SGRPresentYouTubeSearch(self);
    }];
    UIAction *stopAct = [UIAction actionWithTitle:@"Stop YouTube Playback" image:[UIImage systemImageNamed:@"xmark.circle"] identifier:nil handler:^(UIAction *action) {
        [xt stop];
        [self dismissSelf];
    }];
    stopAct.attributes = UIMenuElementAttributesDestructive;

    return [UIMenu menuWithTitle:xt.currentTrack.title ?: @"YouTube" children:@[qMenu, sMenu, queueAct, searchAct, stopAct]];
}

- (void)syncUI {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    if (!xt.active) {
        [self dismissSelf];
        return;
    }
    SGYouTubeCandidate *c = xt.currentTrack;
    _titleLabel.text = c.title ?: @"YouTube";
    _artistLabel.text = c.channelName ?: @"YouTube";
    _lyricsTrackTitle.text = c.title ?: @"YouTube";
    _headerBadge.text = xt.radioQueue.count ? @"YouTube · Radio" : @"YouTube";

    if (c.videoID.length && ![_loadedArtVID isEqualToString:c.videoID]) {
        _loadedArtVID = [c.videoID copy];
        ytLoadThumbInto(_coverArtwork, c.thumbnailURL, c.videoID);
        ytLoadThumbInto(_lyricsMiniThumb, c.thumbnailURL, c.videoID);
        NSString *vid = c.videoID;
        __weak SGRYouTubePlayerController *weakSelf = self;
        [[NSURLSession.sharedSession dataTaskWithURL:c.thumbnailURL completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (!data.length) return;
            UIImage *img = [UIImage imageWithData:data];
            if (!img) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SGRYouTubePlayerController *sc = weakSelf;
                if (!sc || ![sc->_loadedArtVID isEqualToString:vid]) return;
                [sc->_field setArtwork:img identity:vid animated:YES];
            });
        }] resume];
        if (_displayMode == SGRYTPlayerDisplayLyrics) [self loadLyricsIfNeeded];
    }

    [_videoSurface refreshState];
    _moreBtn.menu = [self buildMoreMenu];

    BOOL paused = [xt isPaused];
    _field.motionHeld = paused;
    updateSymbolButton(_playBtn, paused ? @"play.fill" : @"pause.fill", 36, UIColor.whiteColor);

    UIColor *accent = SGRAccentColor() ?: UIColor.systemGreenColor;
    updateSymbolButton(_repeatBtn, @"repeat.1", 18, xt.repeatOne ? accent : [UIColor colorWithWhite:1 alpha:0.6]);
    BOOL autoplay = SGFlag(SGKeyYouTubeAutoplay, YES);
    updateSymbolButton(_radioBtn, @"infinity", 18, autoplay ? accent : [UIColor colorWithWhite:1 alpha:0.6]);
    updateSymbolButton(_footerLyricsBtn, (_displayMode == SGRYTPlayerDisplayLyrics) ? @"quote.bubble.fill" : @"quote.bubble",
                       19, (_displayMode == SGRYTPlayerDisplayLyrics) ? accent : UIColor.whiteColor);

    NSUInteger qCount = xt.userQueue.count;
    _queueBadge.hidden = (qCount == 0);
    if (qCount > 0) _queueBadge.text = [NSString stringWithFormat:@"%lu", (unsigned long)MIN(qCount, 99)];

    BOOL wantShrink = paused && !SGRReduceMotion();
    if (wantShrink != _coverPausedScale) {
        _coverPausedScale = wantShrink;
        CGAffineTransform t = wantShrink ? CGAffineTransformMakeScale(0.86, 0.86) : CGAffineTransformIdentity;
        SGRAnimate(SGRMotionLayout, ^{
            self->_coverArtwork.transform = t;
            SGRShadowPlateIn(self->_coverContainer, kPlayerGlassKey).transform = t;
        }, nil);
    }
    [self tick];
    [self.view setNeedsLayout];
}

- (void)tick {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    if (!xt.active) return;
    double dur = [xt durationSeconds];
    double pos = [xt currentTimeSeconds];
    if (!_draggingScrubber) {
        _scrubber.maximumValue = MAX(1.0, (float)dur);
        _scrubber.value = (float)MIN(dur, MAX(0.0, pos));
        _elapsedLabel.text = ytFormatMMSS(pos);
        _remainingLabel.text = [@"-" stringByAppendingString:ytFormatMMSS(MAX(0.0, dur - pos))];
    }
    if (_displayMode == SGRYTPlayerDisplayLyrics && _lyricLines.count) {
        NSInteger ms = (NSInteger)llround(pos * 1000.0);
        NSInteger activeIdx = SGKaraokeLeadLine(_lyricLines, ms);
        if (activeIdx != _activeLyricRow) {
            _activeLyricRow = activeIdx;
            [_lyricsTable reloadData];
            if (activeIdx >= 0 && activeIdx < (NSInteger)_lyricLines.count) {
                [_lyricsTable scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:activeIdx inSection:0]
                                    atScrollPosition:UITableViewScrollPositionMiddle
                                            animated:YES];
            }
        }
    }
}

#pragma mark - Independent Lyrics Waterfall (LRCLIB / NetEase / KuGou / QQMusic / Genius)

- (void)loadLyricsIfNeeded {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    NSString *vid = xt.currentTrack.videoID;
    if (!vid.length || ([_lyricsLoadedVID isEqualToString:vid] && (_lyricLines.count || _plainLyricLines.count || _lyricsLoading))) return;

    _lyricsLoadedVID = [vid copy];
    _lyricLines = nil;
    _plainLyricLines = nil;
    _lyricProvider = nil;
    _activeLyricRow = -1;
    _lyricsLoading = YES;
    _lyricsStatusLabel.text = @"Searching lyrics…";
    _lyricsStatusLabel.hidden = NO;
    [_lyricsTable reloadData];

    NSString *cleanTitle = SGYouTubeCleanQueryTitle(xt.currentTrack.title ?: @"");
    NSString *artist = xt.currentTrack.channelName ?: @"";
    NSInteger sec = (NSInteger)llround([xt durationSeconds]);

    SGLyricsQuery *q = [SGLyricsQuery new];
    q.trackID = [@"yt_" stringByAppendingString:vid];
    q.title = cleanTitle.length ? cleanTitle : (xt.currentTrack.title ?: @"");
    q.artist = artist;
    q.seconds = sec;

    NSMutableArray<SGLyricsProvider *> *providers = [NSMutableArray array];
    NSArray<NSString *> *order = SGLyricsOrder();
    for (NSString *k in order) {
        SGLyricsProvider *p = SGLyricsProviderFor(k);
        if (p && p.needsName && p.ask) [providers addObject:p];
    }
    SGLyricsProvider *genius = SGLyricsProviderFor(@"genius");
    if (genius && ![providers containsObject:genius] && genius.ask) [providers addObject:genius];

    [self askProviders:providers index:0 query:q videoID:vid bestResult:nil];
}

- (void)askProviders:(NSArray<SGLyricsProvider *> *)providers index:(NSUInteger)idx
               query:(SGLyricsQuery *)q videoID:(NSString *)vid bestResult:(SGLyricsResult *)best {
    if (![vid isEqualToString:_lyricsLoadedVID]) return;
    if (idx >= providers.count || (best && best.synced)) {
        _lyricsLoading = NO;
        if (best.karaokeLines.count) {
            _lyricLines = best.karaokeLines;
            _lyricProvider = best.provider;
            _lyricsStatusLabel.hidden = YES;
        } else if (best.texts.count) {
            _plainLyricLines = best.texts;
            _lyricProvider = best.provider;
            _lyricsStatusLabel.hidden = YES;
        } else {
            _lyricsStatusLabel.text = @"No lyrics found for this YouTube video.";
            _lyricsStatusLabel.hidden = NO;
        }
        [_lyricsTable reloadData];
        return;
    }

    SGLyricsProvider *p = providers[idx];
    __weak SGRYouTubePlayerController *weakSelf = self;
    p.ask(q, ^(SGLyricsResult *res) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGRYouTubePlayerController *sc = weakSelf;
            if (!sc || ![vid isEqualToString:sc->_lyricsLoadedVID]) return;
            SGLyricsResult *nextBest = best;
            if (res && (res.karaokeLines.count || res.texts.count)) {
                if (!nextBest || (res.wordTimed && !nextBest.wordTimed) || (res.synced && !nextBest.synced)) {
                    nextBest = res;
                }
            }
            [sc askProviders:providers index:idx + 1 query:q videoID:vid bestResult:nextBest];
        });
    });
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _lyricLines.count ? _lyricLines.count : _plainLyricLines.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    SGRYTLyricsRowCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ytLyric"];
    if (!cell) {
        cell = [[SGRYTLyricsRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ytLyric"];
        cell.backgroundColor = UIColor.clearColor;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.numberOfLines = 0;
    }
    if (_lyricLines.count) {
        SGKaraokeLine *line = _lyricLines[indexPath.row];
        BOOL active = (indexPath.row == _activeLyricRow);
        cell.textLabel.text = SGKaraokeLineText(line) ?: @"♪";
        cell.textLabel.font = [UIFont systemFontOfSize:(active ? 22 : 19) weight:(active ? UIFontWeightBold : UIFontWeightSemibold)];
        cell.textLabel.textColor = active ? UIColor.whiteColor : [UIColor colorWithWhite:1 alpha:0.42];
    } else {
        cell.textLabel.text = _plainLyricLines[indexPath.row];
        cell.textLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
        cell.textLabel.textColor = [UIColor colorWithWhite:1 alpha:0.86];
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_lyricLines.count && indexPath.row < (NSInteger)_lyricLines.count) {
        SGKaraokeLine *line = _lyricLines[indexPath.row];
        if (line.start > 0 || line.timing != SGKaraokeTimingNone) {
            [[SGYouTubeTransport shared] seekToSeconds:(double)line.start / 1000.0];
        }
    }
}

#pragma mark - Button Actions

- (void)playTapped { [[SGYouTubeTransport shared] togglePlayPause]; }
- (void)prevTapped { [[SGYouTubeTransport shared] skipPrevious]; }
- (void)nextTapped { [[SGYouTubeTransport shared] skipNext]; }
- (void)repeatTapped { [[SGYouTubeTransport shared] toggleRepeatOne]; }
- (void)radioTapped {
    BOOL next = !SGFlag(SGKeyYouTubeAutoplay, YES);
    [NSUserDefaults.standardUserDefaults setBool:next forKey:SGKeyYouTubeAutoplay];
    SGPrefsChanged();
    [self syncUI];
}
- (void)lyricsTapped {
    [self setDisplayMode:(_displayMode == SGRYTPlayerDisplayLyrics ? SGRYTPlayerDisplayVideo : SGRYTPlayerDisplayLyrics) animated:YES];
}
- (void)fullscreenTapped { SGRShowLandscapeMV(YES); }
- (void)queueTapped { SGRPresentYouTubeQueueSheet(self); }

- (void)scrubberDown { _draggingScrubber = YES; }
- (void)scrubberChanged {
    double pos = _scrubber.value;
    double dur = _scrubber.maximumValue;
    _elapsedLabel.text = ytFormatMMSS(pos);
    _remainingLabel.text = [@"-" stringByAppendingString:ytFormatMMSS(MAX(0.0, dur - pos))];
}
- (void)scrubberUp {
    _draggingScrubber = NO;
    [[SGYouTubeTransport shared] seekToSeconds:_scrubber.value];
}

#pragma mark - Layout

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    _sheet.frame = b;
    _field.frame = b;

    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat w = b.size.width;
    CGFloat topY = MAX(safe.top, 44.0) + 4;

    _closeBtn.center = CGPointMake(20 + SGRGlassCircleSize * 0.5, topY + SGRGlassCircleSize * 0.5);
    _moreBtn.center = CGPointMake(w - 20 - SGRGlassCircleSize * 0.5, topY + SGRGlassCircleSize * 0.5);
    _headerBadge.frame = CGRectMake(80, topY + 12, MAX(40, w - 160), 20);
    SGRGlassInside(_closeBtn, kPlayerGlassKey, SGRGlassCircleSize);
    SGRGlassInside(_moreBtn, kPlayerGlassKey, SGRGlassCircleSize);

    CGFloat footY = b.size.height - MAX(safe.bottom, 20.0) - 36;
    CGFloat fGap = MAX(40, (w - 160) * 0.5);
    _footerLyricsBtn.frame = CGRectMake(floor(w * 0.5 - fGap - 22), footY, 44, 34);
    _footerFullscreenBtn.frame = CGRectMake(floor(w * 0.5 - 22), footY, 44, 34);
    _footerQueueBtn.frame = CGRectMake(floor(w * 0.5 + fGap - 22), footY, 44, 34);
    _queueBadge.frame = CGRectMake(25, 1, 16, 14);

    CGFloat transportY = footY - 66;
    _playBtn.frame = CGRectMake(floor(w * 0.5 - 32), transportY - 4, 64, 56);
    _prevBtn.frame = CGRectMake(floor(w * 0.5 - 114), transportY + 4, 48, 40);
    _nextBtn.frame = CGRectMake(floor(w * 0.5 + 66), transportY + 4, 48, 40);
    _repeatBtn.frame = CGRectMake(20, transportY + 6, 36, 36);
    _radioBtn.frame = CGRectMake(w - 56, transportY + 6, 36, 36);

    CGFloat scrubY = transportY - 46;
    _scrubber.frame = CGRectMake(24, scrubY, w - 48, 28);
    _elapsedLabel.frame = CGRectMake(24, scrubY + 24, 64, 16);
    _remainingLabel.frame = CGRectMake(w - 88, scrubY + 24, 64, 16);

    CGFloat infoY = scrubY - 56;
    _titleLabel.frame = CGRectMake(24, infoY, w - 48, 26);
    _artistLabel.frame = CGRectMake(24, infoY + 27, w - 48, 20);

    CGFloat stageTop = topY + SGRGlassCircleSize + 10;
    CGFloat stageH = MAX(140, infoY - stageTop - 12);
    CGRect stageRect = CGRectMake(SGRSideMargin, stageTop, w - 2 * SGRSideMargin, stageH);

    _videoSurface.bounds = CGRectMake(0, 0, w - 48.0, stageH);
    _videoSurface.center = CGPointMake(w * 0.5, stageTop + stageH * 0.5);

    _coverContainer.frame = stageRect;
    CGFloat coverSide = MIN(w - 64, stageH - 16);
    _coverArtwork.bounds = CGRectMake(0, 0, coverSide, coverSide);
    _coverArtwork.center = CGPointMake(stageRect.size.width * 0.5, stageRect.size.height * 0.5);
    SGRShadowPlate *plate = SGRShadowPlateIn(_coverContainer, kPlayerGlassKey);
    plate.bounds = _coverArtwork.bounds;
    plate.center = _coverArtwork.center;
    _switchVideoPill.center = CGPointMake(CGRectGetMaxX(_coverArtwork.frame) - _switchVideoPill.bounds.size.width * 0.5 - 12,
                                          CGRectGetMaxY(_coverArtwork.frame) - _switchVideoPill.bounds.size.height * 0.5 - 12);
    SGRGlassCapsuleInside(_switchVideoPill, kPlayerGlassKey, _switchVideoPill.bounds.size, NO);

    _lyricsContainer.frame = stageRect;
    _lyricsMiniThumb.frame = CGRectMake(8, 4, 54, 54);
    CGFloat pillW = _lyricsBackPill.bounds.size.width;
    _lyricsBackPill.center = CGPointMake(stageRect.size.width - pillW * 0.5 - 8, 31);
    SGRGlassCapsuleInside(_lyricsBackPill, kPlayerGlassKey, _lyricsBackPill.bounds.size, NO);
    _lyricsTrackTitle.frame = CGRectMake(74, 8, MAX(40, CGRectGetMinX(_lyricsBackPill.frame) - 82), 46);
    _lyricsTable.frame = CGRectMake(0, 68, stageRect.size.width, MAX(60, stageRect.size.height - 68));
    _lyricsStatusLabel.frame = CGRectInset(_lyricsTable.frame, 20, 40);
}

@end

void SGRPresentYouTubeFullPlayer(void) {
    if (![SGYouTubeTransport shared].active) return;
    if (sg_fullPlayer && sg_fullPlayer.presentingViewController) return;
    UIViewController *top = SGTopController();
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top) return;

    SGRYouTubePlayerController *vc = [SGRYouTubePlayerController new];
    sg_fullPlayer = vc;
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    SGPresentDark(vc);
    [top presentViewController:vc animated:YES completion:nil];
}

#pragma mark - Now Playing Bar Hook + Floating Fallback Card

static __weak UIViewController *sg_npbContainer;
static SGRYouTubeBarCard *sg_floatingBarCard;

static SGRYouTubeBarCard *barCardIn(UIView *host) {
    SGRYouTubeBarCard *card = objc_getAssociatedObject(host, kBarCardKey);
    if (!card) {
        card = [[SGRYouTubeBarCard alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(host, kBarCardKey, card, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return card;
}

static void syncYouTubeMiniBar(void) {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    BOOL ytActive = xt.active;
    UIViewController *container = sg_npbContainer;
    UIView *containerView = container.viewIfLoaded;
    UIView *barChildView = container.childViewControllers.firstObject.viewIfLoaded;

    if (!ytActive) {
        if (barChildView) {
            barChildView.alpha = 1;
            barChildView.userInteractionEnabled = YES;
        }
        if (containerView) {
            SGRYouTubeBarCard *card = objc_getAssociatedObject(containerView, kBarCardKey);
            card.hidden = YES;
        }
        sg_floatingBarCard.hidden = YES;
        return;
    }

    CGFloat radius = 24;
    CGRect cardRect = containerView.window ? SGRNowPlayingCardFrameIn(containerView, &radius) : CGRectNull;
    if (!CGRectIsNull(cardRect) && cardRect.size.width > 80 && cardRect.size.height > 30) {
        sg_floatingBarCard.hidden = YES;
        if (barChildView) {
            barChildView.alpha = 0;
            barChildView.userInteractionEnabled = NO;
        }
        SGRYouTubeBarCard *card = barCardIn(containerView);
        card.layer.cornerRadius = radius;
        if (card.superview != containerView) [containerView addSubview:card];
        [containerView bringSubviewToFront:card];
        if (!CGRectEqualToRect(card.frame, cardRect)) card.frame = cardRect;
        card.hidden = NO;
        [card syncWithTransport];
        return;
    }

    // Fallback when Spotify has never loaded a session track so NowPlayingBarContainer is not mounted.
    UIWindow *keyWin = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (!w.hidden && w.windowLevel == UIWindowLevelNormal && w.bounds.size.height > w.bounds.size.width) {
                keyWin = w;
                break;
            }
        }
    }
    UIView *rootView = keyWin.rootViewController.view;
    if (!rootView) return;
    if (!sg_floatingBarCard) {
        sg_floatingBarCard = [[SGRYouTubeBarCard alloc] initWithFrame:CGRectZero];
    }
    UIEdgeInsets safe = rootView.safeAreaInsets;
    CGRect floatFrame = CGRectMake(21, rootView.bounds.size.height - MAX(safe.bottom, 20) - 62,
                                   MAX(180, rootView.bounds.size.width - 42), 56);
    if (sg_floatingBarCard.superview != rootView) [rootView addSubview:sg_floatingBarCard];
    [rootView bringSubviewToFront:sg_floatingBarCard];
    if (!CGRectEqualToRect(sg_floatingBarCard.frame, floatFrame)) sg_floatingBarCard.frame = floatFrame;
    sg_floatingBarCard.hidden = NO;
    SGRGlassFloatingCard(sg_floatingBarCard, kBarGlassKey, kBarFilmKey, 24);
    [sg_floatingBarCard syncWithTransport];
}

%hook _TtC18NowPlaying_BarImpl36NowPlayingBarContainerViewController
- (void)viewDidLayoutSubviews {
    %orig;
    sg_npbContainer = (UIViewController *)self;
    syncYouTubeMiniBar();
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubeTransportStateDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ syncYouTubeMiniBar(); });
    }];
    SGRequireClasses(@[@"_TtC18NowPlaying_BarImpl36NowPlayingBarContainerViewController"]);
}
