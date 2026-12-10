// RedditHelper 0.7.0 - rootless tweak for Reddit (com.reddit.Reddit)
//  1. Auto-taps "Continue" on the "NSFW community" popup (ImagePopupViewController)
//  2. Full-screen player (swipe feed) limited to the SAME subreddit, also when opened from Home
//  3. RedGifs posts: play the original RedGifs video (with audio) - never blocks the UI any more
//  4. Long-press post/comment text -> sheet with selectable text + "Copy all" (works per comment now)
//  5. Reddit's own "collapse comment" (tap / thread line / long-press) is disabled
//  6. Saving a Reddit GIF ("Download video") saves the real .gif file to Photos instead of an mp4
// Everything is logged to <Reddit app>/Documents/RedditHelper.log

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Photos/Photos.h>
#import <objc/runtime.h>
#import <objc/message.h>

// ---------------- settings ----------------
static const BOOL kAutoSkipNSFWPopup  = YES;
static const BOOL kSameSubredditOnly  = YES;
static const BOOL kRedgifsOriginal    = YES;
static const BOOL kCopyText           = YES;
static const BOOL kNoCommentCollapse  = YES;
static const BOOL kGifDownload        = YES;
static const BOOL kLogScreens         = YES;
static const BOOL kLogNetwork         = YES;
static const BOOL kLogVideoURLs       = YES;

// ---------------- logging ----------------
static dispatch_queue_t RHQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ q = dispatch_queue_create("com.user.reddithelper.log", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static void RHLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void RHLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    dispatch_async(RHQueue(), ^{
        NSString *dir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (!dir) return;
        NSString *path = [dir stringByAppendingPathComponent:@"RedditHelper.log"];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        if ([attrs fileSize] > 1000000) [fm removeItemAtPath:path error:nil];
        NSString *line = [NSString stringWithFormat:@"%.3f %@\n", [[NSDate date] timeIntervalSince1970], msg];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!h) {
            [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
            return;
        }
        [h seekToEndOfFile];
        [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [h closeFile];
    });
}

static NSObject *RHLock(void) {
    static NSObject *o;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ o = [NSObject new]; });
    return o;
}

// ---------------- view helpers ----------------
static void RHCollectViews(UIView *v, NSMutableArray *out, int depth) {
    if (!v || depth > 30 || out.count > 3000) return;
    [out addObject:v];
    for (UIView *s in v.subviews) RHCollectViews(s, out, depth + 1);
}

// ---------------- 1. NSFW community popup ----------------
// From the log: the popup is "ImagePopupViewController" with a title label,
// body text and two BaseButton (UIButton) views: Go Back / Continue.
static CFAbsoluteTime gLastPopupSkip = 0;

static NSString *RHTextOfView(UIView *v) {
    NSString *t = nil;
    if ([v isKindOfClass:[UILabel class]]) t = ((UILabel *)v).text;
    else if ([v isKindOfClass:[UITextView class]]) t = ((UITextView *)v).text;
    else if ([v respondsToSelector:@selector(attributedText)]) {
        id at = [(id)v attributedText];
        if ([at isKindOfClass:[NSAttributedString class]]) t = [(NSAttributedString *)at string];
    }
    if (!t.length && [v respondsToSelector:@selector(text)]) {
        id x = [(id)v text];
        if ([x isKindOfClass:[NSString class]]) t = x;
    }
    return t;
}

static BOOL RHSkipNSFWPopup(UIViewController *vc, BOOL doTap) {
    if (!vc.isViewLoaded) return NO;
    if (doTap && CFAbsoluteTimeGetCurrent() - gLastPopupSkip < 1.0) return NO;

    NSMutableArray *views = [NSMutableArray array];
    RHCollectViews(vc.view, views, 0);
    BOOL nsfw = NO;
    NSMutableArray *buttons = [NSMutableArray array];
    for (UIView *v in views) {
        NSString *t = RHTextOfView(v);
        if (t.length) {
            if ([t rangeOfString:@"NSFW community" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [t rangeOfString:@"NSFW means" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                [t rangeOfString:@"Not Safe For Work" options:NSCaseInsensitiveSearch].location != NSNotFound) nsfw = YES;
        }
        if ([v isKindOfClass:[UIButton class]]) [buttons addObject:v];
    }
    if (!nsfw) return NO;

    __weak UIViewController *wvc = vc;
    if (!doTap) {
        // Phase 1 (viewWillAppear): only hide it, do NOT tap while the screen is still sliding in.
        if (vc.view.alpha != 0) {
            vc.view.alpha = 0;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIViewController *s = wvc;
                if (s && s.view.window && !s.isBeingDismissed) { s.view.alpha = 1; RHLog(@"nsfw popup: still visible after 4s, restored"); }
            });
        }
        return YES;
    }

    UIButton *cont = nil;
    for (UIButton *b in buttons) {
        NSString *t = [b titleForState:UIControlStateNormal] ?: b.titleLabel.text;
        if (t.length && [t rangeOfString:@"Continue" options:NSCaseInsensitiveSearch].location != NSNotFound) { cont = b; break; }
    }
    if (!cont) {
        CGFloat bestX = -1;
        for (UIButton *b in buttons) {
            if (b.bounds.size.width < 60) continue;
            CGPoint p = [b convertPoint:CGPointZero toView:vc.view];
            if (p.x > bestX) { bestX = p.x; cont = b; }
        }
    }
    if (!cont) { RHLog(@"nsfw popup: no Continue button (buttons=%lu)", (unsigned long)buttons.count); return NO; }

    gLastPopupSkip = CFAbsoluteTimeGetCurrent();
    vc.view.alpha = 0;
    [cont sendActionsForControlEvents:UIControlEventTouchUpInside];
    RHLog(@"nsfw popup: tapped Continue (title=%@)", [cont titleForState:UIControlStateNormal] ?: cont.titleLabel.text);

    __weak UIButton *wb = cont;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *s = wvc; UIButton *b = wb;
        if (s && b && s.view.window && !s.isBeingDismissed) [b sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *s = wvc;
        if (s && s.view.window && !s.isBeingDismissed) { s.view.alpha = 1; RHLog(@"nsfw popup: still visible, restored"); }
    });
    return YES;
}

// ---------------- network helpers ----------------
static NSString *RHOpName(NSURLRequest *req) {
    NSString *op = [req valueForHTTPHeaderField:@"X-APOLLO-OPERATION-NAME"] ?: @"";
    if (!op.length && req.HTTPBody.length) {
        id j = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:0 error:nil];
        if ([j isKindOfClass:[NSDictionary class]]) {
            id name = j[@"operationName"];
            if ([name isKindOfClass:[NSString class]]) op = name;
        }
    }
    return op;
}

