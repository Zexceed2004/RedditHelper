// RedditHelper 0.9.0 - rootless tweak for Reddit (com.reddit.Reddit)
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
#import "RHCommon.h"

// ---------------- settings ----------------
#define kAutoSkipNSFWPopup  RHPrefBool(RHK_SKIP_NSFW)
#define kSameSubredditOnly  RHPrefBool(RHK_SAME_SUB)
#define kSameSubNSFWFetch   RHPrefBool(RHK_SAME_SUB_NSFW)
#define kRedgifsOriginal    RHPrefBool(RHK_REDGIFS)
#define kCopyText           RHPrefBool(RHK_COPY_TEXT)
#define kNoCommentCollapse  RHPrefBool(RHK_NO_COLLAPSE)
#define kGifDownload        RHPrefBool(RHK_GIF_DL)
#define kLogScreens         RHPrefBool(RHK_DEBUG_LOG)
#define kLogNetwork         RHPrefBool(RHK_DEBUG_LOG)
#define kLogVideoURLs       RHPrefBool(RHK_DEBUG_LOG)

// ---------------- logging ----------------
static dispatch_queue_t RHQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ q = dispatch_queue_create("com.user.reddithelper.log", DISPATCH_QUEUE_SERIAL); });
    return q;
}

NSString *RHLogPath(void) {
    NSString *dir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return dir ? [dir stringByAppendingPathComponent:@"RedditHelper.log"] : @"";
}

void RHLog(NSString *fmt, ...) {
    if (!RHPrefBool(RHK_DEBUG_LOG)) return;
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    dispatch_async(RHQueue(), ^{
        NSString *path = RHLogPath();
        if (!path.length) return;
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
void RHCollectViews(UIView *v, NSMutableArray *out, int depth) {
    if (!v || depth > 30 || out.count > 3000) return;
    [out addObject:v];
    for (UIView *s in v.subviews) RHCollectViews(s, out, depth + 1);
}

// ---------------- 1. NSFW community popup ----------------
// From the log: the popup is "ImagePopupViewController" with a title label,
// body text and two BaseButton (UIButton) views: Go Back / Continue.
static CFAbsoluteTime gLastPopupSkip = 0;

NSString *RHTextOfView(UIView *v) {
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

// Posts the app already loaded for its own feeds (FeedPostDetailsByIds / RecommendedMedia).
// Used to build a swipe list for NSFW seeds, where Reddit's recommended feed returns SFW posts only.
static NSMutableDictionary *gNodeCache;     // post id -> @{@"n": node, @"rec": BOOL}
static NSMutableArray *gNodeOrder;          // ids, in the order the app loaded them

static NSMutableDictionary *gVidToPost;     // v.redd.it video id -> post id (diagnostics)
static NSArray *gLastServedIds;             // post ids of the latest swipe list (diagnostics)

static void RHCacheNode(NSDictionary *node, BOOL isRecNode) {
    NSString *nid = node[@"id"];
    if (![nid isKindOfClass:[NSString class]]) return;
    if (RHPrefBool(RHK_DEBUG_LOG) && [node[@"media"] isKindOfClass:[NSDictionary class]]) {
        NSData *md = [NSJSONSerialization dataWithJSONObject:node[@"media"] options:0 error:nil];
        NSString *ms = md ? [[NSString alloc] initWithData:md encoding:NSUTF8StringEncoding] : nil;
        static NSRegularExpression *reVid; static dispatch_once_t once;
        dispatch_once(&once, ^{ reVid = [NSRegularExpression regularExpressionWithPattern:@"v\\.redd\\.it\\\\?/([a-z0-9]+)" options:0 error:nil]; });
        NSTextCheckingResult *m = ms ? [reVid firstMatchInString:ms options:0 range:NSMakeRange(0, ms.length)] : nil;
        if (m) @synchronized (RHLock()) { if (!gVidToPost) gVidToPost = [NSMutableDictionary dictionary]; gVidToPost[[ms substringWithRange:[m rangeAtIndex:1]]] = nid; }
    }

    @synchronized (RHLock()) {
        if (!gNodeCache) { gNodeCache = [NSMutableDictionary dictionary]; gNodeOrder = [NSMutableArray array]; }
        if (!gNodeCache[nid]) {
            [gNodeOrder addObject:nid];
            if (gNodeOrder.count > 800) {
                for (NSUInteger i = 0; i < 200; i++) [gNodeCache removeObjectForKey:gNodeOrder[i]];
                [gNodeOrder removeObjectsInRange:NSMakeRange(0, 200)];
            }
        }
        gNodeCache[nid] = @{@"n": node, @"rec": @(isRecNode)};
    }
}

// A post whose Reddit video can be swapped for the RedGifs original (it has both links).
static BOOL RHNodeIsRedgifs(NSDictionary *node) {
    if (![node isKindOfClass:[NSDictionary class]]) return NO;
    NSData *d = [NSJSONSerialization dataWithJSONObject:node options:0 error:nil];
    NSString *s = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
    return [s containsString:@"redgifs.com"] && [s containsString:@"v.redd.it"];
}

static BOOL RHNodeIsVideoish(NSDictionary *node) {
    id media = node[@"media"];
    if (![media isKindOfClass:[NSDictionary class]]) return NO;
    NSData *d = [NSJSONSerialization dataWithJSONObject:media options:0 error:nil];
    if (!d) return NO;
    NSString *s = [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] lowercaseString];
    return [s containsString:@"streaming"] || [s containsString:@".mp4"] || [s containsString:@"m3u8"] || [s containsString:@"hls"];
}

// ---------------- swipe list straight from the subreddit (NSFW communities) ----------------
// Reddit's recommended feed leaves out most NSFW posts. We ask Reddit for the subreddit's own posts and load them
// in the app's own post format. To keep the player from waiting, this starts the moment the app asks for the swipe
// feed (in parallel with Reddit's own answer), loads details in parallel batches, and remembers everything.
static NSString *RHIndexPost(NSDictionary *post);
static void RHPrefetchRedgifs(NSString *rid);

static NSURLRequest *gDetailsTemplate;     // the app's latest FeedPostDetailsByIds request (replayed for other post ids)
static NSString *gAuthHeader;
static NSString *gUserAgent;
static NSMutableDictionary *gSubNames;     // t5 id -> subreddit name
static NSMutableDictionary *gSubListing;   // t5 id -> @{t: NSDate, posts: [@{id, nsfw, vid}]}
static NSMutableDictionary *gRestNodes;    // t3 id -> post node in the app's format
static NSMutableArray *gRestNodeOrder;
static NSMutableDictionary *gRestPending;  // t5 id -> dispatch_group_t (prefetch running)
static NSMutableDictionary *gRestStarted;  // t5 id -> NSNumber(CFAbsoluteTime)
static NSMutableDictionary *gSeedLocks;    // t5 id -> lock object (one listing fetch per subreddit at a time)
static NSDictionary *gLastRefEdge;         // last usable swipe-feed edge, for replies that contain none
static NSDictionary *gLastRefNode;

static NSObject *RHSeedLock(NSString *seed) {
    @synchronized (RHLock()) {
        if (!gSeedLocks) gSeedLocks = [NSMutableDictionary dictionary];
        NSObject *o = gSeedLocks[seed];
        if (!o) { o = [NSObject new]; gSeedLocks[seed] = o; }
        return o;
    }
}

static void RHNoteGqlRequest(NSURLRequest *req, NSString *op) {
    if (![req.URL.host.lowercaseString hasPrefix:@"gql"]) return;
    NSString *a = [req valueForHTTPHeaderField:@"Authorization"];
    NSString *ua = [req valueForHTTPHeaderField:@"User-Agent"];
    @synchronized (RHLock()) {
        if (a.length) gAuthHeader = a;
        if (ua.length) gUserAgent = ua;
        if ([op isEqualToString:@"FeedPostDetailsByIds"] && req.HTTPBody.length) gDetailsTemplate = [req copy];
    }
}

static BOOL RHIsHarvestOp(NSString *op) {
    return [op hasPrefix:@"PostInfoById"] || [op isEqualToString:@"CommentById"] || [op hasSuffix:@"FeedSdui"] ||
           [op hasSuffix:@"ProfileFeed"] || [op hasSuffix:@"FeedElements"] ||
           [op isEqualToString:@"RecommendedMedia"] || [op isEqualToString:@"FeedPostDetailsByIds"];
}

static NSData *RHRestGet(NSString *pathAndQuery) {
    NSString *auth = nil, *ua = nil;
    @synchronized (RHLock()) { auth = gAuthHeader; ua = gUserAgent; }
    if (!auth.length) return nil;
    NSURL *u = [NSURL URLWithString:[@"https://oauth.reddit.com" stringByAppendingString:pathAndQuery]];
    if (!u) return nil;
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:5];
    [r setValue:auth forHTTPHeaderField:@"Authorization"];
    if (ua.length) [r setValue:ua forHTTPHeaderField:@"User-Agent"];
    return RHSyncFetch(r);
}

static NSString *RHCleanSubName(id n) {
    if (![n isKindOfClass:[NSString class]]) return nil;
    NSString *s = n;
    if ([s hasPrefix:@"r/"]) s = [s substringFromIndex:2];
    NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"] invertedSet];
    return (s.length && [s rangeOfCharacterFromSet:bad].location == NSNotFound) ? s : nil;
}

static NSString *RHSubredditNameForSeed(NSString *seed, NSString *currentPost) {
    @synchronized (RHLock()) { NSString *n = gSubNames[seed]; if (n) return n; }
    NSString *found = nil;
    NSMutableArray *nodes = [NSMutableArray array];
    @synchronized (RHLock()) {
        NSDictionary *cur = currentPost ? gNodeCache[currentPost] : nil;
        if (cur) [nodes addObject:cur[@"n"]];
        NSUInteger n = 0;
        for (NSString *k in gNodeOrder.reverseObjectEnumerator) {
            NSDictionary *en = gNodeCache[k];
            if (en) [nodes addObject:en[@"n"]];
            if (++n > 300) break;
        }
    }
    for (NSDictionary *node in nodes) {
        id sr = [node isKindOfClass:[NSDictionary class]] ? node[@"subreddit"] : nil;
        if (![sr isKindOfClass:[NSDictionary class]] || ![sr[@"id"] isEqual:seed]) continue;
        found = RHCleanSubName(sr[@"name"]) ?: RHCleanSubName(sr[@"prefixedName"]) ?: RHCleanSubName(sr[@"displayName"]);
        if (found) break;
    }
    if (!found) {
        NSData *d = RHRestGet([NSString stringWithFormat:@"/api/info?id=%@&raw_json=1", seed]);
        id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        id kids = [j isKindOfClass:[NSDictionary class]] ? j[@"data"][@"children"] : nil;
        id first = [kids isKindOfClass:[NSArray class]] ? [kids firstObject] : nil;
        found = [first isKindOfClass:[NSDictionary class]] ? RHCleanSubName(first[@"data"][@"display_name"]) : nil;
    }
    if (found) @synchronized (RHLock()) { if (!gSubNames) gSubNames = [NSMutableDictionary dictionary]; gSubNames[seed] = found; }
    return found;
}

static NSArray<NSDictionary *> *RHParseListing(NSData *d, NSString *sub, NSString *sort) {
    id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    id kids = [j isKindOfClass:[NSDictionary class]] ? j[@"data"][@"children"] : nil;
    if (![kids isKindOfClass:[NSArray class]]) {
        NSString *head = d.length ? [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(0, MIN((NSUInteger)140, d.length))] encoding:NSUTF8StringEncoding] : @"(no data)";
        RHLog(@"swipe-rest: r/%@ %@ listing unusable: %@", sub, sort, head);
        return @[];
    }
    NSMutableArray *posts = [NSMutableArray array];
    for (id c in kids) {
        NSDictionary *p = [c isKindOfClass:[NSDictionary class]] ? c[@"data"] : nil;
        if (![p isKindOfClass:[NSDictionary class]]) continue;
        NSString *name = p[@"name"];
        if (![name isKindOfClass:[NSString class]] || ![name hasPrefix:@"t3_"] || [p[@"stickied"] boolValue]) continue;
        NSString *dom = [p[@"domain"] isKindOfClass:[NSString class]] ? [p[@"domain"] lowercaseString] : @"";
        NSString *hint = [p[@"post_hint"] isKindOfClass:[NSString class]] ? p[@"post_hint"] : @"";
        BOOL vid = [p[@"is_video"] boolValue] || [hint containsString:@"video"] || [dom containsString:@"redgifs"] || [dom isEqualToString:@"v.redd.it"];
        double created = [p[@"created_utc"] isKindOfClass:[NSNumber class]] ? [p[@"created_utc"] doubleValue] : 0;
        double age = created > 0 ? [[NSDate date] timeIntervalSince1970] - created : 0;
        [posts addObject:@{@"id": name, @"nsfw": @([p[@"over_18"] boolValue]), @"vid": @(vid), @"age": @(age)}];
    }
    // Old leftovers (pinned or announcement-style posts) can sit at the top of "hot"; drop them when there are plenty of fresh posts.
    NSMutableArray *fresh = [NSMutableArray array];
    for (NSDictionary *p in posts) if ([p[@"age"] doubleValue] < 90 * 86400) [fresh addObject:p];
    if (fresh.count >= 12 && fresh.count < posts.count) {
        RHLog(@"swipe-rest: r/%@ dropped %lu old posts from the list", sub, (unsigned long)(posts.count - fresh.count));
        return fresh;
    }
    return posts;
}

static NSArray<NSDictionary *> *RHRestListing(NSString *seed, NSString *sub) {
    @synchronized (RHSeedLock(seed)) {
        @synchronized (RHLock()) {
            NSDictionary *c = gSubListing[seed];
            if (c && [[NSDate date] timeIntervalSinceDate:c[@"t"]] < 900) return c[@"posts"];
        }
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        NSArray *posts = RHParseListing(RHRestGet([NSString stringWithFormat:@"/r/%@/hot?limit=60&raw_json=1&include_over_18=on", sub]), sub, @"hot");
        if (!posts.count) posts = RHParseListing(RHRestGet([NSString stringWithFormat:@"/r/%@/new?limit=60&raw_json=1&include_over_18=on", sub]), sub, @"new");
        RHLog(@"swipe-rest: r/%@ listing %lu posts (%.2fs)", sub, (unsigned long)posts.count, CFAbsoluteTimeGetCurrent() - t0);
        if (posts.count) @synchronized (RHLock()) {
            if (!gSubListing) gSubListing = [NSMutableDictionary dictionary];
            gSubListing[seed] = @{@"t": [NSDate date], @"posts": posts};
        }
        return posts;
    }
}

static NSArray<NSString *> *RHPickIds(NSArray<NSDictionary *> *posts, int nsfw, BOOL video, NSSet *skip, NSUInteger limit) {
    NSMutableArray *ids = [NSMutableArray array];
    for (NSDictionary *p in posts) {
        NSString *pid = p[@"id"];
        if ([skip containsObject:pid]) continue;
        if (nsfw >= 0 && ([p[@"nsfw"] boolValue] ? 1 : 0) != nsfw) continue;
        if (video && ![p[@"vid"] boolValue]) continue;
        [ids addObject:pid];
        if (ids.count >= limit) break;
    }
    return ids;
}

static NSArray<NSString *> *RHPickIdsRelaxed(NSArray<NSDictionary *> *posts, int nsfw, BOOL video, NSSet *skip, NSUInteger limit) {
    NSArray *ids = RHPickIds(posts, nsfw, video, skip, limit);
    if (ids.count < 4 && nsfw >= 0) {
        NSArray *any = RHPickIds(posts, -1, video, skip, limit);       // this subreddit hardly has such posts: take any NSFW-ness
        if (any.count > ids.count) return any;
    }
    return ids;
}

// Loads post nodes (the app's own format) for the ids, in parallel batches, by replaying the app's
// FeedPostDetailsByIds request with other ids. Results go into gRestNodes.
static void RHFetchPostNodes(NSArray<NSString *> *ids) {
    NSURLRequest *tpl = nil;
    NSString *auth = nil;
    @synchronized (RHLock()) { tpl = gDetailsTemplate; auth = gAuthHeader; }
    if (!ids.count) return;
    if (!tpl.HTTPBody.length) { RHLog(@"swipe-rest: no FeedPostDetailsByIds request captured yet - cannot load %lu posts", (unsigned long)ids.count); return; }
    dispatch_group_t g = dispatch_group_create();
    for (NSUInteger i = 0; i < ids.count && i < 48; i += 12) {
        NSArray *chunk = [ids subarrayWithRange:NSMakeRange(i, MIN((NSUInteger)12, ids.count - i))];
        id j = [NSJSONSerialization JSONObjectWithData:tpl.HTTPBody options:NSJSONReadingMutableContainers error:nil];
        NSMutableDictionary *vars = [j isKindOfClass:[NSMutableDictionary class]] ? j[@"variables"] : nil;
        if (![vars isKindOfClass:[NSMutableDictionary class]]) break;
        BOOL replaced = NO;
        for (NSString *k in [vars allKeys]) {
            id v = vars[k];
            if ([v isKindOfClass:[NSArray class]] && [v count] && [[v firstObject] isKindOfClass:[NSString class]] && [[v firstObject] hasPrefix:@"t3_"]) {
                vars[k] = chunk; replaced = YES; break;
            }
        }
        if (!replaced) { RHLog(@"swipe-rest: details request has no post-id list (variables: %@)", [[vars allKeys] componentsJoinedByString:@","]); break; }
        NSData *body = [NSJSONSerialization dataWithJSONObject:j options:0 error:nil];
        if (!body) break;
        NSMutableURLRequest *m = [tpl mutableCopy];
        m.timeoutInterval = 6;
        m.HTTPBody = body;
        [m setValue:nil forHTTPHeaderField:@"Content-Length"];
        if (auth.length) [m setValue:auth forHTTPHeaderField:@"Authorization"];   // the captured token may have expired
        dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSData *d = RHSyncFetch(m);
            id root = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
            id posts = [root isKindOfClass:[NSDictionary class]] ? root[@"data"][@"postsInfoByIds"] : nil;
            if (![posts isKindOfClass:[NSArray class]]) {
                NSString *head = d.length ? [[NSString alloc] initWithData:[d subdataWithRange:NSMakeRange(0, MIN((NSUInteger)200, d.length))] encoding:NSUTF8StringEncoding] : @"(no data)";
                RHLog(@"swipe-rest: details reply unusable: %@", head);
                return;
            }
            @synchronized (RHLock()) {
                if (!gRestNodes) { gRestNodes = [NSMutableDictionary dictionary]; gRestNodeOrder = [NSMutableArray array]; }
                for (id p in posts) {
                    NSString *pid = [p isKindOfClass:[NSDictionary class]] ? p[@"id"] : nil;
                    if (![pid isKindOfClass:[NSString class]]) continue;
                    if (!gRestNodes[pid]) [gRestNodeOrder addObject:pid];
                    gRestNodes[pid] = p;
                }
                while (gRestNodeOrder.count > 400) { [gRestNodes removeObjectForKey:gRestNodeOrder.firstObject]; [gRestNodeOrder removeObjectAtIndex:0]; }
            }
        });
    }
    dispatch_group_wait(g, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(7 * NSEC_PER_SEC)));
}

