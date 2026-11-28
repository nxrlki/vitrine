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
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.baseForegroundColor = UIColor.whiteColor;
    cfg.contentInsets = NSDirectionalEdgeInsetsZero;
    cfg.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration configurationWithPointSize:13.5 weight:UIImageSymbolWeightSemibold];
    cfg.image = [UIImage systemImageNamed:symbolName];
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    btn.clipsToBounds = NO;
    btn.bounds = CGRectMake(0, 0, kCircleSide, kCircleSide);
    btn.accessibilityLabel = label;
    SGRGlassInside(btn, kMVGlassKey, kCircleSide);
    return btn;
}

static void attachPressFeedback(UIButton *btn) {
    __weak UIButton *weakBtn = btn;
    [btn addAction:[UIAction actionWithHandler:^(UIAction *action) {
        UIButton *b = weakBtn;
        if (!b) return;
        SGRAnimate(SGRMotionPress, ^{ b.transform = CGAffineTransformMakeScale(0.94, 0.94); }, nil);
    }] forControlEvents:UIControlEventTouchDown];
    [btn addAction:[UIAction actionWithHandler:^(UIAction *action) {
        UIButton *b = weakBtn;
        if (!b) return;
        SGRAnimate(SGRMotionPress, ^{ b.transform = CGAffineTransformIdentity; }, nil);
    }] forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
}

static UIMenu *buildQualityMenuFrom(NSArray<NSNumber *> *heights, NSInteger activeHeight, void (^onSelect)(NSInteger height)) {
    NSMutableArray<UIAction *> *actions = [NSMutableArray array];
    NSArray<NSNumber *> *list = heights.count ? heights : @[@480, @720, @1080];
    for (NSNumber *h in list) {
        NSInteger height = h.integerValue;
        NSString *title = [NSString stringWithFormat:@"%ldp", (long)height];
        UIAction *act = [UIAction actionWithTitle:title image:nil identifier:nil handler:^(UIAction *action) {
            if (onSelect) onSelect(height);
        }];
        if (activeHeight == height) act.state = UIMenuElementStateOn;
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
    UIActivityIndicatorView *_spinner;
    UILabel *_errorLabel;

    UIView *_controlsOverlay;
    UIButton *_qualityBtn;
    UIButton *_fullscreenBtn;

    UIView *_stripView;
    UIButton *_closeBtn;
    UIButton *_audioBtn;
    UIButton *_nudgeBtn;
    UIButton *_pickerBtn;
    UILabel *_syncLabel;

    NSTimer *_hideTimer;
    BOOL _controlsVisible;
    BOOL _pausedScaleApplied;
    NSString *_loadedVideoID;
    BOOL _readyToDisplayObserved;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.clipsToBounds = NO;

    SGRShadowPlate *shadow = SGRShadowPlateIn(self, kMVShadowKey);
    shadow.cornerRadius = SGRRadiusCard;

    _card = [UIView new];
    _card.backgroundColor = UIColor.blackColor;
    _card.layer.cornerRadius = SGRRadiusCard;
    _card.layer.cornerCurve = kCACornerCurveContinuous;
    _card.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    _card.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.11].CGColor;
    _card.clipsToBounds = YES;
    [self addSubview:_card];

    _poster = makePosterView();
    [_card addSubview:_poster];

    _playerLayer = [AVPlayerLayer playerLayerWithPlayer:nil];
    _playerLayer.videoGravity = AVLayerVideoGravityResizeAspect;
    [_card.layer addSublayer:_playerLayer];

    _topScrim = [CAGradientLayer layer];
    _topScrim.colors = @[(id)[UIColor colorWithWhite:0 alpha:0.50].CGColor, (id)UIColor.clearColor.CGColor];
    [_card.layer addSublayer:_topScrim];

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

    _qualityBtn = makeGlassPillButton(@"1080p", nil, NO, YES);
    _qualityBtn.showsMenuAsPrimaryAction = YES;
    attachPressFeedback(_qualityBtn);
    [_controlsOverlay addSubview:_qualityBtn];

    _fullscreenBtn = makeGlassCircleButton(@"arrow.up.left.and.arrow.down.right", @"Fullscreen Video");
    [_fullscreenBtn addTarget:self action:@selector(handleFullscreen) forControlEvents:UIControlEventTouchUpInside];
    attachPressFeedback(_fullscreenBtn);
    [_controlsOverlay addSubview:_fullscreenBtn];

    _stripView = [UIView new];
    _stripView.clipsToBounds = NO;
    [self addSubview:_stripView];

    _closeBtn = makeGlassPillButton(@"Artwork", @"photo.on.rectangle", NO, NO);
    [_closeBtn addTarget:self action:@selector(handleClose) forControlEvents:UIControlEventTouchUpInside];
    attachPressFeedback(_closeBtn);
    [_stripView addSubview:_closeBtn];

    _audioBtn = makeGlassPillButton(@"Track Audio", @"waveform", NO, NO);
    [_audioBtn addTarget:self action:@selector(handleAudioToggle) forControlEvents:UIControlEventTouchUpInside];
    attachPressFeedback(_audioBtn);
    [_stripView addSubview:_audioBtn];

    _nudgeBtn = makeGlassCircleButton(@"timer", @"Adjust Video Sync");
    _nudgeBtn.showsMenuAsPrimaryAction = YES;
    attachPressFeedback(_nudgeBtn);
    [_stripView addSubview:_nudgeBtn];

    _pickerBtn = makeGlassCircleButton(@"film", @"Choose Music Video");
    [_pickerBtn addTarget:self action:@selector(handlePicker) forControlEvents:UIControlEventTouchUpInside];
    attachPressFeedback(_pickerBtn);
    [_stripView addSubview:_pickerBtn];

    _syncLabel = [UILabel new];
    _syncLabel.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightMedium];
    _syncLabel.textColor = SGRSecondary();
    _syncLabel.textAlignment = NSTextAlignmentCenter;
    _syncLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_syncLabel];

    UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleFullscreen)];
    doubleTap.numberOfTapsRequired = 2;
    [_card addGestureRecognizer:doubleTap];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleSurfaceTap)];
    [tap requireGestureRecognizerToFail:doubleTap];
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

