// RedditHelper extras: hide tab bar on scroll, comment depth colours, OLED keyboard, undo scroll-to-top,
// cache clearing, and the "Patches" entry in Reddit's side drawer. These replace the separate
// redditColorComments / ColorComments / OledKeyboard / RedditCache / RedditCacheClearer / RedditUndoScrollUp dylibs.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <substrate.h>
#import <AVFoundation/AVFoundation.h>
#import "RHCommon.h"

// ---------------------------------------------------------------- helpers
// Hooks on Reddit's own classes are retried: some of them only exist after the app has finished launching.
typedef struct { const char *cls; SEL sel; IMP repl; IMP *orig; BOOL done; } RHPendingHook;
static RHPendingHook gHooks[8];
static int gHookCount;

static void RHAddHook(const char *cls, SEL sel, IMP repl, IMP *orig) {
    if (gHookCount >= 8) return;
    gHooks[gHookCount++] = (RHPendingHook){cls, sel, repl, orig, NO};
}

static void RHTryHooks(BOOL final) {
    for (int i = 0; i < gHookCount; i++) {
        RHPendingHook *h = &gHooks[i];
        if (h->done) continue;
        Class c = objc_getClass(h->cls);
        if (c && class_getInstanceMethod(c, h->sel)) {
            MSHookMessageEx(c, h->sel, h->repl, h->orig);
            h->done = YES;
            RHLog(@"hook: installed %s %s", h->cls, sel_getName(h->sel));
        } else if (final) {
            RHLog(@"hook: %s %s not available", h->cls, sel_getName(h->sel));
        }
    }
}

static UIViewController *RHOwnerVC(UIView *v) {
    UIResponder *r = v;
    while (r && ![r isKindOfClass:[UIViewController class]]) r = r.nextResponder;
    return (UIViewController *)r;
}

// Cached copies of the prefs read on hot paths (updated when defaults change).
static BOOL gHideTabOn, gUndoOn, gColorOn, gOledOn;
static void RHRefreshHotPrefs(void) {
    gHideTabOn = RHPrefBool(RHK_HIDE_TAB);
    gUndoOn = RHPrefBool(RHK_UNDO_SCROLL);
    gColorOn = RHPrefBool(RHK_COLOR_COMMENTS);
    gOledOn = RHPrefBool(RHK_OLED_KB);
}

// ---------------------------------------------------------------- 1. hide the bottom tab bar while scrolling
// A pan recogniser on the window follows the finger (so it works whatever the feed is built from), and the bar is
// hidden by sliding and/or fading it. Anything that tries to undo that while hidden is ignored and logged.
static __weak UIView *gTabBar;
static BOOL gTabHidden;
static BOOL gTabLogged;
static BOOL gTabInternal;
static CFAbsoluteTime gTabToggleAt;
static int gTabExternalLogs;

UIView *RHFindTabBarView(void) {
    UIWindow *w = RHKeyWindow();
    UIView *cached = gTabBar;
    if (cached && cached.window && cached.window == w) return cached;
    gTabBar = nil;
    if (!w) return nil;
    NSMutableArray *vs = [NSMutableArray array];
    RHCollectViews(w, vs, 0);
    CGFloat W = w.bounds.size.width, H = w.bounds.size.height;
    UIView *best = nil;
    NSMutableArray *bottomViews = [NSMutableArray array];
    for (UIView *v in vs) {
        if (v.hidden) continue;
        CGRect r = [v convertRect:v.bounds toView:w];
        if (CGRectGetMinY(r) < H * 0.6 || CGRectGetMaxY(r) < H - 2 || CGRectGetMaxY(r) > H + 2 || r.size.height < 40 || r.size.height > 150 || r.size.width < W * 0.85) continue;
        NSString *cn = NSStringFromClass([v class]);
        if (bottomViews.count < 8) [bottomViews addObject:[NSString stringWithFormat:@"%@ %@ subs=%lu", cn, NSStringFromCGRect(r), (unsigned long)v.subviews.count]];
        BOOL named = [v isKindOfClass:[UITabBar class]] || [cn containsString:@"TabBar"];
        if (named && !best && ![cn containsString:@"Item"] && ![cn containsString:@"Button"] && ![cn containsString:@"Controller"]) best = v;
    }
    if (!gTabLogged) {
        gTabLogged = YES;
        RHLog(@"tabbar: found=%@ candidates=%@", best ? NSStringFromClass([best class]) : @"none", [bottomViews componentsJoinedByString:@" | "]);
    }
    gTabBar = best;
    return best;
}

