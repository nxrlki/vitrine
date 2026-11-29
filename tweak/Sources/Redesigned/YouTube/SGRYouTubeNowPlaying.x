// 1:1 Vitrine Redesigned YouTube Player, Apple Music Card Morph, Mini-Player Card, Real SGRKaraokeView & Queue Sheet.
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRFluid.h"
#import "Redesigned/Lyrics/SGRKaraokeView.h"
#import "Redesigned/Navbar/Navbar.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Redesigned/Player/Player.h"
#import "Shared/Gestures/Gestures.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SleepTimer.h"
#import "Shared/Player/SpeedPitch.h"
#import "Shared/YouTube/SGYouTube.h"
#import "SGRYouTubeMV.h"

static const CGFloat kCardRadius = 24.0;
static const CGFloat kVideoRadius = 18.0;
static const CGFloat kThumbSide = 72.0;
static const CGFloat kThumbGap = 16.0;
static const CGFloat kStageMargin = 24.0;
static const CGFloat kPausedScale = 0.84;
static const CGFloat kScrubRestH = 7.0;
static const CGFloat kScrubHeldH = 12.0;
static const CGFloat kFooterRowAboveSafe = 20.0;
static const CGFloat kFooterRowMinBottom = 34.0;
static const NSTimeInterval kLyricsRestSeconds = 4.0;

static const void *kBarCardKey = &kBarCardKey;
static const void *kBarGlassKey = &kBarGlassKey;
static const void *kBarFilmKey = &kBarFilmKey;
static const void *kBarDimKey = &kBarDimKey;
static const void *kPlayerGlassKey = &kPlayerGlassKey;
static const void *kShadowPlateKey = &kShadowPlateKey;
static const void *kThumbShadowKey = &kThumbShadowKey;
static const void *kHoldBadgeGlassKey = &kHoldBadgeGlassKey;

typedef NS_ENUM(NSInteger, SGRYTStageMode) {
    SGRYTStageVideo = 0,
    SGRYTStageCover = 1,
    SGRYTStageLyrics = 2,
};

#pragma mark - Formatting & Image Helpers

static NSString *ytFormatMMSS(double seconds) {
    if (!isfinite(seconds) || seconds < 0) seconds = 0;
    NSInteger total = (NSInteger)llround(seconds);
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(total / 60), (long)(total % 60)];
}

static CGFloat deviceScreenRadius(void) {
    static CGFloat r = 55.0;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @try {
            id val = [UIScreen.mainScreen valueForKey:@"_displayCornerRadius"];
            if ([val respondsToSelector:@selector(doubleValue)] && [val doubleValue] > 0) r = [val doubleValue];
        } @catch (__unused NSException *e) {}
    });
    return r;
}

static BOOL isExternalAudioRouteActive(void) {
    AVAudioSessionPortDescription *port = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
    if (!port) return NO;
    NSString *t = port.portType;
    return ![t isEqualToString:AVAudioSessionPortBuiltInSpeaker] && ![t isEqualToString:AVAudioSessionPortBuiltInReceiver];
}

static NSString *ytSpeedLabelText(double speed) {
    NSString *text = [NSString stringWithFormat:@"%.2f", speed];
    while ([text hasSuffix:@"0"]) text = [text substringToIndex:text.length - 1];
    if ([text hasSuffix:@"."]) text = [text substringToIndex:text.length - 1];
    return [text stringByAppendingString:@"×"];
}

static void triggerControlPressSpring(UIView *view, BOOL pressed, CGFloat scale) {
    if (SGUseLegacyGlass()) return;
    SGRAnimate(SGRMotionPress, ^{
        view.transform = pressed ? CGAffineTransformMakeScale(scale, scale) : CGAffineTransformIdentity;
    }, nil);
}

#pragma mark - Glyph Control Button (Vitrine 1:1 Control Behavior)

@interface SGRYTGlyphButton : UIControl
@property (nonatomic, strong, readonly) SGRGlyphView *glyph;
@property (nonatomic, strong) UIView *pressTarget;
@property (nonatomic) CGFloat pressScale;
@property (nonatomic, copy) void (^onTap)(void);
+ (instancetype)buttonWithSymbol:(NSString *)symbol pointSize:(CGFloat)size weight:(UIImageSymbolWeight)weight label:(NSString *)label;
- (void)setSymbol:(NSString *)symbol animated:(BOOL)animated;
@end

@implementation SGRYTGlyphButton

+ (instancetype)buttonWithSymbol:(NSString *)symbol pointSize:(CGFloat)size weight:(UIImageSymbolWeight)weight label:(NSString *)label {
    SGRYTGlyphButton *btn = [SGRYTGlyphButton new];
    btn->_pressScale = 0.88;
    SGRGlyphView *gv = [[SGRGlyphView alloc] initWithSymbol:symbol pointSize:size weight:weight];
    gv.userInteractionEnabled = NO;
    gv.isAccessibilityElement = NO;
    gv.tintColor = SGRPrimary();
    gv.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin
                        | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    btn->_glyph = gv;
    [btn addSubview:gv];
    btn.accessibilityLabel = label;
    btn.isAccessibilityElement = YES;
    btn.accessibilityTraits = UIAccessibilityTraitButton;
    [btn addTarget:btn action:@selector(handleDown) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [btn addTarget:btn action:@selector(handleUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchDragExit | UIControlEventTouchCancel];
    [btn addTarget:btn action:@selector(handleTap) forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)setSymbol:(NSString *)symbol animated:(BOOL)animated {
    [_glyph setSymbol:symbol animated:animated];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGPoint mid = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    if (!CGPointEqualToPoint(_glyph.center, mid)) _glyph.center = mid;
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.alpha = enabled ? 1.0 : 0.35;
}

- (void)handleDown {
    triggerControlPressSpring(_pressTarget ?: _glyph, YES, _pressScale);
}

- (void)handleUp {
    triggerControlPressSpring(_pressTarget ?: _glyph, NO, 1.0);
}

- (void)handleTap {
    if (_onTap) _onTap();
}

@end

#pragma mark - Apple Music Slim Capsule Scrubber (matches PlayerControls.x + PlayerVolume.m)

@interface SGRYTCapsuleScrubber : UIControl
@property (nonatomic) double value;
@property (nonatomic) double maximumValue;
@property (nonatomic, readonly, getter=isScrubbing) BOOL scrubbing;
@property (nonatomic, copy) void (^onScrubBegan)(void);
@property (nonatomic, copy) void (^onScrubChanged)(double value);
@property (nonatomic, copy) void (^onScrubEnded)(double value);
@end

@implementation SGRYTCapsuleScrubber {
    UIView *_track;
    UIView *_fill;
    BOOL _held;
    NSInteger _lastTenth;
    BOOL _atEdge;
    double _scrubStartValue;
    CGFloat _scrubStartX;
    CGFloat _trackSpan;
    BOOL _dragMoved;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _maximumValue = 1.0;
    _track = [UIView new];
    _track.clipsToBounds = YES;
    _track.userInteractionEnabled = NO;
    _track.layer.cornerCurve = kCACornerCurveContinuous;
    _track.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.24];
    _fill = [UIView new];
    _fill.userInteractionEnabled = NO;
    _fill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.75];
    [_track addSubview:_fill];
    [self addSubview:_track];
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"Playback position";
    self.accessibilityTraits = UIAccessibilityTraitAdjustable;
    return self;
}

- (BOOL)isScrubbing {
    return _held;
}

- (void)setValue:(double)value {
    if (_held) return;
    _value = fmax(0.0, fmin(_maximumValue > 0 ? _maximumValue : 1.0, isfinite(value) ? value : 0.0));
    [self updateFill];
}

- (void)setMaximumValue:(double)maximumValue {
    _maximumValue = fmax(1.0, isfinite(maximumValue) ? maximumValue : 1.0);
    if (!_held) [self updateFill];
}

- (void)updateFill {
    CGFloat w = _track.bounds.size.width;
    CGFloat h = _track.bounds.size.height;
    double share = _maximumValue > 0 ? fmax(0.0, fmin(1.0, _value / _maximumValue)) : 0.0;
    _fill.frame = CGRectMake(0, 0, round(w * share), h);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!_held) [self placeTrackAnimated:NO];
}

- (void)placeTrackAnimated:(BOOL)animated {
    CGFloat w = self.bounds.size.width;
    CGFloat midY = CGRectGetMidY(self.bounds);
    CGFloat h = _held ? kScrubHeldH : kScrubRestH;
    CGFloat pad = _held ? 3.0 : 0.0;
    CGRect tf = CGRectMake(-pad, round(midY - h * 0.5), w + 2.0 * pad, h);
    void (^apply)(void) = ^{
        self->_track.frame = tf;
        self->_track.layer.cornerRadius = h * 0.5;
        self->_fill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:self->_held ? 1.0 : 0.72];
        [self updateFill];
    };
    if (animated) SGRAnimate(SGRMotionPress, apply, nil);
    else apply();
}

- (void)checkHapticsForShare:(double)share {
    NSInteger tenth = (NSInteger)floor(fmin(0.9999, fmax(0.0, share)) * 10.0);
    BOOL edge = (share <= 0.005 || share >= 0.995);
    if (edge && !_atEdge) {
        SGPlayFeedback(SGFeedbackEdge);
    } else if (!edge && tenth != _lastTenth && _lastTenth >= 0) {
        SGPlayFeedback(SGFeedbackDetent);
    }
    _atEdge = edge;
    _lastTenth = tenth;
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    _held = YES;
    _dragMoved = NO;
    CGPoint p = [touch locationInView:self];
    CGFloat w = MAX(1.0, self.bounds.size.width);
    double share = _maximumValue > 0 ? fmax(0.0, fmin(1.0, _value / _maximumValue)) : 0.0;
    _scrubStartValue = _value;
    _scrubStartX = p.x;
    _trackSpan = w;
    _lastTenth = (NSInteger)floor(share * 10.0);
    _atEdge = NO;
    SGPrepareFeedback(SGFeedbackDetent);
    SGPlayFeedback(SGFeedbackGrab);
    [self placeTrackAnimated:YES];
    if (_onScrubBegan) _onScrubBegan();
    return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    CGPoint p = [touch locationInView:self];
    CGFloat dx = p.x - _scrubStartX;
    if (!_dragMoved && fabs(dx) > 4.0) {
        _dragMoved = YES;
    }
    if (_dragMoved) {
        double deltaShare = dx / MAX(1.0, _trackSpan);
        double newVal = fmax(0.0, fmin(_maximumValue, _scrubStartValue + deltaShare * _maximumValue));
        _value = newVal;
        [self updateFill];
        double share = _maximumValue > 0 ? newVal / _maximumValue : 0;
        [self checkHapticsForShare:share];
        if (_onScrubChanged) _onScrubChanged(newVal);
    }
    return YES;
}

- (void)finishTracking {
    if (!_held) return;
    _held = NO;
    SGPlayFeedback(SGFeedbackRelease);
    [self placeTrackAnimated:YES];
    if (_onScrubEnded) _onScrubEnded(_value);
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    if (!_dragMoved && touch) {
        CGPoint p = [touch locationInView:self];
        CGFloat w = MAX(1.0, self.bounds.size.width);
        double share = fmax(0.0, fmin(1.0, p.x / w));
        _value = share * _maximumValue;
        [self updateFill];
        SGPlayFeedback(SGFeedbackSkip);
        if (_onScrubChanged) _onScrubChanged(_value);
    }
    [self finishTracking];
}

- (void)cancelTrackingWithEvent:(UIEvent *)event {
    [self finishTracking];
}

@end

#pragma mark - Mini-Player Card Overlay (1:1 NowPlayingBar Match + Inline Tab-Bar Docking)

@interface SGRYouTubeBarCard : UIView
@property (nonatomic) BOOL usesHostGlass;
- (void)syncWithTransport;
- (CGRect)artworkFrameInView:(UIView *)target;
@end

static UIView *makeAirPlayRoutePicker(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/Frameworks/AVKit.framework/AVKit", RTLD_LAZY);
    });
    Class cls = NSClassFromString(@"AVRoutePickerView");
    UIView *picker = cls ? [cls new] : [UIView new];
    picker.tintColor = UIColor.clearColor;
    picker.alpha = 0.02;
    @try {
        [picker setValue:UIColor.clearColor forKey:@"activeTintColor"];
    } @catch (__unused NSException *e) {}
    return picker;
}

