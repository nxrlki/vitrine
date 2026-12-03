// Player redesign: the player grows out of the now playing bar's card and the cover flies out of the
// card's artwork, the way the Music app opens its player, instead of Spotify's slide up and fade.
//
// Spotify 9.1.78 runs the open and the close through SPTBarOverlayPresentationTransition: it hides the
// real bar and tab bar, moves stand-ins, and sets -setProgress: (0 the bar, 1 the player, clamped) on
// every frame of its own display link, from a spring when tapped and from the finger when dragged
// (setProgress: at 0x109815464). There it sets the player's frame to the container's bounds moved down by
// the bar's bottom edge times (1 - progress), and the player's alpha, and moves and fades the bar's stand-in.
//
// The morph rides on that progress, after Spotify's own, so taps, drags and canceled drags follow:
//   the sheet   a rounded rect from the card's frame and radius to the screen's, filled with the
//               field's color, under the player, showing at once;
//   the player  masked to the sheet, its content scaled and moved so its top left is the sheet's
//               (sublayerTransform, and the frame's top moved to the sheet's; Spotify's gesture code
//               reads back only the frame's height), its own background color lifted off meanwhile
//               (a sublayerTransform does not move it), and faded in over the first part of the growth;
//   the bar     Spotify's stand-in riding the sheet's top edge, gone by a quarter of the way;
//   the tab bar Spotify's stand-in hidden, since the real one stays in view around the sheet
//               and the stand-in would be a second tab bar;
//   the cover   a copy flown from the card's artwork to the player's cover, moved within the sheet,
//               the player's own cover and shadow hidden meanwhile.
// All of it is taken down in -destroyTransitioningContext, which Spotify calls from -animationEnded:.
//
// Skipped on a regular width (Spotify's iPad branch), with Reduce Motion on, or while the bar has no
// card (hidden, not styled yet): Spotify's own transition then runs untouched.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Shared/Player/PlayerEvents.h"
#import "Player.h"
#import <objc/message.h>
#import "Core/SGLegacyGlass.h"

extern BOOL SGRLegacyTabBarMinimized(void);

@interface SPTBarOverlayPresentationTransition : NSObject
- (id<UIViewControllerContextTransitioning>)transitioningContext;
- (UIView *)overlayView;
- (UIView *)barSnapshotView;
- (UIView *)tabBarSnapshotView;
- (CGRect)barFrame;
- (double)progress;
@end

static const CGFloat kScreenRadiusFallback = 55;
static char kMorphCardDimKey;

static CGFloat lerp(CGFloat a, CGFloat b, CGFloat t) {
    return a + (b - a) * t;
}

static CGRect lerpRect(CGRect a, CGRect b, CGFloat t) {
    return CGRectMake(lerp(a.origin.x, b.origin.x, t), lerp(a.origin.y, b.origin.y, t),
                      lerp(a.size.width, b.size.width, t), lerp(a.size.height, b.size.height, t));
}

// 0 until `from`, 1 from `to`, eased between.
static CGFloat ramp(CGFloat from, CGFloat to, CGFloat t) {
    CGFloat x = MIN(1, MAX(0, (t - from) / (to - from)));
    return x * x * (3 - 2 * x);
}

static CGFloat screenRadius(void) {
    static CGFloat radius;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        radius = kScreenRadiusFallback;
        @try {
            id value = [UIScreen.mainScreen valueForKey:@"_displayCornerRadius"];
            if ([value respondsToSelector:@selector(doubleValue)] && [value doubleValue] > 0) radius = [value doubleValue];
        } @catch (__unused NSException *e) {}
    });
    return radius;
}

@interface SGRPlayerMorph : NSObject
@property (nonatomic, readonly) CGFloat restY;
@property (nonatomic, readonly) CGRect card;
@property (nonatomic, readonly) BOOL masksStrip;
@end

@implementation SGRPlayerMorph {
    __weak UIView *_container, *_overlay, *_bar;
    UIView *_sheet;
    // The minimized transition grows a live Legacy Glass surface that matches
    // the *real* NPV capsule, not a rendered image or a flat painted proxy.
    SGLegacyGlassView *_miniGlass;
    UIView *_fieldFill;
    UIView *_miniDim;
    BOOL _miniMorph;
    UIImageView *_cover;
    UIView *_coverClip;
    CALayer *_mask;
    // In a Jam (follow mode only): the mask on the stand-in or its picture, its strip part fading on the way open, and
    // a close's copy of the strip's glass, which fades by alpha.
    CALayer *_stripMask, *_stripPart;
    __weak UIView *_masked, *_stripPane;
    CGFloat _stripPaneAlpha;
    CGRect _card, _barArtwork, _barRest, _spotifyFrame;
    CGFloat _cardRadius, _spotifyAlpha;
    CGColorRef _overlayColor;
    BOOL _coverHidden;
    BOOL _tornDown;
    BOOL _follows;   // 9.1.90: Spotify animates the player's frame and alpha, which the morph then only reads
}

// Where the player's top edge rests when it has become the bar: 9.1.90's CompactOverlayTransition slides it down only
// that far (y 727 of 874), not off the screen.
- (CGFloat)restY {
    return CGRectGetMinY(_card);
}

// 9.1.90's CompactOverlayTransition animates the player itself, so the morph follows where it is drawn. Spotify also
// crossfades its bar stand-in with the player at each end, on the render server, so the bar is in its place the moment
// the card lands even when the main thread stalls; the stand-in is left to Spotify.
- (void)followFrom:(UIView *)source {
    _follows = YES;
    // Next turn, once every hook on the transition's start has run: a close's glass copies (BarTransition.x) exist by
    // then whichever hook runs first. At either end the strip sits in the stand-in at Spotify's own alpha, so the turn
    // without the mask shows nothing new.
    __weak SGRPlayerMorph *weak = self;
    __weak UIView *weakSource = source;
    dispatch_async(dispatch_get_main_queue(), ^{ [weak maskStripFrom:weakSource]; });
}