static NSString *RHTabMode(void) { NSString *m = RHPrefString(RHK_TAB_MODE); return m.length ? m : @"slide"; }
static BOOL RHTabSlides(void) { return ![RHTabMode() isEqualToString:@"fade"]; }
static BOOL RHTabFades(void) { return ![RHTabMode() isEqualToString:@"slide"]; }

static void RHApplyTab(UIView *tb, BOOL hidden) {
    gTabInternal = YES;
    if (RHTabSlides()) tb.transform = hidden ? CGAffineTransformMakeTranslation(0, tb.bounds.size.height + 60) : CGAffineTransformIdentity;
    if (RHTabFades()) tb.alpha = hidden ? 0.0 : 1.0;
    tb.userInteractionEnabled = !hidden;
    gTabInternal = NO;
}

static void RHSetTabHidden(BOOL hide, NSString *why) {
    if (hide == gTabHidden) return;
    UIView *tb = RHFindTabBarView();
    if (!tb) return;
    gTabHidden = hide;
    gTabToggleAt = CFAbsoluteTimeGetCurrent();
    gTabExternalLogs = MIN(gTabExternalLogs, 8);            // fresh budget of "someone else touched the bar" logs
    RHLog(@"tabbar: %@ (%@) frame=%@ alpha=%.2f", hide ? @"HIDE" : @"SHOW", why, NSStringFromCGRect(tb.frame), tb.alpha);
    [UIView animateWithDuration:0.22 delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseInOut
                     animations:^{ RHApplyTab(tb, hide); }
                     completion:nil];
}

static void RHLogExternalTabChange(NSString *what) {
    if (gTabExternalLogs >= 14) return;
    gTabExternalLogs++;
    NSArray *st = [NSThread callStackSymbols];
    NSMutableArray *top = [NSMutableArray array];
    for (NSUInteger i = 2; i < MIN(st.count, (NSUInteger)7); i++) [top addObject:[st[i] length] > 90 ? [st[i] substringFromIndex:[st[i] length] - 90] : st[i]];
    RHLog(@"tabbar: %@ changed by the app while %@: %@", what, gTabHidden ? @"hidden" : @"shown", [top componentsJoinedByString:@" <- "]);
}

%hook UITabBar
- (void)setTransform:(CGAffineTransform)t {
    if (!gTabInternal && gTabHidden && RHTabSlides()) { RHLogExternalTabChange(@"transform (ignored)"); return; }
    %orig;
}
- (void)setAlpha:(CGFloat)a {
    if (!gTabInternal && gTabHidden && RHTabFades() && a > 0.01) { RHLogExternalTabChange(@"alpha (ignored)"); return; }
    %orig;
}
- (void)setFrame:(CGRect)f {
    if (!gTabInternal && gTabToggleAt && CFAbsoluteTimeGetCurrent() - gTabToggleAt < 2.0) RHLogExternalTabChange([NSString stringWithFormat:@"frame -> %@", NSStringFromCGRect(f)]);
    %orig;
}
- (void)setHidden:(BOOL)h {
    if (!gTabInternal && gTabToggleAt && CFAbsoluteTimeGetCurrent() - gTabToggleAt < 2.0) RHLogExternalTabChange([NSString stringWithFormat:@"hidden -> %d", h]);
    %orig;
}
- (void)layoutSubviews {
    %orig;
    if (gTabHidden && !gTabInternal) {                       // layout may have reset our offset: put it back
        BOOL off = RHTabSlides() && CGAffineTransformIsIdentity(self.transform);
        BOOL vis = RHTabFades() && self.alpha > 0.01;
        if (off || vis) RHApplyTab(self, YES);
    }
}
%end