// Makes sure about `want` matching posts of the subreddit are loaded (listing + post details).
static void RHRestPrepare(NSString *seed, NSString *currentPost, int nsfw, BOOL video, NSUInteger want) {
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    NSString *sub = RHSubredditNameForSeed(seed, currentPost);
    if (!sub.length) { RHLog(@"swipe-rest: no subreddit name for %@", seed); return; }
    NSArray *posts = RHRestListing(seed, sub);
    NSMutableSet *have = [NSMutableSet set];
    @synchronized (RHLock()) { [have addObjectsFromArray:gRestNodes.allKeys]; }
    if (currentPost) [have addObject:currentPost];
    NSArray *all = RHPickIdsRelaxed(posts, nsfw, video, [NSSet set], want);
    if (!all.count && posts.count) {
        int n = 0, v = 0;
        for (NSDictionary *p in posts) { if ([p[@"nsfw"] boolValue]) n++; if ([p[@"vid"] boolValue]) v++; }
        RHLog(@"swipe-rest: r/%@ nothing usable: %lu posts, %d nsfw, %d video", sub, (unsigned long)posts.count, n, v);
    }
    NSMutableArray *missing = [NSMutableArray array];
    for (NSString *pid in all) if (![have containsObject:pid]) [missing addObject:pid];
    CFAbsoluteTime t1 = CFAbsoluteTimeGetCurrent();
    if (missing.count) RHFetchPostNodes(missing);
    RHLog(@"swipe-rest: r/%@ prepared %lu posts (%lu fetched) listing %.2fs details %.2fs", sub, (unsigned long)all.count,
          (unsigned long)missing.count, t1 - t0, CFAbsoluteTimeGetCurrent() - t1);
}

