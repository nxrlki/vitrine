// Liquid Glass inline 16:9 Music Video card and dedicated landscape fullscreen MV controller.
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Player/Player.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/YouTube/SGYouTube.h"
#import "SGRYouTubeMV.h"

static const CGFloat kControlHideDelay = 3.5;
static const CGFloat kPillHeight = 32.0;
static const CGFloat kCircleSide = 34.0;

static const void *kMVGlassKey = &kMVGlassKey;
static const void *kMVShadowKey = &kMVShadowKey;

static UIImageView *makePosterView(void) {
    UIImageView *iv = [UIImageView new];
    iv.contentMode = UIViewContentModeScaleAspectFill;
    iv.clipsToBounds = YES;
    iv.backgroundColor = UIColor.blackColor;
    return iv;
}

static void applyThumbnailToImageView(UIImageView *iv, NSURL *url, NSString *videoID) {
    if (!url || !videoID.length) {
        iv.image = nil;
        return;
    }
    objc_setAssociatedObject(iv, @selector(setImage:), videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
    __weak UIImageView *weakIV = iv;
    NSURLSessionDataTask *task = [NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!data.length) return;
        UIImage *img = [UIImage imageWithData:data];
        if (!img) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIImageView *strongIV = weakIV;
            if (!strongIV) return;
            NSString *expectedID = objc_getAssociatedObject(strongIV, @selector(setImage:));
            if ([expectedID isEqualToString:videoID]) strongIV.image = img;
        });
    }];
    [task resume];
}

static UIButtonConfiguration *pillButtonConfig(NSString *title, NSString *symbolName, BOOL withChevron) {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.baseForegroundColor = UIColor.whiteColor;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(0, 12, 0, 12);
    cfg.imagePadding = 6.0;
    cfg.titleLineBreakMode = NSLineBreakByTruncatingTail;
    cfg.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold];
    if (symbolName.length) {
        cfg.image = [UIImage systemImageNamed:symbolName];
    }
    NSString *fullTitle = title ?: @"";
    if (withChevron && fullTitle.length) fullTitle = [fullTitle stringByAppendingString:@" ▾"];
    cfg.title = fullTitle;
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *incoming) {
        NSMutableDictionary *attrs = [incoming mutableCopy];
        attrs[NSFontAttributeName] = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
        return attrs;
    };
    return cfg;
}

static UIButton *makeGlassPillButton(NSString *title, NSString *symbolName, BOOL prominent, BOOL withChevron) {
    UIButton *btn = [UIButton buttonWithConfiguration:pillButtonConfig(title, symbolName, withChevron) primaryAction:nil];
    btn.clipsToBounds = NO;
    [btn sizeToFit];
    CGSize sz = CGSizeMake(MAX(kPillHeight, ceil(btn.bounds.size.width) + 4), kPillHeight);
    btn.bounds = CGRectMake(0, 0, sz.width, sz.height);
    SGRGlassCapsuleInside(btn, kMVGlassKey, sz, prominent);
    return btn;
}

static void updateGlassPillButton(UIButton *btn, NSString *title, NSString *symbolName, BOOL prominent, BOOL withChevron) {
    btn.configuration = pillButtonConfig(title, symbolName, withChevron);
    [btn sizeToFit];
    CGSize sz = CGSizeMake(MAX(kPillHeight, ceil(btn.bounds.size.width) + 4), kPillHeight);
    btn.bounds = CGRectMake(0, 0, sz.width, sz.height);
    SGRGlassCapsuleInside(btn, kMVGlassKey, sz, prominent);
}

static UIButton *makeGlassCircleButton(NSString *symbolName, NSString *label) {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.bounds = CGRectMake(0, 0, kCircleSide, kCircleSide);
    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold];
    [btn setImage:[UIImage systemImageNamed:symbolName withConfiguration:symCfg] forState:UIControlStateNormal];
    btn.tintColor = UIColor.whiteColor;
    btn.accessibilityLabel = label;
    SGRGlassInside(btn, kMVGlassKey, kCircleSide);
    return btn;
}

static UIMenu *buildQualityMenu(SGMVSyncController *sync) {
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    NSArray<NSNumber *> *heights = sync.availableHeights.count ? sync.availableHeights : @[@480, @720, @1080];
    for (NSNumber *h in heights) {
        NSInteger height = h.integerValue;
        NSString *title = [NSString stringWithFormat:@"%ldp", (long)height];
        UIAction *act = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *action) {
            [sync selectHeight:height];
        }];
        if (sync.activeHeight == height) act.state = UIMenuElementStateOn;
        [actions addObject:act];
    }
    return [UIMenu menuWithTitle:@"Video Quality" children:actions];
}