static BOOL RHInterestingOp(NSString *op) {
    return [op isEqualToString:@"RecommendedMedia"] || [op isEqualToString:@"FeedPostDetailsByIds"];
}

static void RHLogRequest(NSURLRequest *req) {
    if (!kLogNetwork || !req.URL) return;
    NSString *host = req.URL.host.lowercaseString;
    if (!host || [host rangeOfString:@"reddit"].location == NSNotFound) return;
    if ([host rangeOfString:@"redditmedia"].location != NSNotFound) return;
    if ([host rangeOfString:@"redditstatic"].location != NSNotFound) return;
    if ([host hasPrefix:@"w3-reporting"] || [host hasPrefix:@"e."] || [host hasPrefix:@"alb."]) return;
    RHLog(@"net: %@ op=%@", host, RHOpName(req));
}

// ---------------- 3. same-subreddit filter ----------------
static NSString *RHNodeSubredditId(NSDictionary *node) {
    id sr = node[@"subreddit"];
    if ([sr isKindOfClass:[NSDictionary class]]) {
        id i = ((NSDictionary *)sr)[@"id"];
        if ([i isKindOfClass:[NSString class]]) return i;
    }
    id sid = node[@"subredditId"];
    return [sid isKindOfClass:[NSString class]] ? sid : nil;
}

// Our own requests must not be wrapped/filtered again by the hook below.
static NSData *RHSyncFetch(NSURLRequest *req) {
    __block NSData *out = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSMutableDictionary *td = [NSThread currentThread].threadDictionary;
    td[@"rh_internal"] = @YES;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
                                                                 completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        if (!e) out = d;
        dispatch_semaphore_signal(sem);
    }];
    [td removeObjectForKey:@"rh_internal"];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)));
    return out;
}

static NSURLRequest *RHPagedRequest(NSURLRequest *req, NSString *after, NSInteger pageSize, NSString *sort) {
    if (!req.HTTPBody.length) return nil;
    id j = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:NSJSONReadingMutableContainers error:nil];
    if (![j isKindOfClass:[NSMutableDictionary class]]) return nil;
    id vars = j[@"variables"];
    if (![vars isKindOfClass:[NSMutableDictionary class]]) return nil;
    vars[@"pageSize"] = @(pageSize);
    if (after.length) vars[@"after"] = after; else [vars removeObjectForKey:@"after"];
    if (sort.length) vars[@"sort"] = sort;
    NSData *body = [NSJSONSerialization dataWithJSONObject:j options:0 error:nil];
    if (!body) return nil;
    NSMutableURLRequest *m = [req mutableCopy];
    m.HTTPBody = body;
    [m setValue:nil forHTTPHeaderField:@"Content-Length"];
    return m;
}

// When the swipe feed is opened from Home the server mixes subreddits (feedEndpoint HOME).
// Ask for the COMMUNITY feed of the tapped post's subreddit instead.
static NSURLRequest *RHCommunityRequest(NSURLRequest *req) {
    if (!kSameSubredditOnly || !req.HTTPBody.length) return nil;
    id j = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:NSJSONReadingMutableContainers error:nil];
    if (![j isKindOfClass:[NSMutableDictionary class]]) return nil;
    id vars = j[@"variables"];
    if (![vars isKindOfClass:[NSMutableDictionary class]]) return nil;
    id ctx = vars[@"mediaFeedContext"];
    if (![ctx isKindOfClass:[NSMutableDictionary class]]) return nil;
    NSArray *seeds = ctx[@"seedSubredditIds"];
    if (![seeds isKindOfClass:[NSArray class]] || seeds.count != 1) return nil;
    NSString *ep = ctx[@"feedEndpoint"];
    if (![ep isKindOfClass:[NSString class]] || [ep isEqualToString:@"COMMUNITY"]) return nil;
    ctx[@"feedEndpoint"] = @"COMMUNITY";
    NSData *body = [NSJSONSerialization dataWithJSONObject:j options:0 error:nil];
    if (!body) return nil;
    NSMutableURLRequest *m = [req mutableCopy];
    m.HTTPBody = body;
    [m setValue:nil forHTTPHeaderField:@"Content-Length"];
    RHLog(@"feed: rewrote feedEndpoint %@ -> COMMUNITY", ep);
    return m;
}

static id RHParseFeed(NSData *data) {
    id root = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    return [root isKindOfClass:[NSMutableDictionary class]] ? root : nil;
}

static NSMutableDictionary *RHFeedConn(id root) {
    id conn = root[@"data"][@"recommendedMediaFeed"][@"elements"];
    return [conn isKindOfClass:[NSMutableDictionary class]] ? conn : nil;
}

static BOOL RHFeedLooksValid(NSData *d) {
    if (!d.length) return NO;
    id root = RHParseFeed(d);
    return root && RHFeedConn(root) != nil;
}

static void RHStopPaging(NSMutableDictionary *conn) {
    id pi = conn[@"pageInfo"];
    if ([pi isKindOfClass:[NSMutableDictionary class]]) ((NSMutableDictionary *)pi)[@"hasNextPage"] = @NO;
}

