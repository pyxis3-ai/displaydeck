#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>

// Opens DisplayDeck's menu and takes a picture of it or of one of its submenus.

enum { kMenuWindowLayer = 101 };

static id attribute(id element, CFStringRef name) {
    CFTypeRef value = NULL;
    AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, name, &value);
    return CFBridgingRelease(value);
}

static CGRect frameOf(id element) {
    CGRect frame = CGRectZero;
    id position = attribute(element, kAXPositionAttribute), size = attribute(element, kAXSizeAttribute);
    if (position) AXValueGetValue((__bridge AXValueRef)position, kAXValueCGPointType, &frame.origin);
    if (size)     AXValueGetValue((__bridge AXValueRef)size, kAXValueCGSizeType, &frame.size);
    return frame;
}

static CGRect boundsOf(NSDictionary *window) {
    CGRect bounds = CGRectZero;
    CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)window[(id)kCGWindowBounds], &bounds);
    return bounds;
}

static CGPoint centre(CGRect frame) {
    return CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
}

// Left to right, so the main menu comes first and an open submenu last.
static NSArray<NSDictionary *> *openMenus(pid_t pid) {
    NSArray<NSDictionary *> *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    NSPredicate *isMenu = [NSPredicate predicateWithFormat:@"%K == %d AND %K == %d",
        (id)kCGWindowOwnerPID, pid, (id)kCGWindowLayer, kMenuWindowLayer];
    return [[windows filteredArrayUsingPredicate:isMenu]
        sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [@(boundsOf(a).origin.x) compare:@(boundsOf(b).origin.x)];
        }];
}

static id menuElement(id app, NSDictionary *window) {
    CGRect bounds = boundsOf(window);
    AXUIElementRef hit = NULL;
    AXUIElementCopyElementAtPosition((__bridge AXUIElementRef)app, (float)CGRectGetMidX(bounds),
                                     (float)bounds.origin.y + 12, &hit);
    id element = CFBridgingRelease(hit);
    while (element && ![attribute(element, kAXRoleAttribute) isEqual:(__bridge id)kAXMenuRole])
        element = attribute(element, kAXParentAttribute);
    return element;
}

// Through Accessibility, because a synthetic Escape key would go to whichever
// app has focus (it cancels a terminal session).
static void closeMenu(id app, pid_t pid) {
    NSDictionary *window = openMenus(pid).firstObject;
    id menu = window ? menuElement(app, window) : nil;
    if (!menu) return;
    AXUIElementPerformAction((__bridge AXUIElementRef)menu, kAXCancelAction);
    for (int i = 0; i < 40 && openMenus(pid).count; i++) usleep(50000);
    usleep(250000);
}

static void postMouse(CGEventType type, CGPoint point, CGMouseButton button) {
    CGEventRef event = CGEventCreateMouseEvent(NULL, type, point, button);
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
}

int main(int argc, const char **argv) { @autoreleasepool {
    if (argc < 2) {
        fprintf(stderr, "usage: ddshot <out.png> [row substring]\n"
                        "(no row: captures the main menu and prints each row as \"y<TAB>height<TAB>title\" in pixels)\n");
        return 2;
    }
    NSString *wanted = argc > 2 ? @(argv[2]) : nil;

    pid_t pid = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.local.DisplayDeck"].firstObject.processIdentifier;
    if (!pid) { fprintf(stderr, "DisplayDeck is not running\n"); return 1; }
    id app = CFBridgingRelease(AXUIElementCreateApplication(pid));
    closeMenu(app, pid);

    id statusItem = [attribute(attribute(app, kAXExtrasMenuBarAttribute), kAXChildrenAttribute) firstObject];
    if (!statusItem) { fprintf(stderr, "no status item\n"); return 1; }
    postMouse(kCGEventRightMouseDown, centre(frameOf(statusItem)), kCGMouseButtonRight);
    usleep(60000);
    postMouse(kCGEventRightMouseUp, centre(frameOf(statusItem)), kCGMouseButtonRight);
    usleep(450000);

    NSDictionary *target = openMenus(pid).firstObject;
    if (!target) { fprintf(stderr, "the menu did not open\n"); return 1; }
    CGFloat top = boundsOf(target).origin.y, scale = NSScreen.mainScreen.backingScaleFactor;
    for (id row in attribute(menuElement(app, target), kAXChildrenAttribute)) {
        NSString *title = attribute(row, kAXTitleAttribute) ?: @"";
        CGRect frame = frameOf(row);
        if (!wanted) {
            printf("%.0f\t%.0f\t%s\n", (frame.origin.y - top) * scale, frame.size.height * scale, title.UTF8String);
        } else if ([title localizedCaseInsensitiveContainsString:wanted]) {
            postMouse(kCGEventMouseMoved, centre(frame), kCGMouseButtonLeft);
            usleep(550000);
            target = openMenus(pid).lastObject;
            break;
        }
    }

    NSTask *capture = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/sbin/screencapture"]
        arguments:@[@"-o", @"-x", [NSString stringWithFormat:@"-l%@", target[(id)kCGWindowNumber]], @(argv[1])]
        error:NULL terminationHandler:nil];
    [capture waitUntilExit];
    closeMenu(app, pid);
    return capture && capture.terminationStatus == 0 ? 0 : 1;
} }
