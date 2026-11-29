// Local Saved Music & Playlists UI + Inline Position-Preserving Injection on Playlist & Liked Songs Pages.
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <substrate.h>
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

    UIAction *addByLink = [UIAction actionWithTitle:@"Add Playlist by Link…"
                                              image:[UIImage systemImageNamed:@"link"]
                                         identifier:nil
                                            handler:^(__kindof UIAction *action) {
        [self promptAddPlaylistByLink];
    }];
    UIAction *newLocal = [UIAction actionWithTitle:@"New Local Playlist…"
                                             image:[UIImage systemImageNamed:@"plus.rectangle.on.folder"]
                                        identifier:nil
                                           handler:^(__kindof UIAction *action) {
        [self promptNewLocalPlaylist];
    }];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"]
                                                                              menu:[UIMenu menuWithTitle:@"" children:@[addByLink, newLocal]]];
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

    // Show Liked Songs and any already-known playlists on frame 0 without waiting for network.
    _allPlaylists = [[SGYouTubePlaylistStore shared] knownPlaylistListSync] ?: @[];
    [self applyFilter];

    __weak typeof(self) weakSelf = self;
    _observer = [NSNotificationCenter.defaultCenter addObserverForName:SGYouTubePlaylistsDidChangeNotification object:nil queue:nil
                                                               usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) s = weakSelf;
            if (!s) return;
            s->_allPlaylists = [[SGYouTubePlaylistStore shared] knownPlaylistListSync] ?: s->_allPlaylists;
            [s applyFilter];
        });
    }];

    [[SGYouTubePlaylistStore shared] fetchUserPlaylists:^(NSArray<SGYouTubePlaylistInfo *> *playlists) {
        typeof(self) strong = weakSelf;
        if (!strong) return;
        [strong->_spinner stopAnimating];
        if (playlists.count) {
            strong->_allPlaylists = playlists;
            [strong applyFilter];
        }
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

- (void)promptAddPlaylistByLink {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Add Spotify Playlist"
                                                                message:@"Paste a Spotify playlist link or URI (private playlists work too)."
                                                         preferredStyle:UIAlertControllerStyleAlert];
    ac.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    NSString *pb = UIPasteboard.generalPasteboard.string;
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"https://open.spotify.com/playlist/…";
        tf.keyboardType = UIKeyboardTypeURL;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        if ([pb containsString:@"playlist"] || [pb hasPrefix:@"spotify:playlist:"]) {
            tf.text = pb;
        }
    }];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Add & Save Video" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *txt = ac.textFields.firstObject.text ?: @"";
        [[SGYouTubePlaylistStore shared] addPlaylistByLinkOrURI:txt completion:^(SGYouTubePlaylistInfo *info, NSString *errMsg) {
            typeof(self) sc = weakSelf;
            if (!sc) return;
            if (!info) {
                UIAlertController *errAlert = [UIAlertController alertControllerWithTitle:@"Invalid Link"
                                                                                  message:errMsg ?: @"Could not parse playlist link."
                                                                           preferredStyle:UIAlertControllerStyleAlert];
                errAlert.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
                [errAlert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                SGPresentDark(errAlert);
                [sc presentViewController:errAlert animated:YES completion:nil];
                return;
            }
            if (sc.candidate.videoID.length) {
                SGPlayFeedback(SGFeedbackAdd);
                [[SGYouTubePlaylistStore shared] addCandidate:sc.candidate toPlaylist:info.uri playlistName:info.name atTop:NO completion:nil];
            }
            sc->_allPlaylists = [[SGYouTubePlaylistStore shared] knownPlaylistListSync] ?: sc->_allPlaylists;
            [sc applyFilter];
        }];
    }]];
    SGPresentDark(ac);
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptNewLocalPlaylist {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"New Local Playlist"
                                                                message:@"Saved locally in Vitrine."
                                                         preferredStyle:UIAlertControllerStyleAlert];
    ac.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Playlist name";
        tf.autocapitalizationType = UITextAutocapitalizationTypeWords;
    }];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Create" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        typeof(self) sc = weakSelf;
        if (!sc) return;
        NSString *name = ac.textFields.firstObject.text ?: @"";
        SGYouTubePlaylistInfo *info = [[SGYouTubePlaylistStore shared] createLocalPlaylistNamed:name];
        if (info && sc.candidate.videoID.length) {
            SGPlayFeedback(SGFeedbackAdd);
            [[SGYouTubePlaylistStore shared] addCandidate:sc.candidate toPlaylist:info.uri playlistName:info.name atTop:NO completion:nil];
        }
        sc->_allPlaylists = [[SGYouTubePlaylistStore shared] knownPlaylistListSync] ?: sc->_allPlaylists;
        [sc applyFilter];
    }]];
    SGPresentDark(ac);
    [self presentViewController:ac animated:YES completion:nil];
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
static char kPageURIKey, kListLayoutInfoKey, kListRowPoolKey, kEmptyHostKey, kListTrackOriginKey, kListLoggedKey, kLibCellCheckedKey, kLibRowIDKey, kRetriedAttrKey;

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
    UIAction *moveBottom = [UIAction actionWithTitle:@"Move to Bottom" image:[UIImage systemImageNamed:@"arrow.down.to.line"] identifier:nil handler:^(UIAction *a) {
        [store moveEntryWithID:weakSelf.entry.entryID inPlaylist:weakSelf.playlistURI toExtreme:NO];
    }];
    UIAction *removeAct = [UIAction actionWithTitle:@"Remove from Playlist" image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(UIAction *a) {
        [store removeEntryWithID:weakSelf.entry.entryID fromPlaylist:weakSelf.playlistURI];
    }];
    removeAct.attributes = UIMenuElementAttributesDestructive;
    UIMenu *reorderMenu = [UIMenu menuWithTitle:@"Position" image:[UIImage systemImageNamed:@"arrow.up.arrow.down"] identifier:nil options:0 children:@[moveUp, moveDown, moveTop, moveBottom]];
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