// Keeps only posts of the seed subreddit. If the page has too few, fetches more pages ourselves
// (bounded in time). A list with 0/1 usable posts never keeps "hasNextPage" on, so the player
// can not sit on a dark loading screen forever.
static NSData *RHFilterRecommended(NSURLRequest *req, NSData *data) {
    @try {
        if (!kSameSubredditOnly || !data.length || !req.HTTPBody.length) return data;
        id rj = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:0 error:nil];
        if (![rj isKindOfClass:[NSDictionary class]]) return data;
        id ctx = rj[@"variables"][@"mediaFeedContext"];
        NSArray *seeds = ctx[@"seedSubredditIds"];
        NSString *currentPost = ctx[@"postId"];
        if (![seeds isKindOfClass:[NSArray class]] || seeds.count == 0) return data;

        id root = RHParseFeed(data);
        NSMutableDictionary *conn = root ? RHFeedConn(root) : nil;
        if (!conn) { RHLog(@"filter: unexpected shape"); return data; }

        NSMutableArray *kept = [NSMutableArray array];
        NSMutableSet *seenIds = [NSMutableSet set];
        void (^take)(id) = ^(id edgesObj) {
            if (![edgesObj isKindOfClass:[NSArray class]]) return;
            for (id edge in (NSArray *)edgesObj) {
                NSDictionary *node = [edge isKindOfClass:[NSDictionary class]] ? edge[@"node"] : nil;
                if (![node isKindOfClass:[NSDictionary class]]) continue;
                NSString *nid = node[@"id"];
                if ([nid isKindOfClass:[NSString class]]) {
                    if ([seenIds containsObject:nid]) continue;
                    [seenIds addObject:nid];
                }
                if ([nid isKindOfClass:[NSString class]] && [nid isEqualToString:currentPost]) { [kept addObject:edge]; continue; }
                if ([node[@"__typename"] isEqual:@"AdPost"]) continue;
                NSString *sid = RHNodeSubredditId(node);
                if (sid && [seeds containsObject:sid]) [kept addObject:edge];
            }
        };

        NSUInteger firstCount = [conn[@"edges"] count];
        take(conn[@"edges"]);
        RHLog(@"filter: page1 edges %lu -> kept %lu (seeds=%@)", (unsigned long)firstCount, (unsigned long)kept.count, [seeds componentsJoinedByString:@","]);

        const double kBudget = 5.5;                       // seconds the player may wait for us in total
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        int pages = 0, dry = 0;
        BOOL mixedFeeds = NO;
        NSDictionary *pi = conn[@"pageInfo"];
        while (kept.count < 8 && pages < 6 && dry < 2 && CFAbsoluteTimeGetCurrent() - t0 < kBudget &&
               [pi isKindOfClass:[NSDictionary class]] && [pi[@"hasNextPage"] boolValue] &&
               [pi[@"endCursor"] isKindOfClass:[NSString class]]) {
            NSURLRequest *r2 = RHPagedRequest(req, pi[@"endCursor"], 50, nil);
            if (!r2) break;
            NSData *d2 = RHSyncFetch(r2);
            id root2 = d2 ? RHParseFeed(d2) : nil;
            NSMutableDictionary *conn2 = root2 ? RHFeedConn(root2) : nil;
            if (!conn2) { RHLog(@"filter: extra page %d failed", pages + 1); break; }
            NSUInteger before = kept.count;
            take(conn2[@"edges"]);
            pi = conn2[@"pageInfo"];
            if ([pi isKindOfClass:[NSDictionary class]]) conn[@"pageInfo"] = pi;
            pages++;
            dry = (kept.count == before) ? dry + 1 : 0;
            RHLog(@"filter: extra page %d edges %lu -> +%lu kept", pages, (unsigned long)[conn2[@"edges"] count], (unsigned long)(kept.count - before));
        }

        // Still (almost) nothing from this subreddit: try other sort orders of the same community.
        if (kept.count < 4) {
            for (NSString *sort in @[@"HOT", @"NEW", @"TOP"]) {
                if (kept.count >= 8 || CFAbsoluteTimeGetCurrent() - t0 >= kBudget) break;
                NSURLRequest *r3 = RHPagedRequest(req, nil, 50, sort);
                if (!r3) break;
                NSData *d3 = RHSyncFetch(r3);
                id root3 = d3 ? RHParseFeed(d3) : nil;
                NSMutableDictionary *conn3 = root3 ? RHFeedConn(root3) : nil;
                if (!conn3) { RHLog(@"filter: sort %@ not accepted", sort); continue; }
                NSUInteger before = kept.count;
                take(conn3[@"edges"]);
                mixedFeeds = YES;
                RHLog(@"filter: sort %@ edges %lu -> +%lu kept", sort, (unsigned long)[conn3[@"edges"] count], (unsigned long)(kept.count - before));
            }
        }

        if (kept.count == 0) {
            // We cannot even find the current post: leave Reddit's list alone instead of a dead screen.
            RHLog(@"filter: nothing usable - leaving list unfiltered");
            return data;
        }
        conn[@"edges"] = kept;
        if (kept.count <= 1 || mixedFeeds) RHStopPaging(conn);   // no endless "load more" spinner
        RHLog(@"filter: final kept %lu after %d extra pages (mixed=%d)", (unsigned long)kept.count, pages, mixedFeeds);
        NSData *out = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
        return out ?: data;
    } @catch (NSException *e) {
        RHLog(@"filter exception: %@", e);
        return data;
    }
}

// ---------------- 4. RedGifs original video ----------------
static NSMutableDictionary *gVRedditToRedgifs;   // v.redd.it id -> redgifs id
static NSMutableDictionary *gRedgifsURLs;        // redgifs id   -> mp4 NSURL
static NSMutableSet *gRedgifsInFlight;
static NSMutableDictionary *gRedgifsFailed;   // id -> NSDate of failure
static NSString *gRGToken;
static NSDate *gRGTokenDate;

static void RHInitMaps(void) {
    static dispatch_once_t t;
    dispatch_once(&t, ^{
        gVRedditToRedgifs = [NSMutableDictionary dictionary];
        gRedgifsURLs = [NSMutableDictionary dictionary];
        gRedgifsInFlight = [NSMutableSet set];
        gRedgifsFailed = [NSMutableDictionary dictionary];
    });
}

static NSDate *gRGBackoffUntil;
static int gRGFailLogs = 0;

static NSData *RHSyncGet(NSURL *url, NSString *token, NSInteger *statusOut, double timeout) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url];
    r.timeoutInterval = timeout;
    [r setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 15_8 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.6 Mobile/15E148 Safari/604.1" forHTTPHeaderField:@"User-Agent"];
    if (token) [r setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    __block NSData *out = nil;
    __block NSInteger st = 0;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSMutableDictionary *td = [NSThread currentThread].threadDictionary;
    td[@"rh_internal"] = @YES;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        out = d;
        if ([resp isKindOfClass:[NSHTTPURLResponse class]]) st = ((NSHTTPURLResponse *)resp).statusCode;
        dispatch_semaphore_signal(sem);
    }];
    [td removeObjectForKey:@"rh_internal"];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((timeout + 1) * NSEC_PER_SEC)));
    if (statusOut) *statusOut = st;
    return out;
}

static NSString *RHGetRedgifsToken(void) {
    @synchronized (RHLock()) {
        if (gRGToken && gRGTokenDate && [[NSDate date] timeIntervalSinceDate:gRGTokenDate] < 1200) return gRGToken;
    }
    NSInteger st = 0;
    NSData *d = RHSyncGet([NSURL URLWithString:@"https://api.redgifs.com/v2/auth/temporary"], nil, &st, 4);
    id j = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    NSString *t = [j isKindOfClass:[NSDictionary class]] ? j[@"token"] : nil;
    if ([t isKindOfClass:[NSString class]] && t.length) {
        @synchronized (RHLock()) { gRGToken = t; gRGTokenDate = [NSDate date]; }
        return t;
    }
    RHLog(@"redgifs token fail status=%ld", (long)st);
    if (st == 429 || st == 403) @synchronized (RHLock()) { gRGBackoffUntil = [NSDate dateWithTimeIntervalSinceNow:90]; }
    return nil;
}

static BOOL RHRedgifsInFlight(NSString *rid) {
    @synchronized (RHLock()) { return [gRedgifsInFlight containsObject:rid]; }
}

