// Non-intrusive Now Playing MV toggle, artwork-area video overlay, ⋯ menu items, and manual MV picker.
#import <UIKit/UIKit.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Player/Player.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/YouTube/SGYouTube.h"
#import "SGRYouTubeMV.h"

static const void *kToggleGlassKey = &kToggleGlassKey;

static __weak UIView *sg_npvHost;
static SGRVideoSurfaceView *sg_surfaceView;
static UIButton *sg_togglePill;
static BOOL sg_overlayInstalled;

#pragma mark - Manual YouTube MV Picker Sheet

@interface SGRYouTubePickerCell : UITableViewCell
@property (nonatomic, copy) NSString *representedVideoID;
@end

@implementation SGRYouTubePickerCell
@end

@interface SGRYouTubePickerController : UIViewController <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@property (nonatomic, copy) NSString *trackURI;
@property (nonatomic, copy) NSString *initialQuery;
@end

@implementation SGRYouTubePickerController {
    UISearchBar *_searchBar;
    UITableView *_tableView;
    UIActivityIndicatorView *_spinner;
    UILabel *_emptyLabel;
    NSArray<SGYouTubeCandidate *> *_results;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.title = @"Choose Music Video";
    self.view.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1.0];

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                           target:self
                                                                                           action:@selector(closeTapped)];
    if ([SGMVSyncController shared].active) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Stop MV"
                                                                                  style:UIBarButtonItemStylePlain
                                                                                 target:self
                                                                                 action:@selector(stopMVTapped)];
    }

    _searchBar = [UISearchBar new];
    _searchBar.delegate = self;
    _searchBar.searchBarStyle = UISearchBarStyleMinimal;
    _searchBar.placeholder = @"Search YouTube Music Videos";
    _searchBar.text = _initialQuery;
    _searchBar.tintColor = UIColor.whiteColor;
    [self.view addSubview:_searchBar];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.backgroundColor = UIColor.clearColor;
    _tableView.separatorColor = [UIColor colorWithWhite:1 alpha:0.10];
    _tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _tableView.rowHeight = 68.0;
    [self.view addSubview:_tableView];

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    _spinner.color = UIColor.whiteColor;
    _spinner.hidesWhenStopped = YES;
    [self.view addSubview:_spinner];

    _emptyLabel = [UILabel new];
    _emptyLabel.textColor = UIColor.secondaryLabelColor;
    _emptyLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    _emptyLabel.textAlignment = NSTextAlignmentCenter;
    _emptyLabel.numberOfLines = 2;
    _emptyLabel.hidden = YES;
    [self.view addSubview:_emptyLabel];

    if (_initialQuery.length) {
        [self runSearch:_initialQuery];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect b = self.view.bounds;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat barH = 52.0;
    _searchBar.frame = CGRectMake(8, safe.top + 4, b.size.width - 16, barH);
    CGFloat listTop = CGRectGetMaxY(_searchBar.frame) + 4;
    _tableView.frame = CGRectMake(0, listTop, b.size.width, MAX(0, b.size.height - listTop));
    _spinner.center = CGPointMake(b.size.width * 0.5, listTop + _tableView.bounds.size.height * 0.45);
    _emptyLabel.frame = CGRectMake(24, listTop + 40, b.size.width - 48, 60);
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)stopMVTapped {
    [[SGMVSyncController shared] stopRestoringSpotify:YES];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
    NSString *q = [searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (q.length) [self runSearch:q];
}

- (void)runSearch:(NSString *)query {
    [_spinner startAnimating];
    _emptyLabel.hidden = YES;
    __weak SGRYouTubePickerController *weakSelf = self;
    SGYouTubeSearch(query, 12, ^(NSArray<SGYouTubeCandidate *> *results, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SGRYouTubePickerController *strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf->_spinner stopAnimating];
            strongSelf->_results = results ?: @[];
            if (!strongSelf->_results.count) {
                strongSelf->_emptyLabel.text = error ? error.localizedDescription : @"No YouTube videos found.";
                strongSelf->_emptyLabel.hidden = NO;
            }
            [strongSelf->_tableView reloadData];
        });
    });
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _results.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    SGRYouTubePickerCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ytPickerCell"];
    if (!cell) {
        cell = [[SGRYouTubePickerCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ytPickerCell"];
        cell.backgroundColor = UIColor.clearColor;
    }
    SGYouTubeCandidate *c = _results[indexPath.row];
    cell.representedVideoID = c.videoID;

    NSInteger dur = (NSInteger)llround(c.durationSeconds);
    NSString *durStr = dur > 0 ? [NSString stringWithFormat:@"%ld:%02ld", (long)(dur / 60), (long)(dur % 60)] : @"Live/Unknown";
    NSString *sub = [NSString stringWithFormat:@"%@ · %@", c.channelName ?: @"YouTube", durStr];

    UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
    cfg.text = c.title ?: c.videoID;
    cfg.secondaryText = sub;
    cfg.textProperties.numberOfLines = 2;
    cfg.textProperties.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    cfg.textProperties.color = UIColor.labelColor;
    cfg.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    cfg.image = [UIImage systemImageNamed:@"play.rectangle.fill"];
    cfg.imageProperties.tintColor = SGColorRGB(0xFF2D55);
    cfg.imageProperties.maximumSize = CGSizeMake(64, 44);
    cfg.imageProperties.cornerRadius = 6;
    cell.contentConfiguration = cfg;

    NSString *activeID = [SGMVSyncController shared].activeMatch.videoID ?: [SGMVSyncController shared].currentTrackMatch.videoID;
    cell.accessoryType = [activeID isEqualToString:c.videoID] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.tintColor = UIColor.systemGreenColor;

    if (c.thumbnailURL) {
        NSString *vid = c.videoID;
        __weak SGRYouTubePickerCell *weakCell = cell;
        NSURLSessionDataTask *task = [NSURLSession.sharedSession dataTaskWithURL:c.thumbnailURL completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            if (!data.length) return;
            UIImage *img = [UIImage imageWithData:data];
            if (!img) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SGRYouTubePickerCell *strongCell = weakCell;
                if (!strongCell || ![strongCell.representedVideoID isEqualToString:vid]) return;
                UIListContentConfiguration *updated = (UIListContentConfiguration *)strongCell.contentConfiguration;
                if ([updated isKindOfClass:UIListContentConfiguration.class]) {
                    updated.image = img;
                    strongCell.contentConfiguration = updated;
                }
            });
        }];
        [task resume];
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    SGYouTubeCandidate *c = _results[indexPath.row];
    SGYouTubeSaveManualMatch(_trackURI, c);

    SGYouTubeMatch *match = [SGYouTubeMatch new];
    match.spotifyTrackURI = _trackURI;
    match.videoID = c.videoID;
    match.title = c.title;
    match.channelName = c.channelName;
    match.thumbnailURL = c.thumbnailURL;
    match.durationSeconds = c.durationSeconds;
    match.score = 100;
    match.manual = YES;

    [[SGMVSyncController shared] startForCurrentTrackWithMatch:match];
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

