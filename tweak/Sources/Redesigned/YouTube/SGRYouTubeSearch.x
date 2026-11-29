// Hybrid YouTube Unified Search UI & Quick Sheet for Vitrine Redesigned (Phase 2).
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Search/Search.h"
#import "Shared/Navigation/Links.h"
#import "Shared/YouTube/SGYouTube.h"
#import "SGRYouTubeMV.h"

static char kBrowseRowKey;
static char kBrowseBtnKey;
static char kBrowseBtnGlassKey;
static char kHeaderStateKey;
static char kObs2Key;
static char kThumbURLKey;

static NSString *ytSearchDurationString(double seconds) {
    if (!isfinite(seconds) || seconds <= 0) return @"";
    NSInteger total = (NSInteger)llround(seconds);
    NSInteger hrs = total / 3600;
    NSInteger mins = (total % 3600) / 60;
    NSInteger secs = total % 60;
    if (hrs > 0) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hrs, (long)mins, (long)secs];
    return [NSString stringWithFormat:@"%ld:%02ld", (long)mins, (long)secs];
}

static void ytLoadCellThumb(UIImageView *iv, NSURL *url, NSString *videoID) {
    if (!iv) return;
    NSString *key = videoID ?: url.absoluteString;
    NSString *prev = objc_getAssociatedObject(iv, &kThumbURLKey);
    if (key.length && [prev isEqualToString:key] && iv.image) return;
    objc_setAssociatedObject(iv, &kThumbURLKey, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
    iv.image = nil;
    if (!url || !key.length) return;
    __weak UIImageView *weakIV = iv;
    [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!data.length) return;
        UIImage *img = [UIImage imageWithData:data];
        if (!img) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIImageView *strongIV = weakIV;
            if (!strongIV) return;
            NSString *expected = objc_getAssociatedObject(strongIV, &kThumbURLKey);
            if ([expected isEqualToString:key]) {
                strongIV.image = img;
            }
        });
    }] resume];
}

#pragma mark - Result Cell & Results View

@interface SGRYouTubeSearchCell : UITableViewCell
@property (nonatomic, strong) UIImageView *thumbView;
@property (nonatomic, strong) UILabel *durationBadge;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *channelLabel;
@property (nonatomic, strong) UIButton *moreButton;
@property (nonatomic, strong) SGYouTubeCandidate *candidate;
@end