@implementation SGRYouTubeBarCard {
    UIView *_glassHost;
    UIImageView *_artwork;
    SGMarqueeLabel *_titleLabel;
    SGMarqueeLabel *_artistLabel;
    UIView *_routeHolder;
    UIView *_routePicker;
    SGRGlyphView *_routeGlyph;
    SGRYTGlyphButton *_playBtn;
    UIView *_progressTrack;
    UIView *_progressFill;
    NSTimer *_timer;
    NSString *_loadedVID;
    id _routeObserver;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.clipsToBounds = YES;
    self.layer.cornerRadius = kCardRadius;
    self.layer.cornerCurve = kCACornerCurveContinuous;

    _glassHost = [[UIView alloc] initWithFrame:self.bounds];
    _glassHost.userInteractionEnabled = NO;
    _glassHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:_glassHost];

    _artwork = [UIImageView new];
    _artwork.contentMode = UIViewContentModeScaleAspectFill;
    _artwork.clipsToBounds = YES;
    _artwork.layer.cornerRadius = 20.0;
    _artwork.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    [self addSubview:_artwork];

    _titleLabel = [SGMarqueeLabel new];
    _titleLabel.font = SGRFont(UIFontTextStyleSubheadline, UIFontWeightSemibold, UIContentSizeCategoryLarge);
    _titleLabel.textColor = SGRPrimary();
    [self addSubview:_titleLabel];

    _artistLabel = [SGMarqueeLabel new];
    _artistLabel.font = SGRFont(UIFontTextStyleFootnote, UIFontWeightRegular, UIContentSizeCategoryLarge);
    _artistLabel.textColor = SGRSecondary();
    [self addSubview:_artistLabel];

    _routeHolder = [UIView new];
    _routePicker = makeAirPlayRoutePicker();
    [_routeHolder addSubview:_routePicker];

    _routeGlyph = [[SGRGlyphView alloc] initWithSymbol:@"airplayaudio" pointSize:18 weight:UIImageSymbolWeightRegular];
    _routeGlyph.userInteractionEnabled = NO;
    _routeGlyph.isAccessibilityElement = NO;
    _routeGlyph.tintColor = SGRSecondary();
    [_routeHolder addSubview:_routeGlyph];
    [self addSubview:_routeHolder];

    _playBtn = [SGRYTGlyphButton buttonWithSymbol:@"play.fill" pointSize:19 weight:UIImageSymbolWeightSemibold label:@"Play or Pause"];
    _playBtn.onTap = ^{
        BOOL wasPaused = [[SGYouTubeTransport shared] isPaused];
        SGPlayFeedback(wasPaused ? SGFeedbackPlay : SGFeedbackPause);
        [[SGYouTubeTransport shared] togglePlayPause];
    };
    [self addSubview:_playBtn];

    _progressTrack = [UIView new];
    _progressTrack.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    _progressTrack.layer.cornerRadius = 1.0;
    _progressTrack.clipsToBounds = YES;
    [self addSubview:_progressTrack];

    _progressFill = [UIView new];
    _progressFill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.92];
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
    _routeObserver = [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf updateRouteTint];
        });
    }];
    [self ensureGlass];
    [self updateRouteTint];
    [self syncWithTransport];
    return self;
}

- (void)dealloc {
    [_timer invalidate];
    if (_routeObserver) [NSNotificationCenter.defaultCenter removeObserver:_routeObserver];
}

- (void)ensureGlass {
    if (_usesHostGlass) {
        _glassHost.hidden = YES;
        return;
    }
    _glassHost.hidden = NO;
    if (self.bounds.size.width < 10 || self.bounds.size.height < 10) return;
    CGFloat radius = MIN(kCardRadius, _glassHost.bounds.size.height * 0.5);
    UIView *pane = SGGlassFor(_glassHost, kBarGlassKey);
    if (pane.overrideUserInterfaceStyle != UIUserInterfaceStyleDark) pane.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    pane.frame = _glassHost.bounds;
    SGShapeGlass(pane, radius, NO);
    SGRDarkenGlass(pane, kBarDimKey, radius, SGRBarDim);
    SGRGlassFilm(_glassHost, kBarFilmKey, pane, radius);
}

- (CGRect)artworkFrameInView:(UIView *)target {
    if (!target || !_artwork.window) return CGRectNull;
    return [_artwork convertRect:_artwork.bounds toView:target];
}

- (void)nextTapped {
    SGPlayFeedback(SGFeedbackSkip);
    [[SGYouTubeTransport shared] skipNext];
}

- (void)prevTapped {
    SGPlayFeedback(SGFeedbackSkip);
    [[SGYouTubeTransport shared] skipPrevious];
}

- (void)openPlayer {
    SGRPresentYouTubeFullPlayer();
}

- (void)updateRouteTint {
    BOOL ext = isExternalAudioRouteActive();
    _routeGlyph.tintColor = ext ? SGRAccent() : SGRSecondary();
}

- (void)syncWithTransport {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    SGYouTubeCandidate *c = xt.currentTrack;
    if (!c) return;
    NSString *cleanTitle = nil, *cleanArtist = nil;
    SGYouTubeParseTitleAndArtist(c.title ?: @"YouTube", c.channelName ?: @"YouTube", &cleanTitle, &cleanArtist);
    _titleLabel.text = cleanTitle;
    _artistLabel.text = cleanArtist;
    if (xt.artworkImage) {
        _artwork.image = xt.artworkImage;
        _loadedVID = [c.videoID copy];
    } else if (![_loadedVID isEqualToString:c.videoID]) {
        _loadedVID = [c.videoID copy];
        __weak SGRYouTubeBarCard *weakSelf = self;
        NSString *vid = [c.videoID copy];
        SGYouTubeFetchBestArtwork(vid, c.thumbnailURL, ^(UIImage *img) {
            SGRYouTubeBarCard *sc = weakSelf;
            if (!sc || ![sc->_loadedVID isEqualToString:vid] || !img) return;
            sc->_artwork.image = img;
        });
    }
    BOOL paused = [xt isPaused];
    [_playBtn setSymbol:(paused ? @"play.fill" : @"pause.fill") animated:(self.window != nil)];
    [self updateRouteTint];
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
    [self ensureGlass];
    CGRect b = self.bounds;
    CGFloat h = b.size.height;
    CGFloat w = b.size.width;
    if (w < 40.0 || h < 20.0) return;

    self.layer.cornerRadius = MIN(kCardRadius, h * 0.5);
    BOOL inRow = SGRTabBarMinimized();
    BOOL hideConnect = SGFlag(SGRHideBarConnect, NO) || (inRow && !SGHidden(SGRKeyBarInlineConnect));

    _artwork.frame = CGRectMake(8.0, round((h - 40.0) * 0.5), 40.0, 40.0);
    _artwork.layer.cornerRadius = 20.0;
    _artwork.layer.cornerCurve = kCACornerCurveContinuous;

    CGFloat btnW = 36.0;
    CGFloat rightEdge = w - 8.0;
    _playBtn.frame = CGRectMake(rightEdge - btnW, round((h - 40.0) * 0.5), btnW, 40.0);
    rightEdge = CGRectGetMinX(_playBtn.frame) - 2.0;

    _routeHolder.hidden = NO;
    _routeHolder.frame = CGRectMake(rightEdge - 34.0, round((h - 40.0) * 0.5), 34.0, 40.0);
    _routePicker.frame = _routeHolder.bounds;
    _routeGlyph.center = CGPointMake(CGRectGetMidX(_routeHolder.bounds), CGRectGetMidY(_routeHolder.bounds));
    _routeHolder.alpha = hideConnect ? 0.0 : 1.0;
    _routeHolder.userInteractionEnabled = !hideConnect;
    if (!hideConnect) {
        rightEdge = CGRectGetMinX(_routeHolder.frame) - 4.0;
    }

    CGFloat textX = CGRectGetMaxX(_artwork.frame) + 8.0;
    CGFloat textW = MAX(20.0, rightEdge - textX - 4.0);
    CGFloat titleH = ceil(_titleLabel.font.lineHeight);
    CGFloat artistH = ceil(_artistLabel.font.lineHeight);
    BOOL two = !inRow && _artistLabel.text.length > 0;
    CGFloat shared = 2.0;
    CGFloat top = round((h - titleH - (two ? artistH - shared : 0.0)) * 0.5);
    _titleLabel.frame = CGRectMake(textX, top, textW, titleH);
    _artistLabel.frame = CGRectMake(textX, top + titleH - shared, textW, artistH);
    _artistLabel.hidden = NO;
    _artistLabel.alpha = two ? 1.0 : 0.0;

    CGFloat maxTrackW = MAX(0.0, rightEdge - textX - 6.0);
    CGFloat progW = inRow ? maxTrackW : MAX(0.0, MIN(maxTrackW, w - 160.0));
    _progressTrack.frame = CGRectMake(textX, h - 5.0, progW, 2.0);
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
    self.tableView.separatorColor = [UIColor colorWithWhite:1.0 alpha:0.10];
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
        cell.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    }
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    SGYouTubeCandidate *c = indexPath.section == 0 ? xt.currentTrack
        : indexPath.section == 1 ? xt.userQueue[indexPath.row]
        : xt.radioQueue[indexPath.row];
    cell.representedVID = c.videoID;

    NSString *parsedTitle = nil, *parsedArtist = nil;
    SGYouTubeParseTitleAndArtist(c.title ?: c.videoID, c.channelName ?: @"YouTube", &parsedTitle, &parsedArtist);
    NSString *dur = c.durationSeconds > 0 ? ytFormatMMSS(c.durationSeconds) : @"YouTube";
    UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
    cfg.text = parsedTitle;
    cfg.secondaryText = [NSString stringWithFormat:@"%@ · %@", parsedArtist, dur];
    cfg.textProperties.numberOfLines = 1;
    cfg.textProperties.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
    cfg.textProperties.color = indexPath.section == 0 ? SGRAccent() : UIColor.labelColor;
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

#pragma mark - 1:1 Redesigned YouTube Full Player

@interface SGRYouTubePlayerController : UIViewController <UIGestureRecognizerDelegate, UIViewControllerTransitioningDelegate, UIViewControllerAnimatedTransitioning>
- (UIView *)morphSheetView;
- (UIImage *)currentArtworkImage;
- (CGRect)stageArtworkFrameInView:(UIView *)target;
@end

static __weak SGRYouTubePlayerController *sg_fullPlayer;

@interface UIButton (SGRYouTubeHeaderPress)
- (void)sgr_headerDown;
- (void)sgr_headerUp;
@end