// Runs on the calling thread. Returns the mp4 URL or nil. Never called on the network delegate queue.
static NSURL *RHLookupRedgifsSync(NSString *rid) {
    RHInitMaps();
    @synchronized (RHLock()) {
        NSURL *cached = gRedgifsURLs[rid];
        if (cached) return cached;
        if (gRGBackoffUntil && [gRGBackoffUntil timeIntervalSinceNow] > 0) return nil;
        NSDate *failedAt = gRedgifsFailed[rid];
        if (failedAt && [[NSDate date] timeIntervalSinceDate:failedAt] < 30) return nil;
        if ([gRedgifsInFlight containsObject:rid]) return nil;
        [gRedgifsInFlight addObject:rid];
    }
    NSURL *result = nil;
    NSString *tok = RHGetRedgifsToken();
    if (tok) {
        NSInteger st = 0;
        NSData *d = RHSyncGet([NSURL URLWithString:[@"https://api.redgifs.com/v2/gifs/" stringByAppendingString:rid]], tok, &st, 4);
        id j = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        NSDictionary *urls = ([j isKindOfClass:[NSDictionary class]] && [j[@"gif"] isKindOfClass:[NSDictionary class]]) ? j[@"gif"][@"urls"] : nil;
        NSString *mp4 = nil;
        if ([urls isKindOfClass:[NSDictionary class]]) mp4 = [urls[@"hd"] isKindOfClass:[NSString class]] ? urls[@"hd"] : urls[@"sd"];
        if ([mp4 isKindOfClass:[NSString class]] && mp4.length) {
            result = [NSURL URLWithString:mp4];
            RHLog(@"redgifs resolved %@ -> %@", rid, mp4);
        } else {
            if (gRGFailLogs < 10) {
                gRGFailLogs++;
                RHLog(@"redgifs lookup FAILED %@ status=%ld body=%@", rid, (long)st, d.length ? [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(0, MIN((NSUInteger)200, d.length))] encoding:NSUTF8StringEncoding] : @"(empty)");
            }
            if (st == 429 || st == 401 || st == 403) {
                @synchronized (RHLock()) { gRGBackoffUntil = [NSDate dateWithTimeIntervalSinceNow:90]; gRGToken = nil; }
                RHLog(@"redgifs: backing off 90s (status %ld)", (long)st);
            }
        }
    }
    @synchronized (RHLock()) {
        [gRedgifsInFlight removeObject:rid];
        if (result) gRedgifsURLs[rid] = result; else gRedgifsFailed[rid] = [NSDate date];
    }
    return result;
}

static NSString *RHIndexPost(NSDictionary *post) {
    RHInitMaps();
    NSData *nd = [NSJSONSerialization dataWithJSONObject:post options:0 error:nil];
    if (!nd) return nil;
    NSString *s = [[NSString alloc] initWithData:nd encoding:NSUTF8StringEncoding];
    if (!s) return nil;
    static NSRegularExpression *reRed, *reV;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        reRed = [NSRegularExpression regularExpressionWithPattern:@"redgifs\\.com\\\\?/(?:watch|ifr)\\\\?/([A-Za-z0-9]+)" options:0 error:nil];
        reV = [NSRegularExpression regularExpressionWithPattern:@"v\\.redd\\.it\\\\?/([a-z0-9]+)\\\\?/" options:0 error:nil];
    });
    NSRange full = NSMakeRange(0, s.length);
    NSTextCheckingResult *mr = [reRed firstMatchInString:s options:0 range:full];
    if (!mr) {
        static int unmatchedLogs = 0;
        if (unmatchedLogs < 15 && [s containsString:@"\"isGif\":true"]) {
            unmatchedLogs++;
            NSString *ob = [[post[@"outboundLink"] description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
            RHLog(@"gif post without redgifs link: id=%@ domain=%@ outbound=%@", post[@"id"], post[@"domain"],
                  ob.length > 140 ? [ob substringToIndex:140] : ob);
        }
        return nil;
    }
    NSString *rid = [[s substringWithRange:[mr rangeAtIndex:1]] lowercaseString];
    NSArray *vms = [reV matchesInString:s options:0 range:full];
    if (vms.count == 0) return nil;
    BOOL added = NO;
    @synchronized (RHLock()) {
        for (NSTextCheckingResult *m in vms) {
            NSString *vid = [s substringWithRange:[m rangeAtIndex:1]];
            if (!gVRedditToRedgifs[vid]) { gVRedditToRedgifs[vid] = rid; added = YES; }
        }
    }
    if (added) RHLog(@"redgifs map: reddit video(s) -> %@", rid);
    return added ? rid : nil;
}

static dispatch_queue_t RHPrefetchQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ q = dispatch_queue_create("com.user.reddithelper.prefetch", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static void RHIndexResponse(NSData *data) {
    __block int prefetch = 0;
    // Resolve the RedGifs originals of the whole page in the background (one after another),
    // so swiping to the next video never has to wait for a lookup.
    void (^note)(NSString *) = ^(NSString *rid) {
        if (rid && prefetch < 30) {
            prefetch++;
            dispatch_async(RHPrefetchQueue(), ^{ RHLookupRedgifsSync(rid); });
        }
    };
    @try {
        id j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![j isKindOfClass:[NSDictionary class]]) return;
        id d = j[@"data"];
        id posts = d[@"postsInfoByIds"];
        if ([posts isKindOfClass:[NSArray class]]) {
            for (id p in posts) if ([p isKindOfClass:[NSDictionary class]]) note(RHIndexPost(p));
        }
        id edges = d[@"recommendedMediaFeed"][@"elements"][@"edges"];
        if ([edges isKindOfClass:[NSArray class]]) {
            for (id e in edges) {
                id node = [e isKindOfClass:[NSDictionary class]] ? e[@"node"] : nil;
                if ([node isKindOfClass:[NSDictionary class]]) note(RHIndexPost(node));
            }
        }
    } @catch (NSException *e) {
        RHLog(@"index exception: %@", e);
    }
}

static NSURL *RHRedgifsReplacement(NSURL *u) {
    if (!kRedgifsOriginal || !u) return u;
    if (![u.host isEqualToString:@"v.redd.it"]) return u;
    NSArray *comps = u.pathComponents;
    if (comps.count < 2) return u;
    RHInitMaps();
    NSURL *r = nil;
    NSString *rid = nil;
    @synchronized (RHLock()) {
        rid = gVRedditToRedgifs[comps[1]];
        if (rid) r = gRedgifsURLs[rid];
    }
    if (!r && rid) {
        // Never freeze the UI on a swipe: start the lookup in the background and wait only briefly.
        if (!RHRedgifsInFlight(rid)) dispatch_async(RHPrefetchQueue(), ^{ RHLookupRedgifsSync(rid); });
        int ticks = [NSThread isMainThread] ? 8 : 40;        // 0.4s on the main thread, 2s elsewhere
        for (int i = 0; !r && i < ticks; i++) {
            usleep(50000);
            @synchronized (RHLock()) { r = gRedgifsURLs[rid]; }
        }
        if (!r) RHLog(@"redgifs: no original yet for %@ (%@) - using Reddit copy", comps[1], rid);
    }
    if (r) { RHLog(@"redgifs SWAP %@ -> %@", comps[1], r.absoluteString); return r; }
    return u;
}


// ---------------- 5. long-press -> selectable text sheet ----------------
// Text is looked up ONLY inside the cell (post / comment) under the finger, so a long-press can no
// longer return another comment.
static BOOL RHIsCommentCell(UIView *v) {
    NSString *n = NSStringFromClass([v class]);
    return [n containsString:@"CommentSliceViewModel"] && ![n containsString:@"More"] && ![n containsString:@"Continue"];
}

static UIView *RHEnclosingCell(UIView *v) {
    for (int i = 0; v && i < 40; i++, v = v.superview) {
        if ([v isKindOfClass:[UICollectionViewCell class]] || [v isKindOfClass:[UITableViewCell class]]) return v;
    }
    return nil;
}

static void RHAddPiece(NSMutableArray *out, NSString *t, CGRect r) {
    if (![t isKindOfClass:[NSString class]]) return;
    NSString *s = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0) return;
    if (CGRectIsNull(r) || CGRectIsInfinite(r) || r.size.width < 2 || r.size.height < 2) return;
    [out addObject:@{@"t": s, @"r": [NSValue valueWithCGRect:r]}];
}

