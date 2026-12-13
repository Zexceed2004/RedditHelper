// The "RedditHelper Patches" screen: one switch per feature.
#import <UIKit/UIKit.h>
#import "RHCommon.h"

@interface RHSettingsVC : UITableViewController
@property (nonatomic, copy) NSArray<NSDictionary *> *sections;
@property (nonatomic, copy) NSString *cacheText;
@end

static NSDictionary *T(NSString *title, NSString *sub, NSString *key) { return @{@"t": @"toggle", @"title": title, @"sub": sub ?: @"", @"key": key}; }
static NSDictionary *A(NSString *title, NSString *sub, NSString *act) { return @{@"t": @"action", @"title": title, @"sub": sub ?: @"", @"act": act}; }

@implementation RHSettingsVC

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = @"RedditHelper Patches";
        self.sections = @[
            @{@"h": @"Video & feed", @"rows": @[
                T(@"Skip NSFW popup", @"Auto-continue the “mature content” prompt", RHK_SKIP_NSFW),
                T(@"Same-subreddit swipe", @"Swiping in the video player stays in the same community", RHK_SAME_SUB),
                T(@"Fetch NSFW same-subreddit posts", @"Fills the swipe list from the subreddit itself when Reddit returns none", RHK_SAME_SUB_NSFW),
                T(@"RedGifs original video", @"Play the RedGifs original instead of Reddit's copy", RHK_REDGIFS),
            ]},
            @{@"h": @"GIFs", @"f": @"The Download GIF row only appears in the share sheet when the post you opened it from is a real Reddit GIF (single post or carousel page).", @"rows": @[
                T(@"Download GIF", @"Save Reddit GIFs as .gif from the “More actions” sheet", RHK_GIF_DL),
            ]},
            @{@"h": @"Comments", @"rows": @[
                T(@"Copy text", @"Long-press a post or comment to select and copy its text", RHK_COPY_TEXT),
                T(@"No comment collapse", @"Tapping a comment never collapses the thread", RHK_NO_COLLAPSE),
                T(@"Colored comment lines", @"Depth colors on the comment indentation lines", RHK_COLOR_COMMENTS),
                A(@"Color theme", nil, @"theme"),
            ]},
            @{@"h": @"Navigation", @"rows": @[
                T(@"Hide tab bar while scrolling", @"Hides when you scroll down, returns when you scroll up", RHK_HIDE_TAB),
                A(@"Tab bar style", nil, @"tabmode"),
                T(@"Undo scroll to top", @"Tap the status bar again to return to where you were", RHK_UNDO_SCROLL),
            ]},
            @{@"h": @"Keyboard", @"rows": @[
                T(@"OLED keyboard", @"Pure black keyboard background in dark mode", RHK_OLED_KB),
            ]},
            @{@"h": @"Feed filter", @"f": @"Applied to Reddit's responses before the app shows them. Needs a feed refresh (pull down) to take effect.", @"rows": @[
                T(@"Hide promoted posts", @"Ads in feeds and comment pages", RHK_F_PROMOTED),
                T(@"Hide recommended posts", @"“Because you…” / popular recommendations", RHK_F_RECOMMENDED),
                T(@"Hide livestreams", nil, RHK_F_LIVE),
                T(@"Hide NSFW posts in feeds", nil, RHK_F_NSFW),
                T(@"Hide awards", @"On posts and comments", RHK_F_AWARDS),
                T(@"Hide scores", @"Vote counts on posts and comments", RHK_F_SCORES),
                T(@"Collapse AutoModerator comments", nil, RHK_F_AUTOMOD),
            ]},
            @{@"h": @"Storage", @"rows": @[
                A(@"Clear cache", nil, @"cache"),
                T(@"Clear downloaded video assets on launch", @"Removes Library/…UserManagedAssets… every time Reddit opens", RHK_CLEAR_ASSETS),
            ]},
            @{@"h": @"Location", @"f": @"Reddit sees the coordinate you choose. Turn it off here or inside the map screen.", @"rows": @[
                T(@"Fake location", @"Report a fixed GPS position to Reddit", RHK_LOC_ON),
                A(@"Choose location on map…", nil, @"map"),
            ]},
            @{@"h": @"Debug", @"f": @"Settings that change hooks are safest after fully closing and reopening Reddit.", @"rows": @[
                T(@"Write debug log", @"Documents/RedditHelper.log", RHK_DEBUG_LOG),
                A(@"Add marker to log", @"Tap this right after something goes wrong", @"mark"),
                A(@"Share debug log", nil, @"share"),
                A(@"Delete debug log", nil, @"deletelog"),
            ]},
        ];
        self.cacheText = @"…";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    [self refreshCacheSize];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)refreshCacheSize {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        unsigned long long b = RHCacheSizeBytes();
        NSString *s = [NSByteCountFormatter stringFromByteCount:(long long)b countStyle:NSByteCountFormatterCountStyleFile];
        dispatch_async(dispatch_get_main_queue(), ^{ self.cacheText = s; [self.tableView reloadData]; });
    });
}