// Called as soon as the app asks for the swipe feed, so the work overlaps with Reddit's own answer.
static void RHRestPrefetchForRequest(NSURLRequest *req) {
    id rj = req.HTTPBody.length ? [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:0 error:nil] : nil;
    id ctx = [rj isKindOfClass:[NSDictionary class]] ? rj[@"variables"][@"mediaFeedContext"] : nil;
    if (![ctx isKindOfClass:[NSDictionary class]]) return;
    NSArray *seeds = ctx[@"seedSubredditIds"];
    NSString *currentPost = ctx[@"postId"];
    if (![seeds isKindOfClass:[NSArray class]] || seeds.count != 1) return;
    NSString *seed = seeds[0];
    NSString *pt = ctx[@"postType"];
    BOOL video = [pt isKindOfClass:[NSString class]] && [pt isEqualToString:@"VIDEO"];
    int nsfw = -1;
    @synchronized (RHLock()) {
        NSDictionary *ce = currentPost ? gNodeCache[currentPost] : nil;
        if (ce) nsfw = [ce[@"n"][@"isNsfw"] boolValue] ? 1 : 0;
        if (!gRestPending) { gRestPending = [NSMutableDictionary dictionary]; gRestStarted = [NSMutableDictionary dictionary]; }
        if (gRestPending[seed]) return;                                     // already running
    }
    dispatch_group_t g = dispatch_group_create();
    @synchronized (RHLock()) { gRestPending[seed] = g; gRestStarted[seed] = @(CFAbsoluteTimeGetCurrent()); }
    dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try { RHRestPrepare(seed, currentPost, nsfw, video, 24); } @catch (__unused NSException *e) {}
    });
    dispatch_group_notify(g, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @synchronized (RHLock()) { [gRestPending removeObjectForKey:seed]; }
    });
}

// Diagnostics: how an added post differs from a post in Reddit's own swipe reply. Logs key paths and types only.
static void RHShapeDiff(id ref, id node, NSString *path, NSMutableSet *seen, int depth) {
    if (depth > 12 || seen.count >= 150) return;
    NSString *issue = nil;
    if ([ref isKindOfClass:[NSDictionary class]] && [node isKindOfClass:[NSDictionary class]]) {
        NSDictionary *a = ref, *b = node;
        if (a[@"__typename"] && b[@"__typename"] && ![a[@"__typename"] isEqual:b[@"__typename"]]) {
            issue = [NSString stringWithFormat:@"typename %@ %@ vs %@", path, a[@"__typename"], b[@"__typename"]];
        } else {
            NSMutableSet *keys = [NSMutableSet setWithArray:a.allKeys];
            [keys addObjectsFromArray:b.allKeys];
            for (NSString *k in keys) RHShapeDiff(a[k], b[k], [NSString stringWithFormat:@"%@.%@", path, k], seen, depth + 1);
            return;
        }
    } else if ([ref isKindOfClass:[NSArray class]] && [node isKindOfClass:[NSArray class]]) {
        if ([ref count] && [node count]) RHShapeDiff([ref firstObject], [node firstObject], [path stringByAppendingString:@"[0]"], seen, depth + 1);
        return;
    } else if (!ref) issue = [@"extra " stringByAppendingString:path];
    else if (!node) issue = [@"missing " stringByAppendingString:path];
    else if ((ref == [NSNull null]) != (node == [NSNull null])) issue = [(node == [NSNull null] ? @"null-in-added " : @"null-in-reddit ") stringByAppendingString:path];
    else if ([ref isKindOfClass:[NSString class]] != [node isKindOfClass:[NSString class]]) issue = [@"type " stringByAppendingString:path];
    if (issue && ![seen containsObject:issue]) { [seen addObject:issue]; RHLog(@"shapediff: %@", issue); }
}

// TEMPORARY test build: swipe list = Reddit's own pick, a relabelled copy of the pick, a trimmed added post. Set to 0 to restore.
#define RH_SWIPE_TEST 0

// Returns `val` cut down to the keys that `ref` (a post from Reddit's own swipe reply) has, at every level.
static id RHConform(id ref, id val, int depth) {
    if (depth > 20) return val;
    if ([ref isKindOfClass:[NSDictionary class]] && [val isKindOfClass:[NSDictionary class]]) {
        NSDictionary *a = ref, *b = val;
        if (a[@"__typename"] && ![a[@"__typename"] isEqual:b[@"__typename"]]) return val;   // different union member
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        for (NSString *k in a) out[k] = RHConform(a[k], b[k] ?: [NSNull null], depth + 1);
        return out;
    }
    if ([ref isKindOfClass:[NSArray class]] && [val isKindOfClass:[NSArray class]] && [ref count]) {
        NSMutableArray *out = [NSMutableArray array];
        for (id e in (NSArray *)val) [out addObject:RHConform([ref firstObject], e, depth + 1)];
        return out;
    }
    return val;
}

// Appends edges for posts of the subreddit `seed` (same NSFW-ness as the current post) to `out`.
static NSUInteger RHAppendSubredditPosts(NSMutableArray *out, NSMutableSet *used, NSString *seed, NSString *currentPost,
                                         int curNsfw, BOOL wantVideo, NSDictionary *refEdge, NSDictionary *refNode) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    dispatch_group_t g = nil; CFAbsoluteTime started = now;
    @synchronized (RHLock()) { g = gRestPending[seed]; if (gRestStarted[seed]) started = [gRestStarted[seed] doubleValue]; }
    if (g) {                                                    // the prefetch is already running: wait for it (up to ~4.5s after the request)
        double left = MAX(0.3, started + 4.5 - now);
        dispatch_group_wait(g, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)));
    }
    NSString *sub = nil; NSArray *posts = nil;
    @synchronized (RHLock()) { sub = gSubNames[seed]; posts = gSubListing[seed][@"posts"]; }
    NSMutableSet *skip = [used mutableCopy];
    if (currentPost) [skip addObject:currentPost];
    NSMutableArray *ids = [NSMutableArray array];
    for (NSString *pid in RHPickIdsRelaxed(posts, curNsfw, wantVideo, skip, 60)) {
        BOOL have; @synchronized (RHLock()) { have = gRestNodes[pid] != nil; }
        if (have) [ids addObject:pid];
    }
    if (ids.count < 6 && CFAbsoluteTimeGetCurrent() - started < 5.0) {     // prefetch guessed wrong (or never ran): load exactly what is needed
        RHRestPrepare(seed, currentPost, curNsfw, wantVideo, 24);
        @synchronized (RHLock()) { sub = gSubNames[seed]; posts = gSubListing[seed][@"posts"]; }
        [ids removeAllObjects];
        for (NSString *pid in RHPickIdsRelaxed(posts, curNsfw, wantVideo, skip, 60)) {
            BOOL have; @synchronized (RHLock()) { have = gRestNodes[pid] != nil; }
            if (have) [ids addObject:pid];
        }
    }
    NSSet *refKeys = [NSSet setWithArray:[refNode allKeys]];
    NSUInteger added = 0, dropped = 0, misshaped = 0;
    NSMutableSet *shapeSeen = [NSMutableSet set];
    for (NSString *pid in ids) {
        if (RH_SWIPE_TEST && added >= 2) break;
        NSDictionary *node = nil;
        @synchronized (RHLock()) { node = gRestNodes[pid]; }
        if (!node || [used containsObject:pid]) continue;
        NSMutableSet *missing = [refKeys mutableCopy];
        [missing minusSet:[NSSet setWithArray:[node allKeys]]];
        if (missing.count > 8) {
            if (!misshaped++) RHLog(@"swipe-rest: %@ rejected, missing keys: %@", pid, [[missing allObjects] componentsJoinedByString:@","]);
            continue;
        }
        if (wantVideo && !RHNodeIsVideoish(node)) { dropped++; continue; }       // no Reddit-hosted video: the player would only show a spinner
        if (added < 5 && RHPrefBool(RHK_DEBUG_LOG)) RHShapeDiff(refNode, node, @"node", shapeSeen, 0);
        NSMutableDictionary *ad = [node mutableCopy];
        for (NSString *k in missing) ad[k] = [NSNull null];
        if (RH_SWIPE_TEST) {
            if (added == 1) ad = RHConform(refNode, node, 0);
            else { ad = [refNode mutableCopy]; ad[@"id"] = pid; ad[@"title"] = @"TEST CLONE"; }
            RHLog(@"swipe-test: item %lu is %@ (%@)", (unsigned long)added + 2, pid, added == 1 ? @"trimmed added post" : @"copy of Reddit's pick");
        }
        NSMutableDictionary *edge = [refEdge mutableCopy];
        edge[@"node"] = ad;
        [out addObject:edge];
        [used addObject:pid];
        RHCacheNode(node, YES);
        NSString *rid = RHIndexPost(node);                    // reddit video -> RedGifs original (like every other post)
        if (rid && added < 16) RHPrefetchRedgifs(rid);        // resolve the first ones now; the rest on demand
        added++;
    }
    RHLog(@"swipe-rest: r/%@ nsfw=%d video=%d -> %lu posts (%lu skipped: no playable video), ready %.2fs after the request", sub ?: @"?", curNsfw, wantVideo,
          (unsigned long)added, (unsigned long)dropped, CFAbsoluteTimeGetCurrent() - started);
    if (misshaped) RHLog(@"swipe-rest: %lu posts rejected for shape", (unsigned long)misshaped);
    // warm the cache for next time (more posts of this subreddit)
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @try { RHRestPrepare(seed, currentPost, curNsfw, wantVideo, 48); } @catch (__unused NSException *e) {}
    });
    return added;
}

// Warm-up: when the feed shows an NSFW video, quietly get that subreddit's list ready, so the first swipe is instant.
static void RHRestWarmFromNode(NSDictionary *node) {
    if (!kSameSubredditOnly || !kSameSubNSFWFetch) return;
    if (![node[@"isNsfw"] isKindOfClass:[NSNumber class]] || ![node[@"isNsfw"] boolValue] || !RHNodeIsVideoish(node)) return;
    NSString *seed = RHNodeSubredditId(node);
    NSString *pid = [node[@"id"] isKindOfClass:[NSString class]] ? node[@"id"] : nil;
    if (!seed.length) return;
    static NSMutableDictionary *warmed;
    static dispatch_queue_t q;
    static int queued;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ warmed = [NSMutableDictionary dictionary]; q = dispatch_queue_create("com.user.reddithelper.warm", DISPATCH_QUEUE_SERIAL); });
    @synchronized (warmed) {
        NSDate *last = warmed[seed];
        if ((last && [[NSDate date] timeIntervalSinceDate:last] < 900) || queued >= 4) return;
        warmed[seed] = [NSDate date];
        queued++;
    }
    dispatch_async(q, ^{
        @try { RHRestPrepare(seed, pid, 1, YES, 24); } @catch (__unused NSException *e) {}
        @synchronized (warmed) { queued--; }
    });
}

