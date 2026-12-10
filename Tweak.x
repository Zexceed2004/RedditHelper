// RedditHelper 0.6.0 - rootless tweak for Reddit (com.reddit.Reddit)
//  1. Auto-taps "Continue" on the "NSFW community" popup (ImagePopupViewController)
//  2. (removed) swipe-up change reverted - swipe up opens comments again
//  3. Full-screen player list limited to the same subreddit (ads removed)
//  5. Long-press post/comment text -> sheet with selectable text + "Copy all"
//  4. RedGifs posts: play the original RedGifs video (with audio) instead of Reddit's silent copy
// Everything is logged to <Reddit app>/Documents/RedditHelper.log

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

// ---------------- settings ----------------
static const BOOL kAutoSkipNSFWPopup  = YES;
static const BOOL kSameSubredditOnly  = YES;
static const BOOL kRedgifsOriginal    = YES;
static const BOOL kCopyText           = YES;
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

static NSURLRequest *RHPagedRequest(NSURLRequest *req, NSString *after, NSInteger pageSize) {
    if (!req.HTTPBody.length) return nil;
    id j = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:NSJSONReadingMutableContainers error:nil];
    if (![j isKindOfClass:[NSMutableDictionary class]]) return nil;
    id vars = j[@"variables"];
    if (![vars isKindOfClass:[NSMutableDictionary class]]) return nil;
    vars[@"pageSize"] = @(pageSize);
    if (after.length) vars[@"after"] = after;
    NSData *body = [NSJSONSerialization dataWithJSONObject:j options:0 error:nil];
    if (!body) return nil;
    NSMutableURLRequest *m = [req mutableCopy];
    m.HTTPBody = body;
    [m setValue:nil forHTTPHeaderField:@"Content-Length"];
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

// Keeps only posts of the seed subreddit. If the page has too few, fetches
// more pages ourselves. Other-subreddit posts are never passed to the app.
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
        RHLog(@"filter: page1 edges %lu -> kept %lu", (unsigned long)firstCount, (unsigned long)kept.count);

        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        int pages = 0;
        NSDictionary *pi = conn[@"pageInfo"];
        while (kept.count < 8 && pages < 4 && CFAbsoluteTimeGetCurrent() - t0 < 7.0 &&
               [pi isKindOfClass:[NSDictionary class]] && [pi[@"hasNextPage"] boolValue] &&
               [pi[@"endCursor"] isKindOfClass:[NSString class]]) {
            NSURLRequest *r2 = RHPagedRequest(req, pi[@"endCursor"], 50);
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
            RHLog(@"filter: extra page %d edges %lu -> +%lu kept", pages, (unsigned long)[conn2[@"edges"] count], (unsigned long)(kept.count - before));
        }

        if (kept.count == 0) {
            // Nothing from this subreddit: show Reddit's own list instead of an endless loading screen.
            RHLog(@"filter: no same-subreddit posts after %d extra pages - leaving list unfiltered", pages);
            return data;
        }
        conn[@"edges"] = kept;
        RHLog(@"filter: seeds=%@ final kept %lu after %d extra pages", seeds, (unsigned long)kept.count, pages);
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

static void RHIndexResponse(NSData *data) {
    __block int prefetch = 0;
    void (^note)(NSString *) = ^(NSString *rid) {
        if (rid && prefetch < 3) {
            prefetch++;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ RHLookupRedgifsSync(rid); });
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
        r = RHLookupRedgifsSync(rid);                 // look it up now if nobody has
        for (int i = 0; !r && i < 30 && RHRedgifsInFlight(rid); i++) {   // else wait for the running lookup
            usleep(50000);
            @synchronized (RHLock()) { r = gRedgifsURLs[rid]; }
        }
        if (!r) RHLog(@"redgifs: no original for %@ (%@) - using Reddit copy", comps[1], rid);
    }
    if (r) { RHLog(@"redgifs SWAP %@ -> %@", comps[1], r.absoluteString); return r; }
    return u;
}


// ---------------- 5. long-press -> selectable text sheet ----------------
static NSArray *RHChildren(id node) {
    NSMutableArray *out = [NSMutableArray array];
    @try {
        if ([node isKindOfClass:[UIView class]]) [out addObjectsFromArray:[(UIView *)node subviews]];
        if ([node respondsToSelector:@selector(accessibilityElements)]) {
            id ae = [node accessibilityElements];
            if ([ae isKindOfClass:[NSArray class]]) [out addObjectsFromArray:ae];
        }
        if ([node respondsToSelector:@selector(accessibilityElementCount)]) {
            NSInteger n = [node accessibilityElementCount];
            if (n > 0 && n < 500) {
                for (NSInteger i = 0; i < n; i++) {
                    id e = [node accessibilityElementAtIndex:i];
                    if (e) [out addObject:e];
                }
            }
        }
    } @catch (__unused NSException *e) {}
    return out;
}

static NSArray *RHCollectAll(id root) {
    NSMutableArray *all = [NSMutableArray array];
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    NSHashTable *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    [seen addObject:root];
    while (queue.count > 0 && all.count < 5000) {
        id n = queue[0];
        [queue removeObjectAtIndex:0];
        [all addObject:n];
        for (id c in RHChildren(n)) {
            if (![seen containsObject:c]) { [seen addObject:c]; [queue addObject:c]; }
        }
    }
    return all;
}

static NSString *RHNodeText(id n) {
    NSString *l = nil;
    @try {
        if ([n respondsToSelector:@selector(accessibilityLabel)]) l = [n accessibilityLabel];
        if (![l isKindOfClass:[NSString class]] || l.length == 0) {
            if ([n isKindOfClass:[UIView class]]) l = RHTextOfView((UIView *)n);
        }
    } @catch (__unused NSException *e) {}
    return [l isKindOfClass:[NSString class]] ? l : nil;
}