#pragma mark table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return self.sections.count; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [self.sections[s][@"rows"] count]; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return self.sections[s][@"h"]; }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s { return self.sections[s][@"f"]; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *row = self.sections[ip.section][@"rows"][ip.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.textLabel.text = row[@"title"];
    cell.detailTextLabel.text = [row[@"sub"] length] ? row[@"sub"] : nil;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    if ([row[@"t"] isEqualToString:@"toggle"]) {
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = RHPrefBool(row[@"key"]);
        sw.tag = ip.section * 1000 + ip.row;
        [sw addTarget:self action:@selector(switched:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        NSString *act = row[@"act"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if ([act isEqualToString:@"cache"]) { cell.detailTextLabel.text = self.cacheText; cell.accessoryType = UITableViewCellAccessoryNone; }
        if ([act isEqualToString:@"tabmode"]) cell.detailTextLabel.text = [RHPrefString(RHK_TAB_MODE) capitalizedString];
        if ([act isEqualToString:@"theme"]) cell.detailTextLabel.text = [RHPrefString(RHK_COLOR_THEME) capitalizedString];
        if ([act isEqualToString:@"map"] && RHLocationSpoofActive())
            cell.detailTextLabel.text = [NSString stringWithFormat:@"%.4f, %.4f", RHPrefDouble(RHK_LOC_LAT), RHPrefDouble(RHK_LOC_LON)];
        if ([act isEqualToString:@"deletelog"]) cell.textLabel.textColor = [UIColor systemRedColor];
        if ([act isEqualToString:@"cache"]) cell.textLabel.textColor = [UIColor systemRedColor];
    }
    return cell;
}

- (void)switched:(UISwitch *)sw {
    NSDictionary *row = self.sections[sw.tag / 1000][@"rows"][sw.tag % 1000];
    RHPrefSetBool(row[@"key"], sw.on);
    RHLog(@"settings: %@ = %d", row[@"key"], sw.on);
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *row = self.sections[ip.section][@"rows"][ip.row];
    NSString *act = row[@"act"];
    if (!act) return;
    if ([act isEqualToString:@"cache"]) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Clear cache?" message:@"Removes Reddit's cached images and videos. You stay signed in." preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:@"Clear" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ RHClearCaches(); dispatch_async(dispatch_get_main_queue(), ^{ [self refreshCacheSize]; RHToast(@"Cache cleared"); }); });
        }]];
        [self presentViewController:a animated:YES completion:nil];
    } else if ([act isEqualToString:@"theme"]) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Comment colors" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
        for (NSString *t in @[@"classic", @"ocean", @"colorblind"]) {
            [a addAction:[UIAlertAction actionWithTitle:[t capitalizedString] style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                RHPrefSetString(RHK_COLOR_THEME, t);
                [self.tableView reloadData];
            }]];
        }
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        a.popoverPresentationController.sourceView = self.view;
        a.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2, 1, 1);
        [self presentViewController:a animated:YES completion:nil];
    } else if ([act isEqualToString:@"tabmode"]) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Tab bar style" message:@"Slide moves it off screen, Fade makes it invisible, Both does both. If one misbehaves, try another." preferredStyle:UIAlertControllerStyleActionSheet];
        for (NSString *t in @[@"slide", @"fade", @"both"]) {
            [a addAction:[UIAlertAction actionWithTitle:[t capitalizedString] style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                RHPrefSetString(RHK_TAB_MODE, t);
                [self.tableView reloadData];
            }]];
        }
        [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
        a.popoverPresentationController.sourceView = self.view;
        a.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2, 1, 1);
        [self presentViewController:a animated:YES completion:nil];
    } else if ([act isEqualToString:@"map"]) {
        RHPresentMapPicker();
    } else if ([act isEqualToString:@"share"]) {
        NSString *p = RHLogPath();
        if (![[NSFileManager defaultManager] fileExistsAtPath:p]) { RHToast(@"No log yet"); return; }
        UIActivityViewController *av = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:p]] applicationActivities:nil];
        av.popoverPresentationController.sourceView = self.view;
        av.popoverPresentationController.sourceRect = CGRectMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2, 1, 1);
        [self presentViewController:av animated:YES completion:nil];
    } else if ([act isEqualToString:@"mark"]) {
        UIViewController *under = self.presentingViewController;
        while (under.presentedViewController && under.presentedViewController != self.navigationController) under = under.presentedViewController;
        RHLog(@"=== MARKER: something went wrong here (screen under settings: %@) ===", NSStringFromClass([under class]));
        RHToast(@"Marker added");
    } else if ([act isEqualToString:@"deletelog"]) {
        [[NSFileManager defaultManager] removeItemAtPath:RHLogPath() error:nil];
        RHToast(@"Log deleted");
    }
}

@end

void RHPresentSettings(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = RHTopViewController();
        if (!top) return;
        for (UIViewController *p = top; p; p = p.presentingViewController) {
            if ([p isKindOfClass:[UINavigationController class]] && [((UINavigationController *)p).viewControllers.firstObject isKindOfClass:NSClassFromString(@"RHSettingsVC")]) return; // already open
        }
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[RHSettingsVC new]];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [top presentViewController:nav animated:YES completion:nil];
    });
}