// Diagnostics: what the app asks the swipe feed for (page size, cursor, which post it started from).
static void RHLogFeedRequest(NSURLRequest *req) {
    id j = req.HTTPBody.length ? [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:0 error:nil] : nil;
    id vars = [j isKindOfClass:[NSDictionary class]] ? j[@"variables"] : nil;
    id ctx = [vars isKindOfClass:[NSDictionary class]] ? vars[@"mediaFeedContext"] : nil;
    NSString *after = [vars[@"after"] isKindOfClass:[NSString class]] ? vars[@"after"] : @"-";
    RHLog(@"feed-request: after=%@ pageSize=%@ endpoint=%@ postId=%@ type=%@ seeds=%@", after, vars[@"pageSize"],
          [ctx isKindOfClass:[NSDictionary class]] ? ctx[@"feedEndpoint"] : @"?", [ctx isKindOfClass:[NSDictionary class]] ? ctx[@"postId"] : @"?",
          [ctx isKindOfClass:[NSDictionary class]] ? ctx[@"postType"] : @"?", [ctx isKindOfClass:[NSDictionary class]] ? [ctx[@"seedSubredditIds"] componentsJoinedByString:@","] : @"?");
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

static void RHStopPaging(NSMutableDictionary *conn) {
    id pi = conn[@"pageInfo"];
    if ([pi isKindOfClass:[NSMutableDictionary class]]) ((NSMutableDictionary *)pi)[@"hasNextPage"] = @NO;
}

static BOOL RHFeedLooksValid(NSData *d) {
    if (!d.length) return NO;
    id root = RHParseFeed(d);
    return root && RHFeedConn(root) != nil;
}

// Builds the swipe list: [current post] + posts of the same subreddit. When the server has (almost)
// no other posts of that subreddit, the list is filled with Reddit's related posts of the same kind
// (same NSFW-ness, no ads) instead, so the player always has something to swipe to.
// Never waits long: extra pages are only fetched when the subreddit really has more posts.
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

        __block id currentEdge = nil;
        __block NSDictionary *refEdge = nil;
        __block NSDictionary *refNode = nil;
        __block int curNsfw = -1;                          // -1 unknown
        NSMutableArray *same = [NSMutableArray array];
        NSMutableArray *related = [NSMutableArray array];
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
                BOOL nsfw = [node[@"isNsfw"] boolValue];
                if (!refEdge && ![node[@"__typename"] isEqual:@"AdPost"]) { refEdge = edge; refNode = node; }
                if ([nid isKindOfClass:[NSString class]] && [nid isEqualToString:currentPost]) {
                    currentEdge = edge;
                    curNsfw = nsfw ? 1 : 0;
                    continue;
                }
                if ([node[@"__typename"] isEqual:@"AdPost"]) continue;
                NSString *sid = RHNodeSubredditId(node);
                if (sid && [seeds containsObject:sid]) { [same addObject:edge]; continue; }
                if (curNsfw < 0 || (nsfw ? 1 : 0) == curNsfw) [related addObject:@{@"edge": edge, @"nsfw": @(nsfw)}];
            }
        };

        NSUInteger firstCount = [conn[@"edges"] count];
        take(conn[@"edges"]);
        RHLog(@"filter: page1 edges %lu -> same %lu related %lu current=%d (seeds=%@)", (unsigned long)firstCount,
              (unsigned long)same.count, (unsigned long)related.count, currentEdge != nil, [seeds componentsJoinedByString:@","]);

        // The server only has more posts of this subreddit if the first page already had some.
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        int pages = 0;
        NSDictionary *pi = conn[@"pageInfo"];
        if (curNsfw < 0 && currentPost) {
            NSDictionary *ce0 = nil;
            @synchronized (RHLock()) { ce0 = gNodeCache[currentPost]; }
            if (ce0) curNsfw = [ce0[@"n"][@"isNsfw"] boolValue] ? 1 : 0;
        }
        BOOL restFirst = kSameSubNSFWFetch && curNsfw == 1;      // NSFW: Reddit's next pages hold nothing useful
        while (!restFirst && same.count >= 2 && same.count < 8 && pages < 3 && CFAbsoluteTimeGetCurrent() - t0 < 3.0 &&
               [pi isKindOfClass:[NSDictionary class]] && [pi[@"hasNextPage"] boolValue] &&
               [pi[@"endCursor"] isKindOfClass:[NSString class]]) {
            NSURLRequest *r2 = RHPagedRequest(req, pi[@"endCursor"], 50, nil);
            if (!r2) break;
            NSData *d2 = RHSyncFetch(r2);
            id root2 = d2 ? RHParseFeed(d2) : nil;
            NSMutableDictionary *conn2 = root2 ? RHFeedConn(root2) : nil;
            if (!conn2) { RHLog(@"filter: extra page %d failed", pages + 1); break; }
            NSUInteger before = same.count;
            take(conn2[@"edges"]);
            pi = conn2[@"pageInfo"];
            if ([pi isKindOfClass:[NSDictionary class]]) conn[@"pageInfo"] = pi;
            pages++;
            RHLog(@"filter: extra page %d -> +%lu same", pages, (unsigned long)(same.count - before));
        }

        // Swiping from a RedGifs post: only offer other RedGifs posts.
        NSDictionary *curNode = currentEdge[@"node"];
        if (!curNode && currentPost) @synchronized (RHLock()) { curNode = gNodeCache[currentPost][@"n"]; }
        BOOL curRG = RHNodeIsRedgifs(curNode);
        if (curRG) {
            NSMutableArray *rg = [NSMutableArray array];
            for (NSDictionary *e in same) if (RHNodeIsRedgifs(e[@"node"])) [rg addObject:e];
            [same setArray:rg];
        }

        NSMutableArray *out = [NSMutableArray array];
        NSMutableSet *used = [NSMutableSet set];
        if (currentEdge) { [out addObject:currentEdge]; if (currentPost) [used addObject:currentPost]; }
        for (NSDictionary *e in same) { [out addObject:e]; NSString *i = e[@"node"][@"id"]; if (i) [used addObject:i]; }

        // Reddit's recommended feed leaves out most posts of NSFW subreddits. Ask Reddit for the subreddit's own
        // posts instead and load them in the exact format the app uses for feed posts.
        // NSFW replies can hold no usable edge at all, which used to skip the fallback. Reuse the last good shape.
        @synchronized (RHLock()) {
            if (refEdge) { gLastRefEdge = [refEdge copy]; gLastRefNode = refNode; }
            else if (gLastRefEdge) {
                refEdge = gLastRefEdge; refNode = gLastRefNode;
                RHLog(@"filter: reply had no usable edge - using the previous edge shape");
            } else RHLog(@"filter: reply had no usable edge and none is remembered - subreddit fallback skipped");
        }

        NSUInteger fromRest = 0;
        if (kSameSubNSFWFetch && same.count < 6 && refEdge && seeds.count == 1) {
            if (curNsfw < 0 && currentPost) {
                NSDictionary *ce = nil;
                @synchronized (RHLock()) { ce = gNodeCache[currentPost]; }
                if (ce) curNsfw = [ce[@"n"][@"isNsfw"] boolValue] ? 1 : 0;
            }
            fromRest = RHAppendSubredditPosts(out, used, seeds[0], currentPost, curNsfw,
                                              [ctx[@"postType"] isKindOfClass:[NSString class]] && [ctx[@"postType"] isEqualToString:@"VIDEO"],
                                              refEdge, (RH_SWIPE_TEST && same.count) ? same.firstObject[@"node"] : refNode);
            if (fromRest >= 6) {      // Reddit's own "same subreddit" pick is usually an ancient post that never plays; the subreddit list is better
                NSMutableArray *kept = [NSMutableArray array];
                for (id e in out) if (![same containsObject:e]) [kept addObject:e];
                if (kept.count && kept.count < out.count) {
                    RHLog(@"filter: dropped Reddit's own %lu same-subreddit pick(s) in favour of the subreddit list", (unsigned long)(out.count - kept.count));
                    [out setArray:kept];
                }
            }
        }

        // Not enough posts of this subreddit from the server (NSFW seeds): use posts the app itself
        // already loaded (home / subreddit feed), same NSFW-ness, same subreddit first.
        NSUInteger fromCache = 0;
        if (!RH_SWIPE_TEST && same.count + fromRest < 4 && refEdge) {
            NSDictionary *curEntry = nil;
            NSArray *order = nil;
            @synchronized (RHLock()) { curEntry = currentPost ? gNodeCache[currentPost] : nil; order = [gNodeOrder copy]; }
            if (curNsfw < 0 && curEntry) curNsfw = [curEntry[@"n"][@"isNsfw"] boolValue] ? 1 : 0;
            NSString *postType = ctx[@"postType"];
            BOOL wantVideo = [postType isKindOfClass:[NSString class]] && [postType isEqualToString:@"VIDEO"];
            NSUInteger start = currentPost ? [order indexOfObject:currentPost] : NSNotFound;
            NSMutableArray *rot = [NSMutableArray array];
            if (start != NSNotFound) {
                [rot addObjectsFromArray:[order subarrayWithRange:NSMakeRange(start + 1, order.count - start - 1)]];
                [rot addObjectsFromArray:[order subarrayWithRange:NSMakeRange(0, start)]];
            } else {
                [rot addObjectsFromArray:order];
            }
            NSSet *refKeys = [NSSet setWithArray:[refNode allKeys]];
            NSMutableArray *candSame = [NSMutableArray array], *candOther = [NSMutableArray array];
            static int diffLogs = 0;
            for (NSString *cid in rot) {
                if ([used containsObject:cid]) continue;
                NSDictionary *entry = nil;
                @synchronized (RHLock()) { entry = gNodeCache[cid]; }
                NSDictionary *cn = entry[@"n"];
                if (![cn isKindOfClass:[NSDictionary class]] || [cn[@"__typename"] isEqual:@"AdPost"]) continue;
                BOOL nsfw = [cn[@"isNsfw"] boolValue];
                NSString *sid = RHNodeSubredditId(cn);
                BOOL isSame = sid && [seeds containsObject:sid];
                if (curNsfw >= 0 && (nsfw ? 1 : 0) != curNsfw) continue;
                if (curNsfw < 0 && !isSame) continue;
                if (RHNodeIsVideoish(cn) != wantVideo) continue;
                if (curRG && (!isSame || !RHNodeIsRedgifs(cn))) continue;
                NSMutableDictionary *ad = [cn mutableCopy];
                NSMutableSet *missing = [refKeys mutableCopy];
                [missing minusSet:[NSSet setWithArray:[cn allKeys]]];
                if (diffLogs < 3) {
                    diffLogs++;
                    RHLog(@"cache: node %@ missing keys vs recommended node: %@", cid, [[missing allObjects] componentsJoinedByString:@","]);
                }
                if (missing.count > 8) continue;
                for (NSString *k in missing) ad[k] = [NSNull null];
                NSMutableDictionary *edge = [refEdge mutableCopy];
                edge[@"node"] = ad;
                [used addObject:cid];
                [(isSame ? candSame : candOther) addObject:edge];
                if (candSame.count + candOther.count >= 60) break;
            }
            [out addObjectsFromArray:candSame];
            [out addObjectsFromArray:candOther];
            fromCache = candSame.count + candOther.count;
            RHLog(@"filter: cache cur_nsfw=%d video=%d -> same %lu other %lu (cached posts %lu)", curNsfw, wantVideo,
                  (unsigned long)candSame.count, (unsigned long)candOther.count, (unsigned long)order.count);
        }

        // Reddit's own related posts (only the kind that matches the current post's NSFW-ness).
        BOOL usedRelated = NO;
        if (!RH_SWIPE_TEST && same.count + fromRest + fromCache < 4 && curNsfw >= 0 && !curRG) {
            usedRelated = YES;
            NSUInteger n = 0;
            for (NSDictionary *r in related) { if (([r[@"nsfw"] boolValue] ? 1 : 0) != curNsfw) continue; [out addObject:r[@"edge"]]; if (++n >= 30) break; }
        }
        if (out.count <= 1) {
            // Nothing better than Reddit's own list: leave it alone (never a dead one-item list).
            RHLog(@"filter: nothing usable (cur_nsfw=%d) - leaving Reddit's list", curNsfw);
            return data;
        }
        conn[@"edges"] = out;
        if (fromCache > 0 || fromRest > 0) RHStopPaging(conn);          // Reddit's next page would be SFW posts again
        RHLog(@"filter: final %lu (same %lu, subreddit %lu, cache %lu, related %d) after %d extra pages", (unsigned long)out.count,
              (unsigned long)same.count, (unsigned long)fromRest, (unsigned long)fromCache, usedRelated, pages);
        {   // diagnostics: which posts the player was given, and whether it may ask for more
            NSMutableArray *dbgIds = [NSMutableArray array];
            for (NSDictionary *de in out) { id di = de[@"node"][@"id"]; if ([di isKindOfClass:[NSString class]]) [dbgIds addObject:[di hasPrefix:@"t3_"] ? [di substringFromIndex:3] : di]; }
            NSDictionary *dpi = [conn[@"pageInfo"] isKindOfClass:[NSDictionary class]] ? conn[@"pageInfo"] : nil;
            gLastServedIds = [dbgIds copy];
            RHLog(@"feed-list: current=%@ ids=%@ hasNext=%@ cursor=%@", currentPost ?: @"?", [dbgIds componentsJoinedByString:@","], dpi[@"hasNextPage"], dpi[@"endCursor"]);
        }
        NSData *res = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
        return res ?: data;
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
    NSData *d = nil;
    for (int attempt = 0; attempt < 3; attempt++) {
        st = 0;
        d = RHSyncGet([NSURL URLWithString:@"https://api.redgifs.com/v2/auth/temporary"], nil, &st, 6);
        if (d.length || st != 0) break;
        usleep(600000);
    }
    id j = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    NSString *t = [j isKindOfClass:[NSDictionary class]] ? j[@"token"] : nil;
    if ([t isKindOfClass:[NSString class]] && t.length) {
        @synchronized (RHLock()) { gRGToken = t; gRGTokenDate = [NSDate date]; }
        return t;
    }
    RHLog(@"redgifs token fail status=%ld", (long)st);
    if (st == 429 || st == 403) @synchronized (RHLock()) { gRGBackoffUntil = [NSDate dateWithTimeIntervalSinceNow:90]; }
    else if (st == 0 || st >= 500) {                      // RedGifs unreachable: use Reddit's copy for a while instead of waiting on every video
        @synchronized (RHLock()) { gRGBackoffUntil = [NSDate dateWithTimeIntervalSinceNow:(st == 0 ? 6 : 30)]; }
        RHLog(@"redgifs: unreachable, using Reddit copies for a moment");
    }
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
    NSInteger finalSt = 0;
    NSString *tok = RHGetRedgifsToken();
    if (tok) {
        NSInteger st = 0;
        NSData *d = RHSyncGet([NSURL URLWithString:[@"https://api.redgifs.com/v2/gifs/" stringByAppendingString:rid]], tok, &st, 4);
        if (st == 401) {                                   // token rejected: get a fresh one and retry once
            @synchronized (RHLock()) { gRGToken = nil; }
            NSString *tok2 = RHGetRedgifsToken();
            if (tok2) d = RHSyncGet([NSURL URLWithString:[@"https://api.redgifs.com/v2/gifs/" stringByAppendingString:rid]], tok2, &st, 4);
        }
        id j = d.length ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        finalSt = st;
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
            } else if (st == 0 || st >= 500) {
                @synchronized (RHLock()) { gRGBackoffUntil = [NSDate dateWithTimeIntervalSinceNow:(st == 0 ? 6 : 30)]; }
                RHLog(@"redgifs: unreachable (status %ld), using Reddit copies for a moment", (long)st);
            }
        }
    }
    @synchronized (RHLock()) {
        [gRedgifsInFlight removeObject:rid];
        if (result) gRedgifsURLs[rid] = result; else gRedgifsFailed[rid] = (finalSt == 410 || finalSt == 404) ? [NSDate dateWithTimeIntervalSinceNow:3600] : [NSDate date];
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
    dispatch_once(&t, ^{ q = dispatch_queue_create("com.user.reddithelper.prefetch", DISPATCH_QUEUE_CONCURRENT); });
    return q;
}