// Finds the smallest text-carrying element under the finger (works for UIKit, SwiftUI, Texture).
static NSString *RHTextAtScreenPoint(UIWindow *win, CGPoint sp) {
    NSArray *nodes = RHCollectAll(win);
    NSString *best = nil; CGFloat bestArea = CGFLOAT_MAX;
    NSString *near = nil; CGFloat nearDist = 40;
    for (id n in nodes) {
        if ([n isKindOfClass:[UIView class]] && (((UIView *)n).hidden || ((UIView *)n).alpha < 0.05)) continue;
        NSString *t = RHNodeText(n);
        if (t.length < 12) continue;
        CGRect f = CGRectZero;
        @try { if ([n respondsToSelector:@selector(accessibilityFrame)]) f = [n accessibilityFrame]; } @catch (__unused NSException *e) {}
        if (CGRectIsEmpty(f) || (f.size.width > win.bounds.size.width * 1.01 + 2 && f.size.height > win.bounds.size.height * 0.9)) continue;
        if (CGRectContainsPoint(f, sp)) {
            CGFloat area = f.size.width * f.size.height;
            if (area < bestArea) { bestArea = area; best = t; }
        } else if (sp.x >= f.origin.x && sp.x <= CGRectGetMaxX(f)) {
            CGFloat d = MIN(fabs(sp.y - f.origin.y), fabs(sp.y - CGRectGetMaxY(f)));
            if (d < nearDist) { nearDist = d; near = t; }
        }
    }
    return best ?: near;
}

@interface RHTextVC : UIViewController
@property (nonatomic, copy) NSString *text;
@end

@implementation RHTextVC {
    UITextView *_tv;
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
    UILabel *hint = [[UILabel alloc] init];
    hint.text = @"Touch and hold text to select";
    hint.font = [UIFont systemFontOfSize:12];
    hint.textColor = [UIColor secondaryLabelColor];
    hint.textAlignment = NSTextAlignmentCenter;

    UIStackView *bar = [[UIStackView alloc] initWithArrangedSubviews:@[done, hint, copy]];
    bar.axis = UILayoutConstraintAxisHorizontal;
    bar.distribution = UIStackViewDistributionEqualSpacing;
    bar.alignment = UIStackViewAlignmentCenter;
    bar.translatesAutoresizingMaskIntoConstraints = NO;

    _tv = [[UITextView alloc] init];
    _tv.editable = NO;
    _tv.selectable = YES;
    _tv.font = [UIFont systemFontOfSize:18];
    _tv.textColor = [UIColor labelColor];
    _tv.backgroundColor = [UIColor clearColor];
    _tv.text = self.text;
    _tv.translatesAutoresizingMaskIntoConstraints = NO;

    [self.view addSubview:bar];
    [self.view addSubview:_tv];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:g.topAnchor constant:10],
        [bar.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],
        [bar.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16],
        [_tv.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:8],
        [_tv.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12],
        [_tv.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12],
        [_tv.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-8],
    ]];
}
- (void)rh_close { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)rh_copyAll {
    [UIPasteboard generalPasteboard].string = self.text ?: @"";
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
- (void)handle:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan || !kCopyText) return;
    UIWindow *win = (UIWindow *)g.view;
    if (![win isKindOfClass:[UIWindow class]]) return;
    CGPoint p = [g locationInView:win];
    UIView *hit = [win hitTest:p withEvent:nil];
    if (!hit) return;
    if ([NSStringFromClass([hit class]) hasPrefix:@"RHText"]) return;
    BOOL allowed = RHScreenAllowsCopy(hit);
    CGPoint sp = [win.screen.coordinateSpace convertPoint:p fromCoordinateSpace:win];
    RHLog(@"longpress at %@ hit=%@ allowed=%d", NSStringFromCGPoint(sp), NSStringFromClass([hit class]), allowed);
    if (!allowed) return;
    NSString *text = RHTextAtScreenPoint(win, sp);
    if (!text.length) { RHLog(@"longpress: no text found"); return; }
    RHLog(@"longpress: text %lu chars", (unsigned long)text.length);
    UIViewController *top = win.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top || [top isKindOfClass:[RHTextVC class]]) return;
    UIImpactFeedbackGenerator *h = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [h impactOccurred];
    RHTextVC *vc = [[RHTextVC alloc] init];
    vc.text = text;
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
    lp.minimumPressDuration = 0.6;
    lp.cancelsTouchesInView = NO;
    lp.delaysTouchesBegan = NO;
    lp.delaysTouchesEnded = NO;
    lp.delegate = [RHLongPress shared];
    [w addGestureRecognizer:lp];
    RHLog(@"copy: long-press installed on %@", cn);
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

%hook __NSURLSessionLocal
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request {
    RHLogRequest(request);
    return %orig;
}
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    if ([[NSThread currentThread].threadDictionary[@"rh_internal"] boolValue]) return %orig;
    RHLogRequest(request);
    NSString *op = RHOpName(request);
    if (completionHandler && RHInterestingOp(op)) {
        void (^wrapped)(NSData *, NSURLResponse *, NSError *) = ^(NSData *d, NSURLResponse *r, NSError *e) {
            if (!(d.length && !e)) { completionHandler(d, r, e); return; }
            BOOL recommended = [op isEqualToString:@"RecommendedMedia"];
            // Heavy work happens on our own queue so Reddit's other network replies are never held up.
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSData *outData = recommended ? RHFilterRecommended(request, d) : d;
                completionHandler(outData, r, e);
                RHIndexResponse(d);
            });
        };
        return %orig(request, wrapped);
    }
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

%ctor {
    RHLog(@"RedditHelper 0.6.0 loaded");
}
