// Redesigned UI Music Video overlay & inline/fullscreen video surface (Redesigned/YouTube).
#import <UIKit/UIKit.h>

@interface SGRVideoSurfaceView : UIView
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, copy) void (^onOpenPicker)(UIView *sourceView);
- (void)refreshState;
@end

void SGRShowLandscapeMV(BOOL show);
BOOL SGRLandscapeMVShowing(void);
void SGRYouTubePresentVideoPicker(UIView *sourceView);
NSArray<UIMenuElement *> *SGRYouTubePlayerMenuItems(UIView *moreButton);
void SGRYouTubePlayerLyricsChanged(void);