static void RHGatherPieces(UIView *v, UIWindow *win, NSMutableArray *out, int depth) {
    if (!v || depth > 30 || out.count > 400) return;
    if (v.hidden || v.alpha < 0.05) return;
    CGRect fr = [v convertRect:v.bounds toView:win];
    NSString *t = RHTextOfView(v);
    if (t.length) {
        RHAddPiece(out, t, fr);
    } else if (v.isAccessibilityElement) {
        RHAddPiece(out, v.accessibilityLabel, fr);
    } else {
        NSArray *ae = nil;
        @try { ae = v.accessibilityElements; } @catch (__unused NSException *e) {}
        if ([ae isKindOfClass:[NSArray class]]) {
            for (id e in ae) {
                if ([e isKindOfClass:[UIView class]]) continue;
                NSString *l = nil; CGRect f = CGRectZero;
                @try { l = [e accessibilityLabel]; f = [e accessibilityFrame]; } @catch (__unused NSException *x) {}
                if (l.length && !CGRectIsEmpty(f)) RHAddPiece(out, l, [win convertRect:f fromCoordinateSpace:win.screen.coordinateSpace]);
            }
        }
    }
    for (UIView *s in v.subviews) RHGatherPieces(s, win, out, depth + 1);
}

// Drops duplicates and "composite" labels (a container label that already contains 2+ other pieces).
static NSArray *RHCleanPieces(NSArray *pieces) {
    NSMutableArray *res = [NSMutableArray array];
    NSUInteger n = pieces.count;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *b = pieces[i];
        NSString *bt = b[@"t"];
        CGRect br = [b[@"r"] CGRectValue];
        BOOL dup = NO; int inside = 0;
        for (NSUInteger j = 0; j < n; j++) {
            if (i == j) continue;
            NSDictionary *a = pieces[j];
            NSString *at = a[@"t"];
            if ([at isEqualToString:bt]) {
                if (j < i && CGRectIntersectsRect(br, [a[@"r"] CGRectValue])) { dup = YES; break; }
                continue;
            }
            if (at.length >= 4 && at.length < bt.length && [bt containsString:at]) inside++;
        }
        if (dup || inside >= 2) continue;
        [res addObject:b];
    }
    [res sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
        CGRect rx = [x[@"r"] CGRectValue], ry = [y[@"r"] CGRectValue];
        if (fabs(rx.origin.y - ry.origin.y) > 2) return rx.origin.y < ry.origin.y ? NSOrderedAscending : NSOrderedDescending;
        if (rx.origin.x == ry.origin.x) return NSOrderedSame;
        return rx.origin.x < ry.origin.x ? NSOrderedAscending : NSOrderedDescending;
    }];
    return res;
}

static NSDictionary *RHPickText(UIWindow *win, UIView *hit, CGPoint p) {
    NSMutableArray *raw = [NSMutableArray array];
    UIView *cell = RHEnclosingCell(hit);
    if (cell) {
        RHGatherPieces(cell, win, raw, 0);
    } else {
        UIView *v = hit;
        for (int i = 0; v && i < 6 && raw.count == 0; i++, v = v.superview) RHGatherPieces(v, win, raw, 0);
    }
    NSArray *clean = RHCleanPieces(raw);
    if (clean.count == 0) return nil;

    NSString *target = nil;
    CGFloat bestArea = CGFLOAT_MAX;
    for (NSDictionary *d in clean) {
        CGRect r = [d[@"r"] CGRectValue];
        if (CGRectContainsPoint(r, p)) {
            CGFloat a = r.size.width * r.size.height;
            if (a < bestArea) { bestArea = a; target = d[@"t"]; }
        }
    }
    if (!target) {
        CGFloat bestDist = CGFLOAT_MAX;
        for (NSDictionary *d in clean) {
            CGRect r = [d[@"r"] CGRectValue];
            CGFloat dx = MAX(MAX(CGRectGetMinX(r) - p.x, 0), p.x - CGRectGetMaxX(r));
            CGFloat dy = MAX(MAX(CGRectGetMinY(r) - p.y, 0), p.y - CGRectGetMaxY(r));
            CGFloat dist = sqrt(dx * dx + dy * dy);
            if (dist < bestDist) { bestDist = dist; target = d[@"t"]; }
        }
    }
    NSMutableArray *texts = [NSMutableArray array];
    for (NSDictionary *d in clean) [texts addObject:d[@"t"]];
    return @{@"target": target ?: @"", @"full": [texts componentsJoinedByString:@"\n\n"]};
}

@interface RHTextVC : UIViewController
@property (nonatomic, copy) NSString *text;       // the text block that was pressed
@property (nonatomic, copy) NSString *fullText;   // everything in that post / comment
@end