@interface SGRPlaylistSlotPlan : NSObject
@property (nonatomic, copy) NSString *playlistURI;
@property (nonatomic, copy) NSArray<NSString *> *spotifyTracks;
@property (nonatomic) NSInteger trackSection;
@property (nonatomic) NSInteger firstTrackItem;
@property (nonatomic) NSInteger spotifyItemCount;
@property (nonatomic) NSUInteger totalEntries;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *slotPrefixSums; // size = spotifyItemCount + 2
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSMutableArray<SGYouTubePlaylistEntry *> *> *entriesBySlot;
@end

@implementation SGRPlaylistSlotPlan
@end

static NSString *uriStringFromVC(id obj) {
    if (!obj) return nil;
    for (NSString *name in @[@"spt_pageURI", @"playlistURI", @"playlistURL", @"entityURL", @"URI", @"URL"]) {
        SEL sel = NSSelectorFromString(name);
        if (![obj respondsToSelector:sel]) continue;
        id val = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
        NSString *str = [val isKindOfClass:NSURL.class] ? ((NSURL *)val).absoluteString : [val isKindOfClass:NSString.class] ? val : nil;
        if (str.length) return str;
    }
    Class entityPage = NSClassFromString(@"SGEntityPage");
    if (entityPage && [entityPage respondsToSelector:@selector(playlistURI:)]) {
        NSString *u = [entityPage playlistURI:obj];
        if (u.length) return u;
    }
    return nil;
}

static void inspectHeaderControllerOfVC(UIViewController *vc, NSString **outName, BOOL *outLiked, NSString **outURI) {
    SEL ctrlSel = NSSelectorFromString(@"headerController");
    SEL modelSel = NSSelectorFromString(@"defaultHeaderViewModel");
    SEL typeSel = NSSelectorFromString(@"formatListType");
    SEL nameSel = NSSelectorFromString(@"playlistName");
    NSMutableArray<UIViewController *> *queue = [NSMutableArray array];
    NSMutableSet<UIViewController *> *visited = [NSMutableSet set];
    if (vc) {
        [queue addObject:vc];
        [visited addObject:vc];
    }
    for (NSUInteger i = 0; i < queue.count && i < 32; i++) {
        UIViewController *cur = queue[i];
        if (outURI && !*outURI) {
            NSString *direct = uriStringFromVC(cur);
            if ([direct hasPrefix:@"spotify:playlist:"] || [direct hasPrefix:@"spotify:vitrine:playlist:"]) {
                *outURI = direct;
            }
        }
        if ([cur respondsToSelector:ctrlSel]) {
            id ctrl = ((id (*)(id, SEL))objc_msgSend)(cur, ctrlSel);
            id model = [ctrl respondsToSelector:modelSel] ? ((id (*)(id, SEL))objc_msgSend)(ctrl, modelSel) : nil;
            if (outName && !*outName && [model respondsToSelector:nameSel]) {
                id nm = ((id (*)(id, SEL))objc_msgSend)(model, nameSel);
                if ([nm isKindOfClass:NSString.class] && [nm length]) *outName = nm;
            }
            if (outLiked && [model respondsToSelector:typeSel]) {
                id t = ((id (*)(id, SEL))objc_msgSend)(model, typeSel);
                if ([t isKindOfClass:NSString.class] && [t isEqualToString:@"liked-songs"]) *outLiked = YES;
            }
            if (outURI && !*outURI && model) {
                NSString *mu = uriStringFromVC(model);
                if ([mu hasPrefix:@"spotify:playlist:"] || [mu hasPrefix:@"spotify:vitrine:playlist:"]) {
                    *outURI = mu;
                }
            }
        }
        for (UIViewController *child in cur.childViewControllers) {
            if (queue.count >= 32) break;
            if (![visited containsObject:child]) {
                [visited addObject:child];
                [queue addObject:child];
            }
        }
    }
}