- (void)maskStripFrom:(UIView *)source {
    if (_tornDown || !source) return;
    // In a Jam the stand-in is the whole bar, strip and card, and the sheet grows from the card alone: the strip fades
    // in the first quarter of an open, so it never stands beside the growing player. Its place comes from Spotify's bar
    // the stand-in copies, scaled to the stand-in, not from the card: Spotify has already set the stand-in's end frame.
    UIView *bar = _bar;
    CGRect strip = SGRNowPlayingStripFrameIn(source);
    if (CGRectIsNull(strip) || !bar) return;
    CGSize from = source.bounds.size, to = bar.bounds.size;
    CGFloat sx = from.width > 0 ? to.width / from.width : 1, sy = from.height > 0 ? to.height / from.height : 1;
    strip = CGRectIntersection(CGRectMake(strip.origin.x * sx, strip.origin.y * sy, strip.size.width * sx, strip.size.height * sy), bar.bounds);
    if (CGRectIsEmpty(strip)) return;
    // A close's stand-in is a picture over copies of the bar's glass (BarTransition.x), which a mask above them would
    // break: the mask goes on the picture alone, and the strip's copy of the glass fades by alpha.
    UIView *masked = bar;
    if ([bar isKindOfClass:UIImageView.class] && !((UIImageView *)bar).image && [bar.subviews.lastObject isKindOfClass:UIImageView.class]) {
        masked = bar.subviews.lastObject;
        for (UIView *pane in bar.subviews) {
            if (pane != masked && CGRectContainsPoint(strip, CGPointMake(CGRectGetMidX(pane.frame), CGRectGetMidY(pane.frame)))) _stripPane = pane;
        }
        _stripPaneAlpha = _stripPane.alpha;
    }
    if (masked.layer.mask) {
        _stripPane = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ SGLog(@"player morph: the bar's stand-in has a mask of its own, the Jam strip is not faded"); });
        return;
    }
    strip = [masked convertRect:strip fromView:bar];
    // Opaque but for the strip, above or below the card, which its own part covers at the fade's opacity.
    CAShapeLayer *mask = [CAShapeLayer layer];
    mask.frame = masked.bounds;
    UIBezierPath *path = [UIBezierPath bezierPathWithRect:masked.bounds];
    [path appendPath:[UIBezierPath bezierPathWithRect:strip]];
    mask.path = path.CGPath;
    mask.fillRule = kCAFillRuleEvenOdd;
    _stripPart = [CALayer layer];
    _stripPart.backgroundColor = UIColor.blackColor.CGColor;
    _stripPart.frame = strip;
    [mask addSublayer:_stripPart];
    _stripMask = mask;
    _masked = masked;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    masked.layer.mask = mask;
    [CATransaction commit];
}

- (BOOL)masksStrip {
    return _stripMask != nil;
}