static BOOL RHIsMainFeedScroll(UIScrollView *sv) {
    UIWindow *w = sv.window;
    if (!w || sv.hidden) return NO;
    CGRect r = [sv convertRect:sv.bounds toView:w];
    CGSize S = w.bounds.size;
    if (r.size.width < S.width * 0.9 || r.size.height < S.height * 0.45) return NO;
    CGRect vis = CGRectIntersection(r, w.bounds);
    if (CGRectIsNull(vis) || vis.size.width * vis.size.height < r.size.width * r.size.height * 0.7) return NO;   // off-screen neighbour page
    if (sv.contentSize.width > sv.bounds.size.width * 1.2) return NO;                 // horizontal pagers
    if (sv.contentSize.height <= sv.bounds.size.height + 80) return NO;
    UIViewController *vc = RHOwnerVC(sv);
    for (int i = 0; vc && i < 8; i++, vc = vc.parentViewController) {
        NSString *cn = NSStringFromClass([vc class]);
        if ([cn containsString:@"BottomSheet"] || [cn containsString:@"ActionSheet"] || [cn containsString:@"Overflow"] ||
            [cn containsString:@"Composer"] || [cn containsString:@"Drawer"]) return NO;
    }
    return YES;
}

// ---------------------------------------------------------------- 2. undo scroll-to-top (status bar tap)
static __weak UIScrollView *gUndoSV;
static CGPoint gUndoOffset;
static BOOL gUndoArmed;

static UIScrollView *RHStatusBarTargetScroll(void) {
    UIWindow *w = RHKeyWindow();
    if (!w) return nil;
    NSMutableArray *vs = [NSMutableArray array];
    RHCollectViews(w, vs, 0);
    UIScrollView *best = nil; CGFloat bestArea = 0;
    CGRect screen = w.bounds;
    for (UIView *v in vs) {
        if (![v isKindOfClass:[UIScrollView class]]) continue;
        UIScrollView *sv = (UIScrollView *)v;
        if (!sv.scrollsToTop || sv.hidden || sv.alpha < 0.05) continue;
        CGRect r = CGRectIntersection([sv convertRect:sv.bounds toView:w], screen);
        if (CGRectIsNull(r)) continue;
        CGFloat a = r.size.width * r.size.height;
        if (a > bestArea) { bestArea = a; best = sv; }
    }
    return best;
}

%hook UIStatusBarManager
- (void)handleTapAction:(id)action {
    if (gUndoOn) {
        UIScrollView *sv = RHStatusBarTargetScroll();
        if (sv) {
            CGFloat top = -sv.adjustedContentInset.top;
            if (gUndoArmed && gUndoSV == sv && sv.contentOffset.y <= top + 8) {
                CGPoint back = gUndoOffset;
                gUndoArmed = NO;
                RHLog(@"undo: scrolling back to y=%.0f", back.y);
                dispatch_async(dispatch_get_main_queue(), ^{ [sv setContentOffset:back animated:YES]; });
            } else if (sv.contentOffset.y > top + 120) {
                gUndoSV = sv; gUndoOffset = sv.contentOffset; gUndoArmed = YES;
            }
        }
    }
    %orig;
}
%end

// ---------------------------------------------------------------- shared scroll hook (tab bar + undo bookkeeping)
static void RHScrollMoved(UIScrollView *sv) {
    if (!gHideTabOn && !gUndoOn) return;
    CGFloat y = sv.contentOffset.y;
    CGFloat top = -sv.adjustedContentInset.top;
    if (gUndoArmed && sv == gUndoSV && sv.isDragging && y > top + 80) gUndoArmed = NO;
    if (gHideTabOn && gTabHidden && y <= top + 8 && CFAbsoluteTimeGetCurrent() - gTabToggleAt > 0.4 && RHIsMainFeedScroll(sv))
        RHSetTabHidden(NO, @"back at top");
}

%hook UIScrollView
- (void)setContentOffset:(CGPoint)offset {
    %orig;
    RHScrollMoved(self);
}
%end

