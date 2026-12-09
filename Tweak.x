// RedditHelper - rootless tweak for Reddit (com.reddit.Reddit)
// Phase 1: (a) auto-skip the "NSFW community" roadblock
//          (b) log screens, network operations and video URLs to a file so
//              the next features (same-subreddit video swipe, original
//              RedGifs playback) can be written against real data.

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

// ---------------- settings ----------------
static const BOOL kAutoSkipNSFWRoadblock = YES;
static const BOOL kLogScreens    = YES;
static const BOOL kLogNetwork    = YES;
static const BOOL kLogVideoURLs  = YES;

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

// ---------------- accessibility tree helpers ----------------
// The roadblock is most likely SwiftUI, so we walk both subviews and
// accessibility elements and look for the visible text.
static NSArray *RHChildren(id node) {
    NSMutableArray *out = [NSMutableArray array];
    @try {
        if ([node isKindOfClass:[UIView class]]) {
            [out addObjectsFromArray:[(UIView *)node subviews]];
        }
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

static NSArray *RHCollect(id root) {
    NSMutableArray *all = [NSMutableArray array];
    NSMutableArray *queue = [NSMutableArray arrayWithObject:root];
    NSHashTable *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality];
    [seen addObject:root];
    while (queue.count > 0 && all.count < 4000) {
        id n = queue[0];
        [queue removeObjectAtIndex:0];
        [all addObject:n];
        for (id c in RHChildren(n)) {
            if (![seen containsObject:c]) {
                [seen addObject:c];
                [queue addObject:c];
            }
        }
    }
    return all;
}

static NSString *RHLabel(id n) {
    NSString *l = nil;
    @try {
        if ([n respondsToSelector:@selector(accessibilityLabel)]) l = [n accessibilityLabel];
    } @catch (__unused NSException *e) {}
    return [l isKindOfClass:[NSString class]] ? l : nil;
}

static CFAbsoluteTime gLastSkip = 0;

static BOOL RHIsRoadblockText(NSString *l) {
    return [l rangeOfString:@"NSFW community" options:NSCaseInsensitiveSearch].location != NSNotFound
        || [l rangeOfString:@"Not Safe For Work" options:NSCaseInsensitiveSearch].location != NSNotFound
        || [l rangeOfString:@"NSFW means" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

// Scans every window (the dialog may live in its own window) for the roadblock text.
static BOOL RHTrySkipRoadblock(BOOL dumpLabels) {
    if (CFAbsoluteTimeGetCurrent() - gLastSkip < 1.5) return NO;

    BOOL found = NO;
    id cont = nil;
    NSMutableArray *labels = [NSMutableArray array];
    for (UIWindow *win in [UIApplication sharedApplication].windows) {
        if (win.hidden) continue;
        NSString *wn = NSStringFromClass([win class]);
        if ([wn hasPrefix:@"UIText"] || [wn hasPrefix:@"UIRemote"]) continue;   // keyboard windows
        for (id n in RHCollect(win)) {
            NSString *l = RHLabel(n);
            if (!l.length) continue;
            if (RHIsRoadblockText(l)) found = YES;
            if (!cont && [l caseInsensitiveCompare:@"Continue"] == NSOrderedSame) cont = n;
            if (dumpLabels && labels.count < 60) [labels addObject:l];
        }
    }
    if (dumpLabels) RHLog(@"labels dump: %@", labels);
    if (!found) return NO;

    RHLog(@"roadblock text FOUND");
    if (!cont) {
        RHLog(@"roadblock: no 'Continue' element found");
        return NO;
    }

    BOOL ok = NO;
    if ([cont isKindOfClass:[UIControl class]]) {
        [(UIControl *)cont sendActionsForControlEvents:UIControlEventTouchUpInside];
        ok = YES;
    } else if ([cont respondsToSelector:@selector(accessibilityActivate)]) {
        ok = [cont accessibilityActivate];
    }
    RHLog(@"roadblock: activate Continue (%@) -> %d", NSStringFromClass([cont class]), ok);
    if (ok) gLastSkip = CFAbsoluteTimeGetCurrent();
    return ok;
}

// ---------------- (a) NSFW roadblock ----------------
// The log from v0.1 showed no separate roadblock screen, so the dialog is
// probably a view/overlay on top of the subreddit screen. We therefore scan
// after EVERY screen appears, with delays long enough for the network reply.
%hook UIViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    NSString *cn = NSStringFromClass([self class]);
    if (kLogScreens) RHLog(@"screen: %@ presented=%d", cn, self.presentingViewController != nil);
    if (!kAutoSkipNSFWRoadblock) return;
    if ([cn hasPrefix:@"UI"] || [cn hasPrefix:@"_UI"]) return;   // keyboard, system

    BOOL isSub = [cn rangeOfString:@"Subreddit"].location != NSNotFound;
    NSArray *delays = @[@0.3, @0.8, @1.5, @2.5, @4.0];
    for (NSNumber *d in delays) {
        BOOL dump = isSub && (d.doubleValue == 1.5);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            RHTrySkipRoadblock(dump);
        });
    }
}
%end