- (instancetype)initWithContainer:(UIView *)container overlay:(UIView *)overlay bar:(UIView *)bar barRest:(CGRect)barRest {
    CGFloat radius = 0;
    CGRect card = SGRNowPlayingCardFrameIn(container, &radius);
    if (CGRectIsNull(card) || CGRectIsEmpty(card)) return nil;
    if (!(self = [super init])) return nil;
    _container = container;
    _overlay = overlay;
    _bar = bar;
    _barRest = barRest;
    _card = card;
    _cardRadius = radius;
    _barArtwork = SGRNowPlayingArtworkFrameIn(container);
    _spotifyAlpha = overlay.alpha;

    // followFrom: runs AFTER init, so do not gate creation on _follows.
    _miniMorph = SGUseLegacyGlass() && SGRLegacyTabBarMinimized();
    _sheet = [[UIView alloc] initWithFrame:card];
    _sheet.userInteractionEnabled = NO;
    _sheet.backgroundColor = _miniMorph ? UIColor.clearColor : (SGRPlayerField().fieldColor ?: UIColor.blackColor);
    _sheet.layer.cornerCurve = kCACornerCurveContinuous;
    _sheet.layer.cornerRadius = radius;
    _sheet.clipsToBounds = YES;
    if (_miniMorph) {
        // Preserve the SAME live glass material and darkening used by the
        // inline player. Only the presentation view is separate: reparenting
        // Spotify's real bar would break its own interactive transition.
        UIView *sourcePane = SGRNowPlayingBarGlassPane();
        SGLegacyGlassView *source = [sourcePane isKindOfClass:SGLegacyGlassView.class] ? (SGLegacyGlassView *)sourcePane : nil;
        _miniGlass = [[SGLegacyGlassView alloc] initWithFrame:_sheet.bounds];
        _miniGlass.userInteractionEnabled = NO;
        _miniGlass.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        _miniGlass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _miniGlass.capsule = NO;
        _miniGlass.cornerRadius = radius;
        _miniGlass.clear = source ? source.clear : NO;
        _miniGlass.blurRadius = source ? source.blurRadius : 2;
        _miniGlass.magnification = source ? source.magnification : 1;
        _miniGlass.lensScale = source ? source.lensScale : 1;
        _miniGlass.sharp = source ? source.sharp : NO;
        _miniGlass.rimless = source ? source.rimless : NO;
        [_sheet addSubview:_miniGlass];
        _miniDim = SGRDarkenGlass(_miniGlass, &kMorphCardDimKey, radius, 0.63);
        // The player's colour takes over as the capsule becomes the NPV;
        // the live refracting glass is what is visible on the first frames.
        _fieldFill = [[UIView alloc] initWithFrame:_sheet.bounds];
        _fieldFill.backgroundColor = SGRPlayerField().fieldColor ?: UIColor.blackColor;
        _fieldFill.userInteractionEnabled = NO;
        _fieldFill.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _fieldFill.layer.cornerCurve = kCACornerCurveContinuous;
        _fieldFill.layer.cornerRadius = radius;
        _fieldFill.alpha = 0;
        [_sheet addSubview:_fieldFill];
    }
    [container insertSubview:_sheet belowSubview:overlay];

    // The player's own paint is not a sublayer, so the content's transform would leave it where Spotify
    // put the player, a band below the sheet's top edge; the sheet paints instead.
    _overlayColor = CGColorRetain(overlay.layer.backgroundColor);
    overlay.layer.backgroundColor = NULL;

    _mask = [CALayer layer];
    _mask.backgroundColor = UIColor.blackColor.CGColor;
    _mask.cornerCurve = kCACornerCurveContinuous;
    overlay.layer.mask = _mask;

    if (bar.superview == container) [container bringSubviewToFront:bar];

    UIImage *artwork = SGRNowPlayingArtwork(NULL, NULL);
    if (artwork && !CGRectIsNull(_barArtwork)) {
        _cover = [[UIImageView alloc] initWithImage:artwork];
        _cover.userInteractionEnabled = NO;
        _cover.contentMode = UIViewContentModeScaleAspectFill;
        _cover.clipsToBounds = YES;
        _cover.layer.cornerCurve = kCACornerCurveContinuous;
        if (_miniMorph) {
            // The moving artwork belongs to the SAME morphing capsule as the
            // material. Without this clip it can appear outside its glass.
            _coverClip = [[UIView alloc] initWithFrame:card];
            _coverClip.clipsToBounds = YES;
            _coverClip.layer.cornerCurve = kCACornerCurveContinuous;
            _coverClip.layer.cornerRadius = radius;
            _coverClip.userInteractionEnabled = NO;
            [container addSubview:_coverClip];
            [_coverClip addSubview:_cover];
        } else {
            [container addSubview:_cover];
        }
    }

    static NSUInteger logged;
    if (logged++ < 3) SGLog(@"player morph: card %@ r=%.0f, artwork %@, cover %@, screen r=%.0f", NSStringFromCGRect(card), radius,
                            NSStringFromCGRect(_barArtwork), _cover ? @"flown" : @"not flown", screenRadius());
    return self;
}