%hook UIViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (gTabHidden && [self.parentViewController isKindOfClass:[UINavigationController class]]) RHSetTabHidden(NO, @"screen change");   // a screen was pushed/popped
}
%end

// ---------------------------------------------------------------- 3. comment depth colours
static NSArray<UIColor *> *RHPalette(void) {
    static NSString *lastTheme; static NSArray *cache;
    NSString *theme = RHPrefString(RHK_COLOR_THEME);
    if (cache && [lastTheme isEqualToString:theme]) return cache;
    double (*p)[3]; int n = 7;
    static double classic[7][3] = {{0.6863,0.1804,0.1529},{0.6941,0.3373,0.0627},{0.5882,0.4667,0.1529},{0.1765,0.4392,0.2980},{0.1216,0.4078,0.6941},{0.1333,0.2745,0.5333},{0.3922,0.2314,0.5843}};
    static double ocean[7][3] = {{0.00,0.47,0.62},{0.00,0.58,0.64},{0.13,0.55,0.75},{0.20,0.40,0.70},{0.10,0.30,0.55},{0.25,0.65,0.70},{0.05,0.45,0.45}};
    static double colorblind[7][3] = {{0.902,0.624,0.000},{0.337,0.706,0.914},{0.000,0.620,0.451},{0.941,0.894,0.259},{0.000,0.447,0.698},{0.835,0.369,0.000},{0.800,0.475,0.655}};
    if ([theme isEqualToString:@"ocean"]) p = ocean;
    else if ([theme isEqualToString:@"colorblind"]) p = colorblind;
    else p = classic;
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 0; i < n; i++) [a addObject:[UIColor colorWithRed:p[i][0] green:p[i][1] blue:p[i][2] alpha:1]];
    lastTheme = theme; cache = a;
    return a;
}

static void (*orig_FSV_layoutSubviews)(id, SEL);
static void new_FSV_layoutSubviews(UIView *self, SEL _cmd) {
    orig_FSV_layoutSubviews(self, _cmd);
    if (!gColorOn) return;
    static Class divider;
    if (!divider) divider = objc_getClass("PDP_CommentSheet_Impl.VerticalDivider");
    if (!divider) return;
    BOOL root = self.frame.origin.x == 0;
    NSArray *subs = self.subviews;
    NSArray *pal = RHPalette();
    for (NSUInteger i = 0; i < subs.count; i++) {
        UIView *s = subs[i];
        if (![s isKindOfClass:divider]) continue;
        UIColor *want = root ? [UIColor clearColor] : pal[i % pal.count];
        if (![s.backgroundColor isEqual:want]) s.backgroundColor = want;
    }
}

// ---------------------------------------------------------------- 4. OLED keyboard
@interface UIKBVisualEffectView : UIVisualEffectView
- (void)setBackgroundEffects:(NSArray *)effects;
@end
@interface UIKeyboardDockView : UIView @end
@interface UIKeyboard : UIView @end
@interface UIPredictionViewController : UIViewController @end

static BOOL RHKBDark(UIView *v) { return gOledOn && v.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark; }

%hook UIKBVisualEffectView
- (void)setBackgroundEffects:(NSArray *)effects {
    if (RHKBDark(self)) { %orig(@[]); self.backgroundColor = [UIColor blackColor]; return; }
    %orig;
}
- (void)layoutSubviews {
    %orig;
    if (RHKBDark(self)) self.backgroundColor = [UIColor blackColor];
}
%end

%hook UIKeyboardDockView
- (void)layoutSubviews {
    %orig;
    if (RHKBDark(self)) self.backgroundColor = [UIColor blackColor];
}
%end

%hook UIKeyboard
- (void)layoutSubviews {
    %orig;
    if (RHKBDark(self)) self.backgroundColor = [UIColor blackColor];
}
%end

%hook UIInputView
- (void)layoutSubviews {
    %orig;
    if (self.inputViewStyle == UIInputViewStyleKeyboard && RHKBDark(self)) self.backgroundColor = [UIColor blackColor];
}
%end

