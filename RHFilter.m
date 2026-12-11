// Feed filter (replaces RedditFilter.dylib): post-processes Reddit's GraphQL responses.
// Promoted / recommended / livestream / NSFW posts are dropped from feed lists, awards and scores can be
// hidden, and AutoModerator comments start collapsed. Everything is best effort: Reddit changes its
// response shapes often, so what gets removed is logged ("gqlfilter:" lines) to make problems easy to spot.
#import <Foundation/Foundation.h>
#import "RHCommon.h"

static BOOL RHAnyRemoval(void) {
    return RHPrefBool(RHK_F_PROMOTED) || RHPrefBool(RHK_F_RECOMMENDED) || RHPrefBool(RHK_F_LIVE) || RHPrefBool(RHK_F_NSFW);
}
static BOOL RHAnyTransform(void) {
    return RHPrefBool(RHK_F_AWARDS) || RHPrefBool(RHK_F_SCORES) || RHPrefBool(RHK_F_AUTOMOD);
}

static BOOL RHOpIsFeedList(NSString *op) {
    if (![op containsString:@"Feed"]) return NO;
    if ([op isEqualToString:@"RecommendedMedia"] || [op containsString:@"Details"]) return NO;
    return YES;
}

static BOOL RHOpIsPostData(NSString *op) {
    return [op isEqualToString:@"PostInfoById"] || [op isEqualToString:@"PostInfoByIdComments"] ||
           [op isEqualToString:@"FeedPostDetailsByIds"] || [op isEqualToString:@"CommentById"] ||
           [op isEqualToString:@"PostInfoByIdsComments"];
}

BOOL RHFilterWantsOp(NSString *op) {
    if (!op.length || [op isEqualToString:@"RecommendedMedia"]) return NO;   // swipe feed has its own handling
    if ([op isEqualToString:@"PdpCommentsAds"]) return RHPrefBool(RHK_F_PROMOTED);
    if (RHOpIsFeedList(op)) return RHAnyRemoval() || RHAnyTransform();
    if (RHOpIsPostData(op)) return RHAnyTransform();
    return NO;
}

typedef struct { int ads, recs, live, nsfw, awards, scores, automod, commentAds; } RHStats;

static BOOL RHStr(id o, NSString *s) { return [o isKindOfClass:[NSString class]] && [o isEqualToString:s]; }

static BOOL RHIsAd(NSDictionary *d) {
    NSString *t = d[@"__typename"];
    if ([t isKindOfClass:[NSString class]]) {
        if ([t containsString:@"AdPost"] || [t containsString:@"Promoted"] || [t containsString:@"Sponsored"]) return YES;
        if (t.length > 2 && [t hasPrefix:@"Ad"] && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[t characterAtIndex:2]]) return YES;
    }
    if ([d[@"adPayload"] isKindOfClass:[NSDictionary class]]) return YES;
    if ([d[@"isPromoted"] isKindOfClass:[NSNumber class]] && [d[@"isPromoted"] boolValue]) return YES;
    return NO;
}

static BOOL RHIsRecommended(NSDictionary *d) {
    return [d[@"recommendationContext"] isKindOfClass:[NSDictionary class]];
}

static BOOL RHIsLivestream(NSDictionary *d) {
    NSString *t = d[@"__typename"];
    if (![t isKindOfClass:[NSString class]]) return NO;
    NSString *l = t.lowercaseString;
    return [l containsString:@"livestream"] || [l containsString:@"livebroadcast"] || [l containsString:@"broadcast"];
}

static BOOL RHIsPost(NSDictionary *d) {
    id i = d[@"id"];
    return [i isKindOfClass:[NSString class]] && [i hasPrefix:@"t3_"];
}

static BOOL RHShouldRemove(NSDictionary *d, BOOL feed, RHStats *st) {
    if (!feed) return NO;
    if (RHPrefBool(RHK_F_PROMOTED) && RHIsAd(d)) { st->ads++; return YES; }
    if (RHPrefBool(RHK_F_RECOMMENDED) && RHIsRecommended(d)) { st->recs++; return YES; }
    if (RHPrefBool(RHK_F_LIVE) && RHIsLivestream(d)) { st->live++; return YES; }
    if (RHPrefBool(RHK_F_NSFW) && RHIsPost(d) && [d[@"isNsfw"] isKindOfClass:[NSNumber class]] && [d[@"isNsfw"] boolValue]) { st->nsfw++; return YES; }
    return NO;
}