// Background warm-up: at most 3 RedGifs lookups at the same time.
static void RHPrefetchRedgifs(NSString *rid) {
    static dispatch_semaphore_t sem;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ sem = dispatch_semaphore_create(5); });
    dispatch_async(RHPrefetchQueue(), ^{
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        RHLookupRedgifsSync(rid);
        dispatch_semaphore_signal(sem);
    });
}

// Finds every post (a "t3_" dictionary) in replies of any other shape, such as profile feeds.
static void RHWalkPosts(id obj, void (^found)(NSDictionary *), int depth) {
    if (depth > 24) return;
    if ([obj isKindOfClass:[NSArray class]]) {
        for (id v in obj) RHWalkPosts(v, found, depth + 1);
    } else if ([obj isKindOfClass:[NSDictionary class]]) {
        id pid = obj[@"id"];
        if ([pid isKindOfClass:[NSString class]] && [pid hasPrefix:@"t3_"]) { found(obj); return; }
        for (id v in [obj allValues]) RHWalkPosts(v, found, depth + 1);
    }
}

// Reddit's swipe reply often lacks the RedGifs link. Load the full details of those posts and map them
// before the app gets the list, so the first video asset is already the RedGifs original.
static void RHResolveSwipePosts(NSData *data) {
    @try {
        id j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![j isKindOfClass:[NSDictionary class]]) return;
        id edges = j[@"data"][@"recommendedMediaFeed"][@"elements"][@"edges"];
        if (![edges isKindOfClass:[NSArray class]]) return;
        NSMutableArray *ids = [NSMutableArray array];
        for (id e in edges) {
            id node = [e isKindOfClass:[NSDictionary class]] ? e[@"node"] : nil;
            if (![node isKindOfClass:[NSDictionary class]] || ![node[@"id"] isKindOfClass:[NSString class]]) continue;
            NSString *rid = RHIndexPost(node);
            if (rid) RHPrefetchRedgifs(rid);
            else if (RHNodeIsVideoish(node)) [ids addObject:node[@"id"]];
        }
        if (!ids.count) return;
        RHFetchPostNodes(ids);
        int mapped = 0;
        for (NSString *pid in ids) {
            NSDictionary *full = nil;
            @synchronized (RHLock()) { full = gRestNodes[pid]; }
            NSString *rid = full ? RHIndexPost(full) : nil;
            if (rid) { mapped++; RHPrefetchRedgifs(rid); }
        }
        RHLog(@"swipe-audio: %lu posts needed details, %d new RedGifs links", (unsigned long)ids.count, mapped);
    } @catch (NSException *e) {
        RHLog(@"swipe-audio exception: %@", e);
    }
}