- (void)updatePosterOpacityAnimated:(BOOL)animated {
    BOOL videoReady = NO;
    if (_standaloneMode) {
        SGYouTubeTransport *xt = [SGYouTubeTransport shared];
        videoReady = (_playerLayer.readyForDisplay && _playerLayer.player != nil && !xt.loading);
    } else {
        SGMVSyncController *sync = [SGMVSyncController shared];
        videoReady = (_playerLayer.readyForDisplay && _playerLayer.player != nil && !sync.loading);
    }
    CGFloat target = videoReady ? 0.0 : 1.0;
    if (fabs(_poster.alpha - target) < 0.01) return;
    if (animated) SGRAnimate(SGRMotionFade, ^{ self->_poster.alpha = target; }, nil);
    else _poster.alpha = target;
}

- (void)setStandaloneMode:(BOOL)standaloneMode {
    if (_standaloneMode == standaloneMode) return;
    _standaloneMode = standaloneMode;
    UIButtonConfiguration *pCfg = _pickerBtn.configuration;
    if (pCfg) {
        pCfg.image = [UIImage systemImageNamed:(standaloneMode ? @"list.bullet" : @"film")];
        _pickerBtn.configuration = pCfg;
    }
    _pickerBtn.accessibilityLabel = standaloneMode ? @"Up Next Queue" : @"Choose Music Video";
    _audioBtn.hidden = standaloneMode;
    _nudgeBtn.hidden = standaloneMode;
    [self refreshState];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (object == _playerLayer && [keyPath isEqualToString:@"readyForDisplay"]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updatePosterOpacityAnimated:(self.window != nil)];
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
    };
    if (animated) SGRAnimate(shown ? SGRMotionRespond : SGRMotionFade, apply, nil);
    else apply();
    if (shown) [self restartHideTimer];
}

- (void)restartHideTimer {
    [_hideTimer invalidate];
    _hideTimer = nil;
    if (_standaloneMode) {
        SGYouTubeTransport *xt = [SGYouTubeTransport shared];
        if (!xt.active || xt.loading || xt.lastError.length || [xt isPaused]) return;
    } else {
        SGMVSyncController *sync = [SGMVSyncController shared];
        if (!sync.active || sync.loading || sync.lastError.length || [sync isPaused]) return;
    }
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
    else if (_standaloneMode) SGRPresentYouTubeQueueSheet(nil);
    else SGRYouTubePresentVideoPicker(_pickerBtn);
}

- (void)handleFullscreen {
    [self restartHideTimer];
    SGRShowLandscapeMV(YES);
}