%hook UIPredictionViewController
- (void)viewDidLayoutSubviews {
    %orig;
    if (RHKBDark(self.view)) self.view.backgroundColor = [UIColor blackColor];
}
%end

// ---------------------------------------------------------------- 5. caches
static unsigned long long RHDirSize(NSString *path) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDir]) return 0;
    if (!isDir) return [[fm attributesOfItemAtPath:path error:nil] fileSize];
    unsigned long long total = 0;
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:path];
    for (NSString *f in en) {
        NSDictionary *a = [en fileAttributes];
        if ([a[NSFileType] isEqual:NSFileTypeRegular]) total += [a fileSize];
        (void)f;
    }
    return total;
}

static NSArray<NSString *> *RHCachePaths(void) {
    NSString *home = NSHomeDirectory();
    NSMutableArray *paths = [NSMutableArray arrayWithObjects:
        [home stringByAppendingPathComponent:@"Library/Caches/com.reddit.Reddit"],
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"VideoCache"], nil];
    NSString *lib = [home stringByAppendingPathComponent:@"Library"];
    for (NSString *n in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:lib error:nil] ?: @[]) {
        if ([n containsString:@"UserManagedAssets"]) [paths addObject:[lib stringByAppendingPathComponent:n]];
    }
    return paths;
}

unsigned long long RHCacheSizeBytes(void) {
    unsigned long long t = 0;
    for (NSString *p in RHCachePaths()) t += RHDirSize(p);
    return t;
}

void RHClearUserManagedAssets(void) {
    NSString *lib = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *n in [fm contentsOfDirectoryAtPath:lib error:nil] ?: @[]) {
        if ([n containsString:@"UserManagedAssets"]) {
            [fm removeItemAtPath:[lib stringByAppendingPathComponent:n] error:nil];
            RHLog(@"cache: removed Library/%@", n);
        }
    }
}

void RHClearCaches(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in RHCachePaths()) {
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:p isDirectory:&isDir]) continue;
        if (isDir && ![p containsString:@"UserManagedAssets"]) {
            for (NSString *c in [fm contentsOfDirectoryAtPath:p error:nil] ?: @[]) [fm removeItemAtPath:[p stringByAppendingPathComponent:c] error:nil];
        } else {
            [fm removeItemAtPath:p error:nil];
        }
    }
    RHLog(@"cache: cleared");
}

// ---------------------------------------------------------------- 6. "Patches" entry in the side drawer (+ 3-finger long-press fallback)
@interface RHEntryTarget : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)open;
- (void)longPress:(UILongPressGestureRecognizer *)g;
- (void)panned:(UIPanGestureRecognizer *)g;
@end

static __weak UIScrollView *gPanScroll;
static CGFloat gPanLast, gPanRun;
static int gPanDir;

@implementation RHEntryTarget
+ (instancetype)shared { static RHEntryTarget *o; static dispatch_once_t t; dispatch_once(&t, ^{ o = [RHEntryTarget new]; }); return o; }
- (void)open { RHPresentSettings(); }
- (void)longPress:(UILongPressGestureRecognizer *)g { if (g.state == UIGestureRecognizerStateBegan) RHPresentSettings(); }

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if (![g isKindOfClass:[UIPanGestureRecognizer class]]) return YES;
    if (!gHideTabOn) return NO;
    UIWindow *w = RHKeyWindow();
    if (!w) return NO;
    UIView *hit = [w hitTest:[g locationInView:w] withEvent:nil];
    UIScrollView *found = nil;
    for (UIView *v = hit; v; v = v.superview) {
        if ([v isKindOfClass:[UIScrollView class]] && RHIsMainFeedScroll((UIScrollView *)v)) { found = (UIScrollView *)v; break; }
    }
    gPanScroll = found;
    gPanLast = 0; gPanRun = 0; gPanDir = 0;
    return found != nil;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)o { return YES; }