static void RHIndexResponse(NSData *data) {
    __block int prefetch = 0;
    // Resolve the RedGifs originals of the whole page in the background (one after another),
    // so swiping to the next video never has to wait for a lookup.
    void (^note)(NSString *) = ^(NSString *rid) {
        if (rid && prefetch < 30) {
            prefetch++;
            RHPrefetchRedgifs(rid);
        }
    };
    @try {
        id j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![j isKindOfClass:[NSDictionary class]]) return;
        id d = j[@"data"];
        id posts = d[@"postsInfoByIds"];
        if (!posts && !d[@"recommendedMediaFeed"]) {
            __block int mapped = 0;
            RHWalkPosts(d, ^(NSDictionary *p) {
                NSString *rid = RHIndexPost(p);
                if (rid) { mapped++; note(rid); }
            }, 0);
            if (mapped) RHLog(@"index: %d new RedGifs posts from another feed", mapped);
        }
        if ([posts isKindOfClass:[NSArray class]]) {
            for (id p in posts) if ([p isKindOfClass:[NSDictionary class]]) { RHCacheNode(p, NO); note(RHIndexPost(p)); RHRestWarmFromNode(p); }
        }
        id edges = d[@"recommendedMediaFeed"][@"elements"][@"edges"];
        if ([edges isKindOfClass:[NSArray class]]) {
            for (id e in edges) {
                id node = [e isKindOfClass:[NSDictionary class]] ? e[@"node"] : nil;
                if ([node isKindOfClass:[NSDictionary class]]) { RHCacheNode(node, YES); note(RHIndexPost(node)); }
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
    BOOL skip = NO;
    if (!r && rid) @synchronized (RHLock()) {
        NSDate *f = gRedgifsFailed[rid];
        if ((gRGBackoffUntil && [gRGBackoffUntil timeIntervalSinceNow] > 0) || (f && [[NSDate date] timeIntervalSinceDate:f] < 30)) skip = YES;
    }
    if (!r && rid && !skip) {
        // Needed right now: look it up immediately (not behind the background warm-up queue).
        if (!RHRedgifsInFlight(rid)) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ RHLookupRedgifsSync(rid); });
        int ticks = [NSThread isMainThread] ? 14 : 30;        // wait up to 0.7s (UI thread) / 1.5s for the original video
        for (int i = 0; !r && i < ticks; i++) {
            usleep(50000);
            @synchronized (RHLock()) {
                r = gRedgifsURLs[rid];
                NSDate *f = gRedgifsFailed[rid];
                if (!r && ((gRGBackoffUntil && [gRGBackoffUntil timeIntervalSinceNow] > 0) || (f && [[NSDate date] timeIntervalSinceDate:f] < 30))) break;   // lookup failed: stop waiting
            }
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

// shared with section 8 (the "Download GIF" menu row)
static __weak AVPlayer *gGifPlayer;
static NSString *gGifPlayerId;
static NSString *gMenuGifId;
static CFAbsoluteTime gMenuGifAt;
static const void *kGifRowKey = &kGifRowKey;
static BOOL RHCellShowsDownloadGif(UIView *cell);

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
        if (cell && gMenuGifId.length && objc_getAssociatedObject(cell, kGifRowKey) && RHCellShowsDownloadGif(cell)) {
            [cv deselectItemAtIndexPath:ip animated:NO];
            return;                                  // the tap recognizer on the row does the download
        }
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

static NSString *RHRecentGifIdWithin(double secs) {
    NSString *best = nil; NSDate *bestDate = nil;
    @synchronized (RHLock()) {
        for (NSString *k in gRecentGif) {
            NSDate *d = gRecentGif[k];
            if ([[NSDate date] timeIntervalSinceDate:d] > secs) continue;
            if (!bestDate || [d compare:bestDate] == NSOrderedDescending) { bestDate = d; best = k; }
        }
    }
    return best;
}

static NSString *RHRecentGifId(void) { return RHRecentGifIdWithin(15); }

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
    // only when the share sheet just identified the GIF that is on screen (never "the gif requested last")
    if (!gid && RHFileHasNoAudio(video) && gMenuGifId.length && CFAbsoluteTimeGetCurrent() - gMenuGifAt < 180) gid = gMenuGifId;
    if (!gid) return nil;
    return RHFetchGif(gid);
}

// ---------------- 8. "Download GIF" row in the share ("More actions") sheet ----------------
// Reddit shows no download entry for GIF posts. While the sheet is up for a playing Reddit GIF we
// turn the (useless for GIFs) "Turn on captions" row into "Download GIF".

static NSString *RHGifIdFromString(NSString *str) {
    if (!str.length) return nil;
    NSString *dec = [str stringByRemovingPercentEncoding] ?: str;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"([A-Za-z0-9]{6,})\\.gif" options:0 error:nil];
    NSArray *ms = [re matchesInString:dec options:0 range:NSMakeRange(0, dec.length)];
    NSTextCheckingResult *m = ms.lastObject;
    return m ? [[dec substringWithRange:[m rangeAtIndex:1]] lowercaseString] : nil;
}

static BOOL gLastPlayedIsGif;
static NSDate *gLastPlayedAt;

// Called whenever a player starts. Only a REAL Reddit gif asset (".../<id>.gif..." - e.g. the cached
// "<id>.gif.mp4") counts; RedGifs / v.redd.it videos reset the state, so they never get the button.
static void RHNoteGifPlayer(AVPlayer *p) {
    if (!kGifDownload) return;
    AVAsset *a = p.currentItem.asset;
    if (![a isKindOfClass:[AVURLAsset class]]) return;
    NSURL *u = ((AVURLAsset *)a).URL;
    NSString *host = u.host.lowercaseString ?: @"";
    NSString *gid = nil;
    if (![host containsString:@"redgifs"] && ![host isEqualToString:@"v.redd.it"]) gid = RHGifIdFromString(u.absoluteString);
    if (gid) {
        gGifPlayer = p; gGifPlayerId = gid; gLastPlayedIsGif = YES; gLastPlayedAt = [NSDate date];
    } else if (p.muted == NO || ![host isEqualToString:@""] || u.isFileURL) {
        gLastPlayedIsGif = NO;
    }
}

// ---------------- which GIF is the user looking at? ----------------
// The share sheet only offers "Download GIF" when the post the sheet was opened from really shows a Reddit GIF.
// 1) a video player in the post that plays "<id>.gif..." (Reddit's GIF-as-mp4)      -> that id
// 2) a post we know from Reddit's own responses (matched by its title on screen)   -> its single GIF,
//    or, for a carousel, the GIF of the page that is currently visible
// Anything else (RedGifs, Reddit video, image, unknown) -> no GIF, no row.
static __weak UIView *gLastPostTouchView;
static CFAbsoluteTime gLastPostTouchAt;
static NSMutableDictionary *gPostsByTitle;     // normalized title -> post node
static NSMutableArray *gPostTitleOrder;

static NSString *RHNormTitle(NSString *s) {
    if (![s isKindOfClass:[NSString class]]) return @"";
    NSMutableArray *keep = [NSMutableArray array];
    for (NSString *p in [s componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) if (p.length) [keep addObject:p];
    return [[keep componentsJoinedByString:@" "] lowercaseString];
}

static void RHHarvestPosts(id obj, int depth, int *budget) {
    if (!obj || depth > 14 || *budget <= 0) return;
    (*budget)--;
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *d = obj;
        id pid = d[@"id"], title = d[@"title"];
        if ([pid isKindOfClass:[NSString class]] && [pid hasPrefix:@"t3_"] && [title isKindOfClass:[NSString class]] && [title length] > 3) {
            NSString *k = RHNormTitle(title);
            @synchronized (RHLock()) {
                if (!gPostsByTitle) { gPostsByTitle = [NSMutableDictionary dictionary]; gPostTitleOrder = [NSMutableArray array]; }
                NSDictionary *old = gPostsByTitle[k];
                if (!old) {
                    [gPostTitleOrder addObject:k];
                    if (gPostTitleOrder.count > 700) {
                        for (NSUInteger i = 0; i < 150; i++) [gPostsByTitle removeObjectForKey:gPostTitleOrder[i]];
                        [gPostTitleOrder removeObjectsInRange:NSMakeRange(0, 150)];
                    }
                }
                if (!old || d.count >= old.count) gPostsByTitle[k] = d;
            }
        }
        for (id v in d.allValues) {
            if ([v isKindOfClass:[NSDictionary class]] || [v isKindOfClass:[NSArray class]]) RHHarvestPosts(v, depth + 1, budget);
        }
    } else if ([obj isKindOfClass:[NSArray class]]) {
        for (id v in (NSArray *)obj) RHHarvestPosts(v, depth + 1, budget);
    }
}

static void RHHarvestResponse(NSData *data) {
    if (!data.length) return;
    @try {
        id j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        int budget = 6000;
        RHHarvestPosts(j, 0, &budget);
    } @catch (__unused NSException *e) {}
}

static NSArray<NSString *> *RHGifIdsInObject(id obj) {
    if (!obj || ![NSJSONSerialization isValidJSONObject:obj]) return @[];
    NSData *nd = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    NSString *s = nd ? [[NSString alloc] initWithData:nd encoding:NSUTF8StringEncoding] : nil;
    if (!s) return @[];
    static NSRegularExpression *re;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ re = [NSRegularExpression regularExpressionWithPattern:@"([A-Za-z0-9]{6,})\\.gif(?![A-Za-z0-9])" options:0 error:nil]; });
    NSMutableArray *out = [NSMutableArray array];
    for (NSTextCheckingResult *m in [re matchesInString:s options:0 range:NSMakeRange(0, s.length)]) {
        NSString *g = [[s substringWithRange:[m rangeAtIndex:1]] lowercaseString];
        if (![out containsObject:g]) [out addObject:g];
    }
    return out;
}

static NSArray *RHFindGalleryItems(id obj, int depth) {
    if (depth > 8) return nil;
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *d = obj;
        id g = d[@"gallery"];
        if ([g isKindOfClass:[NSDictionary class]] && [g[@"items"] isKindOfClass:[NSArray class]] && [g[@"items"] count] > 0) return g[@"items"];
        if ([d[@"galleryItems"] isKindOfClass:[NSArray class]] && [d[@"galleryItems"] count] > 0) return d[@"galleryItems"];
        for (id v in d.allValues) {
            if ([v isKindOfClass:[NSDictionary class]] || [v isKindOfClass:[NSArray class]]) {
                NSArray *r = RHFindGalleryItems(v, depth + 1);
                if (r) return r;
            }
        }
    } else if ([obj isKindOfClass:[NSArray class]]) {
        for (id v in (NSArray *)obj) {
            if ([v isKindOfClass:[NSDictionary class]] || [v isKindOfClass:[NSArray class]]) {
                NSArray *r = RHFindGalleryItems(v, depth + 1);
                if (r) return r;
            }
        }
    }
    return nil;
}

// Finds the horizontal pager (carousel) inside `scope` and tells which page is showing. When several pagers
// exist (e.g. a thumbnail strip), the one whose page count matches `wantPages` wins.
static BOOL RHPagerState(UIScrollView *sv, NSInteger *pageOut, NSInteger *pagesOut) {
    if ([sv isKindOfClass:[UICollectionView class]]) {
        UICollectionView *cv = (UICollectionView *)sv;
        CGFloat midX = CGRectGetMidX(cv.bounds), bd = CGFLOAT_MAX;
        NSIndexPath *ip = nil;
        for (UICollectionViewCell *cell in cv.visibleCells) {
            NSIndexPath *p = [cv indexPathForCell:cell];
            CGFloat dd = fabs(cell.center.x - midX);
            if (p && dd < bd) { bd = dd; ip = p; }
        }
        if (ip) { *pageOut = ip.item; *pagesOut = [cv numberOfItemsInSection:ip.section]; return YES; }
    }
    CGFloat w = sv.bounds.size.width;
    if (w < 1) return NO;
    *pagesOut = (NSInteger)llround(sv.contentSize.width / w);
    *pageOut = (NSInteger)llround(sv.contentOffset.x / w);
    return *pagesOut >= 2;
}

static BOOL RHFindPager(UIView *scope, UIView *exclude, NSInteger wantPages, NSInteger *pageOut, NSInteger *pagesOut) {
    NSMutableArray *vs = [NSMutableArray array];
    RHCollectViews(scope, vs, 0);
    CGRect screen = (scope.window ?: RHKeyWindow()).bounds;
    NSMutableArray<NSDictionary *> *cands = [NSMutableArray array];
    for (UIView *v in vs) {
        if (![v isKindOfClass:[UIScrollView class]]) continue;
        if (exclude && [v isDescendantOfView:exclude]) continue;
        UIScrollView *sv = (UIScrollView *)v;
        if (sv.hidden || sv.alpha < 0.05 || !sv.window) continue;
        CGSize cs = sv.contentSize; CGRect b = sv.bounds;
        if (b.size.width < screen.size.width * 0.3) continue;
        if (cs.width < b.size.width * 1.5 || cs.height > b.size.height * 1.3 + 1) continue;
        CGRect vis = CGRectIntersection([sv convertRect:b toView:nil], screen);
        if (CGRectIsNull(vis)) continue;
        [cands addObject:@{@"sv": sv, @"a": @(vis.size.width * vis.size.height)}];
    }
    [cands sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { return [y[@"a"] compare:x[@"a"]]; }];
    BOOL haveFirst = NO;
    for (NSDictionary *c in cands) {
        NSInteger page = 0, pages = 0;
        if (!RHPagerState(c[@"sv"], &page, &pages)) continue;
        if (!haveFirst) { *pageOut = page; *pagesOut = pages; haveFirst = YES; }
        if (wantPages > 0 && pages >= wantPages && pages <= wantPages + 1) { *pageOut = page; *pagesOut = pages; return YES; }
    }
    return haveFirst;
}

static void RHCollectPlayerLayers(CALayer *l, NSMutableArray *out, int depth, int *budget) {
    if (!l || depth > 40 || *budget <= 0) return;
    (*budget)--;
    if ([l isKindOfClass:[AVPlayerLayer class]]) [out addObject:l];
    for (CALayer *s in l.sublayers) RHCollectPlayerLayers(s, out, depth + 1, budget);
}

