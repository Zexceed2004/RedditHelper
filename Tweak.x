// RedditHelper 0.5.0 - rootless tweak for Reddit (com.reddit.Reddit)
//  1. Auto-taps "Continue" on the "NSFW community" popup (ImagePopupViewController)
//  2. (removed) swipe-up change reverted - swipe up opens comments again
//  3. Full-screen player list limited to the same subreddit (ads removed)
//  4. RedGifs posts: play the original RedGifs video (with audio) instead of Reddit's silent copy
// Everything is logged to <Reddit app>/Documents/RedditHelper.log

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

// ---------------- settings ----------------
static const BOOL kAutoSkipNSFWPopup  = YES;
static const BOOL kSameSubredditOnly  = YES;
static const BOOL kRedgifsOriginal    = YES;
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

        conn[@"edges"] = kept;
        if (kept.count == 0) {
            NSMutableDictionary *p2 = [conn[@"pageInfo"] isKindOfClass:[NSDictionary class]] ? [conn[@"pageInfo"] mutableCopy] : [NSMutableDictionary dictionary];
            p2[@"hasNextPage"] = @NO;
            conn[@"pageInfo"] = p2;
        }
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

static void RHFetchJSON(NSURL *url, NSString *token, void (^cb)(NSDictionary *)) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:url];
    r.timeoutInterval = 12;
    [r setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 15_8 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.6 Mobile/15E148 Safari/604.1" forHTTPHeaderField:@"User-Agent"];
    if (token) [r setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *resp, NSError *e) {
        id j = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if (![j isKindOfClass:[NSDictionary class]]) {
            NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)resp).statusCode : 0;
            RHLog(@"redgifs api fail %@ status=%ld err=%@", url.path, (long)code, e.localizedDescription);
            cb(nil);
            return;
        }
        cb(j);
    }] resume];
}

static void RHWithRedgifsToken(void (^cb)(NSString *)) {
    NSString *tok = nil;
    @synchronized (RHLock()) {
        if (gRGToken && gRGTokenDate && [[NSDate date] timeIntervalSinceDate:gRGTokenDate] < 1200) tok = gRGToken;
    }
    if (tok) { cb(tok); return; }
    RHFetchJSON([NSURL URLWithString:@"https://api.redgifs.com/v2/auth/temporary"], nil, ^(NSDictionary *j) {
        NSString *t = j[@"token"];
        if ([t isKindOfClass:[NSString class]]) {
            @synchronized (RHLock()) { gRGToken = t; gRGTokenDate = [NSDate date]; }
            cb(t);
        } else {
            cb(nil);
        }
    });
}

static void RHResolveRedgifs(NSString *rid) {
    RHInitMaps();
    @synchronized (RHLock()) {
        if (gRedgifsURLs[rid] || [gRedgifsInFlight containsObject:rid]) return;
        NSDate *failedAt = gRedgifsFailed[rid];
        if (failedAt && [[NSDate date] timeIntervalSinceDate:failedAt] < 30) return;
        [gRedgifsInFlight addObject:rid];
    }
    RHWithRedgifsToken(^(NSString *token) {
        if (!token) {
            @synchronized (RHLock()) { [gRedgifsInFlight removeObject:rid]; gRedgifsFailed[rid] = [NSDate date]; }
            return;
        }
        NSURL *u = [NSURL URLWithString:[@"https://api.redgifs.com/v2/gifs/" stringByAppendingString:rid]];
        RHFetchJSON(u, token, ^(NSDictionary *j) {
            NSDictionary *urls = [j[@"gif"] isKindOfClass:[NSDictionary class]] ? j[@"gif"][@"urls"] : nil;
            NSString *mp4 = nil;
            if ([urls isKindOfClass:[NSDictionary class]]) {
                mp4 = [urls[@"hd"] isKindOfClass:[NSString class]] ? urls[@"hd"] : urls[@"sd"];
            }
            @synchronized (RHLock()) {
                [gRedgifsInFlight removeObject:rid];
                if ([mp4 isKindOfClass:[NSString class]] && mp4.length) gRedgifsURLs[rid] = [NSURL URLWithString:mp4];
                else gRedgifsFailed[rid] = [NSDate date];
            }
            RHLog(@"redgifs resolved %@ -> %@", rid, mp4 ?: @"(none)");
        });
    });
}

static void RHIndexPost(NSDictionary *post) {
    RHInitMaps();
    NSData *nd = [NSJSONSerialization dataWithJSONObject:post options:0 error:nil];
    if (!nd) return;
    NSString *s = [[NSString alloc] initWithData:nd encoding:NSUTF8StringEncoding];
    if (!s) return;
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
        return;
    }
    NSString *rid = [[s substringWithRange:[mr rangeAtIndex:1]] lowercaseString];
    NSArray *vms = [reV matchesInString:s options:0 range:full];
    if (vms.count == 0) return;
    BOOL added = NO;
    @synchronized (RHLock()) {
        for (NSTextCheckingResult *m in vms) {
            NSString *vid = [s substringWithRange:[m rangeAtIndex:1]];
            if (!gVRedditToRedgifs[vid]) { gVRedditToRedgifs[vid] = rid; added = YES; }
        }
    }
    if (added) {
        RHLog(@"redgifs map: reddit video(s) -> %@", rid);
        RHResolveRedgifs(rid);
    }
}

static void RHIndexResponse(NSData *data) {
    @try {
        id j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![j isKindOfClass:[NSDictionary class]]) return;
        id d = j[@"data"];
        id posts = d[@"postsInfoByIds"];
        if ([posts isKindOfClass:[NSArray class]]) {
            for (id p in posts) if ([p isKindOfClass:[NSDictionary class]]) RHIndexPost(p);
        }
        id edges = d[@"recommendedMediaFeed"][@"elements"][@"edges"];
        if ([edges isKindOfClass:[NSArray class]]) {
            for (id e in edges) {
                id node = [e isKindOfClass:[NSDictionary class]] ? e[@"node"] : nil;
                if ([node isKindOfClass:[NSDictionary class]]) RHIndexPost(node);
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
        // mapped but the RedGifs lookup is not finished: wait briefly instead of playing the silent copy
        RHResolveRedgifs(rid);
        for (int i = 0; i < 24 && !r; i++) {
            usleep(50000);
            @synchronized (RHLock()) { r = gRedgifsURLs[rid]; }
        }
        if (!r) RHLog(@"redgifs lookup not finished for %@ (%@) - using Reddit copy", comps[1], rid);
    }
    if (r) { RHLog(@"redgifs SWAP %@ -> %@", comps[1], r.absoluteString); return r; }
    return u;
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
            NSData *outData = d;
            if (d.length && !e) {
                if ([op isEqualToString:@"RecommendedMedia"]) outData = RHFilterRecommended(request, d);
                NSData *copy = d;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ RHIndexResponse(copy); });
            }
            completionHandler(outData, r, e);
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
    RHLog(@"RedditHelper 0.5.0 loaded");
}