static UIMenu *buildNudgeMenu(SGMVSyncController *sync) {
    NSString *subtitle = [sync syncStatusText];
    NSArray<NSArray *> *steps = @[
        @[@(-0.5), @"-0.5s (Video earlier)", @"backward"],
        @[@(-0.1), @"-0.1s", @"gobackward.minus"],
        @[@(0.1),  @"+0.1s", @"goforward.plus"],
        @[@(0.5),  @"+0.5s (Video later)", @"forward"],
    ];
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    for (NSArray *step in steps) {
        double delta = [step[0] doubleValue];
        [actions addObject:[UIAction actionWithTitle:step[1]
                                               image:[UIImage systemImageNamed:step[2]]
                                          identifier:nil
                                             handler:^(UIAction *action) {
            [sync adjustManualNudge:delta];
        }]];
    }
    [actions addObject:[UIAction actionWithTitle:@"Reset Manual Sync"
                                           image:[UIImage systemImageNamed:@"arrow.counterclockwise"]
                                      identifier:nil
                                         handler:^(UIAction *action) {
        [sync resetManualNudge];
    }]];
    return [UIMenu menuWithTitle:subtitle children:actions];
}

static NSString *formatMMSS(double seconds) {
    if (!isfinite(seconds) || seconds < 0) seconds = 0;
    NSInteger total = (NSInteger)llround(seconds);
    NSInteger m = total / 60;
    NSInteger s = total % 60;
    return [NSString stringWithFormat:@"%ld:%02ld", (long)m, (long)s];
}

#pragma mark - Inline Card Surface

@implementation SGRVideoSurfaceView {
    UIView *_card;
    UIImageView *_poster;
    AVPlayerLayer *_playerLayer;
    CAGradientLayer *_topScrim;
    CAGradientLayer *_bottomScrim;
    UIActivityIndicatorView *_spinner;
    UILabel *_errorLabel;

    UIView *_controlsOverlay;
    UIButton *_closeBtn;
    UIButton *_qualityBtn;
    UIButton *_pickerBtn;
    UIButton *_audioBtn;
    UIButton *_nudgeBtn;
    UIButton *_fullscreenBtn;
    UILabel *_syncLabel;

    NSTimer *_hideTimer;
    BOOL _controlsVisible;
    NSString *_loadedVideoID;
    BOOL _readyToDisplayObserved;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.clipsToBounds = NO;

    SGRShadowPlate *shadow = SGRShadowPlateIn(self, kMVShadowKey);
    shadow.cornerRadius = SGRRadiusArtwork;

    _card = [UIView new];
    _card.backgroundColor = UIColor.blackColor;
    _card.layer.cornerRadius = SGRRadiusArtwork;
    _card.layer.cornerCurve = kCACornerCurveContinuous;
    _card.clipsToBounds = YES;
    [self addSubview:_card];

    _poster = makePosterView();
    [_card addSubview:_poster];

    _playerLayer = [AVPlayerLayer playerLayerWithPlayer:nil];
    _playerLayer.videoGravity = AVLayerVideoGravityResizeAspect;
    [_card.layer addSublayer:_playerLayer];

    _topScrim = [CAGradientLayer layer];
    _topScrim.colors = @[(id)[UIColor colorWithWhite:0 alpha:0.55].CGColor, (id)UIColor.clearColor.CGColor];
    [_card.layer addSublayer:_topScrim];

    _bottomScrim = [CAGradientLayer layer];
    _bottomScrim.colors = @[(id)UIColor.clearColor.CGColor, (id)[UIColor colorWithWhite:0 alpha:0.65].CGColor];
    [_card.layer addSublayer:_bottomScrim];

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    _spinner.color = UIColor.whiteColor;
    _spinner.hidesWhenStopped = YES;
    [_card addSubview:_spinner];

    _errorLabel = [UILabel new];
    _errorLabel.textColor = [UIColor colorWithWhite:1 alpha:0.88];
    _errorLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    _errorLabel.textAlignment = NSTextAlignmentCenter;
    _errorLabel.numberOfLines = 3;
    _errorLabel.hidden = YES;
    [_card addSubview:_errorLabel];

    _controlsOverlay = [UIView new];
    [_card addSubview:_controlsOverlay];

    _closeBtn = makeGlassPillButton(@"Canvas", @"photo.on.rectangle", NO, NO);
    [_closeBtn addTarget:self action:@selector(handleClose) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_closeBtn];

    _qualityBtn = makeGlassPillButton(@"1080p", nil, NO, YES);
    _qualityBtn.showsMenuAsPrimaryAction = YES;
    [_controlsOverlay addSubview:_qualityBtn];

    _pickerBtn = makeGlassCircleButton(@"arrow.triangle.2.circlepath", @"Choose Music Video");
    [_pickerBtn addTarget:self action:@selector(handlePicker) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_pickerBtn];

    _fullscreenBtn = makeGlassCircleButton(@"arrow.up.left.and.arrow.down.right", @"Fullscreen Video");
    [_fullscreenBtn addTarget:self action:@selector(handleFullscreen) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_fullscreenBtn];

    _audioBtn = makeGlassPillButton(@"Track Audio", @"waveform", NO, NO);
    [_audioBtn addTarget:self action:@selector(handleAudioToggle) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_audioBtn];

    _nudgeBtn = makeGlassCircleButton(@"timer", @"Adjust Video Sync");
    _nudgeBtn.showsMenuAsPrimaryAction = YES;
    [_controlsOverlay addSubview:_nudgeBtn];

    _syncLabel = [UILabel new];
    _syncLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    _syncLabel.textColor = [UIColor colorWithWhite:1 alpha:0.78];
    _syncLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_controlsOverlay addSubview:_syncLabel];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleSurfaceTap)];
    [_card addGestureRecognizer:tap];

    _controlsVisible = YES;
    [self restartHideTimer];
    [self refreshState];
    return self;
}