@implementation SGRYouTubePlayerController {
    UIView *_sheet;
    SGRArtworkField *_field;
    UIView *_visualiser;

    UIButton *_closeBtn;
    SGRMediaModeSegment *_modeSegment;
    UIButton *_moreBtn;

    UIView *_videoWrap;
    SGRVideoSurfaceView *_videoSurface;

    UIView *_coverStage;
    UIImageView *_coverArtwork;
    UIView *_hold2xBadge;
    UILongPressGestureRecognizer *_coverHold2x;

    UIView *_lyricsThumb;
    UIImageView *_lyricsThumbImage;
    UIView *_lyricsStage;
    SGRKaraokeView *_karaokeView;
    UILabel *_lyricsEmptyLabel;
    BOOL _lyricsAlone;
    NSTimer *_lyricsRestTimer;
    UITapGestureRecognizer *_lyricsWakeTap;

    UIView *_infoRow;
    SGMarqueeLabel *_titleLabel;
    UIButton *_artistButton;
    SGMarqueeLabel *_artistLabel;
    SGRYTGlyphButton *_infoActionBtn;

    UIView *_controlsBlock;
    SGRYTCapsuleScrubber *_scrubber;
    UILabel *_elapsedLabel;
    UILabel *_remainingLabel;
    BOOL _showTotalDuration;

    SGRYTGlyphButton *_shuffleBtn;
    SGRYTGlyphButton *_prevBtn;
    SGRYTGlyphButton *_playBtn;
    SGRYTGlyphButton *_nextBtn;
    SGRYTGlyphButton *_repeatBtn;
    UIView *_repeatDot;

    UIView *_volumeRow;

    UIView *_footerRow;
    SGRGlyphButton *_footerLyricsBtn;
    UIView *_footerRouteWrap;
    UIView *_footerRoutePicker;
    SGRGlyphView *_footerRouteGlyph;
    SGRGlyphButton *_footerQueueBtn;

    UIPanGestureRecognizer *_dismissPan;
    SGRYTStageMode _stageMode;
    SGRYTStageMode _lastMediaStage; // Video or Cover when exiting lyrics
    BOOL _draggingScrubber;
    BOOL _holding2x;
    float _rateBefore2x;
    BOOL _coverPausedScale;
    NSString *_loadedArtVID;
    NSString *_loadedColorVID;
    UIColor *_coverAccent;
    BOOL _hideShuffle;
    BOOL _hideRepeat;
    BOOL _presenting;

    CADisplayLink *_displayLink;
    id _transportObs;
    id _playlistObs;
    id _lyricsObs;
    id _fluidObs;
    id _routeObs;

    // 1:1 PlayerMorph.x card-morph engine
    BOOL _morphActive;
    BOOL _morphClosingDismiss;
    CGRect _morphCard;
    CGFloat _morphCardRadius;
    CGRect _morphBarArt;
    CGRect _morphStageArtInSheet;
    CGFloat _morphStageRadius;
    UIView *_morphBgSheet;
    CALayer *_morphMask;
    UIImageView *_morphFlyingArt;
    UIView *_morphBarSnapshot;
    __weak UIView *_morphHiddenBar;
    CGFloat _morphProgress;
    CGFloat _morphTarget;
    CGFloat _morphVelocity;
    CADisplayLink *_morphLink;
    __weak id<UIViewControllerContextTransitioning> _activeTransitionCtx;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (UIView *)morphSheetView {
    return _sheet;
}

- (UIImage *)currentArtworkImage {
    return _coverArtwork.image ?: [SGYouTubeTransport shared].artworkImage;
}

- (CGRect)stageArtworkFrameInView:(UIView *)target {
    if (!target || !self.viewIfLoaded) return CGRectNull;
    [self.viewIfLoaded layoutIfNeeded];
    UIView *v = (_stageMode == SGRYTStageCover) ? _coverArtwork : _videoSurface;
    if (!v || CGRectIsEmpty(v.bounds)) return CGRectNull;
    return [v convertRect:v.bounds toView:target];
}

static UIButton *makeHeaderCircleButton(NSString *symbol, NSString *label) {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.baseForegroundColor = UIColor.whiteColor;
    cfg.image = [UIImage systemImageNamed:symbol];
    cfg.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
    cfg.contentInsets = NSDirectionalEdgeInsetsZero;
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    btn.bounds = CGRectMake(0, 0, SGRGlassCircleSize, SGRGlassCircleSize);
    btn.accessibilityLabel = label;
    SGRGlassInside(btn, kPlayerGlassKey, SGRGlassCircleSize);
    [btn addTarget:btn action:@selector(sgr_headerDown) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [btn addTarget:btn action:@selector(sgr_headerUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchDragExit | UIControlEventTouchCancel];
    return btn;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = UIColor.clearColor;
    _hideShuffle = SGFlag(SGRKeyPlayerHideShuffle, NO);
    _hideRepeat = SGFlag(SGRKeyPlayerHideRepeat, NO);

    _sheet = [UIView new];
    _sheet.backgroundColor = SGRNeutralField();
    _sheet.layer.cornerCurve = kCACornerCurveContinuous;
    _sheet.clipsToBounds = YES;
    [self.view addSubview:_sheet];

    _field = [[SGRArtworkField alloc] initWithFrame:UIScreen.mainScreen.bounds];
    _field.showsBackdrop = YES;
    _field.bleed = UIEdgeInsetsMake(200, 0, 200, 0);
    [_sheet addSubview:_field];
    [self applyBackgroundKindAnimated:NO];

    // Header row matching PlayerHeader.x + Apple Music Song | Video Liquid Glass capsule switcher
    _closeBtn = makeHeaderCircleButton(@"chevron.down", @"Minimize Player");
    [_closeBtn addTarget:self action:@selector(dismissSelf) forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:_closeBtn];

    __weak SGRYouTubePlayerController *weakSelf = self;
    _modeSegment = [SGRMediaModeSegment new];
    _modeSegment.selectedIndex = 1;
    _modeSegment.onSelect = ^(NSInteger idx) {
        [weakSelf setStageMode:(idx == 1 ? SGRYTStageVideo : SGRYTStageCover) animated:YES];
    };
    [_sheet addSubview:_modeSegment];

    _moreBtn = makeHeaderCircleButton(@"ellipsis", @"More Options");
    _moreBtn.showsMenuAsPrimaryAction = YES;
    [_sheet addSubview:_moreBtn];

    // Video Stage (floating video over field; transport/status controls live inside surface HUD & auto-hide)
    _videoWrap = [UIView new];
    [_sheet addSubview:_videoWrap];

    _videoSurface = [[SGRVideoSurfaceView alloc] initWithFrame:CGRectZero];
    _videoSurface.standaloneMode = YES;
    _videoSurface.onClose = ^{
        [weakSelf setStageMode:SGRYTStageCover animated:YES];
    };
    _videoSurface.onOpenPicker = ^(UIView *src) {
        SGRPresentYouTubeQueueSheet(weakSelf);
    };
    [_videoWrap addSubview:_videoSurface];

    // Cover Stage (matching PlayerArtwork.x: 392x392 r=12 + SGRShadowPlate + 0.84 paused shrink + 2x hold + Gestures + swipes)
    _coverStage = [UIView new];
    _coverStage.hidden = YES;
    _coverStage.alpha = 0;
    [_sheet addSubview:_coverStage];

    _coverArtwork = [UIImageView new];
    _coverArtwork.contentMode = UIViewContentModeScaleAspectFill;
    _coverArtwork.clipsToBounds = YES;
    _coverArtwork.layer.cornerRadius = SGRRadiusArtwork;
    _coverArtwork.layer.cornerCurve = kCACornerCurveContinuous;
    _coverArtwork.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    _coverArtwork.userInteractionEnabled = YES;
    SGRShadowPlate *plate = SGRShadowPlateIn(_coverStage, kShadowPlateKey);
    plate.cornerRadius = SGRRadiusArtwork;
    [_coverStage addSubview:_coverArtwork];

    _hold2xBadge = [UIView new];
    _hold2xBadge.alpha = 0;
    _hold2xBadge.transform = CGAffineTransformMakeScale(0.88, 0.88);
    _hold2xBadge.userInteractionEnabled = NO;
    _hold2xBadge.bounds = CGRectMake(0, 0, 92, 34);
    SGRGlassCapsuleInside(_hold2xBadge, kHoldBadgeGlassKey, _hold2xBadge.bounds.size, NO);
    UILabel *hold2xLabel = [UILabel new];
    hold2xLabel.textAlignment = NSTextAlignmentCenter;
    hold2xLabel.frame = _hold2xBadge.bounds;
    {
        NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:@"2×  " attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.95],
        }];
        UIImage *ffImg = [UIImage systemImageNamed:@"forward.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]];
        if (ffImg) {
            NSTextAttachment *att = [NSTextAttachment new];
            att.image = [ffImg imageWithTintColor:[UIColor colorWithWhite:1.0 alpha:0.95] renderingMode:UIImageRenderingModeAlwaysOriginal];
            [attr appendAttributedString:[NSAttributedString attributedStringWithAttachment:att]];
        }
        hold2xLabel.attributedText = attr;
    }
    [_hold2xBadge addSubview:hold2xLabel];
    [_coverStage addSubview:_hold2xBadge];

    _coverHold2x = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleCoverHold:)];
    _coverHold2x.minimumPressDuration = 0.25;
    _coverHold2x.delegate = self;
    [_coverArtwork addGestureRecognizer:_coverHold2x];

    UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleCoverDoubleTap:)];
    doubleTap.numberOfTapsRequired = 2;
    [_coverArtwork addGestureRecognizer:doubleTap];

    UISwipeGestureRecognizer *swipeNext = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(nextTapped)];
    swipeNext.direction = UISwipeGestureRecognizerDirectionLeft;
    [_coverArtwork addGestureRecognizer:swipeNext];

    UISwipeGestureRecognizer *swipePrev = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(prevTapped)];
    swipePrev.direction = UISwipeGestureRecognizerDirectionRight;
    [_coverArtwork addGestureRecognizer:swipePrev];

    // Lyrics Overlay (PlayerLyrics.x + REAL SGRKaraokeView)
    _lyricsThumb = [UIView new];
    _lyricsThumb.alpha = 0;
    _lyricsThumb.hidden = YES;
    _lyricsThumb.userInteractionEnabled = YES;
    [_lyricsThumb addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(thumbCloseLyrics)]];
    SGRShadowPlate *thumbPlate = SGRShadowPlateIn(_lyricsThumb, kThumbShadowKey);
    thumbPlate.cornerRadius = SGRRadiusCover;
    _lyricsThumbImage = [UIImageView new];
    _lyricsThumbImage.contentMode = UIViewContentModeScaleAspectFill;
    _lyricsThumbImage.clipsToBounds = YES;
    _lyricsThumbImage.layer.cornerRadius = SGRRadiusCover;
    _lyricsThumbImage.layer.cornerCurve = kCACornerCurveContinuous;
    [_lyricsThumb addSubview:_lyricsThumbImage];
    [_sheet addSubview:_lyricsThumb];

    _lyricsStage = [UIView new];
    _lyricsStage.alpha = 0;
    _lyricsStage.hidden = YES;
    [_sheet addSubview:_lyricsStage];

    _karaokeView = [[SGRKaraokeView alloc] initWithFrame:CGRectZero];
    _karaokeView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _karaokeView.keepsSing = YES;
    _karaokeView.browsingBegan = ^(BOOL onward) {
        SGRYouTubePlayerController *sc = weakSelf;
        if (!sc) return;
        if (onward) [sc setLyricsAlone:YES animated:YES];
        else [sc wakeLyricsControls];
    };
    [_lyricsStage addSubview:_karaokeView];

    _lyricsEmptyLabel = [UILabel new];
    _lyricsEmptyLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    _lyricsEmptyLabel.textColor = SGRSecondary();
    _lyricsEmptyLabel.textAlignment = NSTextAlignmentCenter;
    _lyricsEmptyLabel.numberOfLines = 2;
    _lyricsEmptyLabel.hidden = YES;
    [_lyricsStage addSubview:_lyricsEmptyLabel];

    // Information Row (Title + Tappable Artist/Channel + Action)
    _infoRow = [UIView new];
    [_sheet addSubview:_infoRow];

    _titleLabel = [SGMarqueeLabel new];
    _titleLabel.font = SGRFont(UIFontTextStyleTitle3, UIFontWeightBold, UIContentSizeCategoryExtraLarge);
    _titleLabel.textColor = SGRPrimary();
    [_infoRow addSubview:_titleLabel];

    _artistButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [_artistButton addTarget:self action:@selector(artistTapped) forControlEvents:UIControlEventTouchUpInside];
    _artistLabel = [SGMarqueeLabel new];
    _artistLabel.font = SGRFont(UIFontTextStyleBody, UIFontWeightRegular, UIContentSizeCategoryExtraLarge);
    _artistLabel.textColor = SGRSecondary();
    _artistLabel.userInteractionEnabled = NO;
    [_artistButton addSubview:_artistLabel];
    [_infoRow addSubview:_artistButton];

    _infoActionBtn = [SGRYTGlyphButton buttonWithSymbol:@"plus.circle" pointSize:24 weight:UIImageSymbolWeightSemibold label:@"Save to Liked Songs"];
    _infoActionBtn.glyph.tintColor = [UIColor colorWithWhite:1.0 alpha:0.7];
    _infoActionBtn.onTap = ^{
        SGYouTubeCandidate *cur = [SGYouTubeTransport shared].currentTrack;
        if (!cur.videoID.length) return;
        SGYouTubePlaylistStore *store = [SGYouTubePlaylistStore shared];
        if ([store isVideoSavedAnywhere:cur.videoID]) {
            SGRPresentYouTubePlaylistPicker(cur, weakSelf);
        } else {
            SGPlayFeedback(SGFeedbackAdd);
            [store addCandidate:cur toPlaylist:SGYouTubeLikedSongsURI playlistName:@"Liked Songs" atTop:YES completion:nil];
            [weakSelf updateSaveButtonAnimated:YES];
        }
    };
    UILongPressGestureRecognizer *saveHold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(openPlaylistPickerFromSave)];
    saveHold.minimumPressDuration = 0.35;
    [_infoActionBtn addGestureRecognizer:saveHold];
    [_infoRow addSubview:_infoActionBtn];

    // Bottom Controls Block (Scrubber + Transport + Volume + Footer)
    _controlsBlock = [UIView new];
    [_sheet addSubview:_controlsBlock];

    _scrubber = [SGRYTCapsuleScrubber new];
    _scrubber.onScrubBegan = ^{
        SGRYouTubePlayerController *sc = weakSelf;
        if (!sc) return;
        sc->_draggingScrubber = YES;
        sc->_dismissPan.enabled = NO;
        [sc cancelLyricsRest];
    };
    _scrubber.onScrubChanged = ^(double pos) {
        SGRYouTubePlayerController *sc = weakSelf;
        if (!sc) return;
        [sc updateTimeLabelsAt:pos duration:sc->_scrubber.maximumValue];
    };
    _scrubber.onScrubEnded = ^(double pos) {
        SGRYouTubePlayerController *sc = weakSelf;
        if (!sc) return;
        sc->_draggingScrubber = NO;
        sc->_dismissPan.enabled = YES;
        [[SGYouTubeTransport shared] seekToSeconds:pos];
        [sc restartLyricsRestIfNeeded];
    };
    [_controlsBlock addSubview:_scrubber];

    _elapsedLabel = [UILabel new];
    _elapsedLabel.font = SGRMonospacedDigitsFont([UIFont systemFontOfSize:11 weight:UIFontWeightRegular]);
    _elapsedLabel.textColor = SGRSecondary();
    [_controlsBlock addSubview:_elapsedLabel];

    _remainingLabel = [UILabel new];
    _remainingLabel.font = SGRMonospacedDigitsFont([UIFont systemFontOfSize:11 weight:UIFontWeightRegular]);
    _remainingLabel.textColor = SGRSecondary();
    _remainingLabel.textAlignment = NSTextAlignmentRight;
    _remainingLabel.userInteractionEnabled = YES;
    [_remainingLabel addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggleRemainingMode)]];
    [_controlsBlock addSubview:_remainingLabel];

    // Transport Row (Exact PlayerControls.x sizes: 32pt skip, 44pt play, 20pt shuffle/repeat + 4pt dot)
    _shuffleBtn = [SGRYTGlyphButton buttonWithSymbol:@"shuffle" pointSize:20 weight:UIImageSymbolWeightMedium label:@"Shuffle Queue"];
    _shuffleBtn.alpha = _hideShuffle ? 0 : 1;
    _shuffleBtn.userInteractionEnabled = !_hideShuffle;
    _shuffleBtn.onTap = ^{ [weakSelf shuffleTapped]; };
    [_controlsBlock addSubview:_shuffleBtn];

    _prevBtn = [SGRYTGlyphButton buttonWithSymbol:@"backward.fill" pointSize:32 weight:UIImageSymbolWeightRegular label:@"Previous"];
    _prevBtn.onTap = ^{ [weakSelf prevTapped]; };
    [_controlsBlock addSubview:_prevBtn];

    _playBtn = [SGRYTGlyphButton buttonWithSymbol:@"pause.fill" pointSize:44 weight:UIImageSymbolWeightRegular label:@"Play or Pause"];
    _playBtn.pressScale = 0.85;
    _playBtn.onTap = ^{ [weakSelf playTapped]; };
    [_controlsBlock addSubview:_playBtn];

    _nextBtn = [SGRYTGlyphButton buttonWithSymbol:@"forward.fill" pointSize:32 weight:UIImageSymbolWeightRegular label:@"Next"];
    _nextBtn.onTap = ^{ [weakSelf nextTapped]; };
    [_controlsBlock addSubview:_nextBtn];

    _repeatBtn = [SGRYTGlyphButton buttonWithSymbol:@"repeat" pointSize:20 weight:UIImageSymbolWeightMedium label:@"Repeat"];
    _repeatBtn.alpha = _hideRepeat ? 0 : 1;
    _repeatBtn.userInteractionEnabled = !_hideRepeat;
    _repeatBtn.onTap = ^{ [weakSelf repeatTapped]; };
    [_controlsBlock addSubview:_repeatBtn];

    _repeatDot = [UIView new];
    _repeatDot.layer.cornerRadius = 2.0;
    _repeatDot.userInteractionEnabled = NO;
    _repeatDot.hidden = YES;
    [_repeatBtn addSubview:_repeatDot];

    // System Volume Row (reuses real PlayerVolume.m SGRVolumeRow when SGRPlayerVolumeOn() is YES)
    if (SGRPlayerVolumeOn()) {
        _volumeRow = SGRPlayerMakeVolumeRow();
        [_controlsBlock addSubview:_volumeRow];
    }

    // Lowered 3-Glyph Footer Row (Exact PlayerFooter.x layout: 0.2 / 0.5 / 0.8 * w)
    _footerRow = [UIView new];
    [_sheet addSubview:_footerRow];

    _footerLyricsBtn = [SGRGlyphButton buttonWithSymbol:@"quote.bubble" pointSize:20 title:@"Lyrics"];
    _footerLyricsBtn.glyph.tintColor = SGRSecondary();
    if (SGRPlayerSpotifyIcons()) SGRPlayerEncoreGlyphIn(_footerLyricsBtn, @"lyrics");
    _footerLyricsBtn.onTap = ^{ [weakSelf lyricsTapped]; };
    [_footerRow addSubview:_footerLyricsBtn];

    _footerRouteWrap = [UIView new];
    _footerRoutePicker = makeAirPlayRoutePicker();
    [_footerRouteWrap addSubview:_footerRoutePicker];
    _footerRouteGlyph = [[SGRGlyphView alloc] initWithSymbol:@"airplayaudio" pointSize:20 weight:UIImageSymbolWeightRegular];
    _footerRouteGlyph.userInteractionEnabled = NO;
    _footerRouteGlyph.isAccessibilityElement = NO;
    _footerRouteGlyph.tintColor = SGRSecondary();
    [_footerRouteWrap addSubview:_footerRouteGlyph];
    [_footerRow addSubview:_footerRouteWrap];

    _footerQueueBtn = [SGRGlyphButton buttonWithSymbol:@"list.bullet" pointSize:20 title:@"Queue"];
    _footerQueueBtn.glyph.tintColor = SGRSecondary();
    if (SGRPlayerSpotifyIcons()) SGRPlayerEncoreGlyphIn(_footerQueueBtn, @"queue");
    _footerQueueBtn.onTap = ^{ [weakSelf queueTapped]; };
    [_footerRow addSubview:_footerQueueBtn];

    _dismissPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDismissPan:)];
    _dismissPan.delegate = self;
    [_sheet addGestureRecognizer:_dismissPan];

    _lyricsWakeTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(wakeLyricsControls)];
    _lyricsWakeTap.cancelsTouchesInView = NO;
    _lyricsWakeTap.delegate = self;
    _lyricsWakeTap.enabled = NO;
    [_sheet addGestureRecognizer:_lyricsWakeTap];

    _transportObs = [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubeTransportStateDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf syncUI]; });
    }];
    _playlistObs = [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubePlaylistsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf updateSaveButtonAnimated:NO]; });
    }];
    _lyricsObs = [NSNotificationCenter.defaultCenter addObserverForName:SGKaraokeLinesKeptNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGRYouTubePlayerController *sc = weakSelf;
            if (!sc) return;
            NSString *playing = SGKaraokePlayingTrack();
            if ([note.object isEqual:playing]) {
                [sc refreshLyricsAvailability];
            }
        });
    }];
    _fluidObs = [NSNotificationCenter.defaultCenter addObserverForName:SGRFluidSettingsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf applyBackgroundKindAnimated:YES]; });
    }];
    _routeObs = [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf updateAccentColors]; });
    }];

    _lastMediaStage = SGRYTStageVideo;
    _stageMode = SGRYTStageVideo;
    [SGYouTubeTransport shared].videoSurfaceVisible = YES;
    [self syncUI];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [SGYouTubeTransport shared].videoSurfaceVisible = (_stageMode == SGRYTStageVideo);
    if (!_displayLink) {
        _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
        _displayLink.preferredFrameRateRange = CAFrameRateRangeMake(80, 120, 120);
        [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
    [self restartLyricsRestIfNeeded];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (!self.beingDismissed && self.presentingViewController) return;
    [_lyricsRestTimer invalidate];
    _lyricsRestTimer = nil;
    [_displayLink invalidate];
    _displayLink = nil;
    [SGYouTubeTransport shared].videoSurfaceVisible = NO;
}

- (void)dealloc {
    [_lyricsRestTimer invalidate];
    [_displayLink invalidate];
    [_morphLink invalidate];
    if (_morphHiddenBar) _morphHiddenBar.alpha = 1.0;
    if (_transportObs) [NSNotificationCenter.defaultCenter removeObserver:_transportObs];
    if (_playlistObs) [NSNotificationCenter.defaultCenter removeObserver:_playlistObs];
    if (_lyricsObs) [NSNotificationCenter.defaultCenter removeObserver:_lyricsObs];
    if (_fluidObs) [NSNotificationCenter.defaultCenter removeObserver:_fluidObs];
    if (_routeObs) [NSNotificationCenter.defaultCenter removeObserver:_routeObs];
}

#pragma mark - Background Field & Visualizer

- (void)applyBackgroundKindAnimated:(BOOL)animated {
    SGRPlayerBackgroundKind kind = SGRPlayerBackground();
    _field.flows = (kind == SGRPlayerBackgroundColours);
    _field.fluid = (kind >= SGRPlayerBackgroundFluid);
    if (kind == SGRPlayerBackgroundVisualiser) {
        if (!_visualiser) {
            _visualiser = SGRPlayerVisualiserPreview();
            [_sheet insertSubview:_visualiser aboveSubview:_field];
            _visualiser.frame = _sheet.bounds;
        }
        _visualiser.hidden = NO;
    } else {
        _visualiser.hidden = YES;
    }
    BOOL paused = [[SGYouTubeTransport shared] isPaused];
    _field.motionHeld = paused || (kind == SGRPlayerBackgroundVisualiser) || (_stageMode == SGRYTStageVideo);
}

#pragma mark - Accent Colors (Follow the Cover)

- (UIColor *)activeAccentColor {
    return (SGRPlayerFollowsCover() && _coverAccent) ? _coverAccent : SGRAccent();
}

- (void)openPlaylistPickerFromSave:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    SGYouTubeCandidate *cur = [SGYouTubeTransport shared].currentTrack;
    if (!cur.videoID.length) return;
    SGPlayFeedback(SGFeedbackGrab);
    SGRPresentYouTubePlaylistPicker(cur, self);
}