@implementation RHTextVC {
    UITextView *_tv;
    UIButton *_toggle;
    BOOL _showAll;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    UIButton *done = [UIButton buttonWithType:UIButtonTypeSystem];
    [done setTitle:@"Done" forState:UIControlStateNormal];
    [done addTarget:self action:@selector(rh_close) forControlEvents:UIControlEventTouchUpInside];
    UIButton *copy = [UIButton buttonWithType:UIButtonTypeSystem];
    [copy setTitle:@"Copy all" forState:UIControlStateNormal];
    [copy addTarget:self action:@selector(rh_copyAll) forControlEvents:UIControlEventTouchUpInside];
    _toggle = [UIButton buttonWithType:UIButtonTypeSystem];
    [_toggle setTitle:@"Show whole post" forState:UIControlStateNormal];
    [_toggle addTarget:self action:@selector(rh_toggle) forControlEvents:UIControlEventTouchUpInside];
    _toggle.hidden = (self.fullText.length == 0 || [self.fullText isEqualToString:self.text]);
    UILabel *hint = [[UILabel alloc] init];
    hint.text = @"Touch and hold text to select";
    hint.font = [UIFont systemFontOfSize:12];
    hint.textColor = [UIColor secondaryLabelColor];
    hint.textAlignment = NSTextAlignmentCenter;

    UIStackView *bar = [[UIStackView alloc] initWithArrangedSubviews:@[done, _toggle, copy]];
    bar.axis = UILayoutConstraintAxisHorizontal;
    bar.distribution = UIStackViewDistributionEqualSpacing;
    bar.alignment = UIStackViewAlignmentCenter;
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    hint.translatesAutoresizingMaskIntoConstraints = NO;

    _tv = [[UITextView alloc] init];
    _tv.editable = NO;
    _tv.selectable = YES;
    _tv.font = [UIFont systemFontOfSize:18];
    _tv.textColor = [UIColor labelColor];
    _tv.backgroundColor = [UIColor clearColor];
    _tv.text = self.text;
    _tv.translatesAutoresizingMaskIntoConstraints = NO;

    [self.view addSubview:bar];
    [self.view addSubview:hint];
    [self.view addSubview:_tv];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:g.topAnchor constant:10],
        [bar.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [bar.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [hint.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:2],
        [hint.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [hint.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [_tv.topAnchor constraintEqualToAnchor:hint.bottomAnchor constant:6],
        [_tv.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12],
        [_tv.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12],
        [_tv.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-8],
    ]];
}
- (NSString *)rh_current { return _showAll ? (self.fullText ?: self.text) : self.text; }
- (void)rh_toggle {
    _showAll = !_showAll;
    _tv.text = [self rh_current];
    [_toggle setTitle:(_showAll ? @"Show selected part" : @"Show whole post") forState:UIControlStateNormal];
}
- (void)rh_close { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)rh_copyAll {
    [UIPasteboard generalPasteboard].string = [self rh_current] ?: @"";
    UINotificationFeedbackGenerator *gen = [[UINotificationFeedbackGenerator alloc] init];
    [gen notificationOccurred:UINotificationFeedbackTypeSuccess];
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end

@interface RHLongPress : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)handle:(UILongPressGestureRecognizer *)g;
@end

static BOOL RHScreenAllowsCopy(UIView *hit) {
    UIResponder *r = hit;
    int hops = 0;
    while (r && hops++ < 60) {
        if ([r isKindOfClass:[UIViewController class]]) {
            UIViewController *vc = (UIViewController *)r;
            NSString *n = NSStringFromClass([vc class]);
            if ([n containsString:@"PDP"] || [n containsString:@"Comment"] || [n containsString:@"PostDetail"]) return YES;
            if ([vc.parentViewController isKindOfClass:[UIViewController class]]) {
                NSString *pn = NSStringFromClass([vc.parentViewController class]);
                if ([pn containsString:@"PDP"] || [pn containsString:@"Comment"]) return YES;
            }
        }
        r = r.nextResponder;
    }
    return NO;
}

@implementation RHLongPress
+ (instancetype)shared {
    static RHLongPress *o;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ o = [RHLongPress new]; });
    return o;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { return YES; }
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if (!kCopyText) return NO;
    UIWindow *win = (UIWindow *)g.view;
    if (![win isKindOfClass:[UIWindow class]]) return NO;
    UIView *hit = [win hitTest:[g locationInView:win] withEvent:nil];
    if (!hit) return NO;
    if ([NSStringFromClass([hit class]) hasPrefix:@"RHText"]) return NO;
    for (UIView *v = hit; v; v = v.superview) {          // never steal presses on buttons
        if ([v isKindOfClass:[UIControl class]]) return NO;
        if ([v isKindOfClass:[UICollectionViewCell class]]) break;
    }
    return RHScreenAllowsCopy(hit);
}
- (void)handle:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan || !kCopyText) return;
    UIWindow *win = (UIWindow *)g.view;
    if (![win isKindOfClass:[UIWindow class]]) return;
    CGPoint p = [g locationInView:win];
    UIView *hit = [win hitTest:p withEvent:nil];
    if (!hit) return;
    NSDictionary *pick = RHPickText(win, hit, p);
    NSString *text = pick[@"target"];
    RHLog(@"longpress at %@ hit=%@ cell=%@ text=%lu chars", NSStringFromCGPoint(p), NSStringFromClass([hit class]),
          NSStringFromClass([RHEnclosingCell(hit) class]), (unsigned long)text.length);
    if (!text.length) return;
    UIViewController *top = win.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top || [top isKindOfClass:[RHTextVC class]]) return;
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [h impactOccurred];
    RHTextVC *vc = [[RHTextVC alloc] init];
    vc.text = text;
    vc.fullText = pick[@"full"];
    vc.modalPresentationStyle = UIModalPresentationPageSheet;
    [top presentViewController:vc animated:YES completion:nil];
}
@end

static void RHInstallLongPress(UIWindow *w) {
    NSString *cn = NSStringFromClass([w class]);
    if ([cn hasPrefix:@"UIText"] || [cn hasPrefix:@"UIRemote"] || [cn hasPrefix:@"_UI"]) return;
    static const void *kKey = &kKey;
    if (objc_getAssociatedObject(w, kKey)) return;
    objc_setAssociatedObject(w, kKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:[RHLongPress shared] action:@selector(handle:)];
    lp.minimumPressDuration = 0.5;
    lp.cancelsTouchesInView = YES;     // the finger-up after our sheet must not "tap" the comment underneath
    lp.delaysTouchesBegan = NO;
    lp.delaysTouchesEnded = NO;
    lp.delegate = [RHLongPress shared];
    [w addGestureRecognizer:lp];
    RHLog(@"copy: long-press installed on %@", cn);
}

// ---------------- 6. no "collapse comment" ----------------
// Collapsing came from three places (seen in the view dump of a comment cell):
//   a) a UILongPressGestureRecognizer on the cell's first subview (collapsed the comment while we
//      were still reading the long-press -> layout jumped -> a different comment got picked)
//   b) a UITapGestureRecognizer on the narrow "thread line" FlexStackView at the left of a comment
//   c) collectionView:didSelectItemAtIndexPath: for the comment cell
static void RHNeuterTaps(UIView *v, int depth) {
    if (!v || depth > 8) return;
    if ([NSStringFromClass([v class]) hasSuffix:@"FlexStackView"] && v.bounds.size.width <= 48 && v.bounds.size.height > 40) {
        for (UIGestureRecognizer *g in v.gestureRecognizers) {
            if ([g isKindOfClass:[UITapGestureRecognizer class]] && g.enabled) { g.enabled = NO; }
        }
    }
    for (UIView *s in v.subviews) RHNeuterTaps(s, depth + 1);
}