- (void)dealloc {
    [_hideTimer invalidate];
    if (_readyToDisplayObserved) {
        [_playerLayer removeObserver:self forKeyPath:@"readyForDisplay"];
        _readyToDisplayObserved = NO;
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (object == _playerLayer && [keyPath isEqualToString:@"readyForDisplay"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_poster.alpha = self->_playerLayer.readyForDisplay ? 0.0 : 1.0;
        });
    } else {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    }
}

- (void)handleSurfaceTap {
    [self setControlsShown:!_controlsVisible animated:YES];
}

- (void)setControlsShown:(BOOL)shown animated:(BOOL)animated {
    _controlsVisible = shown;
    [_hideTimer invalidate];
    _hideTimer = nil;
    void (^apply)(void) = ^{
        self->_controlsOverlay.alpha = shown ? 1.0 : 0.0;
        self->_controlsOverlay.userInteractionEnabled = shown;
        self->_topScrim.opacity = shown ? 1.0f : 0.0f;
        self->_bottomScrim.opacity = shown ? 1.0f : 0.0f;
    };
    if (animated) SGRAnimate(shown ? SGRMotionRespond : SGRMotionFade, apply, nil);
    else apply();
    if (shown) [self restartHideTimer];
}

- (void)restartHideTimer {
    [_hideTimer invalidate];
    _hideTimer = nil;
    SGMVSyncController *sync = [SGMVSyncController shared];
    if (!sync.active || sync.loading || sync.lastError.length || [sync isPaused]) return;
    __weak SGRVideoSurfaceView *weakSelf = self;
    _hideTimer = [NSTimer scheduledTimerWithTimeInterval:kControlHideDelay repeats:NO block:^(NSTimer *timer) {
        [weakSelf setControlsShown:NO animated:YES];
    }];
}

- (void)handleClose {
    if (self.onClose) self.onClose();
}

- (void)handlePicker {
    [self restartHideTimer];
    if (self.onOpenPicker) self.onOpenPicker(_pickerBtn);
    else SGRYouTubePresentVideoPicker(_pickerBtn);
}

- (void)handleFullscreen {
    [self restartHideTimer];
    SGRShowLandscapeMV(YES);
}

- (void)handleAudioToggle {
    [self restartHideTimer];
    SGMVSyncController *sync = [SGMVSyncController shared];
    SGYouTubeMVAudioMode next = (sync.audioMode == SGYouTubeMVAudioTrack) ? SGYouTubeMVAudioVideo : SGYouTubeMVAudioTrack;
    [sync setAudioMode:next];
}