static BOOL RHLayerInside(CALayer *l, CALayer *anc) {
    for (CALayer *p = l; p; p = p.superlayer) if (p == anc) return YES;
    return NO;
}

// Players that are on screen inside `scope`: distinct Reddit GIF ids, and how many other (non-GIF) players there are.
static void RHScanPlayers(UIView *scope, UIView *exclude, BOOL onlyPlaying, NSMutableArray *gifIds, int *nonGif) {
    UIWindow *win = RHKeyWindow();
    NSMutableArray *layers = [NSMutableArray array];
    int budget = 4000;
    RHCollectPlayerLayers(scope.layer, layers, 0, &budget);
    for (AVPlayerLayer *pl in layers) {
        if (exclude && RHLayerInside(pl, exclude.layer)) continue;
        AVAsset *a = pl.player.currentItem.asset;
        if (![a isKindOfClass:[AVURLAsset class]]) continue;
        if (pl.hidden || pl.opacity < 0.05) continue;
        if (win && !CGRectIntersectsRect([pl convertRect:pl.bounds toLayer:win.layer], win.bounds)) continue;
        if (onlyPlaying && pl.player.rate < 0.01) continue;
        NSURL *u = ((AVURLAsset *)a).URL;
        NSString *host = u.host.lowercaseString ?: @"";
        NSString *g = nil;
        if (![host containsString:@"redgifs"] && ![host isEqualToString:@"v.redd.it"]) g = RHGifIdFromString(u.absoluteString);
        if (g) { if (![gifIds containsObject:g]) [gifIds addObject:g]; }
        else (*nonGif)++;
    }
}

// The post whose title is visible inside `scope` (exactly one, otherwise nil).
static NSDictionary *RHMatchPost(UIView *scope, UIView *exclude, int *textsOut, int *matchesOut) {
    NSMutableArray *vs = [NSMutableArray array];
    RHCollectViews(scope, vs, 0);
    UIWindow *win = RHKeyWindow();
    NSMutableDictionary *found = [NSMutableDictionary dictionary];     // post id -> node
    int texts = 0;
    for (UIView *v in vs) {
        if (v.hidden || v.alpha < 0.05 || !v.window) continue;
        if (exclude && [v isDescendantOfView:exclude]) continue;
        if (win && !CGRectIntersectsRect([v convertRect:v.bounds toView:nil], win.bounds)) continue;
        NSString *t = RHTextOfView(v);
        if (t.length < 8 || t.length > 400) continue;
        texts++;
        NSString *nt = RHNormTitle(t);
        NSDictionary *node = nil;
        @synchronized (RHLock()) {
            node = gPostsByTitle[nt];
            if (!node && nt.length >= 14 && ([nt hasSuffix:@"…"] || [nt hasSuffix:@"..."])) {
                NSString *pre = [[nt stringByReplacingOccurrencesOfString:@"…" withString:@""] stringByReplacingOccurrencesOfString:@"..." withString:@""];
                for (NSString *k in gPostTitleOrder.reverseObjectEnumerator) if ([k hasPrefix:pre]) { node = gPostsByTitle[k]; break; }
            }
        }
        if (node && [node[@"id"] isKindOfClass:[NSString class]]) found[node[@"id"]] = node;
    }
    if (textsOut) *textsOut = texts;
    if (matchesOut) *matchesOut = (int)found.count;
    return found.count == 1 ? found.allValues.firstObject : nil;
}

static NSString *RHGifForNode(NSDictionary *node, UIView *scope, UIView *exclude, NSString **why) {
    NSString *dom = [node[@"domain"] isKindOfClass:[NSString class]] ? [node[@"domain"] lowercaseString] : @"";
    NSData *nd = [NSJSONSerialization isValidJSONObject:node] ? [NSJSONSerialization dataWithJSONObject:node options:0 error:nil] : nil;
    NSString *ser = nd ? [[NSString alloc] initWithData:nd encoding:NSUTF8StringEncoding] : @"";
    if ([dom containsString:@"redgifs"] || [ser containsString:@"redgifs.com"]) { *why = @"RedGifs post"; return nil; }
    NSArray *items = RHFindGalleryItems(node, 0);
    if (items.count >= 2) {
        NSInteger page = 0, pages = 0;
        if (!RHFindPager(scope, exclude, (NSInteger)items.count, &page, &pages)) { *why = @"carousel, page not found"; return nil; }
        if (pages < (NSInteger)items.count || page < 0 || page >= (NSInteger)items.count) {
            *why = [NSString stringWithFormat:@"carousel page %ld/%ld doesn't fit %lu items", (long)page, (long)pages, (unsigned long)items.count];
            return nil;
        }
        NSString *g = RHGifIdsInObject(items[page]).firstObject;
        *why = g ? [NSString stringWithFormat:@"carousel page %ld/%lu", (long)page + 1, (unsigned long)items.count]
                 : [NSString stringWithFormat:@"carousel page %ld is not a GIF", (long)page + 1];
        return g;
    }
    NSArray *ids = RHGifIdsInObject(node);
    if (ids.count == 1) { *why = @"post media"; return ids[0]; }
    *why = ids.count ? @"several GIF ids, can't tell which" : @"post has no GIF";
    return nil;
}

static NSString *RHResolveGif(UIView *exclude, NSString **whyOut) {
    NSString *why = @"";
    NSString *result = nil;
    UIWindow *win = RHKeyWindow();
    if (!win) { if (whyOut) *whyOut = @"no window"; return nil; }
    UIView *scope = nil;
    UIView *tv = gLastPostTouchView;
    if (tv && tv.window && CFAbsoluteTimeGetCurrent() - gLastPostTouchAt < 90) scope = RHEnclosingCell(tv);
    NSString *scopeName = scope ? @"post" : @"screen";
    if (!scope) scope = win;

    @try {
        NSMutableArray *gifs = [NSMutableArray array];
        int nonGif = 0;
        RHScanPlayers(scope, exclude, NO, gifs, &nonGif);
        if (!gifs.count && !nonGif && scope != win) { RHScanPlayers(win, exclude, YES, gifs, &nonGif); scopeName = @"screen"; }
        BOOL wide = (scope == win) || [scopeName isEqualToString:@"screen"];     // not narrowed down to the tapped post
        int players = (int)gifs.count + nonGif;
        if (gifs.count == 1 && !(wide && nonGif > 0)) { result = gifs.firstObject; why = [NSString stringWithFormat:@"player in %@", scopeName]; }
        else if (gifs.count > 1) { why = [NSString stringWithFormat:@"%lu different GIF players in %@, can't tell which", (unsigned long)gifs.count, scopeName]; }
        else if (players) { why = [NSString stringWithFormat:@"%d non-GIF player(s) in %@", players, scopeName]; }
        else {
            int texts = 0, matches = 0;
            NSDictionary *node = RHMatchPost(scope, exclude, &texts, &matches);
            if (!node && scope != win) { node = RHMatchPost(win, exclude, &texts, &matches); scopeName = @"screen"; }
            if (node) {
                NSString *w2 = @"";
                result = RHGifForNode(node, scope, exclude, &w2);
                why = [NSString stringWithFormat:@"%@: %@", scopeName, w2];
            } else {
                NSUInteger known; @synchronized (RHLock()) { known = gPostsByTitle.count; }
                why = [NSString stringWithFormat:@"%@: no known post (texts=%d matches=%d, %lu known posts)", scopeName, texts, matches, (unsigned long)known];
            }
        }
    } @catch (NSException *e) {
        why = [NSString stringWithFormat:@"exception %@", e.name];
    }
    if (whyOut) *whyOut = why;
    return result;
}

void RHToast(NSString *msg) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = nil;
        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)sc).windows) if (w.isKeyWindow) win = w;
        }
        if (!win) return;
        UILabel *l = [[UILabel alloc] init];
        l.text = [NSString stringWithFormat:@"  %@  ", msg];
        l.textColor = [UIColor whiteColor];
        l.backgroundColor = [UIColor colorWithWhite:0 alpha:0.8];
        l.font = [UIFont boldSystemFontOfSize:15];
        l.layer.cornerRadius = 14;
        l.clipsToBounds = YES;
        [l sizeToFit];
        l.frame = CGRectMake(0, 0, l.bounds.size.width + 8, 36);
        l.center = CGPointMake(win.bounds.size.width / 2, win.bounds.size.height - 120);
        [win addSubview:l];
        [UIView animateWithDuration:0.3 delay:2.0 options:0 animations:^{ l.alpha = 0; } completion:^(BOOL f) { [l removeFromSuperview]; }];
    });
}

static void RHDownloadGifToPhotos(NSString *gid) {
    RHLog(@"gif: menu download %@", gid);
    RHToast(@"Saving GIF...");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURL *f = RHFetchGif(gid);
        if (!f) { RHToast(@"GIF download failed"); return; }
        [[PHPhotoLibrary sharedPhotoLibrary] performChanges:^{
            [PHAssetChangeRequest creationRequestForAssetFromImageAtFileURL:f];
        } completionHandler:^(BOOL ok, NSError *err) {
            RHLog(@"gif: saved to Photos ok=%d err=%@", ok, err);
            RHToast(ok ? @"GIF saved to Photos" : @"Couldn't save GIF");
        }];
    });
}

static BOOL RHCellShowsDownloadGif(UIView *cell) {
    NSMutableArray *vs = [NSMutableArray array];
    RHCollectViews(cell, vs, 0);
    for (UIView *v in vs) if ([RHTextOfView(v) isEqualToString:@"Download GIF"]) return YES;
    return NO;
}

static UIViewController *RHOwningVC(UIView *v) {
    UIResponder *r = v;
    while (r && ![r isKindOfClass:[UIViewController class]]) r = r.nextResponder;
    return (UIViewController *)r;
}

@interface RHGifRowTap : NSObject
+ (instancetype)shared;
- (void)tap:(UITapGestureRecognizer *)g;
@end
@implementation RHGifRowTap
+ (instancetype)shared { static RHGifRowTap *o; static dispatch_once_t t; dispatch_once(&t, ^{ o = [RHGifRowTap new]; }); return o; }
- (void)tap:(UITapGestureRecognizer *)g {
    UIView *cell = g.view;
    if (g.state != UIGestureRecognizerStateEnded || !RHCellShowsDownloadGif(cell) || !gMenuGifId.length) return;
    NSString *gid = gMenuGifId;
    UIViewController *vc = RHOwningVC(cell);
    UIViewController *top = vc;
    while (top.presentingViewController && top.presentingViewController.presentedViewController == top.parentViewController) top = top.parentViewController;
    RHDownloadGifToPhotos(gid);
    [(top ?: vc) dismissViewControllerAnimated:YES completion:nil];
}
@end