void SGRYouTubePresentVideoPicker(UIView *sourceView) {
    SPTPlayerTrack *track = SGPlayerState().track;
    NSString *uri = SGURIString(track.URI);
    if (!uri.length) return;

    NSString *artist = track.artistName ?: @"";
    NSString *title = SGYouTubeCleanQueryTitle(track.trackTitle ?: @"");
    NSString *query = [[NSString stringWithFormat:@"%@ %@", artist, title]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];

    SGRYouTubePickerController *picker = [SGRYouTubePickerController new];
    picker.trackURI = uri;
    picker.initialQuery = query;

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:picker];
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    SGPresentDark(nav);

    UIWindow *preferredWindow = sourceView.window;
    __block int tries = 0;
    __block void (^present)(void);
    present = ^{
        UIViewController *top = preferredWindow && !preferredWindow.hidden ? preferredWindow.rootViewController : nil;
        while (top.presentedViewController) top = top.presentedViewController;
        if (!top) top = SGTopController();
        if ((top.isBeingDismissed || top.isBeingPresented || top.transitionCoordinator) && ++tries < 20) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), present);
            return;
        }
        present = nil;
        [top presentViewController:nav animated:YES completion:nil];
    };
    dispatch_async(dispatch_get_main_queue(), present);
}

#pragma mark - ⋯ Player Menu Items

NSArray<UIMenuElement *> *SGRYouTubePlayerMenuItems(UIView *moreButton) {
    if (!SGEnabled(SGKeyYouTubeEnabled)) return @[];
    SPTPlayerTrack *track = SGPlayerState().track;
    if (!track) return @[];

    SGMVSyncController *sync = [SGMVSyncController shared];
    NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];

    if (sync.active) {
        UIAction *closeMV = [UIAction actionWithTitle:@"Switch to Artwork / Canvas"
                                                image:[UIImage systemImageNamed:@"photo.on.rectangle"]
                                           identifier:nil
                                              handler:^(UIAction *action) {
            [sync stopRestoringSpotify:YES];
        }];
        [items addObject:closeMV];
    } else if (sync.currentTrackMatch) {
        SGYouTubeMatch *match = sync.currentTrackMatch;
        UIAction *openMV = [UIAction actionWithTitle:@"Watch Music Video"
                                               image:[UIImage systemImageNamed:@"play.rectangle.fill"]
                                          identifier:nil
                                             handler:^(UIAction *action) {
            [sync startForCurrentTrackWithMatch:match];
        }];
        openMV.subtitle = match.title;
        [items addObject:openMV];
    }

    UIAction *chooseMV = [UIAction actionWithTitle:@"Choose Music Video…"
                                             image:[UIImage systemImageNamed:@"film"]
                                        identifier:nil
                                           handler:^(UIAction *action) {
        SGRYouTubePresentVideoPicker(moreButton);
    }];
    if (sync.activeMatch ?: sync.currentTrackMatch) {
        chooseMV.subtitle = (sync.activeMatch ?: sync.currentTrackMatch).title;
    }
    [items addObject:chooseMV];
    return items;
}

#pragma mark - Now Playing MV Toggle & Artwork Surface Overlay

