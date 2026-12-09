// RedditHelper - rootless tweak for Reddit (com.reddit.Reddit)
// Phase 1: (a) auto-skip the "NSFW community" roadblock
//          (b) log screens, network operations and video URLs to a file so
//              the next features (same-subreddit video swipe, original
//              RedGifs playback) can be written against real data.

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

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

static BOOL RHTrySkipRoadblock(UIView *anchor) {
    UIWindow *win = anchor.window;
    if (!win) return NO;
    if (CFAbsoluteTimeGetCurrent() - gLastSkip < 1.5) return NO;

    NSArray *nodes = RHCollect(win);
    BOOL found = NO;
    id cont = nil;
    NSMutableArray *labels = [NSMutableArray array];
    for (id n in nodes) {
        NSString *l = RHLabel(n);
        if (!l.length) continue;
        if ([l rangeOfString:@"NSFW community" options:NSCaseInsensitiveSearch].location != NSNotFound) found = YES;
        if (!cont && [l caseInsensitiveCompare:@"Continue"] == NSOrderedSame) cont = n;
        if (labels.count < 40) [labels addObject:l];
    }
    if (!found) return NO;

    RHLog(@"roadblock detected; labels=%@", labels);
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

static BOOL RHNameHint(NSString *cn) {
    NSArray *hints = @[@"roadblock", @"nsfw", @"hosting", @"dialog", @"sheet",
                       @"modal", @"alert", @"popup", @"overlay", @"interstitial"];
    NSString *lc = cn.lowercaseString;
    for (NSString *h in hints) {
        if ([lc rangeOfString:h].location != NSNotFound) return YES;
    }
    return NO;
}

// ---------------- (a) NSFW roadblock ----------------
%hook UIViewController
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    NSString *cn = NSStringFromClass([self class]);
    if (kLogScreens) RHLog(@"screen: %@ presented=%d", cn, self.presentingViewController != nil);
    if (!kAutoSkipNSFWRoadblock) return;
    if (!(self.presentingViewController != nil || RHNameHint(cn))) return;

    __weak UIViewController *wself = self;
    for (NSNumber *d in @[@0.25, @0.7, @1.4]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *s = wself;
            if (s && s.isViewLoaded && s.view.window) RHTrySkipRoadblock(s.view);
        });
    }
}
%end

// ---------------- (b) discovery logging ----------------
static void RHLogRequest(NSURLRequest *req) {
    if (!kLogNetwork || !req.URL) return;
    NSString *host = req.URL.host.lowercaseString;
    if (!host || [host rangeOfString:@"reddit"].location == NSNotFound) return;
    if ([host rangeOfString:@"redditmedia"].location != NSNotFound) return;
    if ([host rangeOfString:@"redditstatic"].location != NSNotFound) return;

    NSString *op = [req valueForHTTPHeaderField:@"X-APOLLO-OPERATION-NAME"] ?: @"";
    NSData *body = req.HTTPBody;
    if (!op.length && body.length) {
        id j = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        if ([j isKindOfClass:[NSDictionary class]]) {
            id name = j[@"operationName"];
            id ident = j[@"id"];
            op = [NSString stringWithFormat:@"%@ %@", name ?: @"", ident ?: @""];
        }
    }
    NSString *url = req.URL.absoluteString;
    if (url.length > 160) url = [url substringToIndex:160];
    RHLog(@"net: %@ %@ op=%@", req.HTTPMethod, url, op);
}

%hook __NSURLSessionLocal
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request {
    RHLogRequest(request);
    return %orig;
}
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    RHLogRequest(request);
    return %orig;
}
%end

%hook AVURLAsset
- (instancetype)initWithURL:(NSURL *)URL options:(NSDictionary *)options {
    if (kLogVideoURLs) RHLog(@"video: %@", URL.absoluteString);
    return %orig;
}
%end

%ctor {
    RHLog(@"RedditHelper 0.1.0 loaded");
}