- (void)updateSaveButtonAnimated:(BOOL)animated {
    SGYouTubeCandidate *cur = [SGYouTubeTransport shared].currentTrack;
    BOOL saved = cur.videoID.length && [[SGYouTubePlaylistStore shared] isVideoSavedAnywhere:cur.videoID];
    BOOL plainCheck = SGRPlainCheckOn();
    NSString *sym = saved ? (plainCheck ? @"checkmark" : @"checkmark.circle.fill") : @"plus.circle";
    CGFloat pt = (saved && plainCheck) ? 19.0 : 24.0;
    _infoActionBtn.glyph.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightSemibold];
    [_infoActionBtn setSymbol:sym animated:animated];
    _infoActionBtn.glyph.tintColor = saved ? [self activeAccentColor] : [UIColor colorWithWhite:1.0 alpha:0.7];
    _infoActionBtn.accessibilityLabel = saved ? @"Edit Playlists" : @"Save to Liked Songs";
    if (animated && self.view.window) {
        _infoActionBtn.transform = CGAffineTransformMakeScale(0.82, 0.82);
        SGRAnimate(SGRMotionPress, ^{
            self->_infoActionBtn.transform = CGAffineTransformIdentity;
        }, nil);
    }
}

- (void)updateAccentColors {
    UIColor *accent = [self activeAccentColor];
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];

    [_shuffleBtn.glyph setTintColor:xt.shuffleEnabled ? accent : SGRSecondary()];

    BOOL repOn = xt.repeatMode != SGYouTubeRepeatOff;
    [_repeatBtn setSymbol:(xt.repeatMode == SGYouTubeRepeatOne ? @"repeat.1" : @"repeat") animated:NO];
    _repeatBtn.glyph.tintColor = repOn ? accent : SGRSecondary();
    _repeatDot.backgroundColor = accent;
    _repeatDot.hidden = !repOn;

    BOOL lyricsOpen = (_stageMode == SGRYTStageLyrics);
    [_footerLyricsBtn.glyph setSymbol:(lyricsOpen ? @"quote.bubble.fill" : @"quote.bubble") animated:(self.view.window != nil)];
    _footerLyricsBtn.glyph.tintColor = lyricsOpen ? SGRPrimary() : SGRSecondary();
    _footerRouteGlyph.tintColor = isExternalAudioRouteActive() ? accent : SGRSecondary();

    [self updateSaveButtonAnimated:NO];
}

- (void)extractCoverAccent:(UIImage *)image forVideoID:(NSString *)vid {
    if (!SGRPlayerFollowsCover() || !image || ([vid isEqualToString:_loadedColorVID] && _coverAccent)) return;
    _loadedColorVID = [vid copy];
    __weak SGRYouTubePlayerController *weakSelf = self;
    [SGRPalette paletteForImage:image request:(SGRPaletteRequest){.flow = YES} completion:^(SGRPalette *palette) {
        SGRYouTubePlayerController *sc = weakSelf;
        if (!sc || ![sc->_loadedColorVID isEqualToString:vid]) return;
        UIColor *best = nil;
        CGFloat bestSat = -1;
        for (UIColor *col in palette.flowColors) {
            CGFloat h, s, v, a;
            if ([col getHue:&h saturation:&s brightness:&v alpha:&a] && s > bestSat && s > 0.25 && v > 0.25) {
                best = col;
                bestSat = s;
            }
        }
        sc->_coverAccent = best;
        [sc updateAccentColors];
    }];
}

#pragma mark - Stage Transitions (Video <-> Cover <-> Real SGRKaraokeView Lyrics)

- (void)thumbCloseLyrics {
    if (_stageMode == SGRYTStageLyrics && !_lyricsAlone) {
        [self setStageMode:_lastMediaStage animated:YES];
    }
}

- (void)refreshLyricsAvailability {
    NSString *track = SGKaraokePlayingTrack();
    NSArray *lines = track ? SGKaraokeLinesForTrack(track) : nil;
    BOOL looking = track && SGKaraokeLooking(track);
    if (lines.count) {
        _lyricsEmptyLabel.hidden = YES;
        _footerLyricsBtn.enabled = YES;
    } else if (_stageMode == SGRYTStageLyrics) {
        _lyricsEmptyLabel.text = looking ? @"Searching lyrics…" : @"No lyrics found for this video.";
        _lyricsEmptyLabel.hidden = NO;
    } else {
        _footerLyricsBtn.enabled = looking || (lines.count > 0) || !SGLyricsEnabled();
    }
}

- (void)cancelLyricsRest {
    [_lyricsRestTimer invalidate];
    _lyricsRestTimer = nil;
}

- (void)restartLyricsRestIfNeeded {
    [self cancelLyricsRest];
    if (_stageMode != SGRYTStageLyrics || [[SGYouTubeTransport shared] isPaused]) return;
    if (SGRLyricsHideMode() == SGRLyricsHideOff) return;
    __weak SGRYouTubePlayerController *weakSelf = self;
    _lyricsRestTimer = [NSTimer scheduledTimerWithTimeInterval:kLyricsRestSeconds repeats:NO block:^(NSTimer *timer) {
        [weakSelf setLyricsAlone:YES animated:YES];
    }];
}

- (void)wakeLyricsControls {
    [self setLyricsAlone:NO animated:YES];
    [self restartLyricsRestIfNeeded];
}