// The finger decides: ~30pt of finger-up movement hides the bar, ~24pt of finger-down movement brings it back.
- (void)panned:(UIPanGestureRecognizer *)g {
    UIScrollView *sv = gPanScroll;
    if (!sv || !gHideTabOn) return;
    CGFloat top = -sv.adjustedContentInset.top, y = sv.contentOffset.y;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL cooled = now - gTabToggleAt > 0.35;
    if (g.state == UIGestureRecognizerStateChanged) {
        CGFloat ty = [g translationInView:g.view].y;
        CGFloat step = ty - gPanLast;
        gPanLast = ty;
        if (step == 0) return;
        int dir = step > 0 ? 1 : -1;
        if (dir != gPanDir) { gPanDir = dir; gPanRun = 0; }
        gPanRun += fabs(step);
        if (y <= top + 24) { if (gTabHidden && cooled) RHSetTabHidden(NO, @"at top"); return; }
        if (dir < 0 && gPanRun > 30 && y > top + 120 && !gTabHidden && cooled) RHSetTabHidden(YES, [NSString stringWithFormat:@"swipe up y=%.0f", y]);
        else if (dir > 0 && gPanRun > 24 && gTabHidden && cooled) RHSetTabHidden(NO, @"swipe down");
    } else if (g.state == UIGestureRecognizerStateEnded) {
        CGFloat vy = [g velocityInView:g.view].y;
        if (fabs(vy) > 900 && cooled) {
            if (vy < 0 && y > top + 120 && !gTabHidden) RHSetTabHidden(YES, @"flick up");
            else if (vy > 0 && gTabHidden) RHSetTabHidden(NO, @"flick down");
        }
    }
}
@end

static const NSInteger kRHDrawerButtonTag = 0x52480001;
static const void *kDrawerInsetKey = &kDrawerInsetKey;

static void RHInstallDrawerEntry(UIViewController *vc) {
    UIView *root = vc.view;
    if (!root || root.bounds.size.width < 100) return;
    const CGFloat extra = 48;
    if (!objc_getAssociatedObject(vc, kDrawerInsetKey)) {
        objc_setAssociatedObject(vc, kDrawerInsetKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIEdgeInsets in = vc.additionalSafeAreaInsets;
        in.top += extra;
        vc.additionalSafeAreaInsets = in;
    }
    UIButton *btn = (UIButton *)[root viewWithTag:kRHDrawerButtonTag];
    if (!btn) {
        btn = [UIButton buttonWithType:UIButtonTypeSystem];
        btn.tag = kRHDrawerButtonTag;
        [btn setTitle:@"  RedditHelper Patches" forState:UIControlStateNormal];
        [btn setImage:[UIImage systemImageNamed:@"slider.horizontal.3"] forState:UIControlStateNormal];
        btn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        btn.tintColor = [UIColor whiteColor];
        btn.backgroundColor = [UIColor colorWithRed:0.0 green:0.47 blue:0.83 alpha:1];
        btn.layer.cornerRadius = 10;
        btn.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [btn addTarget:[RHEntryTarget shared] action:@selector(open) forControlEvents:UIControlEventTouchUpInside];
        [root addSubview:btn];
        RHLog(@"drawer: added Patches button to %@", NSStringFromClass([vc class]));
    }
    CGFloat baseTop = root.safeAreaInsets.top - vc.additionalSafeAreaInsets.top;
    btn.frame = CGRectMake(16, MAX(baseTop, 0) + 6, root.bounds.size.width - 32, 36);
    [root bringSubviewToFront:btn];
}

static void (*orig_UDVC_viewDidLayoutSubviews)(id, SEL);
static void new_UDVC_viewDidLayoutSubviews(UIViewController *self, SEL _cmd) {
    orig_UDVC_viewDidLayoutSubviews(self, _cmd);
    RHInstallDrawerEntry(self);
}

static void (*orig_UDVC_viewDidAppear)(id, SEL, BOOL);
static void new_UDVC_viewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    orig_UDVC_viewDidAppear(self, _cmd, animated);
    RHInstallDrawerEntry(self);
    static int dumps = 0;
    if (dumps < 1) {
        dumps++;
        NSMutableArray *vs = [NSMutableArray array];
        RHCollectViews(self.view, vs, 0);
        for (UIView *v in vs) {
            if ([v isKindOfClass:[UIScrollView class]] || [NSStringFromClass([v class]) containsString:@"Hosting"])
                RHLog(@"drawer-dump %@ %@", NSStringFromClass([v class]), NSStringFromCGRect(v.frame));
        }
    }
}