- (void)refreshState {
    SGMVSyncController *sync = [SGMVSyncController shared];
    AVPlayer *targetPlayer = SGRLandscapeMVShowing() ? nil : sync.videoPlayer;
    if (_playerLayer.player != targetPlayer) {
        if (!_readyToDisplayObserved) {
            [_playerLayer addObserver:self forKeyPath:@"readyForDisplay" options:NSKeyValueObservingOptionNew context:nil];
            _readyToDisplayObserved = YES;
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _playerLayer.player = targetPlayer;
        [CATransaction commit];
    }
    _poster.alpha = (_playerLayer.readyForDisplay && targetPlayer != nil) ? 0.0 : 1.0;

    SGYouTubeMatch *match = sync.activeMatch ?: sync.currentTrackMatch;
    if (match && ![_loadedVideoID isEqualToString:match.videoID]) {
        _loadedVideoID = match.videoID;
        applyThumbnailToImageView(_poster, match.thumbnailURL, match.videoID);
    }

    if (sync.loading) {
        [_spinner startAnimating];
    } else {
        [_spinner stopAnimating];
    }

    if (sync.lastError.length && !sync.loading) {
        _errorLabel.text = [NSString stringWithFormat:@"Video unavailable\n%@", sync.lastError];
        _errorLabel.hidden = NO;
    } else {
        _errorLabel.hidden = YES;
    }

    NSString *qLabel = sync.activeHeight > 0 ? [NSString stringWithFormat:@"%ldp", (long)sync.activeHeight] : @"Auto";
    updateGlassPillButton(_qualityBtn, qLabel, nil, NO, YES);
    _qualityBtn.menu = buildQualityMenu(sync);

    BOOL isVideoAudio = (sync.audioMode == SGYouTubeMVAudioVideo);
    updateGlassPillButton(_audioBtn, isVideoAudio ? @"Video Audio" : @"Track Audio",
                          isVideoAudio ? @"speaker.wave.2.fill" : @"waveform", isVideoAudio, NO);
    _nudgeBtn.menu = buildNudgeMenu(sync);
    _syncLabel.text = [sync syncStatusText];

    [self setNeedsLayout];
    if (sync.loading || sync.lastError.length) {
        [self setControlsShown:YES animated:NO];
    } else if (_controlsVisible) {
        [self restartHideTimer];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    if (CGRectIsEmpty(bounds)) return;

    SGMVSyncController *sync = [SGMVSyncController shared];
    double aspect = sync.videoAspectRatio;
    if (aspect < 1.0 || aspect > 2.4) aspect = 16.0 / 9.0;

    CGFloat w = bounds.size.width;
    CGFloat h = MIN(bounds.size.height, floor(w / aspect));
    if (h < 140) h = MIN(bounds.size.height, floor(w * 9.0 / 16.0));
    CGRect cardRect = CGRectMake(0, floor((bounds.size.height - h) * 0.5), w, h);

    _card.frame = cardRect;
    SGRShadowPlate *shadow = SGRShadowPlateIn(self, kMVShadowKey);
    shadow.frame = cardRect;

    _poster.frame = _card.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _playerLayer.frame = _card.bounds;
    _topScrim.frame = CGRectMake(0, 0, cardRect.size.width, 64);
    _bottomScrim.frame = CGRectMake(0, MAX(0, cardRect.size.height - 68), cardRect.size.width, 68);
    [CATransaction commit];

    _spinner.center = CGPointMake(cardRect.size.width * 0.5, cardRect.size.height * 0.5);
    _errorLabel.frame = CGRectInset(_card.bounds, 20, 48);
    _controlsOverlay.frame = _card.bounds;

    CGFloat pad = 12.0;
    CGFloat gap = 8.0;
    _closeBtn.frame = CGRectMake(pad, pad, _closeBtn.bounds.size.width, kPillHeight);

    CGFloat topRight = cardRect.size.width - pad;
    _fullscreenBtn.frame = CGRectMake(topRight - kCircleSide, pad + (kPillHeight - kCircleSide) * 0.5, kCircleSide, kCircleSide);
    topRight = CGRectGetMinX(_fullscreenBtn.frame) - gap;

    _pickerBtn.frame = CGRectMake(topRight - kCircleSide, pad + (kPillHeight - kCircleSide) * 0.5, kCircleSide, kCircleSide);
    topRight = CGRectGetMinX(_pickerBtn.frame) - gap;

    CGFloat qW = MIN(_qualityBtn.bounds.size.width, MAX(60, topRight - CGRectGetMaxX(_closeBtn.frame) - gap));
    _qualityBtn.frame = CGRectMake(topRight - qW, pad, qW, kPillHeight);

    CGFloat bottomY = cardRect.size.height - pad - kPillHeight;
    _audioBtn.frame = CGRectMake(pad, bottomY, _audioBtn.bounds.size.width, kPillHeight);
    _nudgeBtn.frame = CGRectMake(cardRect.size.width - pad - kCircleSide,
                                 bottomY + (kPillHeight - kCircleSide) * 0.5, kCircleSide, kCircleSide);

    CGFloat labelLeft = CGRectGetMaxX(_audioBtn.frame) + 10;
    CGFloat labelRight = CGRectGetMinX(_nudgeBtn.frame) - 8;
    _syncLabel.frame = CGRectMake(labelLeft, bottomY, MAX(0, labelRight - labelLeft), kPillHeight);
}

@end

#pragma mark - Dedicated Fullscreen Landscape Window Controller

static UIWindow *sg_mvWindow;
static BOOL sg_mvLandscapeShut;

@interface SGRLandscapeMVController : UIViewController
@end

@implementation SGRLandscapeMVController {
    UIImageView *_poster;
    AVPlayerLayer *_playerLayer;
    CAGradientLayer *_topScrim;
    CAGradientLayer *_bottomScrim;
    UIView *_controlsOverlay;

    UIButton *_closeBtn;
    UILabel *_titleLabel;
    UILabel *_artistLabel;
    UIButton *_qualityBtn;
    UIButton *_audioBtn;
    UIButton *_nudgeBtn;
    UIButton *_pickerBtn;

    UIButton *_prevBtn;
    UIButton *_playBtn;
    UIButton *_nextBtn;

    UISlider *_scrubber;
    UILabel *_elapsedLabel;
    UILabel *_remainingLabel;

    NSTimer *_hideTimer;
    NSTimer *_tickTimer;
    BOOL _controlsVisible;
    BOOL _draggingScrubber;
    BOOL _aspectFill;
    NSString *_loadedVideoID;
    id _stateObserver;
    id _matchObserver;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return sg_mvWindow.rootViewController == self ? UIInterfaceOrientationMaskLandscape : UIInterfaceOrientationMaskPortrait;
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    return YES;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = UIColor.blackColor;

    _poster = makePosterView();
    _poster.contentMode = UIViewContentModeScaleAspectFit;
    [self.view addSubview:_poster];

    _playerLayer = [AVPlayerLayer playerLayerWithPlayer:nil];
    _playerLayer.videoGravity = AVLayerVideoGravityResizeAspect;
    [self.view.layer addSublayer:_playerLayer];

    _topScrim = [CAGradientLayer layer];
    _topScrim.colors = @[(id)[UIColor colorWithWhite:0 alpha:0.65].CGColor, (id)UIColor.clearColor.CGColor];
    [self.view.layer addSublayer:_topScrim];

    _bottomScrim = [CAGradientLayer layer];
    _bottomScrim.colors = @[(id)UIColor.clearColor.CGColor, (id)[UIColor colorWithWhite:0 alpha:0.75].CGColor];
    [self.view.layer addSublayer:_bottomScrim];

    _controlsOverlay = [UIView new];
    [self.view addSubview:_controlsOverlay];

    _closeBtn = makeGlassCircleButton(@"arrow.down.right.and.arrow.up.left", @"Exit Fullscreen");
    [_closeBtn addTarget:self action:@selector(handleClose) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_closeBtn];

    _titleLabel = [UILabel new];
    _titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    _titleLabel.textColor = UIColor.whiteColor;
    [_controlsOverlay addSubview:_titleLabel];

    _artistLabel = [UILabel new];
    _artistLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    _artistLabel.textColor = [UIColor colorWithWhite:1 alpha:0.72];
    [_controlsOverlay addSubview:_artistLabel];

    _qualityBtn = makeGlassPillButton(@"1080p", nil, NO, YES);
    _qualityBtn.showsMenuAsPrimaryAction = YES;
    [_controlsOverlay addSubview:_qualityBtn];

    _audioBtn = makeGlassPillButton(@"Track Audio", @"waveform", NO, NO);
    [_audioBtn addTarget:self action:@selector(handleAudioToggle) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_audioBtn];

    _nudgeBtn = makeGlassCircleButton(@"timer", @"Adjust Sync");
    _nudgeBtn.showsMenuAsPrimaryAction = YES;
    [_controlsOverlay addSubview:_nudgeBtn];

    _pickerBtn = makeGlassCircleButton(@"arrow.triangle.2.circlepath", @"Choose Music Video");
    [_pickerBtn addTarget:self action:@selector(handlePicker) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_pickerBtn];

    UIImageSymbolConfiguration *bigCfg = [UIImageSymbolConfiguration configurationWithPointSize:28 weight:UIImageSymbolWeightBold];
    UIImageSymbolConfiguration *skipCfg = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightBold];

    _prevBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_prevBtn setImage:[UIImage systemImageNamed:@"backward.fill" withConfiguration:skipCfg] forState:UIControlStateNormal];
    _prevBtn.tintColor = UIColor.whiteColor;
    [_prevBtn addTarget:self action:@selector(handlePrev) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_prevBtn];

    _playBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_playBtn setImage:[UIImage systemImageNamed:@"pause.fill" withConfiguration:bigCfg] forState:UIControlStateNormal];
    _playBtn.tintColor = UIColor.whiteColor;
    [_playBtn addTarget:self action:@selector(handlePlayPause) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_playBtn];

    _nextBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_nextBtn setImage:[UIImage systemImageNamed:@"forward.fill" withConfiguration:skipCfg] forState:UIControlStateNormal];
    _nextBtn.tintColor = UIColor.whiteColor;
    [_nextBtn addTarget:self action:@selector(handleNext) forControlEvents:UIControlEventTouchUpInside];
    [_controlsOverlay addSubview:_nextBtn];

    _scrubber = [UISlider new];
    _scrubber.minimumTrackTintColor = UIColor.whiteColor;
    _scrubber.maximumTrackTintColor = [UIColor colorWithWhite:1 alpha:0.28];
    [_scrubber addTarget:self action:@selector(scrubberDown) forControlEvents:UIControlEventTouchDown];
    [_scrubber addTarget:self action:@selector(scrubberChanged) forControlEvents:UIControlEventValueChanged];
    [_scrubber addTarget:self action:@selector(scrubberUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [_controlsOverlay addSubview:_scrubber];

    _elapsedLabel = [UILabel new];
    _elapsedLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
    _elapsedLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    [_controlsOverlay addSubview:_elapsedLabel];

    _remainingLabel = [UILabel new];
    _remainingLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
    _remainingLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    _remainingLabel.textAlignment = NSTextAlignmentRight;
    [_controlsOverlay addSubview:_remainingLabel];

    UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap)];
    doubleTap.numberOfTapsRequired = 2;
    [self.view addGestureRecognizer:doubleTap];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap)];
    [tap requireGestureRecognizerToFail:doubleTap];
    [self.view addGestureRecognizer:tap];

    __weak SGRLandscapeMVController *weakSelf = self;
    _stateObserver = [NSNotificationCenter.defaultCenter addObserverForName:SGMVStateDidChangeNotification object:nil queue:nil
                                                                 usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf syncUI]; });
    }];
    _matchObserver = [NSNotificationCenter.defaultCenter addObserverForName:SGMVMatchDidUpdateNotification object:nil queue:nil
                                                                 usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf syncUI]; });
    }];

    _controlsVisible = YES;
    [self syncUI];
    [self startTick];
    [self restartHideTimer];
}