- (void)handleAudioToggle {
    [self restartHideTimer];
    if (_standaloneMode) return;
    SGMVSyncController *sync = [SGMVSyncController shared];
    SGYouTubeMVAudioMode next = (sync.audioMode == SGYouTubeMVAudioTrack) ? SGYouTubeMVAudioVideo : SGYouTubeMVAudioTrack;
    [sync setAudioMode:next];
}

- (void)refreshState {
    AVPlayer *targetPlayer = nil;
    NSString *vid = nil;
    NSURL *thumbURL = nil;
    BOOL isLoading = NO;
    NSString *errText = nil;
    NSInteger activeH = 0;
    NSArray<NSNumber *> *availH = nil;
    BOOL pausedState = NO;

    if (_standaloneMode) {
        SGYouTubeTransport *xt = [SGYouTubeTransport shared];
        targetPlayer = SGRLandscapeMVShowing() ? nil : xt.videoPlayer;
        vid = xt.currentTrack.videoID;
        thumbURL = xt.currentTrack.thumbnailURL;
        isLoading = xt.loading;
        errText = xt.lastError;
        activeH = xt.activeHeight;
        availH = xt.availableHeights;
        pausedState = [xt isPaused];
    } else {
        SGMVSyncController *sync = [SGMVSyncController shared];
        targetPlayer = SGRLandscapeMVShowing() ? nil : sync.videoPlayer;
        SGYouTubeMatch *match = sync.activeMatch ?: sync.currentTrackMatch;
        vid = match.videoID;
        thumbURL = match.thumbnailURL;
        isLoading = sync.loading;
        errText = sync.lastError;
        activeH = sync.activeHeight;
        availH = sync.availableHeights;
        pausedState = [sync isPaused];
    }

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
    [self updatePosterOpacityAnimated:(self.window != nil)];

    if (vid.length && ![_loadedVideoID isEqualToString:vid]) {
        _loadedVideoID = [vid copy];
        applyThumbnailToImageView(_poster, thumbURL, vid);
    }

    if (isLoading) {
        [_spinner startAnimating];
    } else {
        [_spinner stopAnimating];
    }

    if (errText.length && !isLoading) {
        _errorLabel.text = [NSString stringWithFormat:@"Video unavailable\n%@", errText];
        _errorLabel.hidden = NO;
    } else {
        _errorLabel.hidden = YES;
    }

    NSString *qLabel = activeH > 0 ? [NSString stringWithFormat:@"%ldp", (long)activeH] : @"Auto";
    updateGlassPillButton(_qualityBtn, qLabel, nil, NO, YES);
    _qualityBtn.menu = buildQualityMenuFrom(availH, activeH, ^(NSInteger h) {
        if (self->_standaloneMode) [[SGYouTubeTransport shared] selectHeight:h];
        else [[SGMVSyncController shared] selectHeight:h];
    });

    if (_standaloneMode) {
        SGYouTubeTransport *xt = [SGYouTubeTransport shared];
        _audioBtn.hidden = YES;
        _nudgeBtn.hidden = YES;
        updateGlassPillButton(_closeBtn, @"Cover", @"photo.on.rectangle", NO, NO);
        _syncLabel.text = [xt audioStatusText];
    } else {
        SGMVSyncController *sync = [SGMVSyncController shared];
        _audioBtn.hidden = NO;
        _nudgeBtn.hidden = NO;
        updateGlassPillButton(_closeBtn, @"Artwork", @"photo.on.rectangle", NO, NO);
        BOOL isVideoAudio = (sync.audioMode == SGYouTubeMVAudioVideo);
        updateGlassPillButton(_audioBtn, isVideoAudio ? @"Video Audio" : @"Track Audio",
                              isVideoAudio ? @"speaker.wave.2.fill" : @"waveform", isVideoAudio, NO);
        _nudgeBtn.menu = buildNudgeMenu(sync);
        _syncLabel.text = [sync syncStatusText];
    }

    BOOL paused = pausedState && !SGRReduceMotion();
    if (paused != _pausedScaleApplied) {
        _pausedScaleApplied = paused;
        CGFloat scale = paused ? 0.96 : 1.0;
        CGAffineTransform t = CGAffineTransformMakeScale(scale, scale);
        void (^applyScale)(void) = ^{
            self->_card.transform = t;
            SGRShadowPlateIn(self, kMVShadowKey).transform = t;
        };
        if (self.window) SGRAnimate(SGRMotionLayout, applyScale, nil);
        else applyScale();
    }

    [self setNeedsLayout];
    if (isLoading || errText.length) {
        [self setControlsShown:YES animated:NO];
    } else if (_controlsVisible) {
        [self restartHideTimer];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    if (CGRectIsEmpty(bounds)) return;

    double aspect = _standaloneMode ? [SGYouTubeTransport shared].videoAspectRatio : [SGMVSyncController shared].videoAspectRatio;
    if (aspect < 1.0 || aspect > 2.4) aspect = 16.0 / 9.0;

    CGFloat w = bounds.size.width;
    CGFloat stripGap = 14.0;
    CGFloat labelGap = 6.0;
    CGFloat labelH = 16.0;
    CGFloat maxCardH = MAX(120.0, bounds.size.height - stripGap - kPillHeight - labelGap - labelH);
    CGFloat h = MIN(maxCardH, round(w / aspect));
    if (h < 120.0) h = MIN(bounds.size.height - kPillHeight - stripGap, round(w * 9.0 / 16.0));

    CGFloat totalH = h + stripGap + kPillHeight + labelGap + labelH;
    CGFloat cardY = MAX(0.0, floor((bounds.size.height - totalH) * 0.5));
    CGRect cardRect = CGRectMake(0, cardY, w, h);

    _card.bounds = CGRectMake(0, 0, cardRect.size.width, cardRect.size.height);
    _card.center = CGPointMake(CGRectGetMidX(cardRect), CGRectGetMidY(cardRect));
    SGRShadowPlate *shadow = SGRShadowPlateIn(self, kMVShadowKey);
    shadow.bounds = _card.bounds;
    shadow.center = _card.center;

    _poster.frame = _card.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _playerLayer.frame = _card.bounds;
    _topScrim.frame = CGRectMake(0, 0, cardRect.size.width, 54);
    [CATransaction commit];

    _spinner.center = CGPointMake(cardRect.size.width * 0.5, cardRect.size.height * 0.5);
    _errorLabel.frame = CGRectInset(_card.bounds, 20, 36);
    _controlsOverlay.frame = _card.bounds;

    CGFloat pad = 10.0;
    CGFloat qW = _qualityBtn.bounds.size.width;
    _qualityBtn.center = CGPointMake(pad + qW * 0.5, pad + kPillHeight * 0.5);
    _fullscreenBtn.center = CGPointMake(cardRect.size.width - pad - kCircleSide * 0.5, pad + kPillHeight * 0.5);

    CGFloat gap = 8.0;
    CGFloat stripY = CGRectGetMaxY(cardRect) + stripGap;
    _stripView.frame = CGRectMake(0, stripY, w, kPillHeight);
    CGFloat midY = kPillHeight * 0.5;

    if (_standaloneMode) {
        CGFloat rowW = _closeBtn.bounds.size.width + gap + kCircleSide;
        CGFloat x = MAX(0.0, floor((w - rowW) * 0.5));
        _closeBtn.center = CGPointMake(x + _closeBtn.bounds.size.width * 0.5, midY);
        x += _closeBtn.bounds.size.width + gap;
        _pickerBtn.center = CGPointMake(x + kCircleSide * 0.5, midY);
    } else {
        CGFloat rowW = _closeBtn.bounds.size.width + gap + _audioBtn.bounds.size.width + gap + kCircleSide + gap + kCircleSide;
        CGFloat x = MAX(0.0, floor((w - rowW) * 0.5));
        _closeBtn.center = CGPointMake(x + _closeBtn.bounds.size.width * 0.5, midY);
        x += _closeBtn.bounds.size.width + gap;

        _audioBtn.center = CGPointMake(x + _audioBtn.bounds.size.width * 0.5, midY);
        x += _audioBtn.bounds.size.width + gap;

        _nudgeBtn.center = CGPointMake(x + kCircleSide * 0.5, midY);
        x += kCircleSide + gap;

        _pickerBtn.center = CGPointMake(x + kCircleSide * 0.5, midY);
    }

    // Re-assert glass at subviews[0] after UIButtonConfiguration layout updates (SGRGlass.m:104).
    SGRGlassCapsuleInside(_qualityBtn, kMVGlassKey, _qualityBtn.bounds.size, NO);
    SGRGlassInside(_fullscreenBtn, kMVGlassKey, kCircleSide);
    SGRGlassCapsuleInside(_closeBtn, kMVGlassKey, _closeBtn.bounds.size, NO);
    if (!_standaloneMode) {
        SGRGlassCapsuleInside(_audioBtn, kMVGlassKey, _audioBtn.bounds.size, [SGMVSyncController shared].audioMode == SGYouTubeMVAudioVideo);
        SGRGlassInside(_nudgeBtn, kMVGlassKey, kCircleSide);
    }
    SGRGlassInside(_pickerBtn, kMVGlassKey, kCircleSide);

    _syncLabel.frame = CGRectMake(8, CGRectGetMaxY(_stripView.frame) + labelGap, MAX(0, w - 16), labelH);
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
    id _ytObserver;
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
    _ytObserver = [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubeTransportStateDidChangeNotification object:nil queue:nil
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
    if (_ytObserver) [NSNotificationCenter.defaultCenter removeObserver:_ytObserver];
}

- (void)startTick {
    [_tickTimer invalidate];
    __weak SGRLandscapeMVController *weakSelf = self;
    _tickTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        [weakSelf updateTimeline];
    }];
}