- (void)apply:(CGFloat)t {
    UIView *container = _container, *overlay = _overlay, *bar = _bar;
    if (!container || !overlay) return;
    t = MIN(1, MAX(0, t));
    _spotifyAlpha = overlay.alpha;
    _spotifyFrame = overlay.frame;

    if (_follows) {
        // Where Spotify's animation has the player now: its frame's model value is already the end. Not drawn yet (an
        // open's first frame), it is at the bar and transparent.
        CALayer *drawn = overlay.layer.presentationLayer;
        _spotifyFrame = drawn ? drawn.frame : (CGRect){{_spotifyFrame.origin.x, self.restY}, _spotifyFrame.size};
        _spotifyAlpha = drawn ? drawn.opacity : 0;
    }
    CGRect full = container.bounds;
    CGRect sheet = lerpRect(_card, full, t);
    CGFloat radius = lerp(_cardRadius, screenRadius(), t);
    CGFloat scale = full.size.width > 0 ? sheet.size.width / full.size.width : 1;
    // The player's top goes to the sheet's: a mask clips nothing above the layer's bounds, so content
    // raised above Spotify's frame would show square corners. Spotify reads back only the player's
    // height (0x109815b4c, 0x109815c28), which stays.
    CGPoint origin = _follows ? _spotifyFrame.origin : CGPointMake(_spotifyFrame.origin.x, sheet.origin.y);
    CGSize size = overlay.bounds.size;
    CGPoint middle = CGPointMake(size.width / 2, size.height / 2);
    CGPoint target = CGPointMake(sheet.origin.x - origin.x, sheet.origin.y - origin.y);
    // A point q of the player lands at middle + scale * (q - middle) + shift; the top left at target.
    CGPoint shift = CGPointMake(target.x - middle.x + scale * middle.x, target.y - middle.y + scale * middle.y);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        overlay.layer.sublayerTransform = CATransform3DIdentity;
        if (!self->_follows) overlay.frame = (CGRect){origin, self->_spotifyFrame.size};
        CGRect coverInPlayer = SGRPlayerCoverFrameIn(overlay);

        overlay.layer.sublayerTransform = CATransform3DScale(CATransform3DMakeTranslation(shift.x, shift.y, 0), scale, scale, 1);
        self->_mask.frame = CGRectMake(target.x, target.y, sheet.size.width, sheet.size.height);
        self->_mask.cornerRadius = radius;
        self->_mask.opacity = 1;
        if (!self->_follows) overlay.alpha = ramp(0.08, 0.55, t);

        self->_sheet.frame = sheet;
        self->_sheet.layer.cornerRadius = radius;
        if (self->_miniMorph) {
            // Do NOT fade the entire sheet: it now contains real glass. Keep
            // its corner radius and the overlay's clipping mask identical.
            self->_miniGlass.frame = self->_sheet.bounds;
            self->_miniGlass.cornerRadius = radius;
            self->_miniGlass.alpha = 1 - ramp(0.20, 0.65, t);
            self->_fieldFill.frame = self->_sheet.bounds;
            self->_fieldFill.layer.cornerRadius = radius;
            self->_fieldFill.alpha = ramp(0.12, 0.55, t);
            self->_sheet.alpha = 1;
            self->_coverClip.frame = sheet;
            self->_coverClip.layer.cornerRadius = radius;
            self->_miniDim.frame = self->_miniGlass.contentView.bounds;
            self->_miniDim.layer.cornerRadius = radius;
        } else {
            self->_sheet.alpha = self->_follows ? self->_spotifyAlpha : ramp(0, 0.15, t);
        }

        // The card's top edge is the sheet's.
        CGFloat rise = sheet.origin.y - self->_card.origin.y;
        if (bar && !self->_follows) {
            CGRect frame = bar.frame;
            frame.origin.y = self->_barRest.origin.y + rise;
            bar.frame = frame;
            bar.alpha = 1 - ramp(0, 0.25, t);
        } else if (self->_stripPart) {
            // Under Spotify's own crossfade of the stand-in, which stays its own.
            CGFloat strip = 1 - ramp(0, 0.25, t);
            self->_stripPart.opacity = strip;
            self->_stripPane.alpha = self->_stripPaneAlpha * strip;
        }

        if (self->_cover) {
            // Worked out relative to the sheet, so the cover stays on it the whole way rather than
            // heading for where the player's cover is while that is still below the screen.
            CGRect from = CGRectOffset(self->_barArtwork, -self->_card.origin.x, -self->_card.origin.y);
            // The player's cover is held hidden from the first frame, laid out or not: the first open lays it out
            // between two frames of the morph, and it is hidden in that layout pass (PlayerArtwork.x).
            if (!self->_coverHidden) {
                SGRPlayerSetCoverHidden(YES);
                self->_coverHidden = YES;
            }
            if (CGRectIsNull(coverInPlayer)) {
                self->_cover.hidden = YES;
            } else {
                CGRect to = CGRectMake(middle.x + scale * (coverInPlayer.origin.x - middle.x) + shift.x + origin.x,
                                       middle.y + scale * (coverInPlayer.origin.y - middle.y) + shift.y + origin.y,
                                       coverInPlayer.size.width * scale, coverInPlayer.size.height * scale);
                self->_cover.hidden = NO;
                to = CGRectOffset(to, -sheet.origin.x, -sheet.origin.y);
                CGRect flying = CGRectOffset(lerpRect(from, to, t), sheet.origin.x, sheet.origin.y);
                self->_cover.frame = self->_coverClip
                    ? CGRectOffset(flying, -sheet.origin.x, -sheet.origin.y) : flying;
                // The cover's corners are drawn under its paused shrink too.
                self->_cover.layer.cornerRadius = lerp(from.size.width / 2, SGRRadiusArtwork * SGRPlayerCoverScale() * scale, t);
                // Over an animated artwork the player's cover is hidden: the flown one fades out on the
                // way there instead of landing on an empty slot.
                // The moving artwork already lives inside the growing sheet;
                // never hide it alongside the old miniReveal gate.
                self->_cover.alpha = SGRPlayerMotionShowing() ? 1 - ramp(0.6, 1, t) : 1;
            }
        }
    }];
    [CATransaction commit];
}


- (void)tearDown {
    _tornDown = YES;
    UIView *overlay = _overlay;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    overlay.layer.sublayerTransform = CATransform3DIdentity;
    if (overlay.layer.mask == _mask) overlay.layer.mask = nil;
    UIView *masked = _masked, *pane = _stripPane;
    if (_stripMask && masked.layer.mask == _stripMask) masked.layer.mask = nil;
    pane.alpha = _stripPaneAlpha;
    _stripMask = nil;
    _stripPart = nil;
    _stripPane = nil;
    if (!_follows) overlay.alpha = _spotifyAlpha;
    if (overlay && !_follows) overlay.frame = _spotifyFrame;
    if (!overlay.layer.backgroundColor) overlay.layer.backgroundColor = _overlayColor;
    CGColorRelease(_overlayColor);
    _overlayColor = NULL;
    [_sheet removeFromSuperview];
    [_coverClip removeFromSuperview];
    [_cover removeFromSuperview];
    [CATransaction commit];
    if (_coverHidden) SGRPlayerSetCoverHidden(NO);
    _coverHidden = NO;
    _cover = nil;
}

@end

static __weak UIView *sg_playerOverlay, *sg_npvView, *sg_headerHost;
static __weak id sg_activeFollower;
static NSUInteger sg_healGen;
static CFTimeInterval sg_interactivePullAt;
static BOOL sg_npvDisappearing;

static BOOL isVitrineOrEffectView(UIView *v) {
    if (!v || [v isKindOfClass:UIVisualEffectView.class]) return YES;
    NSString *cls = NSStringFromClass(v.class);
    return [cls hasPrefix:@"SG"] || [cls hasPrefix:@"SGR"];
}