@implementation SGRYouTubeSearchCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (!(self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.backgroundColor = UIColor.clearColor;
    self.contentView.backgroundColor = UIColor.clearColor;
    UIView *selBg = [UIView new];
    selBg.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    self.selectedBackgroundView = selBg;

    _thumbView = [UIImageView new];
    _thumbView.translatesAutoresizingMaskIntoConstraints = NO;
    _thumbView.contentMode = UIViewContentModeScaleAspectFill;
    _thumbView.clipsToBounds = YES;
    _thumbView.layer.cornerRadius = SGRRadiusCover;
    _thumbView.layer.cornerCurve = kCACornerCurveContinuous;
    _thumbView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    [self.contentView addSubview:_thumbView];

    _durationBadge = [UILabel new];
    _durationBadge.translatesAutoresizingMaskIntoConstraints = NO;
    _durationBadge.font = SGRMonospacedDigitsFont([UIFont systemFontOfSize:10 weight:UIFontWeightSemibold]);
    _durationBadge.textColor = UIColor.whiteColor;
    _durationBadge.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.78];
    _durationBadge.textAlignment = NSTextAlignmentCenter;
    _durationBadge.layer.cornerRadius = 4;
    _durationBadge.layer.masksToBounds = YES;
    [_thumbView addSubview:_durationBadge];

    _titleLabel = [UILabel new];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    _titleLabel.textColor = SGRPrimary();
    _titleLabel.numberOfLines = 2;
    [self.contentView addSubview:_titleLabel];

    _channelLabel = [UILabel new];
    _channelLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _channelLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    _channelLabel.textColor = SGRSecondary();
    _channelLabel.numberOfLines = 1;
    [self.contentView addSubview:_channelLabel];

    _moreButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _moreButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIFontWeightSemibold];
    [_moreButton setImage:[UIImage systemImageNamed:@"ellipsis" withConfiguration:symCfg] forState:UIControlStateNormal];
    _moreButton.tintColor = SGRSecondary();
    _moreButton.showsMenuAsPrimaryAction = YES;
    [self.contentView addSubview:_moreButton];

    [NSLayoutConstraint activateConstraints:@[
        [_thumbView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:SGRSideMargin],
        [_thumbView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [_thumbView.widthAnchor constraintEqualToConstant:104],
        [_thumbView.heightAnchor constraintEqualToConstant:58],

        [_durationBadge.trailingAnchor constraintEqualToAnchor:_thumbView.trailingAnchor constant:-4],
        [_durationBadge.bottomAnchor constraintEqualToAnchor:_thumbView.bottomAnchor constant:-4],
        [_durationBadge.widthAnchor constraintGreaterThanOrEqualToConstant:30],
        [_durationBadge.heightAnchor constraintEqualToConstant:16],

        [_moreButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-SGRGrid],
        [_moreButton.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        [_moreButton.widthAnchor constraintEqualToConstant:36],
        [_moreButton.heightAnchor constraintEqualToConstant:36],

        [_titleLabel.leadingAnchor constraintEqualToAnchor:_thumbView.trailingAnchor constant:12],
        [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_moreButton.leadingAnchor constant:-4],
        [_titleLabel.topAnchor constraintEqualToAnchor:_thumbView.topAnchor constant:2],

        [_channelLabel.leadingAnchor constraintEqualToAnchor:_titleLabel.leadingAnchor],
        [_channelLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_moreButton.leadingAnchor constant:-4],
        [_channelLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:4],
        [_channelLabel.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-8],
    ]];
    return self;
}

- (void)configureWithCandidate:(SGYouTubeCandidate *)candidate onPlay:(void (^)(SGYouTubeCandidate *c))onPlay {
    _candidate = candidate;
    _titleLabel.text = candidate.title.length ? candidate.title : @"Untitled";
    NSString *dur = ytSearchDurationString(candidate.durationSeconds);
    if (dur.length) {
        _durationBadge.text = [NSString stringWithFormat:@" %@ ", dur];
        _durationBadge.hidden = NO;
    } else {
        _durationBadge.hidden = YES;
    }

    NSString *channel = candidate.channelName.length ? candidate.channelName : @"YouTube";
    _channelLabel.text = candidate.officialChannel ? [NSString stringWithFormat:@"%@ • Official", channel] : channel;
    ytLoadCellThumb(_thumbView, candidate.thumbnailURL, candidate.videoID);

    __weak typeof(self) weakSelf = self;
    UIAction *playNow = [UIAction actionWithTitle:@"Play Now"
                                            image:[UIImage systemImageNamed:@"play.fill"]
                                       identifier:nil
                                          handler:^(__kindof UIAction *action) {
        if (onPlay && weakSelf.candidate) onPlay(weakSelf.candidate);
    }];
    UIAction *playNext = [UIAction actionWithTitle:@"Play Next"
                                             image:[UIImage systemImageNamed:@"text.insert"]
                                        identifier:nil
                                           handler:^(__kindof UIAction *action) {
        if (weakSelf.candidate) [[SGYouTubeTransport shared] playNextCandidate:weakSelf.candidate];
    }];
    UIAction *addQueue = [UIAction actionWithTitle:@"Add to Queue"
                                             image:[UIImage systemImageNamed:@"text.append"]
                                        identifier:nil
                                           handler:^(__kindof UIAction *action) {
        if (weakSelf.candidate) [[SGYouTubeTransport shared] addCandidateToQueue:weakSelf.candidate];
    }];
    UIAction *saveLiked = [UIAction actionWithTitle:@"Save to Liked Songs"
                                              image:[UIImage systemImageNamed:@"heart"]
                                         identifier:nil
                                            handler:^(__kindof UIAction *action) {
        if (weakSelf.candidate) {
            [[SGYouTubePlaylistStore shared] addCandidate:weakSelf.candidate toPlaylist:SGYouTubeLikedSongsURI playlistName:@"Liked Songs" atTop:YES completion:nil];
        }
    }];
    UIAction *addPlaylist = [UIAction actionWithTitle:@"Add to Playlist…"
                                                image:[UIImage systemImageNamed:@"plus.circle"]
                                           identifier:nil
                                              handler:^(__kindof UIAction *action) {
        if (weakSelf.candidate) SGRPresentYouTubePlaylistPicker(weakSelf.candidate, nil);
    }];
    _moreButton.menu = [UIMenu menuWithTitle:@"" children:@[playNow, playNext, addQueue, saveLiked, addPlaylist]];
}

@end

@interface SGRYouTubeSearchResultsView : UIView <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, copy) NSArray<SGYouTubeCandidate *> *results;
@property (nonatomic, copy) NSString *currentQuery;
@property (nonatomic) NSUInteger generation;
@property (nonatomic, copy) void (^onPickCandidate)(SGYouTubeCandidate *candidate);
- (void)runSearch:(NSString *)query;
@end