- (void)dealloc {
    [_hideTimer invalidate];
    [_tickTimer invalidate];
    if (_stateObserver) [NSNotificationCenter.defaultCenter removeObserver:_stateObserver];
    if (_matchObserver) [NSNotificationCenter.defaultCenter removeObserver:_matchObserver];
}

- (void)startTick {
    [_tickTimer invalidate];
    __weak SGRLandscapeMVController *weakSelf = self;
    _tickTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        [weakSelf updateTimeline];
    }];
}

- (void)updateTimeline {
    SGMVSyncController *sync = [SGMVSyncController shared];
    double dur = [sync currentDurationSeconds];
    double pos = [sync currentPlaybackTimeSeconds];
    if (!_draggingScrubber) {
        _scrubber.maximumValue = MAX(1.0, (float)dur);
        _scrubber.value = (float)MIN(dur, MAX(0.0, pos));
        _elapsedLabel.text = formatMMSS(pos);
        _remainingLabel.text = [@"-" stringByAppendingString:formatMMSS(MAX(0.0, dur - pos))];
    }
    BOOL paused = [sync isPaused];
    UIImageSymbolConfiguration *bigCfg = [UIImageSymbolConfiguration configurationWithPointSize:28 weight:UIImageSymbolWeightBold];
    [_playBtn setImage:[UIImage systemImageNamed:(paused ? @"play.fill" : @"pause.fill") withConfiguration:bigCfg]
              forState:UIControlStateNormal];
}

