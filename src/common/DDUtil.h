#import <Cocoa/Cocoa.h>
#import <os/log.h>

NS_ASSUME_NONNULL_BEGIN

// NSLog output is stored as "<private>" in the macOS log, so it cannot be read back.
#define DDLog(...) \
    os_log(OS_LOG_DEFAULT, "DisplayDeck: %{public}@", [NSString stringWithFormat:__VA_ARGS__])

BOOL DDPreference(NSString *key);

NSError *DDError(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
BOOL DDErrorIsCancellation(NSError *error);

NSString *DDShellQuote(NSString *s);
NSString *DDAppleScriptEscape(NSString *s);
BOOL DDRunPrivilegedShell(NSString *script, NSError **error);

// Runs `block` once no menu is open. A block on the main queue would not do for
// one that shows a dialog: nothing else on that queue runs until it returns.
void DDAfterMenuCloses(NSMenu *menu, void (^block)(void));

typedef CGError (*DDDisplayListFn)(uint32_t, CGDirectDisplayID * _Nullable, uint32_t *);
NSArray<NSNumber *> *DDQueryDisplayList(DDDisplayListFn fn);

CGDirectDisplayID DDScreenDisplayID(NSScreen *screen);
NSScreen * _Nullable DDScreenForDisplay(CGDirectDisplayID displayID);

NSWindow *DDOverlayWindow(NSRect frame, NSWindowLevel level, NSView *content);

NS_ASSUME_NONNULL_END
