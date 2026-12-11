# RedditHelper 1.0 (all-in-one)

One tweak that replaces: RedditFilter, redditColorComments / ColorComments, OledKeyboard, RedditCache,
RedditCacheClearer, RedditUndoScrollUp and vgkon9 (location spoofer), on top of the existing RedditHelper features.
**Remove those dylibs from the IPA** and inject only `RedditHelper.dylib` (plus `CydiaSubstrate.framework`, as before).

## Patches screen
Open the Reddit side drawer (tap your avatar): a blue **RedditHelper Patches** button sits at the very top.
Fallback if the drawer button is not there: **long-press the screen with three fingers for about a second**.
Every feature has its own switch. Most apply immediately; hook-level changes are safest after reopening Reddit.

## What changed in 1.0
- **Download GIF** only appears when the post you opened the sheet from is a real Reddit GIF (also carousel pages).
  RedGifs, Reddit video and image posts never show it. Saving a muted video can no longer pick "the last GIF requested".
- **Same-subreddit swipe for NSFW** fills the list from the subreddit itself when Reddit's recommended feed has none.
- **Hide tab bar** while scrolling down, back when scrolling up.
- Merged tweaks: comment depth colors (classic / ocean / colorblind), OLED keyboard, clear cache (button + optional on launch),
  undo scroll-to-top (tap the status bar again), feed filter, location spoof with map picker.

## Debugging
Settings -> Debug -> **Share debug log**. Useful lines: `menu: share sheet opened, gif=...`, `swipe-rest:`, `filter:`,
`gqlfilter:`, `gqlshape`, `tabbar:`, `drawer:`, `hook:`.

## Build
GitHub Actions -> **Build RedditHelper** -> Run workflow. Artifact `RedditHelper` contains `RedditHelper.dylib` (for injecting) and the `.deb`.