static NSString *playlistURIForView(UIView *view) {
    UIView *page = SGRPlaylistPageOf(view);
    if (!page) return nil;

    UIViewController *pageVC = nil;
    for (UIResponder *r = page; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) { pageVC = (UIViewController *)r; break; }
    }
    NSString *resolvedName = nil;
    NSString *resolvedModelURI = nil;
    BOOL likedSongs = NO;
    inspectHeaderControllerOfVC(pageVC, &resolvedName, &likedSongs, &resolvedModelURI);
    if (!likedSongs && !resolvedModelURI) {
        inspectHeaderControllerOfVC(SGRPlaylistHeaderOf(view), &resolvedName, &likedSongs, &resolvedModelURI);
    }

    NSString *cached = objc_getAssociatedObject(page, &kPageURIKey);
    if (cached.length) {
        if (resolvedName.length && [cached hasPrefix:@"spotify:playlist:"]) {
            [[SGYouTubePlaylistStore shared] noteKnownPlaylistURI:cached name:resolvedName imageURL:nil];
        }
        return cached;
    }

    if (likedSongs) {
        objc_setAssociatedObject(page, &kPageURIKey, SGYouTubeLikedSongsURI, OBJC_ASSOCIATION_COPY_NONATOMIC);
        return SGYouTubeLikedSongsURI;
    }

    if (resolvedModelURI.length) {
        [[SGYouTubePlaylistStore shared] noteKnownPlaylistURI:resolvedModelURI name:resolvedName imageURL:nil];
        objc_setAssociatedObject(page, &kPageURIKey, resolvedModelURI, OBJC_ASSOCIATION_COPY_NONATOMIC);
        return resolvedModelURI;
    }

    for (UIViewController *vc = pageVC; vc; vc = vc.parentViewController) {
        NSString *u = uriStringFromVC(vc);
        if (!u.length) continue;
        if ([u isEqualToString:SGYouTubeLikedSongsURI] || ([u containsString:@":collection"] && ![u containsString:@":artist:"])) {
            objc_setAssociatedObject(page, &kPageURIKey, SGYouTubeLikedSongsURI, OBJC_ASSOCIATION_COPY_NONATOMIC);
            return SGYouTubeLikedSongsURI;
        }
        if ([u hasPrefix:@"spotify:playlist:"]) {
            [[SGYouTubePlaylistStore shared] noteKnownPlaylistURI:u name:resolvedName imageURL:nil];
            objc_setAssociatedObject(page, &kPageURIKey, u, OBJC_ASSOCIATION_COPY_NONATOMIC);
            return u;
        }
    }
    return nil;
}