- (void)syncUI {
    SGMVSyncController *sync = [SGMVSyncController shared];
    if (_playerLayer.player != sync.videoPlayer) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _playerLayer.player = sync.videoPlayer;
        [CATransaction commit];
    }
    SGYouTubeMatch *match = sync.activeMatch ?: sync.currentTrackMatch;
    if (match && ![_loadedVideoID isEqualToString:match.videoID]) {
        _loadedVideoID = match.videoID;
        applyThumbnailToImageView(_poster, match.thumbnailURL, match.videoID);
    }
    _poster.hidden = (sync.videoPlayer != nil && !sync.loading);

    id<SPTPlayerTrack> track = SGPlayerState().track;
    _titleLabel.text = track.trackTitle ?: (match.title ?: @"Music Video");
    _artistLabel.text = track.artistTitle ?: (match.channelName ?: @"YouTube");

    NSString *qLabel = sync.activeHeight > 0 ? [NSString stringWithFormat:@"%ldp", (long)sync.activeHeight] : @"Auto";
    updateGlassPillButton(_qualityBtn, qLabel, nil, NO, YES);
    _qualityBtn.menu = buildQualityMenu(sync);

    BOOL isVideoAudio = (sync.audioMode == SGYouTubeMVAudioVideo);
    updateGlassPillButton(_audioBtn, isVideoAudio ? @"Video Audio" : @"Track Audio",
                          isVideoAudio ? @"speaker.wave.2.fill" : @"waveform", isVideoAudio, NO);
    _nudgeBtn.menu = buildNudgeMenu(sync);

    [self updateTimeline];
    [self.view setNeedsLayout];
}

- (void)handleTap {
    [self setControlsShown:!_controlsVisible animated:YES];
}

- (void)handleDoubleTap {
    _aspectFill = !_aspectFill;
    _playerLayer.videoGravity = _aspectFill ? AVLayerVideoGravityResizeAspectFill : AVLayerVideoGravityResizeAspect;
    _poster.contentMode = _aspectFill ? UIViewContentModeScaleAspectFill : UIViewContentModeScaleAspectFit;
    [self restartHideTimer];
}

- (void)setControlsShown:(BOOL)shown animated:(BOOL)animated {
    _controlsVisible = shown;
    [_hideTimer invalidate];
    _hideTimer = nil;
    void (^apply)(void) = ^{
        self->_controlsOverlay.alpha = shown ? 1.0 : 0.0;
        self->_controlsOverlay.userInteractionEnabled = shown;
        self->_topScrim.opacity = shown ? 1.0f : 0.0f;
        self->_bottomScrim.opacity = shown ? 1.0f : 0.0f;
    };
    if (animated) SGRAnimate(shown ? SGRMotionRespond : SGRMotionFade, apply, nil);
    else apply();
    if (shown) [self restartHideTimer];
}