%hook UIWindow
- (void)becomeKeyWindow {
    %orig;
    static const void *kInstalled = &kInstalled;
    if (objc_getAssociatedObject(self, kInstalled)) return;
    objc_setAssociatedObject(self, kInstalled, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UILongPressGestureRecognizer *g = [[UILongPressGestureRecognizer alloc] initWithTarget:[RHEntryTarget shared] action:@selector(longPress:)];
    g.numberOfTouchesRequired = 3;
    g.minimumPressDuration = 0.8;
    g.cancelsTouchesInView = NO;
    [self addGestureRecognizer:g];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:[RHEntryTarget shared] action:@selector(panned:)];
    pan.delegate = [RHEntryTarget shared];
    pan.cancelsTouchesInView = NO;
    pan.delaysTouchesBegan = NO;
    pan.delaysTouchesEnded = NO;
    [self addGestureRecognizer:pan];
}
%end

// ---------------------------------------------------------------- init
static void RHObservePlayerProblems(void) {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    static int logs = 0;
    NSString *(^desc)(AVPlayerItem *) = ^NSString *(AVPlayerItem *item) {
        AVAsset *a = item.asset;
        NSURL *u = [a isKindOfClass:[AVURLAsset class]] ? ((AVURLAsset *)a).URL : nil;
        return [NSString stringWithFormat:@"%@%@", u.host ?: @"(file/none)", u.lastPathComponent ? [@"/" stringByAppendingString:u.lastPathComponent] : @""];
    };
    [nc addObserverForName:AVPlayerItemFailedToPlayToEndTimeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        if (logs++ > 80) return;
        NSError *err = n.userInfo[AVPlayerItemFailedToPlayToEndTimeErrorKey];
        RHLog(@"player: FAILED %@ error=%@ %ld", desc(n.object), err.domain, (long)err.code);
    }];
    [nc addObserverForName:AVPlayerItemPlaybackStalledNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        if (logs++ > 80) return;
        RHLog(@"player: STALLED %@", desc(n.object));
    }];
    [nc addObserverForName:AVPlayerItemNewErrorLogEntryNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        if (logs++ > 80) return;
        AVPlayerItemErrorLogEvent *ev = ((AVPlayerItem *)n.object).errorLog.events.lastObject;
        RHLog(@"player: error log %@ status=%ld %@ %@", desc(n.object), (long)ev.errorStatusCode, ev.errorDomain, ev.errorComment ?: @"");
    }];
}

void RHExtrasInit(void) {
    RHRefreshHotPrefs();
    RHObservePlayerProblems();
    [[NSNotificationCenter defaultCenter] addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil
                                                  usingBlock:^(NSNotification *n) { RHRefreshHotPrefs(); }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil
                                                  usingBlock:^(NSNotification *n) {
        if (RHPrefBool(RHK_CLEAR_ASSETS)) RHClearUserManagedAssets();
    }];
    if (RHPrefBool(RHK_CLEAR_ASSETS)) RHClearUserManagedAssets();

    RHAddHook("SliceKit.FlexStackView", @selector(layoutSubviews), (IMP)new_FSV_layoutSubviews, (IMP *)&orig_FSV_layoutSubviews);
    RHAddHook("UserDrawerViewController", @selector(viewDidLayoutSubviews), (IMP)new_UDVC_viewDidLayoutSubviews, (IMP *)&orig_UDVC_viewDidLayoutSubviews);
    RHAddHook("UserDrawerViewController", @selector(viewDidAppear:), (IMP)new_UDVC_viewDidAppear, (IMP *)&orig_UDVC_viewDidAppear);
    RHTryHooks(NO);
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:nil
                                                  usingBlock:^(NSNotification *n) { RHTryHooks(NO); }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ RHTryHooks(YES); });
}
