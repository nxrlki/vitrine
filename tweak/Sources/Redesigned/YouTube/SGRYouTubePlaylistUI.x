// Local Saved Music & Playlists UI + Inline Position-Preserving Injection on Playlist & Liked Songs Pages.
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Playlist/Playlist.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/YouTube/SGYouTube.h"
#import "SGRYouTubeMV.h"

@interface NSObject (SGYTEntityPage)
+ (NSString *)playlistURI:(id)controller;
@end

#pragma mark - Add to Playlist / Liked Songs Sheet

@interface SGRYouTubePlaylistPickerCell : UITableViewCell
@property (nonatomic, copy) NSString *representedURI;
@end
@implementation SGRYouTubePlaylistPickerCell
@end

@interface SGRYouTubePlaylistPickerController : UIViewController <UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating>
@property (nonatomic, strong) SGYouTubeCandidate *candidate;
@end

@implementation SGRYouTubePlaylistPickerController {
    UITableView *_tableView;
    UIActivityIndicatorView *_spinner;
    NSArray<SGYouTubePlaylistInfo *> *_allPlaylists;
    NSArray<SGYouTubePlaylistInfo *> *_filtered;
    NSString *_query;
    id _observer;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.title = @"Add to Playlist";
    self.view.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1.0];

    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                            target:self
                                                                                            action:@selector(doneTapped)];

    UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
    sc.searchResultsUpdater = self;
    sc.obscuresBackgroundDuringPresentation = NO;
    sc.searchBar.placeholder = @"Find a playlist";
    self.navigationItem.searchController = sc;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _tableView.backgroundColor = self.view.backgroundColor;
    _tableView.separatorColor = SGRHairline();
    _tableView.rowHeight = 64.0;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    [self.view addSubview:_tableView];

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.color = UIColor.whiteColor;
    _spinner.hidesWhenStopped = YES;
    [self.view addSubview:_spinner];
    [_spinner startAnimating];

    __weak typeof(self) weakSelf = self;
    _observer = [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubePlaylistsDidChangeNotification object:nil queue:nil
                                                               usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf.tableView reloadData];
        });
    }];

    [[SGYouTubePlaylistStore shared] fetchUserPlaylists:^(NSArray<SGYouTubePlaylistInfo *> *playlists) {
        typeof(self) strong = weakSelf;
        if (!strong) return;
        [strong->_spinner stopAnimating];
        strong->_allPlaylists = playlists ?: @[];
        [strong applyFilter];
    }];
}

- (UITableView *)tableView {
    return _tableView;
}

- (void)dealloc {
    if (_observer) [NSNotificationCenter.defaultCenter removeObserver:_observer];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    _tableView.frame = self.view.bounds;
    _spinner.center = CGPointMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds));
}

- (void)doneTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    _query = [searchController.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    [self applyFilter];
}