static void ensureOverlayViews(void) {
    if (!sg_togglePill) {
        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
        cfg.baseForegroundColor = UIColor.whiteColor;
        cfg.image = [UIImage systemImageNamed:@"play.rectangle.fill"];
        cfg.preferredSymbolConfigurationForImage =
            [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold];
        cfg.title = @"Video";
        cfg.imagePadding = 6.0;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(0, 12, 0, 12);
        cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *incoming) {
            NSMutableDictionary *attrs = [incoming mutableCopy];
            attrs[NSFontAttributeName] = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
            return attrs;
        };
        sg_togglePill = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
        sg_togglePill.clipsToBounds = NO;
        [sg_togglePill sizeToFit];
        CGSize sz = CGSizeMake(ceil(sg_togglePill.bounds.size.width) + 6, 30.0);
        sg_togglePill.bounds = CGRectMake(0, 0, sz.width, sz.height);
        SGRGlassCapsuleInside(sg_togglePill, kToggleGlassKey, sz, NO);
        [sg_togglePill addAction:[UIAction actionWithHandler:^(UIAction *action) {
            SGMVSyncController *sync = [SGMVSyncController shared];
            if (sync.currentTrackMatch) {
                [sync startForCurrentTrackWithMatch:sync.currentTrackMatch];
            } else {
                SGRYouTubePresentVideoPicker(sg_togglePill);
            }
        }] forControlEvents:UIControlEventTouchUpInside];
    }

    if (!sg_surfaceView) {
        sg_surfaceView = [[SGRVideoSurfaceView alloc] initWithFrame:CGRectZero];
        sg_surfaceView.onClose = ^{
            [[SGMVSyncController shared] stopRestoringSpotify:YES];
        };
        sg_surfaceView.onOpenPicker = ^(UIView *src) {
            SGRYouTubePresentVideoPicker(src);
        };
    }
}

static void layoutMVOverlay(void) {
    UIView *host = sg_npvHost;
    SGMVSyncController *sync = [SGMVSyncController shared];
    if (!host || !host.window || !SGEnabled(SGKeyYouTubeEnabled)) {
        [sg_surfaceView removeFromSuperview];
        [sg_togglePill removeFromSuperview];
        sync.surfaceVisible = NO;
        SGRPlayerMotionSetMVShowing(NO);
        UIView *cover = SGRPlayerCoverList();
        if (cover && cover.alpha < 1.0) cover.alpha = 1.0;
        return;
    }

    ensureOverlayViews();
    CGRect art = SGRPlayerArtworkAreaIn(host);
    BOOL lyricsOpen = SGRPlayerLyricsOpen();
    if (CGRectIsEmpty(art) || art.size.width < 120) {
        sg_togglePill.hidden = YES;
        sg_surfaceView.hidden = YES;
        sync.surfaceVisible = NO;
        SGRPlayerMotionSetMVShowing(NO);
        return;
    }

    if (sync.active && !lyricsOpen) {
        if (sg_surfaceView.superview != host) [host addSubview:sg_surfaceView];
        sg_surfaceView.hidden = NO;
        sg_surfaceView.frame = art;
        [sg_surfaceView refreshState];
        [host bringSubviewToFront:sg_surfaceView];

        sg_togglePill.hidden = YES;
        sync.surfaceVisible = YES;
        SGRPlayerMotionSetMVShowing(YES);

        UIView *cover = SGRPlayerCoverList();
        if (cover) cover.alpha = 0.0;
    } else {
        [sg_surfaceView removeFromSuperview];
        sync.surfaceVisible = NO;
        SGRPlayerMotionSetMVShowing(NO);

        UIView *cover = SGRPlayerCoverList();
        if (cover && cover.alpha < 1.0) cover.alpha = 1.0;

        BOOL showPill = (!lyricsOpen && !sync.active && sync.currentTrackMatch != nil);
        if (showPill) {
            if (sg_togglePill.superview != host) [host addSubview:sg_togglePill];
            CGSize sz = sg_togglePill.bounds.size;
            sg_togglePill.frame = CGRectMake(CGRectGetMaxX(art) - sz.width - 10,
                                             CGRectGetMinY(art) + 10,
                                             sz.width, sz.height);
            sg_togglePill.hidden = NO;
            [host bringSubviewToFront:sg_togglePill];
        } else {
            sg_togglePill.hidden = YES;
        }
    }
}

%hook _TtC19NowPlaying_ViewImpl24NowPlayingViewController

- (void)viewDidLayoutSubviews {
    %orig;
    sg_npvHost = ((UIViewController *)self).view;
    layoutMVOverlay();
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    [SGMVSyncController shared].surfaceVisible = NO;
    SGRPlayerMotionSetMVShowing(NO);
    UIView *cover = SGRPlayerCoverList();
    if (cover && cover.alpha < 1.0) cover.alpha = 1.0;
}

%end

%ctor {
    if (!SGRedesignedUI() || sg_overlayInstalled) return;
    sg_overlayInstalled = YES;
    [NSNotificationCenter.defaultCenter addObserverForName:SGMVStateDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ layoutMVOverlay(); });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:SGMVMatchDidUpdateNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ layoutMVOverlay(); });
    }];
}