static NSInteger slotForEntry(SGYouTubePlaylistEntry *e, NSArray<NSString *> *tracks, NSInteger itemCount) {
    if (itemCount <= 0) return 0;
    NSInteger resolved = -1;
    if (e.anchorTrackURI.length && tracks.count) {
        NSUInteger idx = [tracks indexOfObject:e.anchorTrackURI];
        if (idx != NSNotFound) {
            resolved = e.anchorBefore ? (NSInteger)idx : (NSInteger)idx + 1;
        }
    }
    if (resolved < 0) {
        resolved = MAX(0, e.positionIndex);
    }
    return MAX(0, MIN(itemCount, resolved));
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

#pragma mark - UICollectionViewLayout Hook (Position-Preserving Gap Opening)

static NSMutableDictionary<NSString *, NSValue *> *sg_origContentSizeIMP;
static NSMutableDictionary<NSString *, NSValue *> *sg_origElementsIMP;
static NSMutableDictionary<NSString *, NSValue *> *sg_origItemAttrIMP;
static NSMutableDictionary<NSString *, NSValue *> *sg_origSuppAttrIMP;
static __weak UICollectionView *sg_evaluatingList;

static IMP impLookup(NSMutableDictionary<NSString *, NSValue *> *map, Class startCls, IMP hookIMP) {
    for (Class cls = startCls; cls; cls = class_getSuperclass(cls)) {
        NSValue *val = map[NSStringFromClass(cls)];
        if (val && val.pointerValue != (void *)hookIMP) return (IMP)val.pointerValue;
    }
    return NULL;
}

static CGSize hook_collectionViewContentSize(UICollectionViewLayout *self, SEL _cmd) {
    IMP orig = impLookup(sg_origContentSizeIMP, self.class, (IMP)hook_collectionViewContentSize);
    CGSize sz = orig ? ((CGSize (*)(id, SEL))orig)(self, _cmd) : CGSizeZero;
    UICollectionView *cv = self.collectionView;
    if (!cv || sg_evaluatingList == cv) return sz;
    SGRPlaylistSlotPlan *plan = objc_getAssociatedObject(cv, &kListLayoutInfoKey);
    if (plan.totalEntries > 0) {
        sz.height += (CGFloat)plan.totalEntries * kYTRowHeight;
    }
    return sz;
}

static UICollectionViewLayoutAttributes *shiftedAttrCopy(UICollectionViewLayoutAttributes *attr, SGRPlaylistSlotPlan *plan) {
    if (!attr || !plan || plan.totalEntries == 0) return attr;
    NSIndexPath *ip = attr.indexPath;
    if (!ip) return attr;

    CGFloat dy = 0;
    if (attr.representedElementCategory == UICollectionElementCategoryCell) {
        if (ip.section == plan.trackSection && ip.item >= plan.firstTrackItem) {
            NSInteger tIdx = ip.item - plan.firstTrackItem;
            if (tIdx >= 0 && tIdx < (NSInteger)plan.slotPrefixSums.count) {
                dy = (CGFloat)plan.slotPrefixSums[(NSUInteger)tIdx].integerValue * kYTRowHeight;
            }
        } else if (ip.section > plan.trackSection) {
            dy = (CGFloat)plan.totalEntries * kYTRowHeight;
        }
    } else if (ip.section > plan.trackSection) {
        dy = (CGFloat)plan.totalEntries * kYTRowHeight;
    }
    if (dy <= 0.01) return attr;
    UICollectionViewLayoutAttributes *copy = [attr copy];
    copy.frame = CGRectOffset(copy.frame, 0, dy);
    return copy;
}

static UICollectionViewLayoutAttributes *hook_layoutAttributesForItem(UICollectionViewLayout *self, SEL _cmd, NSIndexPath *indexPath) {
    IMP orig = impLookup(sg_origItemAttrIMP, self.class, (IMP)hook_layoutAttributesForItem);
    UICollectionViewLayoutAttributes *attr = orig ? ((id (*)(id, SEL, id))orig)(self, _cmd, indexPath) : nil;
    UICollectionView *cv = self.collectionView;
    if (!cv || sg_evaluatingList == cv) return attr;
    SGRPlaylistSlotPlan *plan = objc_getAssociatedObject(cv, &kListLayoutInfoKey);
    return shiftedAttrCopy(attr, plan);
}

static UICollectionViewLayoutAttributes *hook_layoutAttributesForSupplementaryView(UICollectionViewLayout *self, SEL _cmd, NSString *kind, NSIndexPath *indexPath) {
    IMP orig = impLookup(sg_origSuppAttrIMP, self.class, (IMP)hook_layoutAttributesForSupplementaryView);
    UICollectionViewLayoutAttributes *attr = orig ? ((id (*)(id, SEL, id, id))orig)(self, _cmd, kind, indexPath) : nil;
    UICollectionView *cv = self.collectionView;
    if (!cv || sg_evaluatingList == cv) return attr;
    SGRPlaylistSlotPlan *plan = objc_getAssociatedObject(cv, &kListLayoutInfoKey);
    return shiftedAttrCopy(attr, plan);
}

static NSArray<UICollectionViewLayoutAttributes *> *hook_layoutAttributesInRect(UICollectionViewLayout *self, SEL _cmd, CGRect rect) {
    IMP orig = impLookup(sg_origElementsIMP, self.class, (IMP)hook_layoutAttributesInRect);
    UICollectionView *cv = self.collectionView;
    SGRPlaylistSlotPlan *plan = (cv && sg_evaluatingList != cv) ? objc_getAssociatedObject(cv, &kListLayoutInfoKey) : nil;
    CGRect queryRect = rect;
    if (plan.totalEntries > 0) {
        CGFloat pad = (CGFloat)plan.totalEntries * kYTRowHeight + 64.0;
        queryRect = CGRectMake(rect.origin.x, MAX(-200.0, rect.origin.y - pad), rect.size.width, rect.size.height + pad * 2.0);
    }
    NSArray<UICollectionViewLayoutAttributes *> *attrs = orig ? ((id (*)(id, SEL, CGRect))orig)(self, _cmd, queryRect) : nil;
    if (!plan || plan.totalEntries == 0 || !attrs.count) return attrs;
    NSMutableArray *shifted = [NSMutableArray arrayWithCapacity:attrs.count];
    for (UICollectionViewLayoutAttributes *a in attrs) {
        [shifted addObject:shiftedAttrCopy(a, plan)];
    }
    return shifted;
}

static void ensureLayoutHooksForList(UICollectionView *list) {
    UICollectionViewLayout *layout = list.collectionViewLayout;
    if (!layout) return;
    if (!sg_origContentSizeIMP) sg_origContentSizeIMP = [NSMutableDictionary dictionary];
    if (!sg_origElementsIMP) sg_origElementsIMP = [NSMutableDictionary dictionary];
    if (!sg_origItemAttrIMP) sg_origItemAttrIMP = [NSMutableDictionary dictionary];
    if (!sg_origSuppAttrIMP) sg_origSuppAttrIMP = [NSMutableDictionary dictionary];

    Class cls = layout.class;
    NSString *key = NSStringFromClass(cls);
    if (sg_origContentSizeIMP[key]) return;

    IMP o1 = NULL, o2 = NULL, o3 = NULL, o4 = NULL;
    MSHookMessageEx(cls, @selector(collectionViewContentSize), (IMP)hook_collectionViewContentSize, &o1);
    MSHookMessageEx(cls, @selector(layoutAttributesForElementsInRect:), (IMP)hook_layoutAttributesInRect, &o2);
    MSHookMessageEx(cls, @selector(layoutAttributesForItemAtIndexPath:), (IMP)hook_layoutAttributesForItem, &o3);
    MSHookMessageEx(cls, @selector(layoutAttributesForSupplementaryViewOfKind:atIndexPath:), (IMP)hook_layoutAttributesForSupplementaryView, &o4);
    if (o1) sg_origContentSizeIMP[key] = [NSValue valueWithPointer:(void *)o1];
    if (o2) sg_origElementsIMP[key] = [NSValue valueWithPointer:(void *)o2];
    if (o3) sg_origItemAttrIMP[key] = [NSValue valueWithPointer:(void *)o3];
    if (o4) sg_origSuppAttrIMP[key] = [NSValue valueWithPointer:(void *)o4];
}

static SGRPlaylistSlotPlan *computePlanForList(UICollectionView *list, NSString *plURI) {
    if (!plURI.length) {
        objc_setAssociatedObject(list, &kListLayoutInfoKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return nil;
    }
    SGYouTubePlaylistStore *store = [SGYouTubePlaylistStore shared];
    NSArray<SGYouTubePlaylistEntry *> *entries = [store entriesForPlaylist:plURI];

    NSInteger numSections = [list numberOfSections];
    NSInteger totalItems = 0;
    for (NSInteger s = 0; s < numSections; s++) {
        totalItems += [list numberOfItemsInSection:s];
    }
    NSInteger trackSection = 0;
    NSInteger firstTrackItem = NSIntegerMax;

    NSString *originSig = [NSString stringWithFormat:@"%ld:%ld", (long)numSections, (long)totalItems];
    NSDictionary *cachedOrigin = objc_getAssociatedObject(list, &kListTrackOriginKey);
    if (totalItems > 0 && cachedOrigin && [cachedOrigin[@"sig"] isEqualToString:originSig]) {
        trackSection = [cachedOrigin[@"sec"] integerValue];
        firstTrackItem = [cachedOrigin[@"item"] integerValue];
    } else if (numSections > 0) {
        sg_evaluatingList = list;
        for (NSInteger s = 0; s < numSections && firstTrackItem == NSIntegerMax; s++) {
            NSInteger items = [list numberOfItemsInSection:s];
            for (NSInteger i = 0; i < MIN(items, 8); i++) {
                UICollectionViewLayoutAttributes *a = [list.collectionViewLayout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:i inSection:s]];
                if (a && a.frame.size.height >= 48.0 && a.frame.size.height <= 88.0) {
                    trackSection = s;
                    firstTrackItem = i;
                    break;
                }
            }
        }
        sg_evaluatingList = nil;
        if (firstTrackItem != NSIntegerMax && totalItems > 0) {
            objc_setAssociatedObject(list, &kListTrackOriginKey,
                                     @{@"sig": originSig, @"sec": @(trackSection), @"item": @(firstTrackItem)},
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    if (firstTrackItem == NSIntegerMax) firstTrackItem = 0;

    NSInteger secItems = (trackSection < numSections) ? [list numberOfItemsInSection:trackSection] : 0;
    NSInteger spotifyCount = MAX(0, secItems - firstTrackItem);
    [store noteTrackCount:spotifyCount forPlaylist:plURI];

    if (!entries.count) {
        objc_setAssociatedObject(list, &kListLayoutInfoKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return nil;
    }

    NSArray<NSString *> *tracks = [store cachedSpotifyTracksForPlaylist:plURI] ?: @[];
    SGRPlaylistSlotPlan *plan = [SGRPlaylistSlotPlan new];
    plan.playlistURI = plURI;
    plan.spotifyTracks = tracks;
    plan.trackSection = trackSection;
    plan.firstTrackItem = firstTrackItem;
    plan.spotifyItemCount = spotifyCount;
    plan.totalEntries = entries.count;
    plan.entriesBySlot = [NSMutableDictionary dictionary];
    plan.slotPrefixSums = [NSMutableArray arrayWithCapacity:(NSUInteger)(spotifyCount + 2)];

    for (SGYouTubePlaylistEntry *e in entries) {
        NSInteger slot = slotForEntry(e, tracks, spotifyCount);
        NSMutableArray *bucket = plan.entriesBySlot[@(slot)];
        if (!bucket) {
            bucket = [NSMutableArray array];
            plan.entriesBySlot[@(slot)] = bucket;
        }
        [bucket addObject:e];
    }

    NSInteger running = 0;
    for (NSInteger s = 0; s <= spotifyCount; s++) {
        running += (NSInteger)[plan.entriesBySlot[@(s)] count];
        [plan.slotPrefixSums addObject:@(running)];
    }
    objc_setAssociatedObject(list, &kListLayoutInfoKey, plan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return plan;
}

static void placeRowAboveCellsInList(UICollectionView *list, SGRYouTubePlaylistRowView *rv) {
    UIView *lastCell = nil;
    NSUInteger lastCellIdx = NSNotFound;
    NSUInteger rvIdx = NSNotFound;
    NSArray<UIView *> *subs = list.subviews;
    for (NSUInteger i = 0; i < subs.count; i++) {
        UIView *sub = subs[i];
        if (sub == rv) {
            rvIdx = i;
        } else if ([sub isKindOfClass:UICollectionViewCell.class]) {
            lastCell = sub;
            lastCellIdx = i;
        }
    }
    if (lastCell) {
        if (rvIdx == NSNotFound || rvIdx < lastCellIdx) {
            [list insertSubview:rv aboveSubview:lastCell];
        }
    } else if (rv.superview != list) {
        [list addSubview:rv];
    }
}

static CGFloat emptyPlaylistBaseY(UIView *page, UICollectionView *list) {
    UIView *searchRoot = SGRPlaylistHeaderOf(page).viewIfLoaded ?: page;
    UIView *headerAnchor = nil;
    Class hdrLayoutCls = NSClassFromString(@"_TtC28EncoreConsumerMobile_BaseKit19HeaderContentLayout");
    if (hdrLayoutCls && searchRoot) {
        __block UIView *found = nil;
        SGForEachView(searchRoot, ^(UIView *v) {
            if (!found && [v isKindOfClass:hdrLayoutCls] && v.bounds.size.height > 20.0) {
                found = v;
            }
        });
        headerAnchor = found;
    }
    if (!headerAnchor) headerAnchor = SGRPlaylistHeaderOf(page).viewIfLoaded;
    if (headerAnchor) {
        return CGRectGetMaxY([headerAnchor convertRect:headerAnchor.bounds toView:list]) + 8.0;
    }
    return MAX(list.contentInset.top, 360.0);
}

static void renderYouTubeRowsInList(UICollectionView *list) {
    UIView *page = SGRPlaylistPageOf(list);
    if (!page) return;
    NSString *plURI = playlistURIForView(list);
    if (!plURI.length) return;

    ensureLayoutHooksForList(list);
    SGRPlaylistSlotPlan *prevPlan = objc_getAssociatedObject(list, &kListLayoutInfoKey);
    SGRPlaylistSlotPlan *plan = computePlanForList(list, plURI);
    BOOL layoutChanged = (!prevPlan && plan) || (prevPlan && !plan);
    if (prevPlan && plan) {
        layoutChanged = (prevPlan.totalEntries != plan.totalEntries ||
                         prevPlan.trackSection != plan.trackSection ||
                         prevPlan.firstTrackItem != plan.firstTrackItem ||
                         ![prevPlan.slotPrefixSums isEqualToArray:plan.slotPrefixSums]);
    }
    if (layoutChanged) {
        [list.collectionViewLayout invalidateLayout];
    }

    NSMutableArray<SGRYouTubePlaylistRowView *> *pool = objc_getAssociatedObject(list, &kListRowPoolKey);
    UIView *emptyHost = objc_getAssociatedObject(list, &kEmptyHostKey);
    emptyHost.hidden = YES;

    if (!plan || plan.totalEntries == 0) {
        for (SGRYouTubePlaylistRowView *rv in pool) rv.hidden = YES;
        return;
    }

    if (!objc_getAssociatedObject(list, &kListLoggedKey)) {
        objc_setAssociatedObject(list, &kListLoggedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SGYouTubeLog(@"playlistUI: list=%@ uri=%@ entries=%lu sec=%ld first=%ld count=%ld",
                     NSStringFromClass(list.class), plURI, (unsigned long)plan.totalEntries,
                     (long)plan.trackSection, (long)plan.firstTrackItem, (long)plan.spotifyItemCount);
    }

    if (!pool) {
        pool = [NSMutableArray array];
        objc_setAssociatedObject(list, &kListRowPoolKey, pool, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat w = list.bounds.size.width;
    UICollectionViewLayout *layout = list.collectionViewLayout;
    NSUInteger used = 0;

    NSArray<NSNumber *> *sortedSlots = [plan.entriesBySlot.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSNumber *slotNum in sortedSlots) {
        NSInteger slot = slotNum.integerValue;
        NSArray<SGYouTubePlaylistEntry *> *bucket = plan.entriesBySlot[slotNum];
        if (!bucket.count) continue;

        CGFloat baseY = 0;
        if (plan.spotifyItemCount == 0) {
            baseY = emptyPlaylistBaseY(page, list);
        } else if (slot == 0) {
            sg_evaluatingList = list;
            UICollectionViewLayoutAttributes *a0 = [layout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:plan.firstTrackItem inSection:plan.trackSection]];
            sg_evaluatingList = nil;
            if (a0) {
                objc_setAssociatedObject(list, &kRetriedAttrKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                baseY = CGRectGetMinY(a0.frame);
            } else {
                if (!objc_getAssociatedObject(list, &kRetriedAttrKey)) {
                    objc_setAssociatedObject(list, &kRetriedAttrKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    dispatch_async(dispatch_get_main_queue(), ^{ [list setNeedsLayout]; });
                }
                baseY = MAX(list.contentInset.top, 340.0);
            }
        } else {
            NSInteger prevItem = plan.firstTrackItem + slot - 1;
            sg_evaluatingList = list;
            UICollectionViewLayoutAttributes *aPrev = [layout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:prevItem inSection:plan.trackSection]];
            sg_evaluatingList = nil;
            NSInteger shiftSlots = (slot - 1 < (NSInteger)plan.slotPrefixSums.count) ? plan.slotPrefixSums[(NSUInteger)(slot - 1)].integerValue : (NSInteger)plan.totalEntries;
            baseY = aPrev ? (CGRectGetMaxY(aPrev.frame) + (CGFloat)shiftSlots * kYTRowHeight) : MAX(list.contentInset.top, 340.0);
        }

        NSString *nextSpotifyURI = (slot < (NSInteger)plan.spotifyTracks.count) ? plan.spotifyTracks[(NSUInteger)slot] : nil;

        for (NSUInteger i = 0; i < bucket.count; i++) {
            while (pool.count <= used) {
                SGRYouTubePlaylistRowView *rv = [SGRYouTubePlaylistRowView new];
                [pool addObject:rv];
            }
            SGRYouTubePlaylistRowView *rv = pool[used++];
            placeRowAboveCellsInList(list, rv);
            rv.hidden = NO;
            rv.frame = CGRectMake(0, baseY + (CGFloat)i * kYTRowHeight, w, kYTRowHeight);
            NSArray<SGYouTubePlaylistEntry *> *follow = [bucket subarrayWithRange:NSMakeRange(i + 1, bucket.count - (i + 1))];
            [rv configureWithEntry:bucket[i] playlistURI:plURI];
            rv.onPlay = ^(SGYouTubePlaylistEntry *e) {
                startPlaylistEntry(e, follow, nextSpotifyURI, plURI);
            };
        }
    }

    for (NSUInteger i = used; i < pool.count; i++) {
        pool[i].hidden = YES;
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
        if ([v isKindOfClass:UICollectionView.class]) {
            NSString *clsName = NSStringFromClass(v.class);
            if ([v.accessibilityIdentifier isEqualToString:SGRPlaylistListIdentifier] ||
                [clsName containsString:@"FTPTouchCancellingCollectionView"]) {
                UICollectionView *cv = (UICollectionView *)v;
                [cv.collectionViewLayout invalidateLayout];
                [cv setNeedsLayout];
            }
        }
    });
}

static void handlePlaylistHeaderRefresh(UIViewController *headerVC) {
    UIView *v = headerVC.viewIfLoaded;
    if (!v) return;
    UIView *page = SGRPlaylistPageOf(v);
    BOOL hadURI = page && [objc_getAssociatedObject(page, &kPageURIKey) length] > 0;
    NSString *resolved = playlistURIForView(v);
    if (!hadURI && resolved.length) {
        dispatch_async(dispatch_get_main_queue(), ^{ invalidateOpenPlaylistLayout(); });
    }
}

static NSString *firstLabelTextInView(UIView *root) {
    if (!root) return nil;
    __block NSString *best = nil;
    SGForEachView(root, ^(UIView *v) {
        if (best.length) return;
        if ([v isKindOfClass:UILabel.class]) {
            NSString *t = ((UILabel *)v).text;
            if (t.length) best = t;
        }
    });
    return best;
}

static void harvestLibraryPlaylistCell(UIView *cell) {
    if (!cell || cell.bounds.size.width < 100.0) return;
    UIView *row = SGRFindByIdentifier(cell, @"Playlist.Row.Library", &kLibRowIDKey);
    if (!row) return;
    NSString *title = firstLabelTextInView(row);
    if (!title.length) return;
    NSString *prev = objc_getAssociatedObject(cell, &kLibCellCheckedKey);
    if (prev && [prev isEqualToString:title]) return;
    objc_setAssociatedObject(cell, &kLibCellCheckedKey, title, OBJC_ASSOCIATION_COPY_NONATOMIC);

    NSString *uri = uriStringFromVC(cell) ?: uriStringFromVC(row);
    if (!uri.length) {
        Class ep = NSClassFromString(@"SGEntityPage");
        if (ep) uri = [ep playlistURI:row] ?: [ep playlistURI:cell];
    }
    if ([uri hasPrefix:@"spotify:playlist:"]) {
        [[SGYouTubePlaylistStore shared] noteKnownPlaylistURI:uri name:title imageURL:nil];
    }
}

%hook SPTFreeTierPlaylistEncoreHeaderViewController
- (void)viewDidLayoutSubviews {
    %orig;
    handlePlaylistHeaderRefresh((UIViewController *)self);
}
- (void)update {
    %orig;
    handlePlaylistHeaderRefresh((UIViewController *)self);
}
%end

%hook _TtC35ListUXPlatform_FreeTierPlaylistImpl32FTPTouchCancellingCollectionView
- (void)layoutSubviews {
    %orig;
    renderYouTubeRowsInList((UICollectionView *)self);
}
%end

%hook _TtC21YourLibrary_CommonKit47YourLibrarySwipeableCollectionViewCellContainer
- (void)layoutSubviews {
    %orig;
    harvestLibraryPlaylistCell((UIView *)self);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    (void)[SGYouTubePlaylistStore shared];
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
        @"_TtC35ListUXPlatform_FreeTierPlaylistImpl32FTPTouchCancellingCollectionView",
    ]);
}
