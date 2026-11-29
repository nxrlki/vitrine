// Redesigned UI Music Video overlay & inline/fullscreen video surface (Redesigned/YouTube).
#import <UIKit/UIKit.h>

@interface SGRVideoSurfaceView : UIView
@property (nonatomic) BOOL standaloneMode;
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, copy) void (^onOpenPicker)(UIView *sourceView);
- (void)refreshState;
@end

void SGRShowLandscapeMV(BOOL show);
BOOL SGRLandscapeMVShowing(void);
void SGRYouTubePresentVideoPicker(UIView *sourceView);
NSArray<UIMenuElement *> *SGRYouTubePlayerMenuItems(UIView *moreButton);
void SGRYouTubePlayerLyricsChanged(void);
void SGRPresentYouTubeFullPlayer(void);
void SGRPresentYouTubeQueueSheet(UIViewController *presenter);
void SGRPresentYouTubeSearch(UIViewController *presenter);
void SGRPresentYouTubeSearchQuery(UIViewController *presenter, NSString *initialQuery);
void SGRPresentYouTubePlaylistPicker(id candidate, UIViewController *presenter);
CGRect SGRYouTubeBarCardFrameIn(UIView *host, CGFloat *radius);
CGRect SGRYouTubeBarArtworkFrameIn(UIView *host);