- (void)restartHideTimer {
    [_hideTimer invalidate];
    _hideTimer = nil;
    if ([[SGMVSyncController shared] isPaused] || UIAccessibilityIsVoiceOverRunning()) return;
    __weak SGRLandscapeMVController *weakSelf = self;
    _hideTimer = [NSTimer scheduledTimerWithTimeInterval:kControlHideDelay repeats:NO block:^(NSTimer *timer) {
        SGRLandscapeMVController *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.presentedViewController || strongSelf->_draggingScrubber) [strongSelf restartHideTimer];
        else [strongSelf setControlsShown:NO animated:YES];
    }];
}

- (void)handleClose {
    sg_mvLandscapeShut = YES;
    SGRShowLandscapeMV(NO);
}

- (BOOL)accessibilityPerformEscape {
    [self handleClose];
    return YES;
}

- (void)handleAudioToggle {
    [self restartHideTimer];
    SGMVSyncController *sync = [SGMVSyncController shared];
    [sync setAudioMode:(sync.audioMode == SGYouTubeMVAudioTrack ? SGYouTubeMVAudioVideo : SGYouTubeMVAudioTrack)];
}

- (void)handlePicker {
    [self restartHideTimer];
    SGRYouTubePresentVideoPicker(_pickerBtn);
}

- (void)handlePrev {
    [self restartHideTimer];
    [SGPlayer() skipToPreviousTrackWithOptions:nil];
}

- (void)handlePlayPause {
    [self restartHideTimer];
    [[SGMVSyncController shared] togglePlayPause];
}

- (void)handleNext {
    [self restartHideTimer];
    [SGPlayer() skipToNextTrackWithOptions:nil];
}

- (void)scrubberDown {
    _draggingScrubber = YES;
    [_hideTimer invalidate];
}

- (void)scrubberChanged {
    double pos = _scrubber.value;
    double dur = _scrubber.maximumValue;
    _elapsedLabel.text = formatMMSS(pos);
    _remainingLabel.text = [@"-" stringByAppendingString:formatMMSS(MAX(0.0, dur - pos))];
}

- (void)scrubberUp {
    double target = _scrubber.value;
    _draggingScrubber = NO;
    [[SGMVSyncController shared] seekToSeconds:target];
    [self restartHideTimer];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    _poster.frame = b;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _playerLayer.frame = b;
    _topScrim.frame = CGRectMake(0, 0, b.size.width, safe.top + 88);
    _bottomScrim.frame = CGRectMake(0, MAX(0, b.size.height - safe.bottom - 110), b.size.width, safe.bottom + 110);
    [CATransaction commit];

    _controlsOverlay.frame = b;
    CGFloat left = MAX(safe.left, 24.0);
    CGFloat right = b.size.width - MAX(safe.right, 24.0);
    CGFloat top = MAX(safe.top, 16.0);
    CGFloat bottom = b.size.height - MAX(safe.bottom, 16.0);

    _closeBtn.frame = CGRectMake(left, top, kCircleSide, kCircleSide);

    CGFloat barRight = right;
    _pickerBtn.frame = CGRectMake(barRight - kCircleSide, top, kCircleSide, kCircleSide);
    barRight = CGRectGetMinX(_pickerBtn.frame) - 8;

    _nudgeBtn.frame = CGRectMake(barRight - kCircleSide, top, kCircleSide, kCircleSide);
    barRight = CGRectGetMinX(_nudgeBtn.frame) - 8;

    _audioBtn.frame = CGRectMake(barRight - _audioBtn.bounds.size.width, top + (kCircleSide - kPillHeight) * 0.5,
                                 _audioBtn.bounds.size.width, kPillHeight);
    barRight = CGRectGetMinX(_audioBtn.frame) - 8;

    _qualityBtn.frame = CGRectMake(barRight - _qualityBtn.bounds.size.width, top + (kCircleSide - kPillHeight) * 0.5,
                                   _qualityBtn.bounds.size.width, kPillHeight);
    barRight = CGRectGetMinX(_qualityBtn.frame) - 12;

    CGFloat titleLeft = CGRectGetMaxX(_closeBtn.frame) + 12;
    CGFloat titleW = MAX(0, barRight - titleLeft);
    _titleLabel.frame = CGRectMake(titleLeft, top - 1, titleW, 20);
    _artistLabel.frame = CGRectMake(titleLeft, top + 19, titleW, 16);

    CGFloat midY = b.size.height * 0.5;
    CGFloat midX = b.size.width * 0.5;
    _playBtn.frame = CGRectMake(midX - 28, midY - 28, 56, 56);
    _prevBtn.frame = CGRectMake(midX - 116, midY - 24, 48, 48);
    _nextBtn.frame = CGRectMake(midX + 68, midY - 24, 48, 48);

    CGFloat scrubY = bottom - 28;
    CGFloat timeW = 54;
    _elapsedLabel.frame = CGRectMake(left, scrubY, timeW, 24);
    _remainingLabel.frame = CGRectMake(right - timeW, scrubY, timeW, 24);
    _scrubber.frame = CGRectMake(left + timeW + 10, scrubY - 3, MAX(40, (right - timeW - 10) - (left + timeW + 10)), 30);
}