- (void)updateTimeline {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    BOOL standalone = xt.active;
    SGMVSyncController *sync = [SGMVSyncController shared];
    double dur = standalone ? [xt durationSeconds] : [sync currentDurationSeconds];
    double pos = standalone ? [xt currentTimeSeconds] : [sync currentPlaybackTimeSeconds];
    if (!_draggingScrubber) {
        _scrubber.maximumValue = MAX(1.0, (float)dur);
        _scrubber.value = (float)MIN(dur, MAX(0.0, pos));
        _elapsedLabel.text = formatMMSS(pos);
        _remainingLabel.text = [@"-" stringByAppendingString:formatMMSS(MAX(0.0, dur - pos))];
    }
    BOOL paused = standalone ? [xt isPaused] : [sync isPaused];
    UIImageSymbolConfiguration *bigCfg = [UIImageSymbolConfiguration configurationWithPointSize:28 weight:UIImageSymbolWeightBold];
    [_playBtn setImage:[UIImage systemImageNamed:(paused ? @"play.fill" : @"pause.fill") withConfiguration:bigCfg]
              forState:UIControlStateNormal];
}

- (void)syncUI {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    BOOL standalone = xt.active;
    SGMVSyncController *sync = [SGMVSyncController shared];
    AVPlayer *targetPlayer = standalone ? xt.videoPlayer : sync.videoPlayer;
    if (_playerLayer.player != targetPlayer) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _playerLayer.player = targetPlayer;
        [CATransaction commit];
    }

    if (standalone) {
        SGYouTubeCandidate *c = xt.currentTrack;
        if (c.videoID.length && ![_loadedVideoID isEqualToString:c.videoID]) {
            _loadedVideoID = [c.videoID copy];
            applyThumbnailToImageView(_poster, c.thumbnailURL, c.videoID);
        }
        _poster.hidden = (xt.videoPlayer != nil && !xt.loading);
        _titleLabel.text = c.title ?: @"YouTube";
        _artistLabel.text = c.channelName ?: @"YouTube";

        NSString *qLabel = xt.activeHeight > 0 ? [NSString stringWithFormat:@"%ldp", (long)xt.activeHeight] : @"Auto";
        updateGlassPillButton(_qualityBtn, qLabel, nil, NO, YES);
        _qualityBtn.menu = buildQualityMenuFrom(xt.availableHeights, xt.activeHeight, ^(NSInteger h) {
            [[SGYouTubeTransport shared] selectHeight:h];
        });
        _audioBtn.hidden = YES;
        _nudgeBtn.hidden = YES;
        _pickerBtn.hidden = YES;
    } else {
        SGYouTubeMatch *match = sync.activeMatch ?: sync.currentTrackMatch;
        if (match && ![_loadedVideoID isEqualToString:match.videoID]) {
            _loadedVideoID = match.videoID;
            applyThumbnailToImageView(_poster, match.thumbnailURL, match.videoID);
        }
        _poster.hidden = (sync.videoPlayer != nil && !sync.loading);

        SPTPlayerTrack *track = SGPlayerState().track;
        _titleLabel.text = track.trackTitle ?: (match.title ?: @"Music Video");
        _artistLabel.text = track.artistName ?: (match.channelName ?: @"YouTube");

        NSString *qLabel = sync.activeHeight > 0 ? [NSString stringWithFormat:@"%ldp", (long)sync.activeHeight] : @"Auto";
        updateGlassPillButton(_qualityBtn, qLabel, nil, NO, YES);
        _qualityBtn.menu = buildQualityMenuFrom(sync.availableHeights, sync.activeHeight, ^(NSInteger h) {
            [[SGMVSyncController shared] selectHeight:h];
        });

        _audioBtn.hidden = NO;
        _nudgeBtn.hidden = NO;
        _pickerBtn.hidden = NO;
        BOOL isVideoAudio = (sync.audioMode == SGYouTubeMVAudioVideo);
        updateGlassPillButton(_audioBtn, isVideoAudio ? @"Video Audio" : @"Track Audio",
                              isVideoAudio ? @"speaker.wave.2.fill" : @"waveform", isVideoAudio, NO);
        _nudgeBtn.menu = buildNudgeMenu(sync);
    }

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
    BOOL paused = [SGYouTubeTransport shared].active ? [[SGYouTubeTransport shared] isPaused] : [[SGMVSyncController shared] isPaused];
    if (paused || UIAccessibilityIsVoiceOverRunning()) return;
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
    if ([SGYouTubeTransport shared].active) return;
    SGMVSyncController *sync = [SGMVSyncController shared];
    [sync setAudioMode:(sync.audioMode == SGYouTubeMVAudioTrack ? SGYouTubeMVAudioVideo : SGYouTubeMVAudioTrack)];
}