static BOOL clearCornerConfigIfRounded(UIView *v) {
    SEL effSel = NSSelectorFromString(@"effectiveRadiusForCorner:");
    SEL getSel = NSSelectorFromString(@"cornerConfiguration");
    SEL setSel = NSSelectorFromString(@"setCornerConfiguration:");
    if (![v respondsToSelector:setSel] || ![v respondsToSelector:getSel]) return NO;
    BOOL rounded = v.layer.cornerRadius > 0.1;
    if (!rounded && [v respondsToSelector:effSel]) {
        rounded = ((CGFloat (*)(id, SEL, NSUInteger))objc_msgSend)(v, effSel, 1) > 0.1;
    }
    if (!rounded) return NO;
    Class cfgCls = NSClassFromString(@"UICornerConfiguration");
    Class radCls = NSClassFromString(@"UICornerRadius");
    SEL uniformSel = NSSelectorFromString(@"configurationWithUniformRadius:");
    SEL fixedSel = NSSelectorFromString(@"fixedRadius:");
    if (![cfgCls respondsToSelector:uniformSel] || ![radCls respondsToSelector:fixedSel]) return NO;
    id rad = ((id (*)(id, SEL, CGFloat))objc_msgSend)(radCls, fixedSel, 0.0);
    id zeroCfg = rad ? ((id (*)(id, SEL, id))objc_msgSend)(cfgCls, uniformSel, rad) : nil;
    if (!zeroCfg) return NO;
    ((void (*)(id, SEL, id))objc_msgSend)(v, setSel, zeroCfg);
    return YES;
}

static void collectFullScreenWrappers(UIView *root, UIWindow *win, int depth, NSMutableSet<UIView *> *out) {
    if (!root || !win || depth > 6) return;
    CGSize winSize = win.bounds.size;
    for (UIView *sub in root.subviews) {
        if (isVitrineOrEffectView(sub) || [sub isKindOfClass:UIScrollView.class] || [sub isKindOfClass:UIStackView.class]) continue;
        if (sub.bounds.size.width >= winSize.width - 2.0 && sub.bounds.size.height >= winSize.height - 2.0) {
            [out addObject:sub];
            collectFullScreenWrappers(sub, win, depth + 1, out);
        }
    }
}

void SGRPlayerNoteHeaderHost(UIView *host) {
    if (host) sg_headerHost = host;
}

void SGRPlayerNoteInteractivePull(void) {
    sg_interactivePullAt = CACurrentMediaTime();
}

static BOOL healPlayerGlassNow(NSString *reason, BOOL forceRebuild) {
    if (!SGPlayerIsOpen() || sg_npvDisappearing || sg_activeFollower) return NO;
    UIWindow *win = (sg_headerHost ?: sg_npvView ?: sg_playerOverlay).window;
    if (!win) return NO;
    UIView *root = sg_playerOverlay.window ? sg_playerOverlay : (sg_npvView.window ? sg_npvView : nil);
    if (!root) {
        UIView *v = sg_headerHost;
        while (v.superview && v.superview != win) v = v.superview;
        root = v;
    }
    if (!root || !root.window) return NO;

    CALayer *drawn = root.layer.presentationLayer ?: root.layer;
    BOOL atTop = fabs(drawn.frame.origin.y) <= 1.5 && drawn.frame.size.width >= win.bounds.size.width - 2.0;
    if (!atTop) return NO;

    BOOL hasAnimations = root.layer.animationKeys.count > 0;
    if (hasAnimations && !forceRebuild) return NO;

    NSMutableSet<UIView *> *targets = [NSMutableSet set];
    for (UIView *anchor in @[sg_headerHost ?: NSNull.null, sg_npvView ?: NSNull.null, sg_playerOverlay ?: NSNull.null]) {
        if (![anchor isKindOfClass:UIView.class] || !anchor.window) continue;
        for (UIView *v = anchor; v && ![v isKindOfClass:UIWindow.class]; v = v.superview) {
            if (!isVitrineOrEffectView(v)) [targets addObject:v];
        }
    }
    collectFullScreenWrappers(root, win, 0, targets);

    CGFloat fullH = win.bounds.size.height;
    NSMutableArray<NSString *> *fixes = [NSMutableArray array];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (UIView *v in targets) {
        if (v.bounds.size.height < fullH - 4.0) continue;
        CALayer *layer = v.layer;
        NSString *tag = NSStringFromClass(v.class);

        if (layer.mask) {
            layer.mask = nil;
            [fixes addObject:[NSString stringWithFormat:@"%@.mask", tag]];
        }
        if (!CATransform3DIsIdentity(layer.sublayerTransform)) {
            layer.sublayerTransform = CATransform3DIdentity;
            [fixes addObject:[NSString stringWithFormat:@"%@.sublayerTransform", tag]];
        }
        if (!CATransform3DIsIdentity(layer.transform)) {
            layer.transform = CATransform3DIdentity;
            [fixes addObject:[NSString stringWithFormat:@"%@.transform", tag]];
        }
        if (!CGAffineTransformIsIdentity(v.transform)) {
            v.transform = CGAffineTransformIdentity;
        }
        if (v.alpha > 0.05 && v.alpha < 1.0) {
            v.alpha = 1.0;
            [fixes addObject:[NSString stringWithFormat:@"%@.alpha", tag]];
        }
        if (layer.opacity > 0.05f && layer.opacity < 1.0f) {
            layer.opacity = 1.0f;
            [fixes addObject:[NSString stringWithFormat:@"%@.opacity", tag]];
        }
        if (layer.speed != 1.0f || layer.timeOffset != 0 || layer.beginTime != 0) {
            layer.speed = 1.0f;
            layer.timeOffset = 0;
            layer.beginTime = 0;
            [fixes addObject:[NSString stringWithFormat:@"%@.clock", tag]];
        }
        if (layer.shouldRasterize) {
            layer.shouldRasterize = NO;
            [fixes addObject:[NSString stringWithFormat:@"%@.shouldRasterize", tag]];
        }
        if (layer.filters.count) {
            layer.filters = nil;
            [fixes addObject:[NSString stringWithFormat:@"%@.filters", tag]];
        }
        if (layer.allowsGroupOpacity) {
            layer.allowsGroupOpacity = NO;
            [fixes addObject:[NSString stringWithFormat:@"%@.groupOpacity", tag]];
        }
        if (layer.cornerRadius > 0) {
            layer.cornerRadius = 0;
            v.clipsToBounds = NO;
            layer.masksToBounds = NO;
            [fixes addObject:[NSString stringWithFormat:@"%@.cornerRadius", tag]];
        }
        if (clearCornerConfigIfRounded(v)) {
            v.clipsToBounds = NO;
            layer.masksToBounds = NO;
            [fixes addObject:[NSString stringWithFormat:@"%@.cornerConfig", tag]];
        }
    }
    [CATransaction commit];

    SGRRebuildGlassIn(root);

    static NSUInteger logged;
    if (fixes.count && logged++ < 10) {
        SGLog(@"player glass heal (%@): fixed [%@]", reason ?: @"?", [fixes componentsJoinedByString:@", "]);
    }
    return YES;
}