@implementation SGRYouTubeSearchResultsView

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.backgroundColor = UIColor.blackColor;

    _tableView = [[UITableView alloc] initWithFrame:self.bounds style:UITableViewStylePlain];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.backgroundColor = UIColor.blackColor;
    _tableView.separatorColor = SGRHairline();
    _tableView.separatorInset = UIEdgeInsetsMake(0, SGRSideMargin + 104 + 12, 0, SGRSideMargin);
    _tableView.rowHeight = 76;
    _tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.contentInset = UIEdgeInsetsMake(4, 0, 120, 0);
    [_tableView registerClass:SGRYouTubeSearchCell.class forCellReuseIdentifier:@"YTCell"];
    [self addSubview:_tableView];

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.translatesAutoresizingMaskIntoConstraints = NO;
    _spinner.color = UIColor.whiteColor;
    _spinner.hidesWhenStopped = YES;
    [self addSubview:_spinner];

    _emptyLabel = [UILabel new];
    _emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    _emptyLabel.textColor = SGRSecondary();
    _emptyLabel.textAlignment = NSTextAlignmentCenter;
    _emptyLabel.numberOfLines = 0;
    _emptyLabel.text = @"Search Vocaloid, J-POP, covers, or music videos";
    [self addSubview:_emptyLabel];

    [NSLayoutConstraint activateConstraints:@[
        [_tableView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [_tableView.topAnchor constraintEqualToAnchor:self.topAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],

        [_spinner.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_spinner.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:-40],

        [_emptyLabel.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_emptyLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:-40],
        [_emptyLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:32],
        [_emptyLabel.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-32],
    ]];
    return self;
}

- (void)runSearch:(NSString *)query {
    NSString *trimmed = [query ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    _currentQuery = trimmed;
    _generation += 1;
    NSUInteger gen = _generation;

    if (!trimmed.length) {
        _results = @[];
        [_tableView reloadData];
        [_spinner stopAnimating];
        _emptyLabel.text = @"Search Vocaloid, J-POP, covers, or music videos";
        _emptyLabel.hidden = NO;
        return;
    }

    _emptyLabel.hidden = YES;
    [_spinner startAnimating];

    __weak typeof(self) weakSelf = self;
    SGYouTubeSearch(trimmed, 24, ^(NSArray<SGYouTubeCandidate *> *results, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.generation != gen) return;
            [strongSelf.spinner stopAnimating];
            strongSelf.results = results ?: @[];
            [strongSelf.tableView reloadData];
            if (strongSelf.results.count == 0) {
                strongSelf.emptyLabel.text = error.localizedDescription.length
                    ? error.localizedDescription
                    : [NSString stringWithFormat:@"No YouTube results for \"%@\"", trimmed];
                strongSelf.emptyLabel.hidden = NO;
            } else {
                strongSelf.emptyLabel.hidden = YES;
            }
        });
    });
}

- (void)handleSelectCandidate:(SGYouTubeCandidate *)candidate {
    if (!candidate) return;
    if (_onPickCandidate) {
        _onPickCandidate(candidate);
        return;
    }
    [[SGYouTubeTransport shared] playCandidate:candidate];
    SGRPresentYouTubeFullPlayer();
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_results.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    SGRYouTubeSearchCell *cell = [tableView dequeueReusableCellWithIdentifier:@"YTCell" forIndexPath:indexPath];
    SGYouTubeCandidate *candidate = _results[indexPath.row];
    __weak typeof(self) weakSelf = self;
    [cell configureWithCandidate:candidate onPlay:^(SGYouTubeCandidate *picked) {
        [weakSelf handleSelectCandidate:picked];
    }];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)_results.count) return;
    [self handleSelectCandidate:_results[indexPath.row]];
}

@end

#pragma mark - Standalone YouTube Search Sheet

@interface SGRYouTubeSearchSheetController : UIViewController <UISearchBarDelegate>
@property (nonatomic, copy) NSString *initialQuery;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) SGRYouTubeSearchResultsView *resultsView;
@property (nonatomic, strong) dispatch_block_t pendingDebounce;
@end