- (void)setLyricsAlone:(BOOL)alone animated:(BOOL)animated {
    if (_stageMode != SGRYTStageLyrics) alone = NO;
    if (_lyricsAlone == alone) return;
    _lyricsAlone = alone;
    _lyricsWakeTap.enabled = alone;
    BOOL keepTitle = (SGRLyricsHideMode() == SGRLyricsHideControls);
    CGFloat uiAlpha = alone ? 0.0 : 1.0;
    CGFloat topAlpha = (alone && !keepTitle) ? 0.0 : 1.0;
    _karaokeView.extrasHidden = alone;

    void (^apply)(void) = ^{
        self->_closeBtn.alpha = topAlpha;
        self->_modeSegment.alpha = topAlpha;
        self->_moreBtn.alpha = topAlpha;
        self->_lyricsThumb.alpha = topAlpha;
        self->_infoRow.alpha = topAlpha;
        self->_controlsBlock.alpha = uiAlpha;
        self->_footerRow.alpha = uiAlpha;
        [self layoutLyricsViewsForCurrentState];
    };
    if (animated && self.view.window) SGRAnimate(SGRMotionFade, apply, nil);
    else apply();
}

- (void)setStageMode:(SGRYTStageMode)mode animated:(BOOL)animated {
    SGRYTStageMode prevMode = _stageMode;
    if (mode != SGRYTStageLyrics) _lastMediaStage = mode;
    _stageMode = mode;
    [SGYouTubeTransport shared].videoSurfaceVisible = (mode == SGRYTStageVideo);
    _field.motionHeld = [[SGYouTubeTransport shared] isPaused] || (SGRPlayerBackground() == SGRPlayerBackgroundVisualiser) || (mode == SGRYTStageVideo);

    BOOL showVideo = (mode == SGRYTStageVideo);
    BOOL showCover = (mode == SGRYTStageCover);
    BOOL showLyrics = (mode == SGRYTStageLyrics);
    [_modeSegment setSelectedIndex:((showVideo || (showLyrics && _lastMediaStage == SGRYTStageVideo)) ? 1 : 0) animated:animated];

    if (!showLyrics) {
        _lyricsAlone = NO;
        _lyricsWakeTap.enabled = NO;
        [self cancelLyricsRest];
    } else {
        NSString *track = SGKaraokePlayingTrack();
        if (track && !SGKaraokeLinesForTrack(track) && !SGKaraokeLooking(track)) {
            SGKaraokeRequestLyrics(track);
        }
        [self refreshLyricsAvailability];
    }

    if (showVideo) _videoWrap.hidden = NO;
    if (showCover) _coverStage.hidden = NO;
    if (showLyrics) {
        _lyricsThumb.hidden = NO;
        _lyricsStage.hidden = NO;
        if (animated && self.view.window && prevMode != SGRYTStageLyrics) {
            UIView *src = (prevMode == SGRYTStageCover) ? (UIView *)_coverArtwork : (UIView *)_videoSurface;
            if (src && !CGRectIsEmpty(src.bounds)) {
                _lyricsThumb.frame = [src convertRect:src.bounds toView:_sheet];
                _lyricsThumbImage.frame = _lyricsThumb.bounds;
                SGRShadowPlate *tp = SGRShadowPlateIn(_lyricsThumb, kThumbShadowKey);
                tp.bounds = _lyricsThumb.bounds;
                tp.center = CGPointMake(CGRectGetMidX(_lyricsThumb.bounds), CGRectGetMidY(_lyricsThumb.bounds));
            }
        }
    }

    void (^apply)(void) = ^{
        self->_videoWrap.alpha = showVideo ? 1.0 : 0.0;
        self->_coverStage.alpha = showCover ? 1.0 : 0.0;
        self->_lyricsThumb.alpha = showLyrics ? 1.0 : 0.0;
        self->_lyricsStage.alpha = showLyrics ? 1.0 : 0.0;
        self->_closeBtn.alpha = 1.0;
        self->_modeSegment.alpha = 1.0;
        self->_moreBtn.alpha = 1.0;
        self->_infoRow.alpha = 1.0;
        self->_controlsBlock.alpha = 1.0;
        self->_footerRow.alpha = 1.0;
        [self layoutStageAndInfo];
        if (!showLyrics && animated && prevMode == SGRYTStageLyrics) {
            UIView *dst = showCover ? (UIView *)self->_coverArtwork : (UIView *)self->_videoSurface;
            if (dst && !CGRectIsEmpty(dst.bounds)) {
                self->_lyricsThumb.frame = [dst convertRect:dst.bounds toView:self->_sheet];
                self->_lyricsThumbImage.frame = self->_lyricsThumb.bounds;
                SGRShadowPlate *tp = SGRShadowPlateIn(self->_lyricsThumb, kThumbShadowKey);
                tp.bounds = self->_lyricsThumb.bounds;
                tp.center = CGPointMake(CGRectGetMidX(self->_lyricsThumb.bounds), CGRectGetMidY(self->_lyricsThumb.bounds));
            }
        }
    };
    void (^done)(BOOL) = ^(BOOL finished) {
        self->_videoWrap.hidden = (self->_stageMode != SGRYTStageVideo);
        self->_coverStage.hidden = (self->_stageMode != SGRYTStageCover);
        self->_lyricsThumb.hidden = (self->_stageMode != SGRYTStageLyrics);
        self->_lyricsStage.hidden = (self->_stageMode != SGRYTStageLyrics);
    };

    if (animated && self.view.window) {
        SGRAnimate(SGRMotionLayout, apply, done);
    } else {
        apply();
        done(YES);
    }
    [self updateAccentColors];
    if (showLyrics) [self restartLyricsRestIfNeeded];
}

#pragma mark - Cover Gestures (Hold 2x, Double-Tap Gestures, Swipe Skip)

- (void)handleCoverHold:(UILongPressGestureRecognizer *)gr {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    if (!xt.active) return;
    if (gr.state == UIGestureRecognizerStateBegan) {
        _holding2x = YES;
        _rateBefore2x = xt.playbackRate;
        xt.playbackRate = 2.0f;
        SGPlayFeedback(SGFeedbackGrab);
        SGRAnimate(SGRMotionPress, ^{
            self->_hold2xBadge.alpha = 1.0;
            self->_hold2xBadge.transform = CGAffineTransformIdentity;
        }, nil);
    } else if (gr.state == UIGestureRecognizerStateEnded || gr.state == UIGestureRecognizerStateCancelled) {
        if (!_holding2x) return;
        _holding2x = NO;
        xt.playbackRate = (_rateBefore2x > 0.45f && _rateBefore2x < 1.95f) ? _rateBefore2x : 1.0f;
        SGPlayFeedback(SGFeedbackRelease);
        SGRAnimate(SGRMotionExit, ^{
            self->_hold2xBadge.alpha = 0.0;
            self->_hold2xBadge.transform = CGAffineTransformMakeScale(0.92, 0.92);
        }, nil);
    }
}

- (void)handleCoverDoubleTap:(UITapGestureRecognizer *)gr {
    if (!SGEnabled(SGKeyGestures)) return;
    CGPoint pt = [gr locationInView:_coverArtwork];
    NSInteger cell = SGGestureCellAt(pt, _coverArtwork.bounds.size);
    NSArray<NSNumber *> *zones = SGGestureZones();
    if (cell < 0 || cell >= (NSInteger)zones.count) return;
    SGGestureAction action = (SGGestureAction)zones[(NSUInteger)cell].integerValue;
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    double cur = [xt currentTimeSeconds];
    double step = SGGestureStep();
    switch (action) {
        case SGGestureSeekBack:
            SGPlayFeedback(SGFeedbackSkip);
            [xt seekToSeconds:MAX(0, cur - step)];
            break;
        case SGGestureSeekForward:
            SGPlayFeedback(SGFeedbackSkip);
            [xt seekToSeconds:cur + step];
            break;
        case SGGesturePlayPause:
            [self playTapped];
            break;
        case SGGestureNextTrack:
            [self nextTapped];
            break;
        case SGGesturePreviousTrack:
            [self prevTapped];
            break;
        case SGGestureShuffle:
            [self shuffleTapped];
            break;
        case SGGestureRepeat:
            [self repeatTapped];
            break;
        case SGGestureNothing:
        default:
            break;
    }
}

#pragma mark - ⋯ Menu (Exact PlayerMenu.m Match)

- (UIMenu *)buildMoreMenu {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    NSMutableArray<UIMenuElement *> *children = [NSMutableArray array];

    // Quick row: Share / Add to Playlist / Add to Queue (exact PlayerMenu.m parity)
    __weak SGRYouTubePlayerController *weakSelf = self;
    NSString *parsedTitle = nil, *parsedArtist = nil;
    SGYouTubeParseTitleAndArtist(xt.currentTrack.title ?: @"YouTube", xt.currentTrack.channelName ?: @"YouTube", &parsedTitle, &parsedArtist);

    UIAction *shareAct = [UIAction actionWithTitle:@"Share" image:[UIImage systemImageNamed:@"square.and.arrow.up"] identifier:nil handler:^(UIAction *action) {
        NSString *vid = xt.currentTrack.videoID;
        if (!vid.length) return;
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://youtu.be/%@", vid]];
        UIActivityViewController *av = [[UIActivityViewController alloc] initWithActivityItems:@[u] applicationActivities:nil];
        SGPresentDark(av);
        [weakSelf presentViewController:av animated:YES completion:nil];
    }];
    UIAction *playlistAct = [UIAction actionWithTitle:@"Add to Playlist"
                                                image:[UIImage systemImageNamed:@"text.badge.plus"]
                                           identifier:nil
                                              handler:^(UIAction *action) {
        SGYouTubeCandidate *cur = xt.currentTrack;
        if (cur) SGRPresentYouTubePlaylistPicker(cur, weakSelf);
    }];
    UIAction *queueAct = [UIAction actionWithTitle:@"Add to Queue"
                                             image:[UIImage systemImageNamed:@"text.line.first.and.arrowtriangle.forward"]
                                        identifier:nil
                                           handler:^(UIAction *action) {
        SGYouTubeCandidate *cur = xt.currentTrack;
        if (cur) {
            SGPlayFeedback(SGFeedbackAdd);
            [xt addCandidateToQueue:cur];
        }
    }];
    [children addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[shareAct, playlistAct, queueAct]]];

    UIAction *artistAct = [UIAction actionWithTitle:[NSString stringWithFormat:@"More by %@", parsedArtist ?: @"Channel"]
                                              image:[UIImage systemImageNamed:@"music.mic"]
                                         identifier:nil
                                            handler:^(UIAction *action) {
        SGRPresentYouTubeSearchQuery(weakSelf, parsedArtist);
    }];
    UIAction *searchAct = [UIAction actionWithTitle:@"Search YouTube…"
                                              image:[UIImage systemImageNamed:@"magnifyingglass"]
                                         identifier:nil
                                            handler:^(UIAction *action) {
        SGRPresentYouTubeSearch(weakSelf);
    }];
    [children addObject:artistAct];
    [children addObject:searchAct];

    // Vitrine Speed, Pitch & Reverb popover
    NSMutableArray<NSString *> *spParts = [NSMutableArray array];
    if (fabs(xt.playbackRate - 1.0f) >= 0.01f) [spParts addObject:ytSpeedLabelText(xt.playbackRate)];
    if (SGPlayerReverb() > 0) [spParts addObject:[NSString stringWithFormat:@"Reverb %.0f%%", SGPlayerReverb()]];
    UIAction *soundAct = [UIAction actionWithTitle:@"Speed, Pitch & Reverb" image:[UIImage systemImageNamed:@"slider.horizontal.3"] identifier:nil handler:^(UIAction *action) {
        SGRYouTubePlayerController *sc = weakSelf;
        if (sc) SGPlayerShowSpeedPitchPanel(sc->_moreBtn);
    }];
    soundAct.subtitle = spParts.count ? [spParts componentsJoinedByString:@", "] : @"Normal";
    [children addObject:soundAct];

    // Vitrine Background Switcher (live without restart)
    SGRPlayerBackgroundKind curBg = SGRPlayerBackground();
    NSArray<NSArray *> *bgs = @[
        @[@(SGRPlayerBackgroundFluid), @"Show Fluid Artwork", @"drop"],
        @[@(SGRPlayerBackgroundVisualiser), @"Show Visualizer", @"waveform"],
        @[@(SGRPlayerBackgroundColours), @"Show Colors", @"paintpalette"],
        @[@(SGRPlayerBackgroundStill), @"Show Still Cover", @"photo"],
    ];
    NSMutableArray<UIAction *> *bgItems = [NSMutableArray array];
    for (NSArray *bg in bgs) {
        SGRPlayerBackgroundKind k = [bg[0] integerValue];
        if (k == curBg) continue;
        [bgItems addObject:[UIAction actionWithTitle:bg[1] image:[UIImage systemImageNamed:bg[2]] identifier:nil handler:^(UIAction *action) {
            SGSetInt(SGRKeyPlayerBackground, k);
            [weakSelf applyBackgroundKindAnimated:YES];
            SGRYouTubePlayerController *sc = weakSelf;
            if (sc) sc->_moreBtn.menu = [sc buildMoreMenu];
        }]];
    }
    if (bgItems.count) {
        [children addObject:[UIMenu menuWithTitle:@"Background" image:[UIImage systemImageNamed:@"sparkles"] identifier:nil options:0 children:bgItems]];
    }

    // Real Lyrics Source panel (matches PlayerMenu.m)
    NSString *track = SGKaraokePlayingTrack();
    if (track.length) {
        UIAction *lsAct = [UIAction actionWithTitle:@"Lyrics Source" image:[UIImage systemImageNamed:@"quote.bubble"] identifier:nil handler:^(UIAction *action) {
            SGRYouTubePlayerController *sc = weakSelf;
            if (sc) SGRPlayerPresentLyricsSourcePanel(sc->_moreBtn);
        }];
        lsAct.subtitle = SGLyricsCreditFor(track);
        [children addObject:lsAct];
    }

    // Video Quality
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
    [children addObject:[UIMenu menuWithTitle:@"Video Quality" image:[UIImage systemImageNamed:@"sparkles.tv"] identifier:nil options:0 children:qActions]];

    // Sleep Timer
    SGSleepTimerMode stMode = SGSleepTimerCurrentMode();
    NSMutableArray<UIAction *> *stItems = [NSMutableArray arrayWithObjects:
        [UIAction actionWithTitle:@"15 minutes" image:nil identifier:nil handler:^(UIAction *a) { SGSetSleepTimer(SGSleepTimerAtTime, 15 * 60); }],
        [UIAction actionWithTitle:@"30 minutes" image:nil identifier:nil handler:^(UIAction *a) { SGSetSleepTimer(SGSleepTimerAtTime, 30 * 60); }],
        [UIAction actionWithTitle:@"1 hour" image:nil identifier:nil handler:^(UIAction *a) { SGSetSleepTimer(SGSleepTimerAtTime, 60 * 60); }],
        [UIAction actionWithTitle:@"End of track" image:nil identifier:nil handler:^(UIAction *a) { SGSetSleepTimer(SGSleepTimerEndOfTrack, 0); }],
        nil];
    if (stMode != SGSleepTimerOff) {
        UIAction *offAct = [UIAction actionWithTitle:@"Turn Off Sleep Timer" image:nil identifier:nil handler:^(UIAction *a) { SGSetSleepTimer(SGSleepTimerOff, 0); }];
        offAct.attributes = UIMenuElementAttributesDestructive;
        [stItems addObject:offAct];
    }
    UIMenu *stMenu = [UIMenu menuWithTitle:@"Sleep Timer" image:[UIImage systemImageNamed:@"moon.zzz"] identifier:nil options:0 children:stItems];
    [children addObject:stMenu];

    UIAction *stopAct = [UIAction actionWithTitle:@"Stop YouTube Playback" image:[UIImage systemImageNamed:@"xmark.circle"] identifier:nil handler:^(UIAction *action) {
        [xt stop];
        [weakSelf dismissSelf];
    }];
    stopAct.attributes = UIMenuElementAttributesDestructive;
    [children addObject:stopAct];

    return [UIMenu menuWithTitle:parsedTitle ?: @"YouTube" children:children];
}