void SGRSchedulePlayerGlassHeal(NSString *reason) {
    if (sg_interactivePullAt <= 0 || CACurrentMediaTime() - sg_interactivePullAt >= 5.0) return;
    NSUInteger gen = ++sg_healGen;
    NSString *tag = [reason copy];
    __block BOOL rebuilt = NO;
    static const double kDelays[] = {0.06, 0.22, 0.45, 0.72, 1.05, 1.45};
    for (size_t i = 0; i < sizeof(kDelays) / sizeof(kDelays[0]); i++) {
        BOOL force = (i >= 4);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kDelays[i] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (gen != sg_healGen || rebuilt) return;
            if (healPlayerGlassNow(tag, force)) {
                rebuilt = YES;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.20 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (gen == sg_healGen) healPlayerGlassNow(tag, NO);
                });
            }
        });
    }
}

static char kMorphKey;

static SGRPlayerMorph *morphFor(SPTBarOverlayPresentationTransition *transition, BOOL create) {
    SGRPlayerMorph *morph = objc_getAssociatedObject(transition, &kMorphKey);
    if (morph || !create || SGRReduceMotion()) return morph;
    id<UIViewControllerContextTransitioning> context = [transition transitioningContext];
    UIView *container = context.containerView, *overlay = [transition overlayView];
    if (!container || !overlay || overlay.superview != container) return nil;
    if (container.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular) return nil;
    morph = [[SGRPlayerMorph alloc] initWithContainer:container overlay:overlay bar:[transition barSnapshotView] barRest:[transition barFrame]];
    if (morph) objc_setAssociatedObject(transition, &kMorphKey, morph, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return morph;
}

%hook SPTBarOverlayPresentationTransition
- (void)setProgress:(double)progress {
    %orig;
    double p = [self progress];
    BOOL mid = (p > 0.001 && p < 0.999);
    if (mid) SGRPlayerNoteInteractivePull();
    SGRPlayerMorph *morph = morphFor(self, mid);
    if (morph) {
        [morph apply:p];
        // The real tab bar stays where it is, as on iOS 26, and Spotify's stand-in, which slides down with the player,
        // is dropped: below iOS 26 with legacy glass too, where BarTransition.x gives the real bar back.
        UIView *standIn = [self tabBarSnapshotView];
        standIn.alpha = 0;
        standIn.hidden = YES;   // its alpha is Spotify's to animate as well
        SGRTabBarStandInDropped(standIn);
        if (!mid) {
            [morph tearDown];
            objc_setAssociatedObject(self, &kMorphKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    if (!mid && p >= 0.999) {
        SGRSchedulePlayerGlassHeal(@"barOverlay returned to 1.0");
    }
}

- (void)destroyTransitioningContext {
    SGRPlayerMorph *morph = morphFor(self, NO);
    if (morph) {
        [morph tearDown];
        objc_setAssociatedObject(self, &kMorphKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}
%end

#pragma mark - 9.1.90

// 9.1.90 presents the player with MainUI_TabBarUIImpl.CompactOverlayTransition, a UIKit animator that moves the
// player up from below the screen (animateTransition:, and startInteractiveTransition: for a drag) with its own
// stand-ins (npbSnapshotView, tabBarSnapshotView; BarTransition.x). A display link reads how far up Spotify's animation
// has the player and morphs to match, so Spotify's frame, alpha and completion stay its own. It is let go once the
// transition is no longer interactive and the player has no animation left and holds still a few frames.
static const CFTimeInterval kGiveUp = 0.9;   // ticking with no move this long; UIKit's whole presentation runs about 0.5 s
static const float kCloseSpeed = 1.5;         // how much faster than Spotify's a close it runs on its own plays

@interface SGRMorphFollower : NSObject
@property (nonatomic, strong) SGRPlayerMorph *morph;
@property (nonatomic, weak) UIView *container, *overlay;
@property (nonatomic, weak) id<UIViewControllerContextTransitioning> context;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic) NSInteger still;
@property (nonatomic) CGFloat lastY, lastT;
@property (nonatomic) CGRect npbFrame;   // Spotify's bar frame, for the Jam close log
@property (nonatomic) CFTimeInterval settledSince;   // when it last moved or was driven by a finger, or began
@property (nonatomic) CFTimeInterval lastTick;
@property (nonatomic) BOOL sped;                     // the container's layer runs at kCloseSpeed until let go
@property (nonatomic) BOOL closing, wasInteractive;
@property (nonatomic) BOOL departed;                 // the player has been seen away from the bar
@end


// The container's clock runs at `speed` from now on, continuing from where its animations are.
static void runAtSpeed(CALayer *layer, float speed) {
    CFTimeInterval now = CACurrentMediaTime(), local = [layer convertTime:now fromLayer:nil];
    layer.speed = speed;
    layer.beginTime = layer.superlayer ? [layer.superlayer convertTime:now fromLayer:nil] : now;
    layer.timeOffset = local;
}

@implementation SGRMorphFollower
- (void)tick:(CADisplayLink *)link {
    UIView *container = self.container, *overlay = self.overlay;
    if (!container || !overlay || !overlay.window) {
        [self finish];
        return;
    }
    CALayer *drawn = overlay.layer.presentationLayer;
    CGFloat rest = self.morph.restY > 0 ? self.morph.restY : container.bounds.size.height;
    // Spotify 9.1.90 still parks its CompactOverlayTransition at the *expanded*
    // now-playing bar when a gesture is reversed. The legacy minimized card,
    // however, has been moved down into the tab row by InlineShift. Without
    // removing this shift from the progress denominator the lowest Spotify
    // presentation y (727 on the captured device) is read as progress 0.084,
    // so our sheet/avatar hover 67pt above the real compact card (y=794).
    // Use the real live inline shift, never a fixed 67pt correction.
    if (SGRLegacyTabBarMinimized()) {
        CGFloat inlineShift = SGRNowPlayingBarInlineShift();
        if (inlineShift > 0 && inlineShift < rest * 0.25)
            rest -= inlineShift;
    }
    // An open's first frame has no presentation layer yet and its model already holds the end; Spotify starts it at the bar.
    CGFloat y = drawn ? drawn.frame.origin.y : rest;
    self.lastT = rest > 0 ? MIN(1, MAX(0, 1 - y / rest)) : 1;
    [self.morph apply:self.lastT];
    BOOL interactive = self.context.isInteractive;
    // A close dragged by a finger runs faster from the moment it is let go (unless cancelled).
    if (self.closing && !self.context.transitionWasCancelled && self.wasInteractive && !interactive && !self.sped) {
        runAtSpeed(container.layer, kCloseSpeed);
        self.sped = YES;
    }
    self.wasInteractive = interactive;
    BOOL moved = fabs(y - self.lastY) > 0.5;
    BOOL transitional = interactive || SGPlayerTransitionEnds() > 0;
    // A cancelled interactive open can leave a completed UIKit animation key
    // attached even though its presentation has already reached the bar.
    // Never wait for that stale key to disappear before restoring our masks.
    // Only once the player has left the bar: an open's first frames sit at the bar too, still easing out.
    if (self.lastT > 0.05) self.departed = YES;
    BOOL atRest = self.departed && !interactive && self.lastT < 0.003 && fabs(y - rest) < 1.5;
    BOOL moving = moved || transitional || (!atRest && overlay.layer.animationKeys.count > 0);
    self.lastY = y;
    self.still = moving ? 0 : self.still + 1;
    // Let go once still, or after it last moved whatever the layer holds: a mask and a transform left on the player
    // would keep its glass buttons from drawing. Counted from the last move and over ticks only, so a stall of the main
    // thread before the slide (a cold open's first layout) does not use it up.
    CFTimeInterval now = CACurrentMediaTime();
    if (interactive || moved || !self.settledSince || now - self.lastTick > kGiveUp / 4) self.settledSince = now;
    self.lastTick = now;
    if (self.still >= 3 || (!interactive && now - self.settledSince > (transitional ? 3.0 : kGiveUp))) [self finish];
}
static char kFollowerKey;
static char kOverlayFollowerKey;

// Back to normal layer clock when finished or cancelled.
- (void)finish {
    if (!self.link) return;
    static NSUInteger logged;
    if (logged++ < 3) SGLog(@"player morph: let go after %.2f s still, %@", CACurrentMediaTime() - self.settledSince, self.still >= 3 ? @"settled" : @"given up");
    [self.link invalidate];
    self.link = nil;
    UIView *overlay = self.overlay;
    if (overlay && objc_getAssociatedObject(overlay, &kOverlayFollowerKey) == self) {
        objc_setAssociatedObject(overlay, &kOverlayFollowerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (sg_activeFollower == self) sg_activeFollower = nil;
    if (self.sped) {
        CALayer *cl = self.container.layer;
        cl.speed = 1.0f;
        cl.timeOffset = 0;
        cl.beginTime = 0;
    }
    // Whether a close in a Jam ends at t 0: Spotify parks the player at its bar frame's top, the strip's, and restY is the card's.
    if (self.closing && self.morph.masksStrip) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            SGLog(@"player morph: Jam close ended, npbFrame %@, card %@, restY %.1f, last t %.3f", NSStringFromCGRect(self.npbFrame),
                  NSStringFromCGRect(self.morph.card), self.morph.restY, self.lastT);
        });
    }
    BOOL cancelledIntoMini = SGUseLegacyGlass() && SGRLegacyTabBarMinimized() &&
        self.lastT < 0.025 && self.morph != nil;
    [self.morph tearDown];
    self.morph = nil;
    if (cancelledIntoMini) SGRNowPlayingBarRestoreLegacyCard();
}
@end

static id ivarOf(id object, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    return ivar ? object_getIvar(object, ivar) : nil;
}

// A CGRect a Swift object keeps, read at its ivar's offset; CGRectNull without that ivar, or when it cannot be a CGRect
// (an Objective-C type other than one, or too little room in the object), and the class's ivars are then logged once.
static CGRect rectIvarOf(id object, const char *name) {
    Class cls = object_getClass(object);
    Ivar ivar = class_getInstanceVariable(cls, name);
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    BOOL fits = ivar && ivar_getOffset(ivar) >= 0 && (size_t)ivar_getOffset(ivar) + sizeof(CGRect) <= class_getInstanceSize(cls);
    if (fits && (!type || !*type || strncmp(type, "{CGRect", 7) == 0)) return *(CGRect *)((char *)(__bridge void *)object + ivar_getOffset(ivar));
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        NSMutableString *names = [NSMutableString string];
        for (unsigned int i = 0; i < count; i++) [names appendFormat:@" %s", ivar_getName(ivars[i])];
        free(ivars);
        SGLog(@"player morph: %@ has no CGRect %s, its ivars:%@", cls, name, names);
    });
    return CGRectNull;
}

static void followTransition(id transition, id<UIViewControllerContextTransitioning> context) {
    if (SGRReduceMotion() || !context) return;
    UIView *container = context.containerView;
    if (container.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular) return;
    UIViewController *to = [context viewControllerForKey:UITransitionContextToViewControllerKey];
    UIViewController *fromVC = [context viewControllerForKey:UITransitionContextFromViewControllerKey];
    UIView *overlay = to.isBeingPresented ? [context viewForKey:UITransitionContextToViewKey] : [context viewForKey:UITransitionContextFromViewKey];
    if (!overlay || overlay.superview != container) return;
    sg_playerOverlay = overlay;
    if (fromVC.transitionCoordinator) {
        if (!to.isBeingPresented && context.isInteractive) SGRPlayerNoteInteractivePull();
        [fromVC.transitionCoordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
            if (ctx.isCancelled) {
                SGRPlayerNoteInteractivePull();
                SGRSchedulePlayerGlassHeal(@"fromVC coordinator cancelled");
            }
        }];
    }
    SGRMorphFollower *old = objc_getAssociatedObject(transition, &kFollowerKey);
    [old finish];
    SGRMorphFollower *oldOnOverlay = objc_getAssociatedObject(overlay, &kOverlayFollowerKey);
    if (oldOnOverlay && oldOnOverlay != old) [oldOnOverlay finish];
    // Interactive dismissals slide full-size without attaching _mask/sublayerTransform/runAtSpeed,
    // preventing broken Liquid Glass backdrops if the user swipes down and cancels.
    if (!to.isBeingPresented && context.isInteractive) {
        SGRPlayerNoteInteractivePull();
        return;
    }
    SGRPlayerMorph *morph = [[SGRPlayerMorph alloc] initWithContainer:container overlay:overlay bar:ivarOf(transition, "npbSnapshotView") barRest:CGRectZero];
    if (!morph) return;
    [morph followFrom:ivarOf(transition, "npbView")];
    UIView *tabStandIn = ivarOf(transition, "tabBarSnapshotView");
    tabStandIn.alpha = 0;
    tabStandIn.hidden = YES;   // its alpha is Spotify's to animate as well
    SGRTabBarStandInDropped(tabStandIn);
    SGRMorphFollower *follower = [SGRMorphFollower new];
    follower.morph = morph;
    follower.container = container;
    follower.overlay = overlay;
    follower.context = context;
    follower.lastY = CGFLOAT_MAX;
    if (SGRNowPlayingStripHeight() > 0) follower.npbFrame = rectIvarOf(transition, "npbFrame");
    // A close plays faster: its slide, its stand-ins and so the morph that follows them.
    follower.closing = !to.isBeingPresented;
    follower.wasInteractive = context.isInteractive;
    if (follower.closing && !context.isInteractive) {
        runAtSpeed(container.layer, kCloseSpeed);
        follower.sped = YES;
    }
    follower.link = [CADisplayLink displayLinkWithTarget:follower selector:@selector(tick:)];
    follower.link.preferredFrameRateRange = CAFrameRateRangeMake(80, 120, 120);
    [follower.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    sg_activeFollower = follower;
    objc_setAssociatedObject(transition, &kFollowerKey, follower, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(overlay, &kOverlayFollowerKey, follower, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [follower tick:follower.link];
    static NSUInteger logged;
    if (logged++ < 3) SGLog(@"player morph: follows CompactOverlayTransition (%@)", to.isBeingPresented ? @"open" : @"close");
}

%hook _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition
- (void)animateTransition:(id<UIViewControllerContextTransitioning>)context {
    %orig;
    followTransition(self, context);
}
- (void)startInteractiveTransition:(id<UIViewControllerContextTransitioning>)context {
    %orig;
    followTransition(self, context);
}
%end

%hook _TtC19NowPlaying_ViewImpl24NowPlayingViewController
- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    sg_npvDisappearing = YES;
    UIViewController *vc = (UIViewController *)self;
    if (vc.viewIfLoaded) sg_npvView = vc.viewIfLoaded;
    id<UIViewControllerTransitionCoordinator> coordinator = vc.transitionCoordinator;
    if (!coordinator) return;
    if (coordinator.initiallyInteractive) SGRPlayerNoteInteractivePull();
    [coordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        if (ctx.isCancelled) {
            SGRPlayerNoteInteractivePull();
            SGRSchedulePlayerGlassHeal(@"npvWillDisappear cancelled");
        }
    }];
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    sg_healGen++;
    sg_interactivePullAt = 0;
    sg_npvDisappearing = NO;
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UIView *view = ((UIViewController *)self).viewIfLoaded;
    if (view) sg_npvView = view;
    if (sg_npvDisappearing) {
        sg_npvDisappearing = NO;
        SGRPlayerNoteInteractivePull();
        SGRSchedulePlayerGlassHeal(@"npvDidAppear after cancel");
    }
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:SGPlayerTransitionEndedNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (SGPlayerIsOpen()) {
                SGRSchedulePlayerGlassHeal(@"transition ended while open");
            }
        });
    }];
    SGRequireClasses(@[@"SPTBarOverlayPresentationTransition", @"_TtC19NowPlaying_ViewImpl24NowPlayingViewController"]);
}