@implementation SGRYouTubeSearchSheetController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = UIColor.blackColor;

    UILabel *title = [UILabel new];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBold];
    title.textColor = UIColor.whiteColor;
    title.text = @"YouTube Music & MVs";
    [self.view addSubview:title];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    closeBtn.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *sym = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIFontWeightBold];
    [closeBtn setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:sym] forState:UIControlStateNormal];
    closeBtn.tintColor = UIColor.whiteColor;
    [closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    SGRGlassInside(closeBtn, &kBrowseBtnGlassKey, 36);
    [self.view addSubview:closeBtn];

    _searchBar = [UISearchBar new];
    _searchBar.translatesAutoresizingMaskIntoConstraints = NO;
    _searchBar.searchBarStyle = UISearchBarStyleMinimal;
    _searchBar.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _searchBar.placeholder = @"Search Vocaloid, J-POP, covers, MVs...";
    _searchBar.returnKeyType = UIReturnKeySearch;
    _searchBar.delegate = self;
    _searchBar.tintColor = SGRAccent();
    [self.view addSubview:_searchBar];

    UIScrollView *chipsScroll = [UIScrollView new];
    chipsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    chipsScroll.showsHorizontalScrollIndicator = NO;
    [self.view addSubview:chipsScroll];

    UIStackView *chipsRow = [UIStackView new];
    chipsRow.translatesAutoresizingMaskIntoConstraints = NO;
    chipsRow.axis = UILayoutConstraintAxisHorizontal;
    chipsRow.spacing = 8;
    [chipsScroll addSubview:chipsRow];

    NSArray<NSString *> *presets = @[@"Ado", @"YOASOBI", @"Vocaloid", @"DECO*27", @"Hatsune Miku", @"Official MV"];
    for (NSString *tag in presets) {
        UIButtonConfiguration *chipCfg = [UIButtonConfiguration plainButtonConfiguration];
        chipCfg.baseForegroundColor = UIColor.whiteColor;
        chipCfg.contentInsets = NSDirectionalEdgeInsetsMake(6, 12, 6, 12);
        chipCfg.attributedTitle = [[NSAttributedString alloc] initWithString:tag attributes:@{
            NSFontAttributeName: [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: UIColor.whiteColor,
        }];
        UIButton *chip = [UIButton buttonWithConfiguration:chipCfg primaryAction:nil];
        chip.accessibilityIdentifier = tag;
        chip.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        chip.layer.cornerRadius = 15;
        chip.layer.cornerCurve = kCACornerCurveContinuous;
        [chip addTarget:self action:@selector(presetChipTapped:) forControlEvents:UIControlEventTouchUpInside];
        [chipsRow addArrangedSubview:chip];
    }

    _resultsView = [SGRYouTubeSearchResultsView new];
    _resultsView.translatesAutoresizingMaskIntoConstraints = NO;
    __weak typeof(self) weakSelf = self;
    _resultsView.onPickCandidate = ^(SGYouTubeCandidate *candidate) {
        [[SGYouTubeTransport shared] playCandidate:candidate];
        [weakSelf dismissViewControllerAnimated:YES completion:^{
            SGRPresentYouTubeFullPlayer();
        }];
    };
    [self.view addSubview:_resultsView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16],
        [title.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:SGRSideMargin],

        [closeBtn.centerYAnchor constraintEqualToAnchor:title.centerYAnchor],
        [closeBtn.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-SGRSideMargin],
        [closeBtn.widthAnchor constraintEqualToConstant:36],
        [closeBtn.heightAnchor constraintEqualToConstant:36],

        [_searchBar.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:8],
        [_searchBar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
        [_searchBar.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],

        [chipsScroll.topAnchor constraintEqualToAnchor:_searchBar.bottomAnchor constant:4],
        [chipsScroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [chipsScroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [chipsScroll.heightAnchor constraintEqualToConstant:34],

        [chipsRow.leadingAnchor constraintEqualToAnchor:chipsScroll.contentLayoutGuide.leadingAnchor constant:SGRSideMargin],
        [chipsRow.trailingAnchor constraintEqualToAnchor:chipsScroll.contentLayoutGuide.trailingAnchor constant:-SGRSideMargin],
        [chipsRow.topAnchor constraintEqualToAnchor:chipsScroll.contentLayoutGuide.topAnchor],
        [chipsRow.bottomAnchor constraintEqualToAnchor:chipsScroll.contentLayoutGuide.bottomAnchor],
        [chipsRow.heightAnchor constraintEqualToAnchor:chipsScroll.frameLayoutGuide.heightAnchor],

        [_resultsView.topAnchor constraintEqualToAnchor:chipsScroll.bottomAnchor constant:8],
        [_resultsView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_resultsView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_resultsView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    if (_initialQuery.length) {
        _searchBar.text = _initialQuery;
        [_resultsView runSearch:_initialQuery];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!_searchBar.text.length && !_initialQuery.length) {
        [_searchBar becomeFirstResponder];
    }
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)presetChipTapped:(UIButton *)sender {
    NSString *tag = sender.accessibilityIdentifier ?: sender.configuration.attributedTitle.string;
    if (!tag.length) return;
    _searchBar.text = tag;
    [_searchBar resignFirstResponder];
    [_resultsView runSearch:tag];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    if (_pendingDebounce) {
        dispatch_block_cancel(_pendingDebounce);
        _pendingDebounce = nil;
    }
    NSString *query = [searchText copy];
    __weak typeof(self) weakSelf = self;
    dispatch_block_t block = dispatch_block_create(0, ^{
        [weakSelf.resultsView runSearch:query];
    });
    _pendingDebounce = block;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.38 * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    if (_pendingDebounce) {
        dispatch_block_cancel(_pendingDebounce);
        _pendingDebounce = nil;
    }
    [searchBar resignFirstResponder];
    [_resultsView runSearch:searchBar.text];
}

@end

void SGRPresentYouTubeSearch(UIViewController *presenter) {
    SGRPresentYouTubeSearchQuery(presenter, nil);
}

void SGRPresentYouTubeSearchQuery(UIViewController *presenter, NSString *initialQuery) {
    UIViewController *host = presenter ?: SGTopController();
    while (host.presentedViewController) host = host.presentedViewController;
    if (!host) return;
    SGRYouTubeSearchSheetController *vc = [SGRYouTubeSearchSheetController new];
    vc.initialQuery = initialQuery;
    vc.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sheet = vc.sheetPresentationController;
    if (sheet) {
        sheet.detents = @[UISheetPresentationControllerDetent.largeDetent, UISheetPresentationControllerDetent.mediumDetent];
        sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
        sheet.prefersGrabberVisible = YES;
        sheet.preferredCornerRadius = 28;
    }
    SGPresentDark(vc);
    [host presentViewController:vc animated:YES completion:nil];
}

#pragma mark - Browse Page Header Entry (Search Tab)

static void ytBrowseButtonTapped(UIButton *sender) {
    UIViewController *presenter = nil;
    for (UIResponder *r = sender; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) {
            presenter = (UIViewController *)r;
            break;
        }
    }
    SGRPresentYouTubeSearch(presenter);
}

@interface SGRYTBrowseTapProxy : NSObject
@end
@implementation SGRYTBrowseTapProxy
+ (instancetype)shared {
    static SGRYTBrowseTapProxy *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [SGRYTBrowseTapProxy new]; });
    return s;
}
- (void)handleTap:(UIButton *)sender {
    ytBrowseButtonTapped(sender);
}
@end

static void layoutBrowseSearchButton(UIView *root) {
    if (!root) return;
    UIView *row = SGRFindByIdentifier(root, @"SearchToolBar.Header", &kBrowseRowKey);
    if (!row || row.bounds.size.width < 120) return;

    UIButton *btn = objc_getAssociatedObject(row, &kBrowseBtnKey);
    if (!SGEnabled(SGKeyYouTubeEnabled)) {
        if (btn) btn.hidden = YES;
        return;
    }

    if (!btn) {
        btn = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImageSymbolConfiguration *sym = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIFontWeightSemibold];
        [btn setImage:[UIImage systemImageNamed:@"play.rectangle.fill" withConfiguration:sym] forState:UIControlStateNormal];
        btn.tintColor = UIColor.whiteColor;
        btn.accessibilityLabel = @"Search YouTube";
        [btn addTarget:[SGRYTBrowseTapProxy shared] action:@selector(handleTap:) forControlEvents:UIControlEventTouchUpInside];
        // Add as a regular subview (never arrangedSubview) so SearchPage.x does not vanish it.
        [row addSubview:btn];
        objc_setAssociatedObject(row, &kBrowseBtnKey, btn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    btn.hidden = NO;

    __block UIView *avatar = nil;
    SGForEachView(row, ^(UIView *v) {
        if (avatar) return;
        if ([NSStringFromClass(v.class) containsString:@"AdaptiveFaceContainer"] && v.bounds.size.width > 10) {
            avatar = v;
        }
    });

    CGFloat side = SGRGlassCircleSize; // 44
    CGFloat rightEdge = avatar ? CGRectGetMinX(avatar.frame) - 8 : row.bounds.size.width;
    CGRect target = CGRectMake(MAX(0, rightEdge - side), round(CGRectGetMidY(row.bounds) - side / 2.0), side, side);
    if (!CGRectEqualToRect(btn.frame, target)) {
        btn.frame = target;
    }
    SGRGlassInside(btn, &kBrowseBtnGlassKey, side);
    [row bringSubviewToFront:btn];
}

%hook _TtC21Browse_BrowsePageImpl24BrowsePageViewController
- (void)viewDidLayoutSubviews {
    %orig;
    layoutBrowseSearchButton(((UIViewController *)self).viewIfLoaded);
}
%end

#pragma mark - Unified Spotify | YouTube Toggle in Search Results Header

static char kSearchInsetDeltaKey, kSearchOrigYKey, kSearchHostWatchedKey;
static const CGFloat kScopeBandHeight = 44.0; // 6pt top + 32pt segment + 6pt bottom

@interface SGRHeaderUnifiedState : NSObject
@property (nonatomic, weak) UIViewController *headerVC;
@property (nonatomic, strong) SGRMediaModeSegment *scopeSegment;
@property (nonatomic, strong) UIView *scopeBackdrop;
@property (nonatomic, strong) CAGradientLayer *backdropGrad;
@property (nonatomic, strong) SGRYouTubeSearchResultsView *resultsView;
@property (nonatomic) BOOL youtubeMode;
@property (nonatomic, copy) NSString *lastSearchedQuery;
@property (nonatomic, strong) id textObserver;
@property (nonatomic, strong) dispatch_block_t debounceBlock;
@end

static NSString *ytExtractQueryFromHeader(UIView *headerView) {
    if (!headerView) return @"";
    __block NSString *found = nil;
    SGForEachView(headerView, ^(UIView *v) {
        if (found) return;
        if ([v isKindOfClass:UITextField.class]) {
            NSString *t = ((UITextField *)v).text;
            if (t.length) found = t;
        } else if ([v isKindOfClass:UITextView.class]) {
            NSString *t = ((UITextView *)v).text;
            if (t.length) found = t;
        }
    });
    return found ?: @"";
}

@implementation SGRHeaderUnifiedState

- (void)dealloc {
    if (_textObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:_textObserver];
    }
    id obs2 = objc_getAssociatedObject(self, &kObs2Key);
    if (obs2) {
        [NSNotificationCenter.defaultCenter removeObserver:obs2];
    }
    if (_debounceBlock) {
        dispatch_block_cancel(_debounceBlock);
    }
}

- (void)spotifyTapped {
    if (!_youtubeMode) return;
    _youtubeMode = NO;
    [_scopeSegment setSelectedIndex:0 animated:YES];
    SGRAnimate(SGRMotionRespond, ^{
        self.resultsView.alpha = 0.0;
    }, ^(BOOL finished) {
        if (!self.youtubeMode) self.resultsView.hidden = YES;
    });
}

- (void)youtubeTapped {
    if (!_youtubeMode) {
        _youtubeMode = YES;
        [_scopeSegment setSelectedIndex:1 animated:YES];
        _resultsView.hidden = NO;
        _resultsView.alpha = 0.0;
        SGRAnimate(SGRMotionRespond, ^{
            self.resultsView.alpha = 1.0;
        }, nil);
    }
    [self triggerSearchImmediate:YES];
}

- (void)triggerSearchImmediate:(BOOL)immediate {
    NSString *q = ytExtractQueryFromHeader(_headerVC.viewIfLoaded);
    if (_debounceBlock) {
        dispatch_block_cancel(_debounceBlock);
        _debounceBlock = nil;
    }
    if (!immediate) {
        __weak typeof(self) weakSelf = self;
        dispatch_block_t block = dispatch_block_create(0, ^{
            typeof(self) s = weakSelf;
            if (!s || !s.youtubeMode) return;
            NSString *live = ytExtractQueryFromHeader(s.headerVC.viewIfLoaded);
            if (![live isEqualToString:s.lastSearchedQuery] || !live.length) {
                s.lastSearchedQuery = live;
                [s.resultsView runSearch:live];
            }
        });
        _debounceBlock = block;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.38 * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
        return;
    }
    if (![q isEqualToString:_lastSearchedQuery] || _resultsView.results.count == 0) {
        _lastSearchedQuery = q;
        [_resultsView runSearch:q];
    }
}

@end

static void adjustSearchContentInHost(UIView *hostView, UIView *headerView,
                                      UIView *scopeBackdrop, UIView *scopeSegment, UIView *resultsView,
                                      CGFloat headerBottom, CGFloat bandHeight) {
    CGFloat hostH = hostView.bounds.size.height;
    for (UIView *sub in hostView.subviews) {
        if (sub == headerView || sub == scopeBackdrop || sub == scopeSegment || sub == resultsView) continue;
        if (sub.frame.origin.y >= headerBottom - 6.0 && sub.bounds.size.height > 120.0) {
            NSNumber *origY = objc_getAssociatedObject(sub, &kSearchOrigYKey);
            if (!origY) {
                origY = @(sub.frame.origin.y);
                objc_setAssociatedObject(sub, &kSearchOrigYKey, origY, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            CGFloat targetY = origY.doubleValue + bandHeight;
            CGFloat targetH = MAX(0.0, hostH - targetY);
            if (fabs(sub.frame.origin.y - targetY) > 0.5 || fabs(sub.frame.size.height - targetH) > 0.5) {
                sub.frame = CGRectMake(sub.frame.origin.x, targetY, sub.frame.size.width, targetH);
            }
            continue;
        }
        SGForEachView(sub, ^(UIView *v) {
            if (![v isKindOfClass:UIScrollView.class]) return;
            UIScrollView *sv = (UIScrollView *)v;
            if (sv.bounds.size.height < 120.0 || [sv isDescendantOfView:headerView]) return;
            if (sv.contentSize.width > sv.bounds.size.width + 20.0 && sv.contentSize.height <= sv.bounds.size.height) return;

            NSNumber *applied = objc_getAssociatedObject(sv, &kSearchInsetDeltaKey);
            CGFloat prevDelta = applied ? applied.doubleValue : 0.0;
            BOOL spotifyResetInset = (bandHeight > 0.5 && prevDelta > 0.5 && sv.contentInset.top < headerBottom + bandHeight * 0.5);

            if (fabs(prevDelta - bandHeight) > 0.5 || spotifyResetInset) {
                CGFloat baseTop = spotifyResetInset ? sv.contentInset.top : (sv.contentInset.top - prevDelta);
                CGFloat newTop = baseTop + bandHeight;
                BOOL wasAtTop = (!sv.isDragging && !sv.isDecelerating && sv.contentOffset.y <= -sv.contentInset.top + 8.0);
                objc_setAssociatedObject(sv, &kSearchInsetDeltaKey, @(bandHeight), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                UIEdgeInsets ins = sv.contentInset;
                ins.top = newTop;
                sv.contentInset = ins;
                UIEdgeInsets ind = sv.verticalScrollIndicatorInsets;
                ind.top = newTop;
                sv.verticalScrollIndicatorInsets = ind;
                if (wasAtTop) {
                    sv.contentOffset = CGPointMake(sv.contentOffset.x, -newTop);
                }
            }
        });
    }
}

static void layoutUnifiedHeader(UIViewController *headerVC) {
    UIView *headerView = headerVC.viewIfLoaded;
    UIView *hostView = headerVC.parentViewController.viewIfLoaded;
    if (!headerView || !hostView || !headerView.window) return;

    SGRHeaderUnifiedState *state = objc_getAssociatedObject(headerVC, &kHeaderStateKey);
    if (!SGEnabled(SGKeyYouTubeEnabled)) {
        if (state) {
            state.scopeSegment.hidden = YES;
            state.scopeBackdrop.hidden = YES;
            state.resultsView.hidden = YES;
            state.youtubeMode = NO;
            CGRect headerFrame = [headerView.superview convertRect:headerView.frame toView:hostView];
            adjustSearchContentInHost(hostView, headerView, state.scopeBackdrop, state.scopeSegment, state.resultsView,
                                      CGRectGetMaxY(headerFrame), 0.0);
        }
        return;
    }

    if (!state) {
        state = [SGRHeaderUnifiedState new];
        state.headerVC = headerVC;

        UIView *backdrop = [UIView new];
        backdrop.userInteractionEnabled = NO;
        CAGradientLayer *grad = [CAGradientLayer layer];
        grad.colors = @[
            (id)UIColor.blackColor.CGColor,
            (id)UIColor.blackColor.CGColor,
            (id)[UIColor.blackColor colorWithAlphaComponent:0.0].CGColor,
        ];
        grad.locations = @[@0.0, @0.84, @1.0];
        [backdrop.layer addSublayer:grad];
        state.scopeBackdrop = backdrop;
        state.backdropGrad = grad;
        [hostView addSubview:backdrop];

        __weak SGRHeaderUnifiedState *weakStateForSeg = state;
        SGRMediaModeSegment *seg = [[SGRMediaModeSegment alloc] initWithLeftTitle:@"Spotify" rightTitle:@"YouTube" width:176.0];
        seg.selectedIndex = 0;
        seg.onSelect = ^(NSInteger idx) {
            if (idx == 1) [weakStateForSeg youtubeTapped];
            else [weakStateForSeg spotifyTapped];
        };
        state.scopeSegment = seg;
        [hostView addSubview:seg];

        SGRYouTubeSearchResultsView *results = [SGRYouTubeSearchResultsView new];
        results.hidden = YES;
        results.alpha = 0.0;
        results.onPickCandidate = ^(SGYouTubeCandidate *candidate) {
            [[SGYouTubeTransport shared] playCandidate:candidate];
            SGRPresentYouTubeFullPlayer();
        };
        state.resultsView = results;
        [hostView addSubview:results];

        __weak SGRHeaderUnifiedState *weakState = state;
        void (^textChanged)(NSNotification *) = ^(NSNotification *note) {
            UIView *inputView = [note.object isKindOfClass:UIView.class] ? (UIView *)note.object : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                SGRHeaderUnifiedState *s = weakState;
                if (!s) return;
                layoutUnifiedHeader(s.headerVC);
                if (!s.youtubeMode) return;
                UIView *hv = s.headerVC.viewIfLoaded;
                if (hv && inputView && !SGIsInside(inputView, hv)) return;
                [s triggerSearchImmediate:NO];
            });
        };
        id obs1 = [NSNotificationCenter.defaultCenter addObserverForName:UITextFieldTextDidChangeNotification object:nil queue:nil usingBlock:textChanged];
        id obs2 = [NSNotificationCenter.defaultCenter addObserverForName:UITextViewTextDidChangeNotification object:nil queue:nil usingBlock:textChanged];
        state.textObserver = obs1;
        objc_setAssociatedObject(state, &kObs2Key, obs2, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        if (!objc_getAssociatedObject(hostView, &kSearchHostWatchedKey)) {
            objc_setAssociatedObject(hostView, &kSearchHostWatchedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            __weak UIViewController *weakHVC = headerVC;
            SGRObserveLayout(hostView, ^(UIView *laidOut) {
                UIViewController *strongHVC = weakHVC;
                if (strongHVC) layoutUnifiedHeader(strongHVC);
            });
        }

        objc_setAssociatedObject(headerVC, &kHeaderStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    state.scopeSegment.hidden = NO;
    state.scopeBackdrop.hidden = NO;

    CGRect headerFrame = [headerView.superview convertRect:headerView.frame toView:hostView];
    CGFloat headerBottom = CGRectGetMaxY(headerFrame);
    CGFloat segH = 32.0;
    CGFloat segW = 176.0;
    CGFloat segY = headerBottom + 6.0;
    CGRect segFrame = CGRectMake(round((hostView.bounds.size.width - segW) * 0.5), segY, segW, segH);
    if (!CGRectEqualToRect(state.scopeSegment.frame, segFrame)) {
        state.scopeSegment.frame = segFrame;
    }

    CGFloat scopeBottom = headerBottom + kScopeBandHeight;
    CGRect backdropFrame = CGRectMake(0, 0, hostView.bounds.size.width, scopeBottom + 8.0);
    if (!CGRectEqualToRect(state.scopeBackdrop.frame, backdropFrame)) {
        state.scopeBackdrop.frame = backdropFrame;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        state.backdropGrad.frame = state.scopeBackdrop.bounds;
        [CATransaction commit];
    }

    CGRect resFrame = CGRectMake(0, scopeBottom, hostView.bounds.size.width, MAX(0, hostView.bounds.size.height - scopeBottom));
    if (!CGRectEqualToRect(state.resultsView.frame, resFrame)) {
        state.resultsView.frame = resFrame;
    }

    adjustSearchContentInHost(hostView, headerView, state.scopeBackdrop, state.scopeSegment, state.resultsView,
                              headerBottom, kScopeBandHeight);

    [hostView bringSubviewToFront:state.scopeBackdrop];
    if (state.youtubeMode) [hostView bringSubviewToFront:state.resultsView];
    [hostView bringSubviewToFront:headerView];
    [hostView bringSubviewToFront:state.scopeSegment];
}

%hook _TtC18Search_FeatureImpl20HeaderViewController
- (void)viewDidLayoutSubviews {
    %orig;
    layoutUnifiedHeader((UIViewController *)self);
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    __weak UIViewController *weakSelf = (UIViewController *)self;
    layoutUnifiedHeader((UIViewController *)self);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf) layoutUnifiedHeader(weakSelf);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.20 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf) layoutUnifiedHeader(weakSelf);
    });
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    SGRHeaderUnifiedState *state = objc_getAssociatedObject(self, &kHeaderStateKey);
    if (state.debounceBlock) {
        dispatch_block_cancel(state.debounceBlock);
        state.debounceBlock = nil;
    }
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    SGYouTubeRegisterOpenSearchHandler(^(UIViewController *presenter) {
        SGRPresentYouTubeSearch(presenter);
    });
    SGRegisterVitrineURIHandler(^BOOL(NSURL *uri) {
        NSString *abs = uri.absoluteString;
        if (![abs hasPrefix:@"spotify:vitrine:youtube"]) return NO;
        if ([abs hasPrefix:@"spotify:vitrine:youtube:"]) {
            NSString *vid = [abs substringFromIndex:@"spotify:vitrine:youtube:".length];
            if (vid.length >= 11) {
                vid = [vid substringToIndex:11];
                SGYouTubeCandidate *c = [SGYouTubeCandidate new];
                c.videoID = vid;
                c.title = vid;
                c.channelName = @"YouTube";
                c.thumbnailURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", vid]];
                [[SGYouTubeTransport shared] playCandidate:c];
                SGRPresentYouTubeFullPlayer();
                return YES;
            }
        }
        SGRPresentYouTubeSearch(nil);
        return YES;
    });
    %init;
}