static void RHNeuterCommentCell(UIView *cell) {
    if (!kNoCommentCollapse || !cell) return;
    NSMutableArray *tops = [NSMutableArray arrayWithObject:cell];
    [tops addObjectsFromArray:cell.subviews];
    BOOL changed = NO;
    for (UIView *top in tops) {
        for (UIGestureRecognizer *g in top.gestureRecognizers) {
            if (g.enabled && [g class] == [UILongPressGestureRecognizer class]) { g.enabled = NO; changed = YES; }
        }
    }
    for (UIView *top in cell.subviews) RHNeuterTaps(top, 0);
    static int logs = 0;
    if (changed && logs < 5) { logs++; RHLog(@"collapse: disabled cell long-press (%@)", NSStringFromClass([cell class])); }
}

static NSMutableSet *gPatchedDelegates;
static void RHPatchCollectionDelegate(id d) {
    if (!kNoCommentCollapse || !d) return;
    Class c = object_getClass(d);
    NSString *cn = NSStringFromClass(c);
    @synchronized (RHLock()) {
        if (!gPatchedDelegates) gPatchedDelegates = [NSMutableSet set];
        if ([gPatchedDelegates containsObject:cn]) return;
        [gPatchedDelegates addObject:cn];
    }
    SEL sel = @selector(collectionView:didSelectItemAtIndexPath:);
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    const char *types = method_getTypeEncoding(m);
    IMP repl = imp_implementationWithBlock(^(id slf, UICollectionView *cv, NSIndexPath *ip) {
        UICollectionViewCell *cell = [cv cellForItemAtIndexPath:ip];
        if (cell && RHIsCommentCell(cell)) {
            static int logs = 0;
            if (logs < 5) { logs++; RHLog(@"collapse: blocked comment select"); }
            [cv deselectItemAtIndexPath:ip animated:NO];
            return;
        }
        ((void (*)(id, SEL, id, id))orig)(slf, sel, cv, ip);
    });
    class_replaceMethod(c, sel, repl, types);
    RHLog(@"collapse: patched didSelect on %@", cn);
}

// ---------------- 7. Reddit GIF -> real .gif in Photos ----------------
// "Download video" on a Reddit GIF saves Reddit's mp4 copy (cache name "<id>.gif.mp4").
// We swap it for the original https://i.redd.it/<id>.gif right when the app hands the file to Photos.
static NSMutableDictionary *gRecentGif;      // gif id -> NSDate of the last request for it

static void RHNoteMediaURL(NSURL *u) {
    if (!kGifDownload || !u) return;
    NSString *h = u.host.lowercaseString;
    if (![h isEqualToString:@"i.redd.it"] && ![h isEqualToString:@"preview.redd.it"]) return;
    NSString *last = u.lastPathComponent;
    if (![last.lowercaseString hasSuffix:@".gif"]) return;
    NSString *q = u.query.lowercaseString ?: @"";
    if ([q containsString:@"format=png"] || [q containsString:@"format=jpg"] || [q containsString:@"format=pjpg"] ||
        [q containsString:@"format=jpeg"] || [q containsString:@"format=webp"]) return;
    NSString *gid = [last substringToIndex:last.length - 4];
    if (gid.length < 4) return;
    @synchronized (RHLock()) {
        if (!gRecentGif) gRecentGif = [NSMutableDictionary dictionary];
        gRecentGif[gid] = [NSDate date];
    }
    static int logs = 0;
    if (logs < 40) { logs++; RHLog(@"gif: media request %@%@", u.host, u.path); }
}

static NSString *RHGifIdFromFile(NSURL *file) {
    NSString *name = file.lastPathComponent.lowercaseString;
    NSRange r = [name rangeOfString:@".gif"];
    if (r.location != NSNotFound && r.location >= 4) {
        NSString *gid = [name substringToIndex:r.location];
        NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789"] invertedSet];
        if ([gid rangeOfCharacterFromSet:bad].location == NSNotFound) return gid;
    }
    return nil;
}

static NSString *RHRecentGifId(void) {
    NSString *best = nil; NSDate *bestDate = nil;
    @synchronized (RHLock()) {
        for (NSString *k in gRecentGif) {
            NSDate *d = gRecentGif[k];
            if ([[NSDate date] timeIntervalSinceDate:d] > 15) continue;
            if (!bestDate || [d compare:bestDate] == NSOrderedDescending) { bestDate = d; best = k; }
        }
    }
    return best;
}

static BOOL RHFileHasNoAudio(NSURL *file) {
    AVURLAsset *a = [AVURLAsset URLAssetWithURL:file options:nil];
    return [a tracksWithMediaType:AVMediaTypeAudio].count == 0 && CMTimeGetSeconds(a.duration) < 120;
}

static NSURL *RHFetchGif(NSString *gid) {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"RedditHelperGifs"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [dir stringByAppendingPathComponent:[gid stringByAppendingPathExtension:@"gif"]];
    if ([fm fileExistsAtPath:path]) return [NSURL fileURLWithPath:path];
    NSInteger st = 0;
    NSData *d = RHSyncGet([NSURL URLWithString:[NSString stringWithFormat:@"https://i.redd.it/%@.gif", gid]], nil, &st, 20);
    if (d.length < 200 || memcmp(d.bytes, "GIF8", 4) != 0) {
        RHLog(@"gif: download of %@ failed status=%ld bytes=%lu", gid, (long)st, (unsigned long)d.length);
        return nil;
    }
    [d writeToFile:path atomically:YES];
    RHLog(@"gif: downloaded %@ (%lu bytes)", gid, (unsigned long)d.length);
    return [NSURL fileURLWithPath:path];
}

// Returns a .gif file URL if `video` (a file the app wants to save as a video) is a Reddit GIF.
static NSURL *RHGifForVideoFile(NSURL *video) {
    if (!kGifDownload || ![video isKindOfClass:[NSURL class]] || !video.isFileURL) return nil;
    RHLog(@"photos: save video %@", video.path);
    NSString *gid = RHGifIdFromFile(video);
    if (!gid && RHFileHasNoAudio(video)) gid = RHRecentGifId();     // fallback: gif requested a moment ago
    if (!gid) return nil;
    return RHFetchGif(gid);
}