- (void)handlePicker {
    [self restartHideTimer];
    if ([SGYouTubeTransport shared].active) return;
    SGRYouTubePresentVideoPicker(_pickerBtn);
}

- (void)handlePrev {
    [self restartHideTimer];
    if ([SGYouTubeTransport shared].active) [[SGYouTubeTransport shared] skipPrevious];
    else [SGPlayer() skipToPreviousTrackWithOptions:nil];
}

- (void)handlePlayPause {
    [self restartHideTimer];
    if ([SGYouTubeTransport shared].active) [[SGYouTubeTransport shared] togglePlayPause];
    else [[SGMVSyncController shared] togglePlayPause];
}

- (void)handleNext {
    [self restartHideTimer];
    if ([SGYouTubeTransport shared].active) [[SGYouTubeTransport shared] skipNext];
    else [SGPlayer() skipToNextTrackWithOptions:nil];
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
    if ([SGYouTubeTransport shared].active) [[SGYouTubeTransport shared] seekToSeconds:target];
    else [[SGMVSyncController shared] seekToSeconds:target];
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
    if (!_pickerBtn.hidden) {
        _pickerBtn.frame = CGRectMake(barRight - kCircleSide, top, kCircleSide, kCircleSide);
        barRight = CGRectGetMinX(_pickerBtn.frame) - 8;
    }
    if (!_nudgeBtn.hidden) {
        _nudgeBtn.frame = CGRectMake(barRight - kCircleSide, top, kCircleSide, kCircleSide);
        barRight = CGRectGetMinX(_nudgeBtn.frame) - 8;
    }
    if (!_audioBtn.hidden) {
        _audioBtn.frame = CGRectMake(barRight - _audioBtn.bounds.size.width, top + (kCircleSide - kPillHeight) * 0.5,
                                     _audioBtn.bounds.size.width, kPillHeight);
        barRight = CGRectGetMinX(_audioBtn.frame) - 8;
    }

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

    SGRGlassInside(_closeBtn, kMVGlassKey, kCircleSide);
    SGRGlassCapsuleInside(_qualityBtn, kMVGlassKey, _qualityBtn.bounds.size, NO);
    if (!_audioBtn.hidden) {
        SGRGlassCapsuleInside(_audioBtn, kMVGlassKey, _audioBtn.bounds.size, [SGMVSyncController shared].audioMode == SGYouTubeMVAudioVideo);
    }
    if (!_nudgeBtn.hidden) SGRGlassInside(_nudgeBtn, kMVGlassKey, kCircleSide);
    if (!_pickerBtn.hidden) SGRGlassInside(_pickerBtn, kMVGlassKey, kCircleSide);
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
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    BOOL canOpen = (sync.active && sync.surfaceVisible && !SGRPlayerLyricsOpen())
        || (xt.active && xt.videoSurfaceVisible);
    if (UIDeviceOrientationIsLandscape(orientation)) {
        if (!sg_mvLandscapeShut && canOpen) {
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