- (void)applyFilter {
    if (!_query.length) {
        _filtered = _allPlaylists ?: @[];
    } else {
        NSMutableArray *hits = [NSMutableArray array];
        for (SGYouTubePlaylistInfo *info in _allPlaylists) {
            if ([info.name rangeOfString:_query options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [hits addObject:info];
            }
        }
        _filtered = hits;
    }
    [_tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return _filtered.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    SGRYouTubePlaylistPickerCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ytPickPl"];
    if (!cell) {
        cell = [[SGRYouTubePlaylistPickerCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ytPickPl"];
        cell.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    }
    SGYouTubePlaylistInfo *info = _filtered[indexPath.row];
    cell.representedURI = info.uri;

    NSArray<SGYouTubePlaylistEntry *> *ytEntries = [[SGYouTubePlaylistStore shared] entriesForPlaylist:info.uri];
    BOOL saved = [[SGYouTubePlaylistStore shared] isVideo:_candidate.videoID inPlaylist:info.uri];

    UIListContentConfiguration *cfg = [UIListContentConfiguration subtitleCellConfiguration];
    cfg.text = info.name ?: @"Playlist";
    NSString *ytNote = ytEntries.count > 0 ? [NSString stringWithFormat:@"%lu YouTube", (unsigned long)ytEntries.count] : @"Spotify Playlist";
    if (info.isLikedSongs) {
        cfg.secondaryText = ytEntries.count > 0 ? [NSString stringWithFormat:@"Saved Music · %lu YouTube", (unsigned long)ytEntries.count] : @"Saved Music";
        cfg.image = [UIImage systemImageNamed:@"heart.fill"];
        cfg.imageProperties.tintColor = SGRAccent();
    } else {
        cfg.secondaryText = info.spotifyTrackCount > 0
            ? [NSString stringWithFormat:@"%ld songs · %@", (long)info.spotifyTrackCount, ytNote]
            : ytNote;
        cfg.image = [UIImage systemImageNamed:@"music.note.list"];
        cfg.imageProperties.tintColor = SGRSecondary();
    }
    cfg.textProperties.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    cfg.textProperties.color = SGRPrimary();
    cfg.secondaryTextProperties.color = SGRSecondary();
    cfg.imageProperties.maximumSize = CGSizeMake(44, 44);
    cfg.imageProperties.cornerRadius = SGRRadiusThumb;
    cell.contentConfiguration = cfg;

    UIImageView *acc = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:(saved ? @"checkmark.circle.fill" : @"plus.circle")]];
    acc.tintColor = saved ? SGRAccent() : SGRSecondary();
    cell.accessoryView = acc;

    if (info.imageURL && !info.isLikedSongs) {
        NSString *uri = info.uri;
        __weak SGRYouTubePlaylistPickerCell *weakCell = cell;
        [[NSURLSession.sharedSession dataTaskWithURL:info.imageURL completionHandler:^(NSData *data, NSURLResponse *r, NSError *e) {
            if (!data.length) return;
            UIImage *img = [UIImage imageWithData:data];
            if (!img) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                SGRYouTubePlaylistPickerCell *sc = weakCell;
                if (!sc || ![sc.representedURI isEqualToString:uri]) return;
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

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    SGYouTubePlaylistInfo *info = _filtered[indexPath.row];
    if (!_candidate.videoID.length || !info.uri.length) return;
    SGYouTubePlaylistStore *store = [SGYouTubePlaylistStore shared];
    if ([store isVideo:_candidate.videoID inPlaylist:info.uri]) {
        SGPlayFeedback(SGFeedbackToggle);
        [store removeVideo:_candidate.videoID fromPlaylist:info.uri];
    } else {
        SGPlayFeedback(SGFeedbackAdd);
        [store addCandidate:_candidate toPlaylist:info.uri playlistName:info.name atTop:info.isLikedSongs completion:nil];
    }
}

@end

void SGRPresentYouTubePlaylistPicker(id candidateObj, UIViewController *presenter) {
    SGYouTubeCandidate *candidate = [candidateObj isKindOfClass:SGYouTubeCandidate.class] ? (SGYouTubeCandidate *)candidateObj : nil;
    if (!candidate.videoID.length) return;
    UIViewController *top = presenter ?: SGTopController();
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top) return;

    SGRYouTubePlaylistPickerController *vc = [SGRYouTubePlaylistPickerController new];
    vc.candidate = candidate;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sheet = nav.sheetPresentationController;
    if (sheet) {
        sheet.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
        sheet.prefersGrabberVisible = YES;
    }
    SGPresentDark(nav);
    [top presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Playlist & Liked Songs Inline Track Row (Matches PlaylistRows.x 1:1)

static const CGFloat kYTRowHeight = 64.0;
static char kPageURIKey, kTrackSectionKey, kCellYTStackKey, kEmptyHostKey;

@interface SGRYouTubePlaylistRowView : UIControl
@property (nonatomic, strong) SGYouTubePlaylistEntry *entry;
@property (nonatomic, copy) NSString *playlistURI;
@property (nonatomic, copy) void (^onPlay)(SGYouTubePlaylistEntry *entry);
@end

@implementation SGRYouTubePlaylistRowView {
    UIImageView *_art;
    UILabel *_title;
    UILabel *_subtitle;
    UIButton *_more;
    CALayer *_hairline;
    NSString *_loadedVID;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = UIColor.clearColor;

    _art = [UIImageView new];
    _art.contentMode = UIViewContentModeScaleAspectFill;
    _art.clipsToBounds = YES;
    _art.layer.cornerRadius = SGRRadiusThumb;
    _art.layer.cornerCurve = kCACornerCurveContinuous;
    _art.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    [self addSubview:_art];

    _title = [UILabel new];
    _title.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    _title.textColor = SGRPrimary();
    _title.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_title];

    _subtitle = [UILabel new];
    _subtitle.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    _subtitle.textColor = SGRSecondary();
    _subtitle.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_subtitle];

    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.image = [UIImage systemImageNamed:@"ellipsis"];
    cfg.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];
    cfg.baseForegroundColor = SGRSecondary();
    _more = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    _more.showsMenuAsPrimaryAction = YES;
    [self addSubview:_more];

    _hairline = [CALayer layer];
    _hairline.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    [self.layer addSublayer:_hairline];

    [self addTarget:self action:@selector(touchDown) forControlEvents:UIControlEventTouchDown];
    [self addTarget:self action:@selector(touchUp) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    return self;
}

- (void)touchDown {
    self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
}

- (void)touchUp {
    self.backgroundColor = UIColor.clearColor;
}

- (void)tapped {
    self.backgroundColor = UIColor.clearColor;
    if (_onPlay && _entry) _onPlay(_entry);
}

- (void)configureWithEntry:(SGYouTubePlaylistEntry *)entry playlistURI:(NSString *)plURI {
    _entry = entry;
    _playlistURI = [plURI copy];

    NSString *title = nil, *artist = nil;
    SGYouTubeParseTitleAndArtist(entry.title ?: entry.videoID, entry.channelName ?: entry.artist ?: @"YouTube", &title, &artist);
    _title.text = title;
    _subtitle.text = artist;

    SGYouTubeTransport *xt = [SGYouTubeTransport shared];
    BOOL playingHere = xt.active && [xt.currentTrack.videoID isEqualToString:entry.videoID];
    _title.textColor = playingHere ? SGRAccent() : SGRPrimary();

    if (![_loadedVID isEqualToString:entry.videoID]) {
        _loadedVID = [entry.videoID copy];
        _art.image = nil;
        __weak typeof(self) weakSelf = self;
        NSString *vid = [entry.videoID copy];
        SGYouTubeFetchBestArtwork(vid, entry.thumbnailURL, ^(UIImage *img) {
            typeof(self) sc = weakSelf;
            if (!sc || ![sc->_loadedVID isEqualToString:vid] || !img) return;
            sc->_art.image = img;
        });
    }

    __weak typeof(self) weakSelf = self;
    SGYouTubePlaylistStore *store = [SGYouTubePlaylistStore shared];
    UIAction *playNext = [UIAction actionWithTitle:@"Play Next" image:[UIImage systemImageNamed:@"text.insert"] identifier:nil handler:^(UIAction *a) {
        SGPlayFeedback(SGFeedbackAdd);
        [[SGYouTubeTransport shared] playNextCandidate:[weakSelf.entry asCandidate]];
    }];
    UIAction *addQueue = [UIAction actionWithTitle:@"Add to Queue" image:[UIImage systemImageNamed:@"text.append"] identifier:nil handler:^(UIAction *a) {
        SGPlayFeedback(SGFeedbackAdd);
        [[SGYouTubeTransport shared] addCandidateToQueue:[weakSelf.entry asCandidate]];
    }];
    UIAction *addPl = [UIAction actionWithTitle:@"Add to Another Playlist…" image:[UIImage systemImageNamed:@"plus.circle"] identifier:nil handler:^(UIAction *a) {
        SGRPresentYouTubePlaylistPicker([weakSelf.entry asCandidate], nil);
    }];
    UIAction *moveUp = [UIAction actionWithTitle:@"Move Up" image:[UIImage systemImageNamed:@"arrow.up"] identifier:nil handler:^(UIAction *a) {
        [store moveEntryWithID:weakSelf.entry.entryID inPlaylist:weakSelf.playlistURI delta:-1];
    }];
    UIAction *moveDown = [UIAction actionWithTitle:@"Move Down" image:[UIImage systemImageNamed:@"arrow.down"] identifier:nil handler:^(UIAction *a) {
        [store moveEntryWithID:weakSelf.entry.entryID inPlaylist:weakSelf.playlistURI delta:1];
    }];
    UIAction *moveTop = [UIAction actionWithTitle:@"Move to Top" image:[UIImage systemImageNamed:@"arrow.up.to.line"] identifier:nil handler:^(UIAction *a) {
        [store moveEntryWithID:weakSelf.entry.entryID inPlaylist:weakSelf.playlistURI toExtreme:YES];
    }];
    UIAction *removeAct = [UIAction actionWithTitle:@"Remove from Playlist" image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(UIAction *a) {
        [store removeEntryWithID:weakSelf.entry.entryID fromPlaylist:weakSelf.playlistURI];
    }];
    removeAct.attributes = UIMenuElementAttributesDestructive;
    UIMenu *reorderMenu = [UIMenu menuWithTitle:@"Position" image:[UIImage systemImageNamed:@"arrow.up.arrow.down"] identifier:nil options:0 children:@[moveUp, moveDown, moveTop]];
    _more.menu = [UIMenu menuWithTitle:@"" children:@[playNext, addQueue, addPl, reorderMenu, removeAct]];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    _art.frame = CGRectMake(SGRSideMargin, floor((h - 48.0) * 0.5), 48.0, 48.0);
    CGFloat moreW = 44.0;
    _more.frame = CGRectMake(w - SGRSideMargin - moreW + 8.0, floor((h - 44.0) * 0.5), moreW, 44.0);
    CGFloat textX = CGRectGetMaxX(_art.frame) + 12.0;
    CGFloat textW = MAX(40.0, CGRectGetMinX(_more.frame) - textX - 4.0);
    _title.frame = CGRectMake(textX, 12.0, textW, 21.0);
    _subtitle.frame = CGRectMake(textX, 34.0, textW, 17.0);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _hairline.frame = CGRectMake(textX, h - 0.5, MAX(0.0, w - textX - SGRSideMargin), 0.5);
    [CATransaction commit];
}

@end

@interface SGRPlaylistSlotMap : NSObject
@property (nonatomic, copy) NSString *playlistURI;
@property (nonatomic, copy) NSArray<NSString *> *spotifyTracks;
@property (nonatomic, copy) NSArray<SGYouTubePlaylistEntry *> *beforeFirst;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSArray<SGYouTubePlaylistEntry *> *> *afterIndexMap;
@end
@implementation SGRPlaylistSlotMap
@end

static NSString *playlistURIForView(UIView *view) {
    UIView *page = SGRPlaylistPageOf(view);
    if (!page) return nil;
    NSString *cached = objc_getAssociatedObject(page, &kPageURIKey);
    if (cached.length) return cached;

    UIViewController *headerVC = nil;
    UIViewController *ftpVC = nil;
    for (UIResponder *r = page; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) {
            ftpVC = (UIViewController *)r;
            break;
        }
    }
    if (!headerVC) headerVC = SGRPlaylistHeaderOf(view);

    SEL ctrlSel = NSSelectorFromString(@"headerController");
    SEL modelSel = NSSelectorFromString(@"defaultHeaderViewModel");
    SEL typeSel = NSSelectorFromString(@"formatListType");
    SEL nameSel = NSSelectorFromString(@"playlistName");
    NSString *resolvedName = nil;
    if (headerVC && [headerVC respondsToSelector:ctrlSel]) {
        id ctrl = ((id (*)(id, SEL))objc_msgSend)(headerVC, ctrlSel);
        id model = [ctrl respondsToSelector:modelSel] ? ((id (*)(id, SEL))objc_msgSend)(ctrl, modelSel) : nil;
        if ([model respondsToSelector:nameSel]) {
            id nm = ((id (*)(id, SEL))objc_msgSend)(model, nameSel);
            if ([nm isKindOfClass:NSString.class]) resolvedName = nm;
        }
        if ([model respondsToSelector:typeSel]) {
            id t = ((id (*)(id, SEL))objc_msgSend)(model, typeSel);
            if ([t isKindOfClass:NSString.class] && [t isEqualToString:@"liked-songs"]) {
                objc_setAssociatedObject(page, &kPageURIKey, SGYouTubeLikedSongsURI, OBJC_ASSOCIATION_COPY_NONATOMIC);
                return SGYouTubeLikedSongsURI;
            }
        }
    }

    Class entityPage = NSClassFromString(@"SGEntityPage");
    NSString *foundURI = nil;
    if (ftpVC && entityPage && [entityPage respondsToSelector:@selector(playlistURI:)]) {
        foundURI = [entityPage playlistURI:ftpVC];
    }
    if (!foundURI.length && headerVC && entityPage && [entityPage respondsToSelector:@selector(playlistURI:)]) {
        foundURI = [entityPage playlistURI:headerVC];
    }
    if ([foundURI hasPrefix:@"spotify:playlist:"]) {
        [[SGYouTubePlaylistStore shared] noteKnownPlaylistURI:foundURI name:resolvedName imageURL:nil];
        objc_setAssociatedObject(page, &kPageURIKey, foundURI, OBJC_ASSOCIATION_COPY_NONATOMIC);
        return foundURI;
    }
    return nil;
}

static SGRPlaylistSlotMap *buildSlotMapForPlaylist(NSString *plURI) {
    if (!plURI.length) return nil;
    SGYouTubePlaylistStore *store = [SGYouTubePlaylistStore shared];
    NSArray<SGYouTubePlaylistEntry *> *entries = [store entriesForPlaylist:plURI];
    if (!entries.count) return nil;
    NSArray<NSString *> *tracks = [store cachedSpotifyTracksForPlaylist:plURI] ?: @[];

    NSMutableArray<SGYouTubePlaylistEntry *> *beforeFirst = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSMutableArray<SGYouTubePlaylistEntry *> *> *afterMap = [NSMutableDictionary dictionary];

    for (SGYouTubePlaylistEntry *e in entries) {
        if (!tracks.count) {
            [beforeFirst addObject:e];
            continue;
        }
        NSInteger resolvedSlot = -1;
        if (e.anchorTrackURI.length) {
            NSUInteger idx = [tracks indexOfObject:e.anchorTrackURI];
            if (idx != NSNotFound) {
                resolvedSlot = e.anchorBefore ? (NSInteger)idx - 1 : (NSInteger)idx;
            }
        }
        if (resolvedSlot < -1) {
            if (e.positionIndex <= 0) resolvedSlot = -1;
            else resolvedSlot = MIN((NSInteger)tracks.count - 1, e.positionIndex - 1);
        }
        if (resolvedSlot < 0) {
            [beforeFirst addObject:e];
        } else {
            NSNumber *k = @(MIN((NSInteger)tracks.count - 1, resolvedSlot));
            NSMutableArray *bucket = afterMap[k];
            if (!bucket) {
                bucket = [NSMutableArray array];
                afterMap[k] = bucket;
            }
            [bucket addObject:e];
        }
    }

    SGRPlaylistSlotMap *map = [SGRPlaylistSlotMap new];
    map.playlistURI = plURI;
    map.spotifyTracks = tracks;
    map.beforeFirst = beforeFirst;
    map.afterIndexMap = afterMap;
    return map;
}

static void startPlaylistEntry(SGYouTubePlaylistEntry *entry, NSArray<SGYouTubePlaylistEntry *> *following,
                               NSString *nextSpotifyTrackURI, NSString *playlistURI) {
    SGPlayFeedback(SGFeedbackAdd);
    [[SGYouTubeTransport shared] playFromPlaylistEntry:entry
                                      followingEntries:following
                                   nextSpotifyTrackURI:nextSpotifyTrackURI
                                           playlistURI:playlistURI];
    SGRPresentYouTubeFullPlayer();
}

static BOOL isPlaylistTrackCell(UIView *cell) {
    if (!SGRPlaylistHeaderOf(cell)) return NO;
    return SGRFindByIdentifier(cell, @"Encore.ListRow", nil) != nil || SGRFindByIdentifier(cell, @"Track.Row", nil) != nil;
}

static NSInteger trackIndexForCell(UIView *cell, UICollectionView *list) {
    NSIndexPath *ip = [list indexPathForCell:(UICollectionViewCell *)cell];
    if (!ip) return -1;
    UIView *page = SGRPlaylistPageOf(list);
    NSNumber *trackSection = page ? objc_getAssociatedObject(page, &kTrackSectionKey) : nil;
    if (!trackSection || ip.section < trackSection.integerValue) {
        if (page) objc_setAssociatedObject(page, &kTrackSectionKey, @(ip.section), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return ip.item;
    }
    if (ip.section == trackSection.integerValue) return ip.item;
    return -1;
}

static void layoutEmbeddedRowsInCell(UIView *cell) {
    UIView *page = SGRPlaylistPageOf(cell);
    if (!page) return;
    UICollectionView *list = nil;
    for (UIView *v = cell.superview; v && v != page; v = v.superview) {
        if ([v isKindOfClass:UICollectionView.class]) { list = (UICollectionView *)v; break; }
    }
    if (!list) return;

    NSString *plURI = playlistURIForView(cell);
    SGRPlaylistSlotMap *map = plURI ? buildSlotMapForPlaylist(plURI) : nil;
    NSInteger trackIdx = (map && isPlaylistTrackCell(cell)) ? trackIndexForCell(cell, list) : -1;

    NSMutableArray<SGYouTubePlaylistEntry *> *before = [NSMutableArray array];
    NSMutableArray<SGYouTubePlaylistEntry *> *after = [NSMutableArray array];
    if (map && trackIdx >= 0) {
        if (trackIdx == 0 && map.beforeFirst.count) [before addObjectsFromArray:map.beforeFirst];
        NSArray *afterBucket = map.afterIndexMap[@(trackIdx)];
        if (afterBucket.count) [after addObjectsFromArray:afterBucket];
    }

    NSMutableArray<SGRYouTubePlaylistRowView *> *pool = objc_getAssociatedObject(cell, &kCellYTStackKey);
    if (!before.count && !after.count) {
        for (SGRYouTubePlaylistRowView *rv in pool) [rv removeFromSuperview];
        [pool removeAllObjects];
        return;
    }

    UIView *nativeContent = ((UICollectionViewCell *)cell).contentView;
    CGFloat w = cell.bounds.size.width;
    CGFloat totalExtra = (before.count + after.count) * kYTRowHeight;
    CGFloat baseH = MAX(kYTRowHeight, cell.bounds.size.height - totalExtra);
    CGFloat topY = before.count * kYTRowHeight;
    if (nativeContent) {
        nativeContent.frame = CGRectMake(0, topY, w, baseH);
    }

    if (!pool) {
        pool = [NSMutableArray array];
        objc_setAssociatedObject(cell, &kCellYTStackKey, pool, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSUInteger needed = before.count + after.count;
    while (pool.count < needed) {
        SGRYouTubePlaylistRowView *rv = [SGRYouTubePlaylistRowView new];
        [pool addObject:rv];
    }
    for (NSUInteger i = needed; i < pool.count; i++) {
        [pool[i] removeFromSuperview];
    }

    NSString *afterSpotifyURI = (trackIdx + 1 < (NSInteger)map.spotifyTracks.count) ? map.spotifyTracks[(NSUInteger)(trackIdx + 1)] : nil;
    NSString *firstSpotifyURI = map.spotifyTracks.firstObject;

    for (NSUInteger i = 0; i < before.count; i++) {
        SGRYouTubePlaylistRowView *rv = pool[i];
        if (rv.superview != cell) [cell addSubview:rv];
        rv.frame = CGRectMake(0, i * kYTRowHeight, w, kYTRowHeight);
        NSArray *follow = [before subarrayWithRange:NSMakeRange(i + 1, before.count - (i + 1))];
        [rv configureWithEntry:before[i] playlistURI:plURI];
        rv.onPlay = ^(SGYouTubePlaylistEntry *e) {
            startPlaylistEntry(e, follow, firstSpotifyURI, plURI);
        };
    }

    for (NSUInteger i = 0; i < after.count; i++) {
        SGRYouTubePlaylistRowView *rv = pool[before.count + i];
        if (rv.superview != cell) [cell addSubview:rv];
        rv.frame = CGRectMake(0, topY + baseH + i * kYTRowHeight, w, kYTRowHeight);
        NSArray *follow = [after subarrayWithRange:NSMakeRange(i + 1, after.count - (i + 1))];
        [rv configureWithEntry:after[i] playlistURI:plURI];
        rv.onPlay = ^(SGYouTubePlaylistEntry *e) {
            startPlaylistEntry(e, follow, afterSpotifyURI, plURI);
        };
    }
}

%hook _TtC35ListUXPlatform_FreeTierPlaylistImpl17FTPViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    UIView *page = ((UIViewController *)self).viewIfLoaded;
    if (!page) return;
    NSString *plURI = playlistURIForView(page);
    if (plURI.length) {
        [[SGYouTubePlaylistStore shared] resolveSpotifyTracksForPlaylist:plURI completion:^(NSArray<NSString *> *tracks) {
            SGForEachView(page, ^(UIView *v) {
                if ([v isKindOfClass:UICollectionView.class]) {
                    [((UICollectionView *)v).collectionViewLayout invalidateLayout];
                    [v setNeedsLayout];
                }
            });
        }];
    }
}
%end

%hook _TtC35ListUXPlatform_FreeTierPlaylistImpl25ElementCollectionViewCell
- (void)layoutSubviews {
    %orig;
    layoutEmbeddedRowsInCell((UIView *)self);
}

- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)attributes {
    UICollectionViewLayoutAttributes *result = %orig;
    UIView *cell = (UIView *)self;
    if (!isPlaylistTrackCell(cell)) return result;
    NSString *plURI = playlistURIForView(cell);
    SGRPlaylistSlotMap *map = plURI ? buildSlotMapForPlaylist(plURI) : nil;
    if (!map) return result;
    UIView *page = SGRPlaylistPageOf(cell);
    NSNumber *trackSection = page ? objc_getAssociatedObject(page, &kTrackSectionKey) : nil;
    if (trackSection && attributes.indexPath.section != trackSection.integerValue) return result;
    NSInteger trackIdx = attributes.indexPath.item;
    NSUInteger extra = (trackIdx == 0 ? map.beforeFirst.count : 0) + [map.afterIndexMap[@(trackIdx)] count];
    if (extra > 0) {
        result.size = CGSizeMake(result.size.width, result.size.height + extra * kYTRowHeight);
    }
    return result;
}
%end

%hook _TtC35ListUXPlatform_FreeTierPlaylistImpl32FTPTouchCancellingCollectionView
- (void)layoutSubviews {
    %orig;
    UICollectionView *list = (UICollectionView *)self;
    UIView *page = SGRPlaylistPageOf(list);
    if (!page) return;
    NSString *plURI = playlistURIForView(list);
    NSArray<SGYouTubePlaylistEntry *> *entries = plURI ? [[SGYouTubePlaylistStore shared] entriesForPlaylist:plURI] : @[];
    UIView *emptyHost = objc_getAssociatedObject(list, &kEmptyHostKey);

    BOOL hasSpotifyTrackCell = NO;
    for (UICollectionViewCell *c in list.visibleCells) {
        if (isPlaylistTrackCell(c)) { hasSpotifyTrackCell = YES; break; }
    }
    if (hasSpotifyTrackCell || !entries.count) {
        emptyHost.hidden = YES;
        return;
    }

    UIViewController *headerVC = SGRPlaylistHeaderOf(page);
    UIView *headerView = headerVC.viewIfLoaded;
    CGFloat startY = headerView ? CGRectGetMaxY([headerView convertRect:headerView.bounds toView:list]) + 8.0 : 360.0;
    if (!emptyHost) {
        emptyHost = [UIView new];
        objc_setAssociatedObject(list, &kEmptyHostKey, emptyHost, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [list addSubview:emptyHost];
    }
    emptyHost.hidden = NO;
    CGFloat w = list.bounds.size.width;
    emptyHost.frame = CGRectMake(0, startY, w, entries.count * kYTRowHeight);
    while (emptyHost.subviews.count < entries.count) {
        [emptyHost addSubview:[SGRYouTubePlaylistRowView new]];
    }
    for (NSUInteger i = 0; i < emptyHost.subviews.count; i++) {
        SGRYouTubePlaylistRowView *rv = emptyHost.subviews[i];
        if (i < entries.count) {
            rv.hidden = NO;
            rv.frame = CGRectMake(0, i * kYTRowHeight, w, kYTRowHeight);
            NSArray *follow = [entries subarrayWithRange:NSMakeRange(i + 1, entries.count - (i + 1))];
            [rv configureWithEntry:entries[i] playlistURI:plURI];
            rv.onPlay = ^(SGYouTubePlaylistEntry *e) {
                startPlaylistEntry(e, follow, nil, plURI);
            };
        } else {
            rv.hidden = YES;
        }
    }
}
%end

static void invalidateOpenPlaylistLayout(void) {
    UIWindow *keyWin = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (!w.hidden && w.windowLevel == UIWindowLevelNormal) { keyWin = w; break; }
        }
    }
    if (!keyWin) return;
    SGForEachView(keyWin, ^(UIView *v) {
        if ([v isKindOfClass:UICollectionView.class] && [v.accessibilityIdentifier isEqualToString:SGRPlaylistListIdentifier]) {
            UICollectionView *cv = (UICollectionView *)v;
            [cv.collectionViewLayout invalidateLayout];
            [cv setNeedsLayout];
            for (UICollectionViewCell *c in cv.visibleCells) {
                [c setNeedsLayout];
            }
        }
    });
}

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubePlaylistsDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ invalidateOpenPlaylistLayout(); });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubeTransportStateDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ invalidateOpenPlaylistLayout(); });
    }];
    SGRequireClasses(@[
        @"_TtC35ListUXPlatform_FreeTierPlaylistImpl17FTPViewController",
        @"_TtC35ListUXPlatform_FreeTierPlaylistImpl25ElementCollectionViewCell",
        @"_TtC35ListUXPlatform_FreeTierPlaylistImpl32FTPTouchCancellingCollectionView",
    ]);
}