static BOOL RHSetViewText(UIView *v, NSString *t) {
    if ([v isKindOfClass:[UILabel class]]) { ((UILabel *)v).text = t; }
    else if ([v isKindOfClass:[UITextView class]]) { ((UITextView *)v).text = t; }
    else {
        @try { [(id)v setValue:t forKey:@"text"]; } @catch (__unused NSException *e) {}
        if (![RHTextOfView(v) isEqualToString:t]) {
            @try { [(id)v setValue:[[NSAttributedString alloc] initWithString:t] forKey:@"attributedText"]; } @catch (__unused NSException *e) {}
        }
    }
    return [RHTextOfView(v) isEqualToString:t];
}

static BOOL RHRewriteMenu(UIView *root) {
    if (!gMenuGifId.length || !root) return NO;
    NSMutableArray *vs = [NSMutableArray array];
    RHCollectViews(root, vs, 0);
    BOOL found = NO;
    for (UIView *v in vs) {
        NSString *t = RHTextOfView(v);
        if (!t.length || t.length > 30) continue;
        if ([t isEqualToString:@"Download GIF"]) { found = YES; continue; }
        if ([t rangeOfString:@"captions" options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        if (!RHSetViewText(v, @"Download GIF")) { RHLog(@"menu: could not change row text (%@)", NSStringFromClass([v class])); continue; }
        UIView *cell = RHEnclosingCell(v);
        if (cell && !objc_getAssociatedObject(cell, kGifRowKey)) {
            objc_setAssociatedObject(cell, kGifRowKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            UITapGestureRecognizer *tg = [[UITapGestureRecognizer alloc] initWithTarget:[RHGifRowTap shared] action:@selector(tap:)];
            tg.cancelsTouchesInView = YES;
            [cell addGestureRecognizer:tg];
            NSMutableArray *cvs = [NSMutableArray array];
            RHCollectViews(cell, cvs, 0);
            NSMutableArray *imgs = [NSMutableArray array];
            for (UIView *c in cvs) if ([c isKindOfClass:[UIImageView class]] && ((UIImageView *)c).image) [imgs addObject:c];
            if (imgs.count == 1) {
                UIImage *ic = [UIImage systemImageNamed:@"arrow.down.to.line"];
                if (ic) ((UIImageView *)imgs[0]).image = [ic imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
            }
        }
        found = YES;
        RHLog(@"menu: turned the captions row into Download GIF (%@)", gMenuGifId);
    }
    return found;
}

static void RHDumpViews(UIView *v, int depth, int *count) {
    if (!v || depth > 16 || *count > 220) return;
    (*count)++;
    NSString *t = RHTextOfView(v);
    RHLog(@"menu-dump %*s%@ %@%@", depth * 2, "", NSStringFromClass([v class]), NSStringFromCGRect(v.frame),
          t.length ? [NSString stringWithFormat:@" text=\"%@\"", [t substringToIndex:MIN(t.length, 40)]] : @"");
    for (UIView *s in v.subviews) RHDumpViews(s, depth + 1, count);
}

static const void *kGifFallbackKey = &kGifFallbackKey;

// If the sheet has no "Turn on captions" row to reuse, add our own row above the first list item.
static void RHInsertGifRowFallback(UIView *root) {
    if (!gMenuGifId.length || !root) return;
    NSMutableArray *vs = [NSMutableArray array];
    RHCollectViews(root, vs, 0);
    UICollectionView *best = nil;
    for (UIView *v in vs) {
        if ([RHTextOfView(v) isEqualToString:@"Download GIF"]) return;
        if ([v isKindOfClass:[UICollectionView class]] && (!best || v.bounds.size.height > best.bounds.size.height)) best = (UICollectionView *)v;
    }
    if (!best || objc_getAssociatedObject(best, kGifFallbackKey)) return;
    objc_setAssociatedObject(best, kGifFallbackKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat h = 56;
    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, -h, best.bounds.size.width, h)];
    row.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(16, 16, 24, 24)];
    iv.image = [[UIImage systemImageNamed:@"arrow.down.to.line"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    iv.tintColor = [UIColor labelColor];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(56, 0, MAX(best.bounds.size.width - 72, 100), h)];
    l.text = @"Download GIF";
    l.font = [UIFont systemFontOfSize:17];
    l.textColor = [UIColor labelColor];
    l.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [row addSubview:iv];
    [row addSubview:l];
    UITapGestureRecognizer *tg = [[UITapGestureRecognizer alloc] initWithTarget:[RHGifRowTap shared] action:@selector(tap:)];
    [row addGestureRecognizer:tg];
    [best addSubview:row];
    UIEdgeInsets in = best.contentInset;
    in.top += h;
    best.contentInset = in;
    best.contentOffset = CGPointMake(0, -best.adjustedContentInset.top);
    RHLog(@"menu: inserted own Download GIF row (%@)", gMenuGifId);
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
    if (kGifDownload && [cn containsString:@"OverflowSharingListModel"]) {
        UIViewController *outer = self;
        while (outer.parentViewController) outer = outer.parentViewController;
        NSString *why = nil;
        NSString *gid = RHResolveGif(outer.view, &why);
        gMenuGifId = gid;
        gMenuGifAt = gid ? CFAbsoluteTimeGetCurrent() : 0;
        RHLog(@"menu: share sheet opened, gif=%@ (%@)", gid ?: @"none", why ?: @"");
        static int dumps = 0;
        if (dumps < 3) { dumps++; int c = 0; RHDumpViews(self.view, 0, &c); }
        if (gid) {
            __weak UIViewController *wv = self;
            for (NSNumber *d in @[@0.05, @0.3, @0.7, @1.3, @2.2]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    UIViewController *sv = wv;
                    if (sv) { BOOL ok = RHRewriteMenu(sv.view); if (!ok && d.doubleValue >= 1.3) RHInsertGifRowFallback(sv.view); }
                });
            }
        }
    }
    if (!kGifDownload && [cn containsString:@"OverflowSharingListModel"]) gMenuGifId = nil;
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
- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches) {
        for (UITouch *t in event.allTouches) {
            if (t.phase != UITouchPhaseBegan || !t.view) continue;
            UIResponder *r = t.view;
            while (r && ![r isKindOfClass:[UIViewController class]]) r = r.nextResponder;
            NSString *cn = r ? NSStringFromClass([r class]) : @"";
            if ([cn containsString:@"Sheet"] || [cn containsString:@"Overflow"] || [cn containsString:@"PortraitNavigationController"] || [cn containsString:@"Alert"]) continue;
            gLastPostTouchView = t.view;
            gLastPostTouchAt = CFAbsoluteTimeGetCurrent();
        }
    }
    %orig;
}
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
    if (gMenuGifId.length) {
        UIViewController *vc = RHOwningVC(self);
        if (vc && [NSStringFromClass([vc class]) containsString:@"OverflowSharingListModel"]) RHRewriteMenu(self);
    }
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
    RHNoteGqlRequest(request, op);
    if ([op isEqualToString:@"RecommendedMedia"]) RHLogFeedRequest(request);
    if ([op isEqualToString:@"RecommendedMedia"] && kSameSubredditOnly && kSameSubNSFWFetch) RHRestPrefetchForRequest(request);
    BOOL isGql = [request.URL.host.lowercaseString hasPrefix:@"gql"];
    BOOL filterOp = isGql && RHFilterWantsOp(op);
    BOOL harvestOp = isGql && RHIsHarvestOp(op);
    if (completionHandler && (RHInterestingOp(op) || filterOp || harvestOp)) {
        BOOL recommended = [op isEqualToString:@"RecommendedMedia"];
        NSURLRequest *sent = request;
        BOOL rewritten = NO;
        if (recommended) {
            NSURLRequest *c = RHCommunityRequest(request);
            if (c) { sent = c; rewritten = YES; }
        }
        NSURLRequest *use = sent;
        void (^wrapped)(NSData *, NSURLResponse *, NSError *) = ^(NSData *d, NSURLResponse *r, NSError *e) {
            if (!(d.length && !e)) {
                if (recommended) RHLog(@"feed: RecommendedMedia FAILED status=%ld error=%@ bytes=%lu", (long)([r isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)r).statusCode : 0), e ? [NSString stringWithFormat:@"%@ %ld", e.domain, (long)e.code] : @"none", (unsigned long)d.length);
                completionHandler(d, r, e);
                return;
            }
            if (recommended) {
                BOOL hasErrors = [d rangeOfData:[@"\"errors\"" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, d.length)].location != NSNotFound;
                RHLog(@"feed: RecommendedMedia answered status=%ld bytes=%lu%@", (long)([r isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)r).statusCode : 0), (unsigned long)d.length, hasErrors ? @" (contains GraphQL errors)" : @"");
            }
            // Heavy work happens on our own queue so Reddit's other network replies are never held up.
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                RHIndexResponse(d);                 // start the RedGifs lookups before anything else
                RHHarvestResponse(d);               // remember posts (title -> media) for the GIF button
                NSData *base = d;
                NSURLRequest *effective = use;
                if (recommended && rewritten && !RHFeedLooksValid(d)) {
                    RHLog(@"feed: COMMUNITY rewrite rejected by server - retrying original request");
                    NSData *d0 = RHSyncFetch(request);
                    if (d0.length) { base = d0; effective = request; }
                }
                if (recommended && kRedgifsOriginal) RHResolveSwipePosts(base);
                NSData *outData;
                if (recommended) outData = RHFilterRecommended(effective, base);
                else outData = filterOp ? RHFilterGraphQL(op, base) : base;
                completionHandler(outData, r, e);
                if (base != d) RHIndexResponse(base);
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
    if (kLogVideoURLs) {
        NSString *full = URL.absoluteString ?: @"";
        NSString *vidId = URL.pathComponents.count > 1 ? URL.pathComponents[1] : nil;
        NSString *ownerPost = nil; NSInteger listIdx = -1;
        @synchronized (RHLock()) {
            ownerPost = vidId ? gVidToPost[vidId] : nil;
            if (ownerPost) { NSUInteger ix = [gLastServedIds indexOfObject:[ownerPost hasPrefix:@"t3_"] ? [ownerPost substringFromIndex:3] : ownerPost]; listIdx = ix == NSNotFound ? -1 : (NSInteger)ix; }
        }
        RHLog(@"video: %@%@ post=%@ listIdx=%ld [%@]", URL.host, URL.path, ownerPost ?: @"?", (long)listIdx, [full substringToIndex:MIN(full.length, 220)]);

    }
    return %orig(use, options);
}
%end

// Learn whether the app mutes RedGifs players (for the audio part)
%hook AVPlayer
- (void)play {
    RHNoteGifPlayer(self);
    %orig;
}
- (void)setRate:(float)rate {
    if (rate > 0) RHNoteGifPlayer(self);
    %orig;
}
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
    RHRegisterDefaults();
    RHLog(@"RedditHelper 1.0.6 loaded");
    RHExtrasInit();
}