// ---------------- hooks ----------------
%hook UIViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (!kAutoSkipNSFWPopup) return;
    if (![NSStringFromClass([self class]) isEqualToString:@"ImagePopupViewController"]) return;
    __weak UIViewController *w = self;
    for (NSNumber *d in @[@0.0, @0.08, @0.2]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *s = w;
            if (s) RHSkipNSFWPopup(s, NO);      // hide only
        });
    }
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    NSString *cn = NSStringFromClass([self class]);
    if (kLogScreens) RHLog(@"screen: %@", cn);
    if (![cn isEqualToString:@"ImagePopupViewController"] || !kAutoSkipNSFWPopup) return;

    __weak UIViewController *w = self;
    for (NSNumber *d in @[@0.0, @0.15, @0.4, @0.9]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *s = w;
            if (s) RHSkipNSFWPopup(s, YES);     // transition finished: tap Continue
        });
    }
}
%end

%hook UIWindow
- (void)makeKeyAndVisible {
    %orig;
    if (kCopyText) RHInstallLongPress(self);
}
- (void)becomeKeyWindow {
    %orig;
    if (kCopyText) RHInstallLongPress(self);
}
%end

%hook UICollectionViewCell
- (void)layoutSubviews {
    %orig;
    if (kNoCommentCollapse && RHIsCommentCell(self)) RHNeuterCommentCell(self);
}
- (void)didMoveToWindow {
    %orig;
    if (kNoCommentCollapse && self.window && RHIsCommentCell(self)) RHNeuterCommentCell(self);
}
%end

%hook UICollectionView
- (void)setDelegate:(id)delegate {
    %orig;
    RHPatchCollectionDelegate(delegate);
}
- (void)didMoveToWindow {
    %orig;
    if (self.window) RHPatchCollectionDelegate(self.delegate);
}
%end

%hook __NSURLSessionLocal
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request {
    RHLogRequest(request);
    RHNoteMediaURL(request.URL);
    return %orig;
}
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    if ([[NSThread currentThread].threadDictionary[@"rh_internal"] boolValue]) return %orig;
    RHLogRequest(request);
    RHNoteMediaURL(request.URL);
    NSString *op = RHOpName(request);
    if (completionHandler && RHInterestingOp(op)) {
        BOOL recommended = [op isEqualToString:@"RecommendedMedia"];
        NSURLRequest *sent = request;
        BOOL rewritten = NO;
        if (recommended) {
            NSURLRequest *c = RHCommunityRequest(request);
            if (c) { sent = c; rewritten = YES; }
        }
        NSURLRequest *use = sent;
        void (^wrapped)(NSData *, NSURLResponse *, NSError *) = ^(NSData *d, NSURLResponse *r, NSError *e) {
            if (!(d.length && !e)) { completionHandler(d, r, e); return; }
            // Heavy work happens on our own queue so Reddit's other network replies are never held up.
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSData *base = d;
                NSURLRequest *effective = use;
                if (recommended && rewritten && !RHFeedLooksValid(d)) {
                    RHLog(@"feed: COMMUNITY rewrite rejected by server - retrying original request");
                    NSData *d0 = RHSyncFetch(request);
                    if (d0.length) { base = d0; effective = request; }
                }
                NSData *outData = recommended ? RHFilterRecommended(effective, base) : base;
                completionHandler(outData, r, e);
                RHIndexResponse(base);
            });
        };
        return %orig(use, wrapped);
    }
    return %orig;
}
- (NSURLSessionDownloadTask *)downloadTaskWithRequest:(NSURLRequest *)request {
    RHNoteMediaURL(request.URL);
    return %orig;
}
- (NSURLSessionDownloadTask *)downloadTaskWithRequest:(NSURLRequest *)request
                                    completionHandler:(void (^)(NSURL *, NSURLResponse *, NSError *))completionHandler {
    RHNoteMediaURL(request.URL);
    return %orig;
}
- (NSURLSessionDownloadTask *)downloadTaskWithURL:(NSURL *)url {
    RHNoteMediaURL(url);
    return %orig;
}
- (NSURLSessionDownloadTask *)downloadTaskWithURL:(NSURL *)url
                                completionHandler:(void (^)(NSURL *, NSURLResponse *, NSError *))completionHandler {
    RHNoteMediaURL(url);
    return %orig;
}
%end

%hook AVURLAsset
- (instancetype)initWithURL:(NSURL *)URL options:(NSDictionary *)options {
    NSURL *use = RHRedgifsReplacement(URL);
    if (kLogVideoURLs) RHLog(@"video: %@%@", URL.host, URL.path);
    return %orig(use, options);
}
%end

// Learn whether the app mutes RedGifs players (for the audio part)
%hook AVPlayer
- (void)setMuted:(BOOL)muted {
    static int n = 0;
    if (kLogVideoURLs && n < 80) {
        n++;
        AVAsset *a = self.currentItem.asset;
        NSString *u = [a isKindOfClass:[AVURLAsset class]] ? ((AVURLAsset *)a).URL.host : @"?";
        RHLog(@"player setMuted:%d host=%@", muted, u);
    }
    %orig;
}
%end

%hook PHAssetChangeRequest
+ (instancetype)creationRequestForAssetFromVideoAtFileURL:(NSURL *)fileURL {
    NSURL *gif = RHGifForVideoFile(fileURL);
    if (gif) {
        RHLog(@"gif: saving %@ as GIF instead of video", gif.lastPathComponent);
        return [self creationRequestForAssetFromImageAtFileURL:gif];
    }
    return %orig;
}
%end

%hook PHAssetCreationRequest
- (void)addResourceWithType:(PHAssetResourceType)type fileURL:(NSURL *)fileURL options:(PHAssetResourceCreationOptions *)options {
    if (type == PHAssetResourceTypeVideo) {
        NSURL *gif = RHGifForVideoFile(fileURL);
        if (gif) {
            PHAssetResourceCreationOptions *o = [[PHAssetResourceCreationOptions alloc] init];
            o.originalFilename = gif.lastPathComponent;
            RHLog(@"gif: saving %@ as GIF instead of video (resource)", gif.lastPathComponent);
            %orig(PHAssetResourceTypePhoto, gif, o);
            return;
        }
    }
    %orig;
}
%end

%hookf(void, UISaveVideoAtPathToSavedPhotosAlbum, NSString *videoPath, id target, SEL selector, void *contextInfo) {
    NSURL *gif = videoPath.length ? RHGifForVideoFile([NSURL fileURLWithPath:videoPath]) : nil;
    if (!gif) { %orig; return; }
    RHLog(@"gif: saving %@ as GIF instead of video (UISave)", gif.lastPathComponent);
    [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
        [PHAssetChangeRequest creationRequestForAssetFromImageAtFileURL:gif];
    } completionHandler:^(BOOL ok, NSError *err) {
        if (target && selector && [target respondsToSelector:selector]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                ((void (*)(id, SEL, NSString *, NSError *, void *))objc_msgSend)(target, selector, videoPath, err, contextInfo);
            });
        }
    }];
}

%ctor {
    RHLog(@"RedditHelper 0.7.0 loaded");
}
