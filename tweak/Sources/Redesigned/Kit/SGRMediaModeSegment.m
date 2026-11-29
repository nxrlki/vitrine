#import "SGRMediaModeSegment.h"
#import "Core/SGCore.h"
#import "SGRGlass.h"
#import "SGRTokens.h"
#import "Shared/Haptics/Haptics.h"

static const CGFloat kSegmentWidth = 138.0;
static const CGFloat kSegmentHeight = 32.0;
static const CGFloat kHitOutsetY = -6.0;   // expands 32pt visual capsule to 44pt HIG hit target
static const CGFloat kThumbInset = 3.0;
static char kSegGlassKey, kSegDimKey;

@implementation SGRMediaModeSegment {
    UIView *_thumb;
    UILabel *_songLabel;
    UILabel *_videoLabel;
    NSString *_leftTitle;
    NSString *_rightTitle;
    CGFloat _preferredWidth;
    BOOL _trackingDrag;
}

- (instancetype)initWithFrame:(CGRect)frame {
    CGFloat w = CGRectIsEmpty(frame) ? kSegmentWidth : frame.size.width;
    return [self initWithLeftTitle:@"Song" rightTitle:@"Video" width:w];
}

- (instancetype)initWithLeftTitle:(NSString *)leftTitle rightTitle:(NSString *)rightTitle width:(CGFloat)width {
    CGFloat w = width > 20.0 ? width : kSegmentWidth;
    CGRect f = CGRectMake(0, 0, w, kSegmentHeight);
    if (!(self = [super initWithFrame:f])) return nil;
    _leftTitle = [leftTitle.length ? leftTitle : @"Song" copy];
    _rightTitle = [rightTitle.length ? rightTitle : @"Video" copy];
    _preferredWidth = w;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.clipsToBounds = NO;

    UIView *glass = SGRGlassCapsuleInside(self, &kSegGlassKey, f.size, NO);
    if (glass) SGRDarkenGlass(glass, &kSegDimKey, f.size.height * 0.5, SGRBarDim);

    _thumb = [UIView new];
    _thumb.userInteractionEnabled = NO;
    _thumb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    _thumb.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:_thumb];

    _songLabel = [UILabel new];
    _songLabel.text = _leftTitle;
    _songLabel.textAlignment = NSTextAlignmentCenter;
    _songLabel.userInteractionEnabled = NO;
    [self addSubview:_songLabel];

    _videoLabel = [UILabel new];
    _videoLabel.text = _rightTitle;
    _videoLabel.textAlignment = NSTextAlignmentCenter;
    _videoLabel.userInteractionEnabled = NO;
    [self addSubview:_videoLabel];

    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    [self updateAppearanceAnimated:NO];
    return self;
}

- (CGSize)intrinsicContentSize {
    return CGSizeMake(_preferredWidth > 0 ? _preferredWidth : kSegmentWidth, kSegmentHeight);
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(CGRectInset(self.bounds, -4.0, kHitOutsetY), point);
}

- (void)setSelectedIndex:(NSInteger)selectedIndex {
    [self setSelectedIndex:selectedIndex animated:NO];
}

- (void)setSelectedIndex:(NSInteger)index animated:(BOOL)animated {
    NSInteger clamped = index == 1 ? 1 : 0;
    _selectedIndex = clamped;
    NSString *curName = (clamped == 0 ? _leftTitle : _rightTitle) ?: @"Option";
    NSString *otherName = (clamped == 0 ? _rightTitle : _leftTitle) ?: @"Other";
    self.accessibilityLabel = [NSString stringWithFormat:@"Mode: %@", curName];
    self.accessibilityHint = [NSString stringWithFormat:@"Double tap to switch to %@", otherName];
    [self updateAppearanceAnimated:animated];
}

- (void)updateAppearanceAnimated:(BOOL)animated {
    BOOL songActive = (_selectedIndex == 0);
    _songLabel.font = [UIFont systemFontOfSize:13.0 weight:songActive ? UIFontWeightSemibold : UIFontWeightMedium];
    _videoLabel.font = [UIFont systemFontOfSize:13.0 weight:!songActive ? UIFontWeightSemibold : UIFontWeightMedium];
    void (^apply)(void) = ^{
        self->_songLabel.textColor = songActive ? SGRPrimary() : SGRSecondary();
        self->_videoLabel.textColor = !songActive ? SGRPrimary() : SGRSecondary();
        [self placeThumb];
    };
    if (animated && self.window) SGRAnimate(SGRMotionLayout, apply, nil);
    else apply();
}

- (void)placeThumb {
    CGRect b = self.bounds;
    if (b.size.width < 20.0 || b.size.height < 12.0) return;
    CGFloat halfW = floor((b.size.width - kThumbInset * 2.0) * 0.5);
    CGFloat thumbH = MAX(8.0, b.size.height - kThumbInset * 2.0);
    _thumb.bounds = CGRectMake(0, 0, halfW, thumbH);
    _thumb.layer.cornerRadius = thumbH * 0.5;
    CGFloat midX = _selectedIndex == 0
        ? (kThumbInset + halfW * 0.5)
        : (b.size.width - kThumbInset - halfW * 0.5);
    _thumb.center = CGPointMake(midX, b.size.height * 0.5);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    if (b.size.width < 20.0 || b.size.height < 12.0) return;
    UIView *glass = SGRGlassCapsuleInside(self, &kSegGlassKey, b.size, NO);
    if (glass) SGRDarkenGlass(glass, &kSegDimKey, b.size.height * 0.5, SGRBarDim);
    CGFloat halfW = b.size.width * 0.5;
    _songLabel.frame = CGRectMake(0, 0, halfW, b.size.height);
    _videoLabel.frame = CGRectMake(halfW, 0, halfW, b.size.height);
    [self placeThumb];
}

- (void)setPressed:(BOOL)pressed {
    if (SGUseLegacyGlass()) return;
    SGRAnimate(SGRMotionPress, ^{
        self.transform = pressed ? CGAffineTransformMakeScale(0.96, 0.96) : CGAffineTransformIdentity;
    }, nil);
}

- (NSInteger)indexForTouch:(UITouch *)touch {
    CGPoint p = [touch locationInView:self];
    return (p.x >= self.bounds.size.width * 0.5) ? 1 : 0;
}

- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    _trackingDrag = YES;
    [self setPressed:YES];
    return YES;
}

- (BOOL)continueTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    return YES;
}

- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    if (!_trackingDrag) return;
    _trackingDrag = NO;
    [self setPressed:NO];
    if (!CGRectContainsPoint(CGRectInset(self.bounds, -14.0, -14.0), [touch locationInView:self])) return;
    NSInteger picked = [self indexForTouch:touch];
    if (picked != _selectedIndex) {
        [self setSelectedIndex:picked animated:YES];
        SGPlayFeedback(SGFeedbackToggle);
        if (_onSelect) _onSelect(picked);
    }
}

- (void)cancelTrackingWithEvent:(UIEvent *)event {
    _trackingDrag = NO;
    [self setPressed:NO];
}

@end