// ---------------- (b) discovery logging ----------------
static NSString *RHOpName(NSURLRequest *req) {
    NSString *op = [req valueForHTTPHeaderField:@"X-APOLLO-OPERATION-NAME"] ?: @"";
    if (!op.length && req.HTTPBody.length) {
        id j = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:0 error:nil];
        if ([j isKindOfClass:[NSDictionary class]]) {
            id name = j[@"operationName"];
            id ident = j[@"id"];
            op = [NSString stringWithFormat:@"%@ %@", name ?: @"", ident ?: @""];
        }
    }
    return op;
}

static BOOL RHInterestingOp(NSString *op) {
    return [op isEqualToString:@"RecommendedMedia"] || [op isEqualToString:@"FeedPostDetailsByIds"];
}

static NSString *RHPrefix(NSData *d, NSUInteger n) {
    if (!d.length) return @"";
    NSData *cut = d.length > n ? [d subdataWithRange:NSMakeRange(0, n)] : d;
    return [[NSString alloc] initWithData:cut encoding:NSUTF8StringEncoding] ?: @"<non-utf8>";
}

static void RHLogRequest(NSURLRequest *req) {
    if (!kLogNetwork || !req.URL) return;
    NSString *host = req.URL.host.lowercaseString;
    if (!host || [host rangeOfString:@"reddit"].location == NSNotFound) return;
    if ([host rangeOfString:@"redditmedia"].location != NSNotFound) return;
    if ([host rangeOfString:@"redditstatic"].location != NSNotFound) return;

    NSString *op = RHOpName(req);
    NSString *url = req.URL.absoluteString;
    if (url.length > 160) url = [url substringToIndex:160];
    RHLog(@"net: %@ %@ op=%@", req.HTTPMethod, url, op);
    if (RHInterestingOp(op)) {
        RHLog(@"REQBODY %@: %@", op, RHPrefix(req.HTTPBody, 2500));
    }
}

static void RHLogResponse(NSURLRequest *req, NSData *data) {
    NSString *op = RHOpName(req);
    if (!RHInterestingOp(op)) return;
    RHLog(@"RESPBODY %@ (%lu bytes): %@", op, (unsigned long)data.length, RHPrefix(data, 4000));
}

// Apollo may use delegate callbacks instead of completion handlers, so we also
// wrap the session delegate's didReceiveData: method (once per class).
static void RHHookDelegate(id delegate) {
    if (!delegate) return;
    static NSMutableSet *done;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ done = [NSMutableSet set]; });
    Class c = [delegate class];
    NSString *key = NSStringFromClass(c);
    @synchronized (done) {
        if ([done containsObject:key]) return;
        [done addObject:key];
    }
    SEL sel = @selector(URLSession:dataTask:didReceiveData:);
    Method m = class_getInstanceMethod(c, sel);
    if (!m) { RHLog(@"delegate %@ has no didReceiveData:", key); return; }
    typedef void (*OrigFn)(id, SEL, NSURLSession *, NSURLSessionDataTask *, NSData *);
    OrigFn orig = (OrigFn)method_getImplementation(m);
    IMP imp = imp_implementationWithBlock(^(id obj, NSURLSession *s, NSURLSessionDataTask *t, NSData *d) {
        RHLogResponse(t.originalRequest, d);
        orig(obj, sel, s, t, d);
    });
    method_setImplementation(m, imp);
    RHLog(@"hooked delegate %@", key);
}

%hook __NSURLSessionLocal
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request {
    RHLogRequest(request);
    RHHookDelegate([(NSURLSession *)self delegate]);
    return %orig;
}
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    RHLogRequest(request);
    if (completionHandler && RHInterestingOp(RHOpName(request))) {
        void (^wrapped)(NSData *, NSURLResponse *, NSError *) = ^(NSData *d, NSURLResponse *r, NSError *e) {
            RHLogResponse(request, d);
            completionHandler(d, r, e);
        };
        return %orig(request, wrapped);
    }
    return %orig;
}
%end

// Where does Reddit remember "I accepted this NSFW community"?
static int gDefaultsLogs = 0;
%hook NSUserDefaults
- (void)setObject:(id)value forKey:(NSString *)key {
    if (gDefaultsLogs < 80 && [key isKindOfClass:[NSString class]] &&
        [key rangeOfString:@"nsfw" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        gDefaultsLogs++;
        RHLog(@"defaults SET %@ = %@", key, value);
    }
    %orig;
}
- (id)objectForKey:(NSString *)key {
    id v = %orig;
    if (gDefaultsLogs < 80 && [key isKindOfClass:[NSString class]] &&
        [key rangeOfString:@"nsfw" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        gDefaultsLogs++;
        RHLog(@"defaults GET %@ -> %@", key, v);
    }
    return v;
}
%end

%hook AVURLAsset
- (instancetype)initWithURL:(NSURL *)URL options:(NSDictionary *)options {
    if (kLogVideoURLs) RHLog(@"video: %@", URL.absoluteString);
    return %orig;
}
%end

%ctor {
    RHLog(@"RedditHelper 0.2.0 loaded");
}
