// Shared declarations for all RedditHelper source files.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---- logging / UI helpers (defined in Tweak.x) ----
void RHLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
void RHToast(NSString *msg);
void RHCollectViews(UIView *v, NSMutableArray *out, int depth);
NSString *RHTextOfView(UIView *v);
NSString *RHLogPath(void);

// ---- preferences (RHPrefs.m) ----
void RHRegisterDefaults(void);
BOOL RHPrefBool(NSString *key);
void RHPrefSetBool(NSString *key, BOOL v);
NSString *RHPrefString(NSString *key);
void RHPrefSetString(NSString *key, NSString *v);
double RHPrefDouble(NSString *key);
void RHPrefSetDouble(NSString *key, double v);

// ---- windows / controllers (RHPrefs.m) ----
UIWindow *RHKeyWindow(void);
UIViewController *RHTopViewController(void);

// ---- settings UI (RHSettingsUI.m) ----
void RHPresentSettings(void);

// ---- extras (RHExtras.x) ----
void RHExtrasInit(void);
unsigned long long RHCacheSizeBytes(void);
void RHClearCaches(void);
void RHClearUserManagedAssets(void);
UIView *RHFindTabBarView(void);

// ---- feed filter (RHFilter.m) ----
BOOL RHFilterWantsOp(NSString *op);
NSData *RHFilterGraphQL(NSString *op, NSData *data);

// ---- location spoof (RHLocation.m) ----
void RHLocationInit(void);
BOOL RHLocationSpoofActive(void);
void RHPresentMapPicker(void);

#ifdef __cplusplus
}
#endif

// Preference keys
#define RHK_SKIP_NSFW      @"rh.skipNSFW"
#define RHK_SAME_SUB       @"rh.sameSubreddit"
#define RHK_SAME_SUB_NSFW  @"rh.sameSubredditNSFWFetch"
#define RHK_REDGIFS        @"rh.redgifsOriginal"
#define RHK_COPY_TEXT      @"rh.copyText"
#define RHK_NO_COLLAPSE    @"rh.noCommentCollapse"
#define RHK_GIF_DL         @"rh.gifDownload"
#define RHK_HIDE_TAB       @"rh.hideTabBar"
#define RHK_TAB_MODE       @"rh.tabBarMode"
#define RHK_COLOR_COMMENTS @"rh.colorComments"
#define RHK_COLOR_THEME    @"rh.colorTheme"
#define RHK_OLED_KB        @"rh.oledKeyboard"
#define RHK_UNDO_SCROLL    @"rh.undoScrollUp"
#define RHK_CLEAR_ASSETS   @"rh.clearAssetsOnActive"
#define RHK_F_PROMOTED     @"rh.filter.promoted"
#define RHK_F_RECOMMENDED  @"rh.filter.recommended"
#define RHK_F_LIVE         @"rh.filter.livestreams"
#define RHK_F_NSFW         @"rh.filter.nsfw"
#define RHK_F_AWARDS       @"rh.filter.hideAwards"
#define RHK_F_SCORES       @"rh.filter.hideScores"
#define RHK_F_AUTOMOD      @"rh.filter.collapseAutoMod"
#define RHK_LOC_ON         @"rh.location.on"
#define RHK_LOC_LAT        @"rh.location.lat"
#define RHK_LOC_LON        @"rh.location.lon"
#define RHK_DEBUG_LOG      @"rh.debugLog"