static void RHTransform(NSMutableDictionary *d, RHStats *st) {
    if (RHPrefBool(RHK_F_AWARDS)) {
        if ([d[@"awardings"] isKindOfClass:[NSArray class]] && [d[@"awardings"] count] > 0) { d[@"awardings"] = @[]; st->awards++; }
        if ([d[@"isGildable"] isKindOfClass:[NSNumber class]] && [d[@"isGildable"] boolValue]) { d[@"isGildable"] = @NO; st->awards++; }
        if (d[@"goldenUpvoteInfo"] && ![d[@"goldenUpvoteInfo"] isKindOfClass:[NSNull class]]) { d[@"goldenUpvoteInfo"] = [NSNull null]; st->awards++; }
        if ([d[@"totalAwardsReceived"] isKindOfClass:[NSNumber class]] && [d[@"totalAwardsReceived"] integerValue] > 0) { d[@"totalAwardsReceived"] = @0; st->awards++; }
    }
    if (RHPrefBool(RHK_F_SCORES)) {
        if ([d[@"isScoreHidden"] isKindOfClass:[NSNumber class]] && ![d[@"isScoreHidden"] boolValue]) { d[@"isScoreHidden"] = @YES; st->scores++; }
    }
    if (RHPrefBool(RHK_F_AUTOMOD)) {
        id ai = d[@"authorInfo"];
        if ([ai isKindOfClass:[NSDictionary class]] && RHStr(ai[@"id"], @"t2_6l4z3")) {
            id cur = d[@"isInitiallyCollapsed"];
            BOOL isComment = [d[@"id"] isKindOfClass:[NSString class]] && [d[@"id"] hasPrefix:@"t1_"];
            if (cur != nil || isComment) {
                if (![cur isKindOfClass:[NSNumber class]] || ![cur boolValue]) { d[@"isInitiallyCollapsed"] = @YES; st->automod++; }
            }
        }
    }
    if (RHPrefBool(RHK_F_PROMOTED) && [d[@"commentsPageAds"] isKindOfClass:[NSArray class]] && [d[@"commentsPageAds"] count] > 0) {
        d[@"commentsPageAds"] = @[]; st->commentAds++;
    }
}

static void RHWalk(id obj, BOOL feed, BOOL xform, RHStats *st, int depth) {
    if (depth > 40) return;
    if ([obj isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *d = obj;
        if (xform || RHPrefBool(RHK_F_PROMOTED)) RHTransform(d, st);
        for (id k in [d allKeys]) {
            id v = d[k];
            if ([v isKindOfClass:[NSMutableDictionary class]] || [v isKindOfClass:[NSMutableArray class]]) RHWalk(v, feed, xform, st, depth + 1);
        }
    } else if ([obj isKindOfClass:[NSMutableArray class]]) {
        NSMutableArray *a = obj;
        for (NSInteger i = (NSInteger)a.count - 1; i >= 0; i--) {
            id e = a[i];
            if ([e isKindOfClass:[NSDictionary class]]) {
                NSDictionary *cand = [e[@"node"] isKindOfClass:[NSDictionary class]] ? e[@"node"] : e;
                if (RHShouldRemove(cand, feed, st)) { [a removeObjectAtIndex:i]; continue; }
            }
            if ([e isKindOfClass:[NSMutableDictionary class]] || [e isKindOfClass:[NSMutableArray class]]) RHWalk(e, feed, xform, st, depth + 1);
        }
    }
}

// Logs the outline of a response once per operation so an unknown shape can be diagnosed from the log.
static void RHProbe(NSString *op, id obj, NSString *path, int depth, int *budget) {
    if (*budget <= 0 || depth > 6) return;
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *d = obj;
        NSString *t = [d[@"__typename"] isKindOfClass:[NSString class]] ? d[@"__typename"] : @"";
        NSArray *keys = [[d allKeys] sortedArrayUsingSelector:@selector(compare:)];
        (*budget)--;
        RHLog(@"gqlshape %@ %@ {%@} keys=%@", op, path, t, [[keys subarrayWithRange:NSMakeRange(0, MIN(keys.count, 14))] componentsJoinedByString:@","]);
        for (id k in keys) {
            id v = d[k];
            if ([v isKindOfClass:[NSDictionary class]] || [v isKindOfClass:[NSArray class]])
                RHProbe(op, v, [NSString stringWithFormat:@"%@.%@", path, k], depth + 1, budget);
        }
    } else if ([obj isKindOfClass:[NSArray class]]) {
        NSArray *a = obj;
        (*budget)--;
        RHLog(@"gqlshape %@ %@ [%lu]", op, path, (unsigned long)a.count);
        if (a.count) RHProbe(op, a.firstObject, [path stringByAppendingString:@"[0]"], depth + 1, budget);
    }
}

NSData *RHFilterGraphQL(NSString *op, NSData *data) {
    if (!data.length || !RHFilterWantsOp(op)) return data;
    @try {
        id root = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
        if (![root isKindOfClass:[NSMutableDictionary class]]) return data;
        static NSMutableSet *probed;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ probed = [NSMutableSet set]; });
        @synchronized (probed) {
            if (![probed containsObject:op]) {
                [probed addObject:op];
                int budget = 22;
                RHProbe(op, root, @"$", 0, &budget);
            }
        }
        BOOL feed = RHOpIsFeedList(op) || [op isEqualToString:@"PdpCommentsAds"];
        BOOL xform = RHAnyTransform() || [op isEqualToString:@"PdpCommentsAds"];
        RHStats st = {0};
        RHWalk(root, feed, xform, &st, 0);
        int total = st.ads + st.recs + st.live + st.nsfw + st.awards + st.scores + st.automod + st.commentAds;
        if (total == 0) return data;
        RHLog(@"gqlfilter: %@ removed ads=%d recommended=%d live=%d nsfw=%d | changed awards=%d scores=%d automod=%d commentAds=%d",
              op, st.ads, st.recs, st.live, st.nsfw, st.awards, st.scores, st.automod, st.commentAds);
        NSData *out = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
        return out.length ? out : data;
    } @catch (NSException *e) {
        RHLog(@"gqlfilter exception: %@", e);
        return data;
    }
}
