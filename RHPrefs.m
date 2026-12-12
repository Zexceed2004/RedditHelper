#import "RHCommon.h"

static NSUserDefaults *RHDefaults(void) { return [NSUserDefaults standardUserDefaults]; }

void RHRegisterDefaults(void) {
    [RHDefaults() registerDefaults:@{
        RHK_SKIP_NSFW: @YES,
        RHK_SAME_SUB: @YES,
        RHK_SAME_SUB_NSFW: @YES,
        RHK_REDGIFS: @YES,
        RHK_COPY_TEXT: @YES,
        RHK_NO_COLLAPSE: @YES,
        RHK_GIF_DL: @YES,
        RHK_HIDE_TAB: @YES,
        RHK_TAB_MODE: @"slide",
        RHK_COLOR_COMMENTS: @YES,
        RHK_COLOR_THEME: @"classic",
        RHK_OLED_KB: @YES,
        RHK_UNDO_SCROLL: @YES,
        RHK_CLEAR_ASSETS: @NO,
        RHK_F_PROMOTED: @YES,
        RHK_F_RECOMMENDED: @YES,
        RHK_F_LIVE: @YES,
        RHK_F_NSFW: @NO,
        RHK_F_AWARDS: @NO,
        RHK_F_SCORES: @NO,
        RHK_F_AUTOMOD: @YES,
        RHK_LOC_ON: @NO,
        RHK_LOC_LAT: @0.0,
        RHK_LOC_LON: @0.0,
        RHK_DEBUG_LOG: @YES,
    }];
}

BOOL RHPrefBool(NSString *key) { return [RHDefaults() boolForKey:key]; }
void RHPrefSetBool(NSString *key, BOOL v) { [RHDefaults() setBool:v forKey:key]; }
NSString *RHPrefString(NSString *key) { return [RHDefaults() stringForKey:key] ?: @""; }
void RHPrefSetString(NSString *key, NSString *v) { [RHDefaults() setObject:v forKey:key]; }
double RHPrefDouble(NSString *key) { return [RHDefaults() doubleForKey:key]; }
void RHPrefSetDouble(NSString *key, double v) { [RHDefaults() setDouble:v forKey:key]; }

UIWindow *RHKeyWindow(void) {
    UIWindow *best = nil;
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if (![sc isKindOfClass:[UIWindowScene class]]) continue;
        if (sc.activationState != UISceneActivationStateForegroundActive && best) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) {
            if (w.isKeyWindow) best = w;
        }
    }
    return best;
}

UIViewController *RHTopViewController(void) {
    UIViewController *vc = RHKeyWindow().rootViewController;
    for (int i = 0; vc && i < 20; i++) {
        if (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
        else if ([vc isKindOfClass:[UINavigationController class]] && ((UINavigationController *)vc).topViewController) vc = ((UINavigationController *)vc).topViewController;
        else if ([vc isKindOfClass:[UITabBarController class]] && ((UITabBarController *)vc).selectedViewController) vc = ((UITabBarController *)vc).selectedViewController;
        else break;
    }
    return vc;
}