#pragma mark - Actions & Sync

- (void)syncUI {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    if (!xt.active) {
        [self dismissSelf];
        return;
    }
    SGYouTubeCandidate *c = xt.currentTrack;
    NSString *cleanTitle = nil, *cleanArtist = nil;
    SGYouTubeParseTitleAndArtist(c.title ?: @"YouTube", c.channelName ?: @"YouTube", &cleanTitle, &cleanArtist);
    _titleLabel.text = cleanTitle;
    _artistLabel.text = cleanArtist;

    if (xt.artworkImage) {
        _coverArtwork.image = xt.artworkImage;
        _lyricsThumbImage.image = xt.artworkImage;
        [_field setArtwork:xt.artworkImage identity:c.videoID animated:YES];
        [self extractCoverAccent:xt.artworkImage forVideoID:c.videoID];
        _loadedArtVID = [c.videoID copy];
    } else if (c.videoID.length && ![_loadedArtVID isEqualToString:c.videoID]) {
        _loadedArtVID = [c.videoID copy];
        NSString *vid = [c.videoID copy];
        __weak SGRYouTubePlayerController *weakSelf = self;
        SGYouTubeFetchBestArtwork(vid, c.thumbnailURL, ^(UIImage *img) {
            SGRYouTubePlayerController *sc = weakSelf;
            if (!sc || ![sc->_loadedArtVID isEqualToString:vid] || !img) return;
            sc->_coverArtwork.image = img;
            sc->_lyricsThumbImage.image = img;
            [sc->_field setArtwork:img identity:vid animated:YES];
            [sc extractCoverAccent:img forVideoID:vid];
        });
    }

    [_videoSurface refreshState];
    _moreBtn.menu = [self buildMoreMenu];
    [self updateSaveButtonAnimated:NO];

    BOOL paused = [xt isPaused];
    _field.motionHeld = paused || (SGRPlayerBackground() == SGRPlayerBackgroundVisualiser) || (_stageMode == SGRYTStageVideo);
    [_playBtn setSymbol:(paused ? @"play.fill" : @"pause.fill") animated:(self.view.window != nil)];

    if (paused && _lyricsRestTimer) [self cancelLyricsRest];
    else if (!paused && _stageMode == SGRYTStageLyrics && !_lyricsAlone && !_lyricsRestTimer) [self restartLyricsRestIfNeeded];

    BOOL wantShrink = paused && !SGRReduceMotion();
    if (wantShrink != _coverPausedScale) {
        _coverPausedScale = wantShrink;
        CGAffineTransform t = wantShrink ? CGAffineTransformMakeScale(kPausedScale, kPausedScale) : CGAffineTransformIdentity;
        SGRAnimate(SGRMotionLayout, ^{
            self->_coverArtwork.transform = t;
            SGRShadowPlateIn(self->_coverStage, kShadowPlateKey).transform = t;
        }, nil);
    }

    [self updateAccentColors];
    [self refreshLyricsAvailability];
    [_karaokeView setNeedsLayout];
    [self tick];
    [self.view setNeedsLayout];
}

- (void)updateTimeLabelsAt:(double)pos duration:(double)dur {
    _elapsedLabel.text = ytFormatMMSS(pos);
    _remainingLabel.text = _showTotalDuration
        ? ytFormatMMSS(dur)
        : [@"-" stringByAppendingString:ytFormatMMSS(MAX(0.0, dur - pos))];
}

- (void)tick {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    if (!xt.active) return;
    double dur = [xt durationSeconds];
    double pos = [xt currentTimeSeconds];
    if (!_draggingScrubber) {
        _scrubber.maximumValue = MAX(1.0, dur);
        _scrubber.value = pos;
        [self updateTimeLabelsAt:pos duration:dur];
    }
}

- (void)toggleRemainingMode {
    _showTotalDuration = !_showTotalDuration;
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    [self updateTimeLabelsAt:[xt currentTimeSeconds] duration:[xt durationSeconds]];
}

- (void)playTapped {
    BOOL wasPaused = [[SGYouTubeTransport shared] isPaused];
    SGPlayFeedback(wasPaused ? SGFeedbackPlay : SGFeedbackPause);
    [[SGYouTubeTransport shared] togglePlayPause];
}

- (void)prevTapped {
    SGPlayFeedback(SGFeedbackSkip);
    [[SGYouTubeTransport shared] skipPrevious];
}

- (void)nextTapped {
    SGPlayFeedback(SGFeedbackSkip);
    [[SGYouTubeTransport shared] skipNext];
}

- (void)shuffleTapped {
    SGPlayFeedback(SGFeedbackToggle);
    [[SGYouTubeTransport shared] toggleShuffle];
}

- (void)repeatTapped {
    SGPlayFeedback(SGFeedbackToggle);
    [[SGYouTubeTransport shared] cycleRepeatMode];
}

- (void)lyricsTapped {
    SGPlayFeedback(SGFeedbackToggle);
    [self setStageMode:(_stageMode == SGRYTStageLyrics ? _lastMediaStage : SGRYTStageLyrics) animated:YES];
}

- (void)queueTapped {
    SGRPresentYouTubeQueueSheet(self);
}

- (void)artistTapped {
    NSString *title = nil, *artist = nil;
    SGYouTubeCandidate *c = [SGYouTubeTransport shared].currentTrack;
    SGYouTubeParseTitleAndArtist(c.title ?: @"", c.channelName ?: @"", &title, &artist);
    if (artist.length) SGRPresentYouTubeSearchQuery(self, artist);
}

static SGRYouTubeBarCard *activeBarCardInWindow(UIWindow *window);

static CGFloat ytMorphLerp(CGFloat a, CGFloat b, CGFloat t) {
    return a + (b - a) * t;
}

static CGRect ytMorphLerpRect(CGRect a, CGRect b, CGFloat t) {
    return CGRectMake(ytMorphLerp(a.origin.x, b.origin.x, t), ytMorphLerp(a.origin.y, b.origin.y, t),
                      ytMorphLerp(a.size.width, b.size.width, t), ytMorphLerp(a.size.height, b.size.height, t));
}

static CGFloat ytMorphRamp(CGFloat from, CGFloat to, CGFloat t) {
    return MIN(1.0, MAX(0.0, (t - from) / (to - from)));
}

#pragma mark - Gestures & Unified 1:1 PlayerMorph Card Morph

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (gestureRecognizer == _coverHold2x) {
        if (_stageMode != SGRYTStageCover) return NO;
        CGPoint pt = [touch locationInView:_coverArtwork];
        CGFloat w = _coverArtwork.bounds.size.width;
        return w > 0 && (pt.x <= w / 3.0 || pt.x >= w * 2.0 / 3.0);
    }
    if (gestureRecognizer == _dismissPan) {
        if ([touch.view isKindOfClass:UIControl.class]) return NO;
        if (_scrubber.isScrubbing) return NO;
        if (_stageMode == SGRYTStageLyrics) {
            CGPoint pt = [touch locationInView:_lyricsStage];
            if (CGRectContainsPoint(_lyricsStage.bounds, pt)) return NO;
        }
    }
    if (gestureRecognizer == _lyricsWakeTap) {
        if ([touch.view isKindOfClass:UIControl.class]) return NO;
        if (_stageMode == SGRYTStageLyrics && [_karaokeView tapSeeksAt:[touch locationInView:_karaokeView]]) return NO;
    }
    return YES;
}

- (void)stopMorphSpring {
    [_morphLink invalidate];
    _morphLink = nil;
}

- (BOOL)beginMorphInView:(UIView *)hostView {
    if (_morphActive) return YES;
    if (!hostView || CGRectIsEmpty(hostView.bounds)) return NO;
    if (_stageMode == SGRYTStageLyrics) {
        [self setStageMode:_lastMediaStage animated:NO];
    }
    self.view.frame = hostView.bounds;
    [self.view layoutIfNeeded];

    CGFloat cardR = kCardRadius;
    CGRect card = SGRYouTubeBarCardFrameIn(self.view, &cardR);
    CGRect barArt = SGRYouTubeBarArtworkFrameIn(self.view);
    if (CGRectIsNull(card) || CGRectIsEmpty(card)) return NO;

    _morphActive = YES;
    _morphCard = card;
    _morphCardRadius = cardR;
    _morphBarArt = barArt;

    SGRYouTubeBarCard *barCard = activeBarCardInWindow(self.view.window ?: hostView.window);
    if (barCard) {
        UIView *snap = [barCard snapshotViewAfterScreenUpdates:NO];
        if (snap) {
            snap.userInteractionEnabled = NO;
            snap.frame = card;
            [self.view addSubview:snap];
            _morphBarSnapshot = snap;
        }
        barCard.alpha = 0.0;
        _morphHiddenBar = barCard;
    }

    _morphBgSheet = [[UIView alloc] initWithFrame:card];
    _morphBgSheet.userInteractionEnabled = NO;
    _morphBgSheet.backgroundColor = _field.fieldColor ?: SGRNeutralField();
    _morphBgSheet.layer.cornerCurve = kCACornerCurveContinuous;
    _morphBgSheet.clipsToBounds = YES;
    [self.view insertSubview:_morphBgSheet belowSubview:_sheet];

    _morphMask = [CALayer layer];
    _morphMask.backgroundColor = UIColor.blackColor.CGColor;
    _morphMask.cornerCurve = kCACornerCurveContinuous;
    _sheet.layer.mask = _morphMask;
    _sheet.layer.cornerRadius = 0.0;

    UIView *stageView = (_stageMode == SGRYTStageCover) ? (UIView *)_coverArtwork : (UIView *)_videoSurface;
    if (stageView && !CGRectIsEmpty(stageView.bounds)) {
        _morphStageArtInSheet = [stageView convertRect:stageView.bounds toView:_sheet];
        _morphStageRadius = (_stageMode == SGRYTStageCover) ? SGRRadiusArtwork : kVideoRadius;
    } else {
        _morphStageArtInSheet = CGRectNull;
        _morphStageRadius = SGRRadiusArtwork;
    }

    UIImage *art = [self currentArtworkImage];
    if (art && !CGRectIsNull(_morphBarArt) && !CGRectIsNull(_morphStageArtInSheet)) {
        _morphFlyingArt = [[UIImageView alloc] initWithImage:art];
        _morphFlyingArt.userInteractionEnabled = NO;
        _morphFlyingArt.contentMode = UIViewContentModeScaleAspectFill;
        _morphFlyingArt.clipsToBounds = YES;
        _morphFlyingArt.layer.cornerCurve = kCACornerCurveContinuous;
        [self.view addSubview:_morphFlyingArt];
        _coverArtwork.alpha = 0.0;
    }
    return YES;
}