@end

#pragma mark - Orientation & Window Presentation

static UIInterfaceOrientationMask (*sg_mvOrigOrientations)(id, SEL, UIApplication *, UIWindow *);

static UIInterfaceOrientationMask mvOrientationsFor(id self, SEL _cmd, UIApplication *application, UIWindow *window) {
    if (window && window == sg_mvWindow) return UIInterfaceOrientationMaskLandscape;
    return sg_mvOrigOrientations ? sg_mvOrigOrientations(self, _cmd, application, window) : UIInterfaceOrientationMaskPortrait;
}

static void hookMVOrientationsIfNeeded(void) {
    static BOOL done;
    id delegate = UIApplication.sharedApplication.delegate;
    if (done || !delegate) return;
    done = YES;
    SEL selector = @selector(application:supportedInterfaceOrientationsForWindow:);
    Method method = class_getInstanceMethod([delegate class], selector);
    if (method) sg_mvOrigOrientations = (void *)method_setImplementation(method, (IMP)mvOrientationsFor);
    else class_addMethod([delegate class], selector, (IMP)mvOrientationsFor, "Q@:@@");
}

static void requestMVOrientations(UIWindowScene *scene, UIInterfaceOrientationMask mask) {
    __weak UIWindow *window = sg_mvWindow;
    if (@available(iOS 16.0, *)) {
        UIWindowSceneGeometryPreferencesIOS *prefs = [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:mask];
        [scene requestGeometryUpdateWithPreferences:prefs errorHandler:^(NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (window && window == sg_mvWindow && window.alpha < 1) {
                    SGRAnimate(SGRMotionFade, ^{ window.alpha = 1; }, nil);
                }
            });
        }];
    }
}

BOOL SGRLandscapeMVShowing(void) {
    return sg_mvWindow != nil;
}

void SGRShowLandscapeMV(BOOL show) {
    UIWindowScene *scene = (UIWindowScene *)UIApplication.sharedApplication.connectedScenes.anyObject;
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    if (show && !sg_mvWindow) {
        hookMVOrientationsIfNeeded();
        sg_mvWindow = [[UIWindow alloc] initWithWindowScene:scene];
        sg_mvWindow.windowLevel = UIWindowLevelNormal + 1;
        sg_mvWindow.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        sg_mvWindow.alpha = 0;
        sg_mvWindow.rootViewController = [SGRLandscapeMVController new];
        [sg_mvWindow makeKeyAndVisible];
        requestMVOrientations(scene, UIInterfaceOrientationMaskLandscape);
        SGRAnimate(SGRMotionFade, ^{ sg_mvWindow.alpha = 1; }, nil);
        [NSNotificationCenter.defaultCenter postNotificationName:SGMVStateDidChangeNotification object:nil];
        SGYouTubeLog(@"fullscreen MV opened");
    } else if (!show && sg_mvWindow) {
        UIWindow *window = sg_mvWindow;
        sg_mvWindow = nil;
        window.userInteractionEnabled = NO;
        [window.rootViewController dismissViewControllerAnimated:NO completion:nil];
        if (@available(iOS 16.0, *)) [window.rootViewController setNeedsUpdateOfSupportedInterfaceOrientations];
        requestMVOrientations(scene, UIInterfaceOrientationMaskPortrait);
        SGRAnimate(SGRMotionFade, ^{ window.alpha = 0; }, ^(BOOL finished) {
            window.hidden = YES;
            if (sg_mvWindow) return;
            for (UIWindow *other in scene.windows) {
                if (other != window && !other.hidden && other.windowLevel == UIWindowLevelNormal) {
                    [other makeKeyWindow];
                    break;
                }
            }
        });
        [NSNotificationCenter.defaultCenter postNotificationName:SGMVStateDidChangeNotification object:nil];
        SGYouTubeLog(@"fullscreen MV closed");
    }
}

static void mvOrientationChanged(void) {
    if (!SGRedesignedUI() || !SGEnabled(SGKeyYouTubeEnabled)) return;
    UIDeviceOrientation orientation = UIDevice.currentDevice.orientation;
    SGMVSyncController *sync = [SGMVSyncController shared];
    if (UIDeviceOrientationIsLandscape(orientation)) {
        if (!sg_mvLandscapeShut && sync.active && sync.surfaceVisible && !SGRPlayerLyricsOpen()) {
            SGRShowLandscapeMV(YES);
        }
    } else if (orientation == UIDeviceOrientationPortrait) {
        sg_mvLandscapeShut = NO;
        if (sg_mvWindow) SGRShowLandscapeMV(NO);
    }
}

__attribute__((constructor))
static void sg_mvLandscapeInit(void) {
    if (!SGRedesignedUI()) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIDevice.currentDevice beginGeneratingDeviceOrientationNotifications];
        [NSNotificationCenter.defaultCenter addObserverForName:UIDeviceOrientationDidChangeNotification object:nil queue:nil
                                                    usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ mvOrientationChanged(); });
        }];
    });
}
