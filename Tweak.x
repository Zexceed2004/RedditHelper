// RedditHelper 0.4.0 - rootless tweak for Reddit (com.reddit.Reddit)
//  1. Auto-taps "Continue" on the "NSFW community" popup (ImagePopupViewController)
//  2. Swipe UP in the full-screen video/picture player -> next item (instead of comments)
//  3. Full-screen player list limited to the same subreddit (ads removed)
//  4. RedGifs posts: play the original RedGifs video (with audio) instead of Reddit's silent copy
// Everything is logged to <Reddit app>/Documents/RedditHelper.log

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

// ---------------- settings ----------------
static const BOOL kAutoSkipNSFWPopup  = YES;
static const BOOL kSwipeUpNext        = YES;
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

static void RHDumpViews(UIView *root, int depth, int *budget) {
    if (!root || depth > 10 || *budget <= 0) return;
    (*budget)--;
    NSMutableString *g = [NSMutableString string];
    for (UIGestureRecognizer *gr in root.gestureRecognizers) [g appendFormat:@"%@ ", NSStringFromClass([gr class])];
    NSString *extra = @"";
    if ([root isKindOfClass:[UIScrollView class]]) {
        UIScrollView *sv = (UIScrollView *)root;
        extra = [NSString stringWithFormat:@" SCROLL content=%@ offset=%@ paging=%d",
                 NSStringFromCGSize(sv.contentSize), NSStringFromCGPoint(sv.contentOffset), sv.isPagingEnabled];
    }
    NSString *pad = [@"" stringByPaddingToLength:(NSUInteger)(depth * 2) withString:@" " startingAtIndex:0];
    RHLog(@"v %@%@ %@%@ gr=[%@]", pad, NSStringFromClass([root class]), NSStringFromCGRect(root.frame), extra, g);
    for (UIView *sv in root.subviews) RHDumpViews(sv, depth + 1, budget);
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

static BOOL RHSkipNSFWPopup(UIViewController *vc) {
    if (!vc.isViewLoaded) return NO;
    if (CFAbsoluteTimeGetCurrent() - gLastPopupSkip < 1.0) return NO;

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
    vc.view.alpha = 0;     // hide the flash; restored below if it did not go away
    [cont sendActionsForControlEvents:UIControlEventTouchUpInside];
    RHLog(@"nsfw popup: tapped Continue (title=%@)", [cont titleForState:UIControlStateNormal] ?: cont.titleLabel.text);

    __weak UIViewController *wvc = vc;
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

// ---------------- 2. swipe up -> next item ----------------
// From the log: Video_FBP_Impl.FBPListView contains a horizontal paging
// SliceKit.ListCollectionView. Two pan recognizers on the FBPListView (not the
// scroll view) are most likely the swipe-up/comments and swipe-down/close ones.
static CFAbsoluteTime gLastAdvance = 0;

static UIScrollView *RHFindPager(UIView *root) {
    NSMutableArray *views = [NSMutableArray array];
    RHCollectViews(root, views, 0);
    for (UIView *v in views) {
        if (![v isKindOfClass:[UIScrollView class]]) continue;
        UIScrollView *sv = (UIScrollView *)v;
        if (sv.isPagingEnabled && sv.contentSize.width > sv.bounds.size.width * 1.5 &&
            sv.contentSize.height <= sv.bounds.size.height * 1.2) return sv;
    }
    return nil;
}

static void RHAdvance(UIView *listView) {
    if (CFAbsoluteTimeGetCurrent() - gLastAdvance < 0.5) return;
    UIScrollView *sv = RHFindPager(listView);
    if (!sv) { RHLog(@"advance: pager not found"); return; }
    CGFloat w = sv.bounds.size.width;
    if (w <= 0) return;
    NSInteger idx = (NSInteger)llround(sv.contentOffset.x / w);
    CGFloat maxX = sv.contentSize.width - w;
    CGFloat nx = MIN((idx + 1) * w, maxX);
    if (nx <= sv.contentOffset.x + 1) { RHLog(@"advance: already at end"); return; }
    gLastAdvance = CFAbsoluteTimeGetCurrent();
    RHLog(@"advance: page %ld -> %ld", (long)idx, (long)idx + 1);
    [sv setContentOffset:CGPointMake(nx, 0) animated:YES];
    __weak UIScrollView *wsv = sv;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIScrollView *s = wsv;
        id d = s.delegate;
        if (s && [d respondsToSelector:@selector(scrollViewDidEndDecelerating:)]) [d scrollViewDidEndDecelerating:s];
    });
}