- (void)applyMorphProgress:(CGFloat)t {
    if (!_morphActive) return;
    t = MIN(1.0, MAX(0.0, t));
    _morphProgress = t;

    CGRect full = self.view.bounds;
    CGRect sheet = ytMorphLerpRect(_morphCard, full, t);
    CGFloat radius = ytMorphLerp(_morphCardRadius, deviceScreenRadius(), t);
    CGFloat scale = full.size.width > 0 ? sheet.size.width / full.size.width : 1.0;

    CGSize size = _sheet.bounds.size;
    CGPoint middle = CGPointMake(size.width * 0.5, size.height * 0.5);
    CGPoint target = sheet.origin;
    CGPoint shift = CGPointMake(target.x - middle.x + scale * middle.x, target.y - middle.y + scale * middle.y);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        self->_sheet.layer.sublayerTransform = CATransform3DScale(CATransform3DMakeTranslation(shift.x, shift.y, 0), scale, scale, 1.0);
        self->_morphMask.frame = CGRectMake(target.x, target.y, sheet.size.width, sheet.size.height);
        self->_morphMask.cornerRadius = radius;
        self->_sheet.alpha = ytMorphRamp(0.08, 0.55, t);

        self->_morphBgSheet.frame = sheet;
        self->_morphBgSheet.layer.cornerRadius = radius;
        self->_morphBgSheet.alpha = ytMorphRamp(0.0, 0.15, t);

        if (self->_morphBarSnapshot) {
            CGRect bf = self->_morphCard;
            bf.origin.y = sheet.origin.y;
            self->_morphBarSnapshot.frame = bf;
            self->_morphBarSnapshot.alpha = 1.0 - ytMorphRamp(0.0, 0.25, t);
        }

        if (self->_morphFlyingArt && !CGRectIsNull(self->_morphStageArtInSheet)) {
            CGRect from = CGRectOffset(self->_morphBarArt, -self->_morphCard.origin.x, -self->_morphCard.origin.y);
            CGRect cov = self->_morphStageArtInSheet;
            CGRect to = CGRectMake(middle.x + scale * (cov.origin.x - middle.x) + shift.x,
                                   middle.y + scale * (cov.origin.y - middle.y) + shift.y,
                                   cov.size.width * scale, cov.size.height * scale);
            to = CGRectOffset(to, -sheet.origin.x, -sheet.origin.y);
            self->_morphFlyingArt.frame = CGRectOffset(ytMorphLerpRect(from, to, t), sheet.origin.x, sheet.origin.y);
            self->_morphFlyingArt.layer.cornerRadius = ytMorphLerp(from.size.width * 0.5, self->_morphStageRadius * scale, t);
            if (self->_stageMode == SGRYTStageVideo) {
                self->_morphFlyingArt.alpha = 1.0 - ytMorphRamp(0.65, 1.0, t);
                self->_videoWrap.alpha = ytMorphRamp(0.55, 0.92, t);
            } else {
                self->_morphFlyingArt.alpha = 1.0;
            }
        }
    }];
    [CATransaction commit];
}

- (void)endMorphAtOpen:(BOOL)opened {
    [self stopMorphSpring];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _sheet.layer.sublayerTransform = CATransform3DIdentity;
    if (_sheet.layer.mask == _morphMask) _sheet.layer.mask = nil;
    _sheet.layer.cornerRadius = 0.0;
    _sheet.alpha = 1.0;
    _coverArtwork.alpha = 1.0;
    _videoWrap.alpha = (_stageMode == SGRYTStageVideo) ? 1.0 : 0.0;
    [_morphBgSheet removeFromSuperview];
    [_morphFlyingArt removeFromSuperview];
    [_morphBarSnapshot removeFromSuperview];
    [CATransaction commit];

    if (_morphHiddenBar) _morphHiddenBar.alpha = 1.0;
    _morphHiddenBar = nil;
    _morphBgSheet = nil;
    _morphMask = nil;
    _morphFlyingArt = nil;
    _morphBarSnapshot = nil;
    _morphActive = NO;
}

- (void)finishDismissAfterMorph {
    [self endMorphAtOpen:NO];
    [_lyricsRestTimer invalidate];
    _lyricsRestTimer = nil;
    [_displayLink invalidate];
    _displayLink = nil;
    [SGYouTubeTransport shared].videoSurfaceVisible = NO;
    _morphClosingDismiss = NO;
    [self dismissViewControllerAnimated:NO completion:nil];
}

- (void)runMorphSpringTo:(CGFloat)target velocity:(CGFloat)vel dismissOnSettle:(BOOL)dismissCtxless {
    [self stopMorphSpring];
    _morphTarget = target;
    _morphVelocity = vel;
    _morphClosingDismiss = dismissCtxless;
    _morphLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(stepMorphSpring:)];
    _morphLink.preferredFrameRateRange = CAFrameRateRangeMake(80, 120, 120);
    [_morphLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)stepMorphSpring:(CADisplayLink *)link {
    CFTimeInterval rawDt = link.targetTimestamp - link.timestamp;
    CGFloat dt = (rawDt > 0.001 && rawDt < 0.05) ? (CGFloat)rawDt : (1.0 / 60.0);
    const CGFloat omega = (_morphTarget < 0.5) ? 28.0 : 24.0;
    const CGFloat zeta = 0.94;
    CGFloat x = _morphProgress - _morphTarget;
    CGFloat accel = -omega * omega * x - 2.0 * zeta * omega * _morphVelocity;
    _morphVelocity += accel * dt;
    CGFloat nextT = _morphProgress + _morphVelocity * dt;
    [self applyMorphProgress:nextT];

    BOOL settled = (fabs(nextT - _morphTarget) < 0.0025 && fabs(_morphVelocity) < 0.025) ||
                   (_morphTarget <= 0.001 && nextT <= 0.002) ||
                   (_morphTarget >= 0.999 && nextT >= 0.998);
    if (!settled) return;

    [self applyMorphProgress:_morphTarget];
    [self stopMorphSpring];

    id<UIViewControllerContextTransitioning> ctx = _activeTransitionCtx;
    _activeTransitionCtx = nil;
    if (ctx) {
        BOOL opened = (_morphTarget >= 0.5);
        [self endMorphAtOpen:opened];
        if (!opened) [self.view removeFromSuperview];
        _presenting = NO;
        [ctx completeTransition:!ctx.transitionWasCancelled];
    } else if (_morphClosingDismiss) {
        [self finishDismissAfterMorph];
    } else {
        [self endMorphAtOpen:YES];
    }
}

- (void)dismissSelf {
    if (_presenting || _morphClosingDismiss) return;
    if (!SGRReduceMotion() && [self beginMorphInView:self.view]) {
        [self applyMorphProgress:1.0];
        [self runMorphSpringTo:0.0 velocity:0.0 dismissOnSettle:YES];
        return;
    }
    [self endMorphAtOpen:NO];
    [_lyricsRestTimer invalidate];
    _lyricsRestTimer = nil;
    [_displayLink invalidate];
    _displayLink = nil;
    [SGYouTubeTransport shared].videoSurfaceVisible = NO;
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)handleDismissPan:(UIPanGestureRecognizer *)pan {
    CGPoint tr = [pan translationInView:self.view];
    CGPoint vel = [pan velocityInView:self.view];
    if (pan.state == UIGestureRecognizerStateBegan) {
        [self stopMorphSpring];
        if (!SGRReduceMotion() && !_morphActive) {
            if ([self beginMorphInView:self.view]) {
                [self applyMorphProgress:1.0];
            }
        }
        return;
    }

    if (!_morphActive) {
        CGFloat maxH = MAX(1.0, self.view.bounds.size.height);
        if (pan.state == UIGestureRecognizerStateChanged) {
            CGFloat dy = tr.y < 0 ? -((-tr.y * 0.25) / (1.0 + (-tr.y / 160.0))) : tr.y;
            _sheet.transform = CGAffineTransformMakeTranslation(0, dy);
        } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
            if (pan.state == UIGestureRecognizerStateEnded && (tr.y > maxH * 0.25 || vel.y > 700.0)) {
                [self dismissSelf];
            } else {
                SGRAnimate(SGRMotionLayout, ^{ self->_sheet.transform = CGAffineTransformIdentity; }, nil);
            }
        }
        return;
    }

    CGFloat restY = MAX(200.0, CGRectGetMinY(_morphCard));
    if (pan.state == UIGestureRecognizerStateChanged) {
        CGFloat dy = tr.y < 0 ? 0.0 : tr.y;
        CGFloat t = MIN(1.0, MAX(0.0, 1.0 - dy / restY));
        [self applyMorphProgress:t];
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat projectedY = (tr.y < 0 ? 0.0 : tr.y) + (vel.y / 1000.0) * 0.998 / 0.002;
        CGFloat vProg = MAX(-12.0, MIN(12.0, -vel.y / restY));
        if (pan.state == UIGestureRecognizerStateEnded && (projectedY > restY * 0.26 || vel.y > 650.0)) {
            [self runMorphSpringTo:0.0 velocity:vProg dismissOnSettle:YES];
        } else {
            [self runMorphSpringTo:1.0 velocity:vProg dismissOnSettle:NO];
        }
    }
}

#pragma mark - Apple Music Card Morph Presentation Animator

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForPresentedController:(UIViewController *)presented
                                                                  presentingController:(UIViewController *)presenting
                                                                      sourceController:(UIViewController *)source {
    _presenting = YES;
    return self;
}

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForDismissedController:(UIViewController *)dismissed {
    _presenting = NO;
    return self;
}

- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)transitionContext {
    return SGRReduceMotion() ? 0.18 : 0.44;
}

- (void)animateTransition:(id<UIViewControllerContextTransitioning>)ctx {
    UIView *container = ctx.containerView;
    if (!container) {
        [ctx completeTransition:NO];
        return;
    }

    if (_presenting) {
        [container addSubview:self.view];
        self.view.frame = container.bounds;
        [self.view layoutIfNeeded];

        if (!SGRReduceMotion() && [self beginMorphInView:container]) {
            _activeTransitionCtx = ctx;
            [self applyMorphProgress:0.0];
            [self runMorphSpringTo:1.0 velocity:0.0 dismissOnSettle:NO];
            return;
        }

        _sheet.frame = container.bounds;
        _sheet.alpha = 0.0;
        [UIView animateWithDuration:0.20 animations:^{
            self->_sheet.alpha = 1.0;
        } completion:^(BOOL f) {
            self->_presenting = NO;
            [ctx completeTransition:!ctx.transitionWasCancelled];
        }];
    } else {
        if (!SGRReduceMotion() && [self beginMorphInView:container]) {
            _activeTransitionCtx = ctx;
            [self applyMorphProgress:1.0];
            [self runMorphSpringTo:0.0 velocity:0.0 dismissOnSettle:NO];
            return;
        }

        [UIView animateWithDuration:0.22 animations:^{
            self->_sheet.transform = CGAffineTransformMakeTranslation(0, container.bounds.size.height);
            self->_sheet.alpha = 0.0;
        } completion:^(BOOL f) {
            [self.view removeFromSuperview];
            [ctx completeTransition:YES];
        }];
    }
}

#pragma mark - 1:1 Geometry Layout

- (void)layoutLyricsViewsForCurrentState {
    CGRect b = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat w = b.size.width;
    CGFloat topY = MAX(safe.top, 44.0) + 4.0;
    CGFloat stageTop = topY + SGRGlassCircleSize + 10.0;
    CGFloat thumbTop = stageTop + 8.0;

    _lyricsThumb.frame = CGRectMake(kStageMargin, thumbTop, kThumbSide, kThumbSide);
    _lyricsThumbImage.frame = _lyricsThumb.bounds;
    SGRShadowPlate *tp = SGRShadowPlateIn(_lyricsThumb, kThumbShadowKey);
    tp.bounds = _lyricsThumb.bounds;
    tp.center = CGPointMake(CGRectGetMidX(_lyricsThumb.bounds), CGRectGetMidY(_lyricsThumb.bounds));

    CGFloat linesTop = (_lyricsAlone && SGRLyricsHideMode() == SGRLyricsHideAll)
        ? safe.top + 8.0
        : thumbTop + kThumbSide + 18.0;
    CGFloat linesBottom = _lyricsAlone
        ? b.size.height - MAX(safe.bottom, 16.0)
        : CGRectGetMinY(_controlsBlock.frame) - 8.0;
    _lyricsStage.frame = CGRectMake(0, linesTop, w, MAX(120.0, linesBottom - linesTop));
    _karaokeView.frame = _lyricsStage.bounds;
    _lyricsEmptyLabel.frame = CGRectInset(_lyricsStage.bounds, 28, 40);
}

