#import "DDUtil.h"
#import <Carbon/Carbon.h>

static NSErrorDomain const kErrorDomain = @"com.local.DisplayDeck";

BOOL DDFail(NSError **error, NSString *format, ...) {
    if (!error) return NO;
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    *error = [NSError errorWithDomain:kErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}

BOOL DDErrorIsCancellation(NSError *error) {
    return error.code == userCanceledErr;
}

NSString *DDShellQuote(NSString *s) {
    return [NSString stringWithFormat:@"'%@'", [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

NSString *DDAppleScriptEscape(NSString *s) {
    NSString *o = [s stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    return [o stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
}

BOOL DDRunPrivilegedShell(NSString *script, NSError **error) {
    NSCAssert(NSThread.isMainThread, @"NSAppleScript only works on the main thread");
    NSString *source = [NSString stringWithFormat:
        @"do shell script \"%@\" with administrator privileges", DDAppleScriptEscape(script)];
    NSDictionary *failure = nil;
    if ([[[NSAppleScript alloc] initWithSource:source] executeAndReturnError:&failure]) return YES;
    if (error)
        *error = [NSError errorWithDomain:kErrorDomain code:[failure[NSAppleScriptErrorNumber] integerValue] userInfo:@{
            NSLocalizedDescriptionKey: failure[NSAppleScriptErrorMessage] ?: @"Shell script failed."}];
    return NO;
}

BOOL DDPreference(NSString *key) {
    return [NSUserDefaults.standardUserDefaults boolForKey:key];
}

void DDAfterMenuCloses(NSMenu *menu, void (^block)(void)) {
    [menu cancelTracking];
    [NSRunLoop.mainRunLoop performBlock:block];
}

NSArray<NSNumber *> *DDQueryDisplayList(DDDisplayListFn fn) {
    uint32_t count = 0;
    if (fn(0, NULL, &count) != kCGErrorSuccess || count == 0) return @[];
    NSMutableData *ids = [NSMutableData dataWithLength:count * sizeof(CGDirectDisplayID)];
    if (fn(count, ids.mutableBytes, &count) != kCGErrorSuccess) return @[];
    const CGDirectDisplayID *list = ids.bytes;
    NSMutableArray<NSNumber *> *out = [NSMutableArray arrayWithCapacity:count];
    for (uint32_t i = 0; i < count; i++) [out addObject:@(list[i])];
    return out;
}

CGDirectDisplayID DDScreenDisplayID(NSScreen *screen) {
    return [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
}

NSScreen *DDScreenForDisplay(CGDirectDisplayID displayID) {
    CGDirectDisplayID source = CGDisplayMirrorsDisplay(displayID);
    if (source != kCGNullDirectDisplay) displayID = source;
    for (NSScreen *screen in NSScreen.screens)
        if (DDScreenDisplayID(screen) == displayID) return screen;
    return nil;
}

NSArray<NSDictionary *> *DDWindowList(CGWindowListOption options) {
    return CFBridgingRelease(CGWindowListCopyWindowInfo(options, kCGNullWindowID)) ?: @[];
}

CGRect DDWindowBounds(NSDictionary *window) {
    CGRect bounds = CGRectZero;
    CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[(id)kCGWindowBounds], &bounds);
    return bounds;
}

NSWindow *DDOverlayWindow(NSRect frame, NSWindowLevel level, NSView *content) {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
                                                   styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered defer:NO];
    window.opaque = NO;
    window.backgroundColor = NSColor.clearColor;
    window.hasShadow = NO;
    window.ignoresMouseEvents = YES;
    window.releasedWhenClosed = NO;
    window.level = level;
    window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                NSWindowCollectionBehaviorStationary |
                                NSWindowCollectionBehaviorIgnoresCycle |
                                NSWindowCollectionBehaviorFullScreenAuxiliary;
    window.contentView = content;
    return window;
}
