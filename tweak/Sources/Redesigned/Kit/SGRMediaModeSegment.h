// Two-option Apple Music style Liquid Glass header switcher ("Song" | "Video").
// Threading: main thread only.
#import <UIKit/UIKit.h>

@interface SGRMediaModeSegment : UIControl
@property (nonatomic) NSInteger selectedIndex;
@property (nonatomic, copy) void (^onSelect)(NSInteger index);
- (instancetype)initWithLeftTitle:(NSString *)leftTitle rightTitle:(NSString *)rightTitle width:(CGFloat)width;
- (void)setSelectedIndex:(NSInteger)index animated:(BOOL)animated;
@end