- (void)layoutStageAndInfo {
    CGRect b = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat w = b.size.width;
    CGFloat topY = MAX(safe.top, 44.0) + 4.0;
    CGFloat stageTop = topY + SGRGlassCircleSize + 10.0;

    CGFloat infoH = 54.0;
    CGFloat controlsTop = CGRectGetMinY(_controlsBlock.frame);
    CGFloat infoY = controlsTop - infoH - 14.0;

    if (_stageMode == SGRYTStageLyrics) {
        CGFloat thumbTop = stageTop + 8.0;
        CGFloat titleX = kStageMargin + kThumbSide + kThumbGap;
        CGFloat actionW = 40.0;
        CGFloat textW = MAX(60.0, w - titleX - kStageMargin - actionW - 8.0);
        _infoRow.frame = CGRectMake(0, round(thumbTop + (kThumbSide - infoH) * 0.5), w, infoH);
        _titleLabel.frame = CGRectMake(titleX, 4.0, textW, 25.0);
        _artistButton.frame = CGRectMake(titleX, 30.0, textW, 22.0);
        _artistLabel.frame = _artistButton.bounds;
        _infoActionBtn.frame = CGRectMake(w - kStageMargin - actionW, round((infoH - 40.0) * 0.5), actionW, 40.0);
    } else {
        _infoRow.frame = CGRectMake(0, infoY, w, infoH);
        CGFloat actionW = 40.0;
        CGFloat textW = MAX(80.0, w - 2 * kStageMargin - actionW - 8.0);
        _titleLabel.frame = CGRectMake(kStageMargin, 2.0, textW, 26.0);
        _artistButton.frame = CGRectMake(kStageMargin, 29.0, textW, 22.0);
        _artistLabel.frame = _artistButton.bounds;
        _infoActionBtn.frame = CGRectMake(w - kStageMargin - actionW, round((infoH - 40.0) * 0.5), actionW, 40.0);
    }

    CGFloat stageH = MAX(160.0, infoY - stageTop - 12.0);
    // Cover stage (392x392 on 440pt phone, centered vertically in stage)
    _coverStage.frame = CGRectMake(0, stageTop, w, stageH);
    CGFloat coverSide = MIN(w - 2 * kStageMargin, stageH);
    _coverArtwork.bounds = CGRectMake(0, 0, coverSide, coverSide);
    _coverArtwork.center = CGPointMake(w * 0.5, round(stageH * 0.5));
    SGRShadowPlate *plate = SGRShadowPlateIn(_coverStage, kShadowPlateKey);
    plate.bounds = _coverArtwork.bounds;
    plate.center = _coverArtwork.center;

    _hold2xBadge.center = CGPointMake(w * 0.5, CGRectGetMinY(_coverArtwork.frame) + 28.0);
    SGRGlassCapsuleInside(_hold2xBadge, kHoldBadgeGlassKey, _hold2xBadge.bounds.size, NO);

    // Video stage (16:9 r=18 centered vertically over the field, clean without persistent pills)
    _videoWrap.frame = CGRectMake(0, stageTop, w, stageH);
    CGFloat vw = w - 2 * kStageMargin;
    double aspect = [SGYouTubeTransport shared].videoAspectRatio;
    if (aspect < 0.8 || aspect > 2.4) aspect = 16.0 / 9.0;
    CGFloat vh = MIN(stageH, round(vw / aspect));
    _videoSurface.bounds = CGRectMake(0, 0, vw, vh);
    _videoSurface.center = CGPointMake(w * 0.5, round(stageH * 0.5));

    [self layoutLyricsViewsForCurrentState];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_morphActive) return;
    CGRect b = self.view.bounds;
    if (CGRectIsEmpty(b)) return;
    _sheet.frame = b;
    _field.frame = b;
    if (_visualiser) _visualiser.frame = b;

    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat w = b.size.width;
    CGFloat topY = MAX(safe.top, 44.0) + 4.0;

    // Header (exact PlayerHeader.x positions + centered Song | Video Liquid Glass segment)
    _closeBtn.center = CGPointMake(20.0 + SGRGlassCircleSize * 0.5, topY + SGRGlassCircleSize * 0.5);
    _moreBtn.center = CGPointMake(w - 20.0 - SGRGlassCircleSize * 0.5, topY + SGRGlassCircleSize * 0.5);
    _modeSegment.center = CGPointMake(w * 0.5, topY + SGRGlassCircleSize * 0.5);
    SGRGlassInside(_closeBtn, kPlayerGlassKey, SGRGlassCircleSize);
    SGRGlassInside(_moreBtn, kPlayerGlassKey, SGRGlassCircleSize);

    // Lowered Footer Row (exact PlayerFooter.x: 0.2 / 0.5 / 0.8 * w)
    CGFloat footMidY = b.size.height - MAX(safe.bottom + kFooterRowAboveSafe, kFooterRowMinBottom);
    CGFloat footH = 44.0;
    _footerRow.frame = CGRectMake(0, round(footMidY - footH * 0.5), w, footH);
    _footerLyricsBtn.frame = CGRectMake(round(w * 0.20 - 22.0), 0, 44.0, 44.0);
    _footerRouteWrap.frame = CGRectMake(round(w * 0.50 - 22.0), 0, 44.0, 44.0);
    _footerRoutePicker.frame = _footerRouteWrap.bounds;
    _footerRouteGlyph.center = CGPointMake(22.0, 22.0);
    _footerQueueBtn.frame = CGRectMake(round(w * 0.80 - 22.0), 0, 44.0, 44.0);

    // Controls Block (Scrubber + Transport + optional Volume row matching PlayerVolume.m)
    BOOL hasVol = (_volumeRow != nil);
    CGFloat scrubH = 46.0;
    CGFloat transportH = 68.0;
    CGFloat volH = hasVol ? 44.0 : 0.0;
    CGFloat blockH = scrubH + 14.0 + transportH + (hasVol ? 14.0 + volH : 0.0);
    CGFloat blockTop = CGRectGetMinY(_footerRow.frame) - (hasVol ? 10.0 : 18.0) - blockH;
    _controlsBlock.frame = CGRectMake(0, blockTop, w, blockH);

    _scrubber.frame = CGRectMake(kStageMargin, 0, w - 2 * kStageMargin, 28.0);
    _elapsedLabel.frame = CGRectMake(kStageMargin, 26.0, 72.0, 16.0);
    _remainingLabel.frame = CGRectMake(w - kStageMargin - 72.0, 26.0, 72.0, 16.0);

    CGFloat transY = scrubH + 14.0;
    CGFloat midX = w * 0.5;
    _playBtn.frame = CGRectMake(round(midX - 32.0), transY, 64.0, 64.0);
    if (_hideShuffle && _hideRepeat) {
        CGFloat span = (w - 2 * kStageMargin) * 0.25;
        _prevBtn.frame = CGRectMake(round(midX - span - 28.0), transY + 4.0, 56.0, 56.0);
        _nextBtn.frame = CGRectMake(round(midX + span - 28.0), transY + 4.0, 56.0, 56.0);
    } else {
        _prevBtn.frame = CGRectMake(round(midX - 96.0 - 28.0), transY + 4.0, 56.0, 56.0);
        _nextBtn.frame = CGRectMake(round(midX + 96.0 - 28.0), transY + 4.0, 56.0, 56.0);
    }
    _shuffleBtn.frame = CGRectMake(20.0, transY + 10.0, 44.0, 44.0);
    _repeatBtn.frame = CGRectMake(w - 64.0, transY + 10.0, 44.0, 44.0);
    _repeatDot.frame = CGRectMake(20.0, 36.0, 4.0, 4.0);

    if (_volumeRow) {
        _volumeRow.frame = CGRectMake(kStageMargin, transY + transportH + 14.0, w - 2 * kStageMargin, 32.0);
    }

    [self layoutStageAndInfo];
}

@end

@implementation UIButton (SGRYouTubeHeaderPress)
- (void)sgr_headerDown {
    UIView *circle = objc_getAssociatedObject(self, kPlayerGlassKey);
    triggerControlPressSpring(circle, YES, 0.92);
}
- (void)sgr_headerUp {
    UIView *circle = objc_getAssociatedObject(self, kPlayerGlassKey);
    triggerControlPressSpring(circle, NO, 1.0);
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
    vc.modalPresentationStyle = UIModalPresentationCustom;
    vc.transitioningDelegate = vc;
    SGPresentDark(vc);
    [top presentViewController:vc animated:YES completion:nil];
}

#pragma mark - Now Playing Bar Hook + Inline Tab Bar Support + Morph Frames

static __weak UIViewController *sg_npbContainer;
static SGRYouTubeBarCard *sg_floatingBarCard;

static SGRYouTubeBarCard *activeBarCardInWindow(UIWindow *window) {
    UIView *containerView = sg_npbContainer.viewIfLoaded;
    if (containerView && containerView.window == window) {
        SGRYouTubeBarCard *card = objc_getAssociatedObject(containerView, kBarCardKey);
        if (card && !card.hidden && card.window == window) return card;
    }
    if (sg_floatingBarCard && !sg_floatingBarCard.hidden && sg_floatingBarCard.window == window) {
        return sg_floatingBarCard;
    }
    return nil;
}

CGRect SGRYouTubeBarCardFrameIn(UIView *host, CGFloat *radius) {
    UIWindow *win = [host isKindOfClass:UIWindow.class] ? (UIWindow *)host : host.window;
    SGRYouTubeBarCard *card = activeBarCardInWindow(win);
    if (!card || !host) return CGRectNull;
    if (radius) *radius = kCardRadius;
    return [card convertRect:card.bounds toView:host];
}

CGRect SGRYouTubeBarArtworkFrameIn(UIView *host) {
    UIWindow *win = [host isKindOfClass:UIWindow.class] ? (UIWindow *)host : host.window;
    SGRYouTubeBarCard *card = activeBarCardInWindow(win);
    if (!card || !host) return CGRectNull;
    return [card artworkFrameInView:host];
}

static SGRYouTubeBarCard *barCardIn(UIView *host) {
    SGRYouTubeBarCard *card = objc_getAssociatedObject(host, kBarCardKey);
    if (!card) {
        card = [[SGRYouTubeBarCard alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(host, kBarCardKey, card, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return card;
}

static void syncYouTubeMiniBarWithContainer(UIViewController *container, UIView *cardGlass) {
    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    BOOL ytActive = xt.active;
    if (!container) container = sg_npbContainer;
    UIView *containerView = container.viewIfLoaded;
    UIView *barChildView = container.childViewControllers.firstObject.viewIfLoaded;

    if (!ytActive) {
        if (barChildView) {
            barChildView.alpha = 1.0;
            barChildView.userInteractionEnabled = YES;
        }
        if (containerView) {
            SGRYouTubeBarCard *card = objc_getAssociatedObject(containerView, kBarCardKey);
            card.hidden = YES;
        }
        sg_floatingBarCard.hidden = YES;
        return;
    }

    CGRect cardRect = CGRectNull;
    CGFloat radius = kCardRadius;
    if (cardGlass && cardGlass.superview == containerView && cardGlass.window) {
        cardRect = cardGlass.frame;
        radius = MIN(kCardRadius, cardRect.size.height * 0.5);
    } else if (containerView.window) {
        cardRect = SGRNowPlayingCardFrameIn(containerView, &radius);
    }

    if (!CGRectIsNull(cardRect) && cardRect.size.width > 80 && cardRect.size.height > 30) {
        sg_floatingBarCard.hidden = YES;
        if (barChildView) {
            barChildView.alpha = 0.0;
            barChildView.userInteractionEnabled = NO;
        }
        SGRYouTubeBarCard *card = barCardIn(containerView);
        card.usesHostGlass = YES;
        card.layer.cornerRadius = radius;
        if (card.superview != containerView) [containerView addSubview:card];
        [containerView bringSubviewToFront:card];
        BOOL frameChanged = !CGRectEqualToRect(card.frame, cardRect);
        if (frameChanged) card.frame = cardRect;
        card.hidden = NO;
        [card syncWithTransport];
        [card setNeedsLayout];
        [card layoutIfNeeded];
        return;
    }

    // Cold-launch fallback when Spotify has never loaded a session track: honor SGRTabBarInlineSlot & SGRTabBarGlassRow.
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
    sg_floatingBarCard.usesHostGlass = NO;

    CGRect target = CGRectNull;
    if (SGRTabBarMinimized()) {
        target = SGRTabBarInlineSlot(rootView, 56.0);
    }
    if (CGRectIsNull(target)) {
        CGRect barRow = SGRTabBarGlassRow(rootView);
        UIEdgeInsets safe = rootView.safeAreaInsets;
        if (!CGRectIsNull(barRow) && barRow.size.width > 120) {
            target = CGRectMake(barRow.origin.x, CGRectGetMinY(barRow) - 8.0 - 56.0, barRow.size.width, 56.0);
        } else {
            target = CGRectMake(21.0, rootView.bounds.size.height - MAX(safe.bottom, 20.0) - 62.0 - 64.0,
                                MAX(180.0, rootView.bounds.size.width - 42.0), 56.0);
        }
    }

    if (sg_floatingBarCard.superview != rootView) [rootView addSubview:sg_floatingBarCard];
    [rootView bringSubviewToFront:sg_floatingBarCard];
    sg_floatingBarCard.hidden = NO;
    if (!CGRectEqualToRect(sg_floatingBarCard.frame, target)) {
        sg_floatingBarCard.frame = target;
    }
    [sg_floatingBarCard syncWithTransport];
    [sg_floatingBarCard setNeedsLayout];
    [sg_floatingBarCard layoutIfNeeded];
}

static void syncYouTubeMiniBar(void) {
    syncYouTubeMiniBarWithContainer(sg_npbContainer, nil);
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
    SGRNowPlayingBarSetLayoutHook(^(UIViewController *c, UIView *g) {
        if (c) sg_npbContainer = c;
        syncYouTubeMiniBarWithContainer(c ?: sg_npbContainer, g);
    });
    [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubeTransportStateDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ syncYouTubeMiniBar(); });
    }];
    SGRequireClasses(@[@"_TtC18NowPlaying_BarImpl36NowPlayingBarContainerViewController"]);
}