static void RHInstallSwipeUp(UIView *listView) {
    Class c = [listView class];
    static NSMutableSet *done;
    static dispatch_once_t o;
    dispatch_once(&o, ^{ done = [NSMutableSet set]; });
    NSString *key = NSStringFromClass(c);
    @synchronized (RHLock()) {
        if ([done containsObject:key]) return;
        [done addObject:key];
    }
    SEL sel = @selector(gestureRecognizerShouldBegin:);
    Method m = class_getInstanceMethod(c, sel);
    if (!m) { RHLog(@"swipe-up: no gestureRecognizerShouldBegin on %@", key); return; }
    typedef BOOL (*Fn)(id, SEL, id);
    Fn orig = (Fn)method_getImplementation(m);
    IMP imp = imp_implementationWithBlock(^BOOL(UIView *view, UIGestureRecognizer *gr) {
        BOOL ok = orig(view, sel, gr);
        if (!ok || !kSwipeUpNext) return ok;
        if (![gr isKindOfClass:[UIPanGestureRecognizer class]] || gr.view != view) return ok;
        UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)gr;
        CGPoint t = [pan translationInView:view];
        CGPoint vel = [pan velocityInView:view];
        BOOL up = (t.y < -2 && fabs(t.y) > fabs(t.x)) || (vel.y < -150 && fabs(vel.y) > fabs(vel.x));
        if (up) {
            RHLog(@"swipe-up intercepted (t=%@ v=%@)", NSStringFromCGPoint(t), NSStringFromCGPoint(vel));
            RHAdvance(view);
            return NO;
        }
        return ok;
    });
    class_replaceMethod(c, sel, imp, method_getTypeEncoding(m));
    RHLog(@"swipe-up: installed on %@", key);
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

static NSData *RHFilterRecommended(NSURLRequest *req, NSData *data) {
    @try {
        if (!kSameSubredditOnly || !data.length || !req.HTTPBody.length) return data;
        id rj = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:0 error:nil];
        if (![rj isKindOfClass:[NSDictionary class]]) return data;
        id ctx = rj[@"variables"][@"mediaFeedContext"];
        NSArray *seeds = ctx[@"seedSubredditIds"];
        NSString *currentPost = ctx[@"postId"];
        if (![seeds isKindOfClass:[NSArray class]] || seeds.count == 0) return data;

        id root = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
        if (![root isKindOfClass:[NSMutableDictionary class]]) return data;
        id conn = root[@"data"][@"recommendedMediaFeed"][@"elements"];
        if (![conn isKindOfClass:[NSMutableDictionary class]]) { RHLog(@"filter: unexpected shape"); return data; }
        NSArray *edges = conn[@"edges"];
        if (![edges isKindOfClass:[NSArray class]]) return data;

        NSMutableArray *kept = [NSMutableArray array];
        for (id edge in edges) {
            NSDictionary *node = [edge isKindOfClass:[NSDictionary class]] ? edge[@"node"] : nil;
            if (![node isKindOfClass:[NSDictionary class]]) { [kept addObject:edge]; continue; }
            NSString *nid = node[@"id"];
            if ([nid isKindOfClass:[NSString class]] && [nid isEqualToString:currentPost]) { [kept addObject:edge]; continue; }
            if ([node[@"__typename"] isEqual:@"AdPost"]) continue;
            NSString *sid = RHNodeSubredditId(node);
            if (!sid || [seeds containsObject:sid]) [kept addObject:edge];   // unknown -> keep (safe)
        }
        RHLog(@"filter: seeds=%@ edges %lu -> kept %lu", seeds, (unsigned long)edges.count, (unsigned long)kept.count);
        if (kept.count == edges.count || kept.count == 0) return data;
        conn[@"edges"] = kept;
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
static NSString *gRGToken;
static NSDate *gRGTokenDate;

static void RHInitMaps(void) {
    static dispatch_once_t t;
    dispatch_once(&t, ^{
        gVRedditToRedgifs = [NSMutableDictionary dictionary];
        gRedgifsURLs = [NSMutableDictionary dictionary];
        gRedgifsInFlight = [NSMutableSet set];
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
        [gRedgifsInFlight addObject:rid];
    }
    RHWithRedgifsToken(^(NSString *token) {
        if (!token) {
            @synchronized (RHLock()) { [gRedgifsInFlight removeObject:rid]; }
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
    if (!mr) return;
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
    if (r) { RHLog(@"redgifs SWAP %@ -> %@", comps[1], r.absoluteString); return r; }
    if (rid) RHLog(@"redgifs not ready yet for %@ (%@)", comps[1], rid);
    return u;
}

// ---------------- hooks ----------------
%hook UIViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (!kAutoSkipNSFWPopup) return;
    if (![NSStringFromClass([self class]) isEqualToString:@"ImagePopupViewController"]) return;
    __weak UIViewController *w = self;
    for (NSNumber *d in @[@0.0, @0.1, @0.3, @0.7]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *s = w;
            if (s) RHSkipNSFWPopup(s);
        });
    }
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    NSString *cn = NSStringFromClass([self class]);
    if (kLogScreens) RHLog(@"screen: %@", cn);

    if ([cn isEqualToString:@"ImagePopupViewController"] && kAutoSkipNSFWPopup) {
        RHSkipNSFWPopup(self);
        return;
    }

    NSString *lcn = cn.lowercaseString;
    if ([lcn containsString:@"fbplistviewmodel"] && self.isViewLoaded) {
        if ([NSStringFromClass([self.view class]) containsString:@"FBPListView"]) RHInstallSwipeUp(self.view);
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
    RHLog(@"RedditHelper 0.4.0 loaded");
}
