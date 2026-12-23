#import "AXWindow.h"
#import <Cocoa/Cocoa.h>

BOOL DDAXTrusted(void) {
    return AXIsProcessTrusted();
}

void DDAXRequestTrust(void) {
    NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
}

static id systemWideElement(void) {
    return CFBridgingRelease(AXUIElementCreateSystemWide());
}

void DDAXLimitWaits(void) {
    AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)systemWideElement(), 1.0f);
}

// Another app fills these in, so the type is checked before it is used.
static id copyAttribute(AXUIElementRef element, CFStringRef name, CFTypeID type) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, name, &value) != kAXErrorSuccess || !value) return nil;
    id object = CFBridgingRelease(value);
    return CFGetTypeID((__bridge CFTypeRef)object) == type ? object : nil;
}

static BOOL copyFrame(AXUIElementRef window, CGRect *frame) {
    id position = copyAttribute(window, kAXPositionAttribute, AXValueGetTypeID());
    id size = copyAttribute(window, kAXSizeAttribute, AXValueGetTypeID());
    return position && size &&
           AXValueGetValue((__bridge AXValueRef)position, kAXValueCGPointType, &frame->origin) &&
           AXValueGetValue((__bridge AXValueRef)size, kAXValueCGSizeType, &frame->size);
}

static BOOL isStandardWindow(AXUIElementRef window) {
    return [copyAttribute(window, kAXRoleAttribute, CFStringGetTypeID()) isEqual:(__bridge NSString *)kAXWindowRole] &&
           [copyAttribute(window, kAXSubroleAttribute, CFStringGetTypeID()) isEqual:(__bridge NSString *)kAXStandardWindowSubrole] &&
           ![copyAttribute(window, kAXMinimizedAttribute, CFBooleanGetTypeID()) boolValue];
}

@interface DDManagedWindow ()
@property (nonatomic, strong) id element;
@property (nonatomic) NSInteger zIndex;
@end

@implementation DDManagedWindow

// nil when `element` is nil or has no size to work with.
- (instancetype)initWithElement:(id)element {
    self = [super init];
    if (!self || !element) return nil;
    _element = element;
    if (AXUIElementGetPid((__bridge AXUIElementRef)element, &_pid) != kAXErrorSuccess ||
        !copyFrame((__bridge AXUIElementRef)element, &_frame) || CGRectIsEmpty(_frame)) return nil;
    return self;
}

- (id)copyWithZone:(NSZone *)zone { (void)zone; return self; }
- (NSUInteger)hash { return [self.element hash]; }
- (BOOL)isEqual:(id)other {
    return [other isKindOfClass:DDManagedWindow.class] && [self.element isEqual:[other element]];
}

- (BOOL)getCurrentFrame:(CGRect *)frame {
    return copyFrame((__bridge AXUIElementRef)self.element, frame);
}

- (void)moveTo:(CGRect)frame {
    AXUIElementRef window = (__bridge AXUIElementRef)self.element;
    id position = CFBridgingRelease(AXValueCreate(kAXValueCGPointType, &frame.origin));
    id size = CFBridgingRelease(AXValueCreate(kAXValueCGSizeType, &frame.size));
    // macOS shrinks a window that would hang off the screen, so it is moved
    // first, and again in case the new size pushed it back.
    AXUIElementSetAttributeValue(window, kAXPositionAttribute, (__bridge CFTypeRef)position);
    AXUIElementSetAttributeValue(window, kAXSizeAttribute, (__bridge CFTypeRef)size);
    AXUIElementSetAttributeValue(window, kAXPositionAttribute, (__bridge CFTypeRef)position);
}

- (void)bringToFront {
    AXUIElementPerformAction((__bridge AXUIElementRef)self.element, kAXRaiseAction);
    id app = CFBridgingRelease(AXUIElementCreateApplication(self.pid));
    AXUIElementSetAttributeValue((__bridge AXUIElementRef)app, kAXFrontmostAttribute, kCFBooleanTrue);
}

@end

DDManagedWindow *DDAXFocusedWindow(void) {
    id app = copyAttribute((__bridge AXUIElementRef)systemWideElement(), kAXFocusedApplicationAttribute, AXUIElementGetTypeID());
    if (!app) return nil;
    return [[DDManagedWindow alloc] initWithElement:
        copyAttribute((__bridge AXUIElementRef)app, kAXFocusedWindowAttribute, AXUIElementGetTypeID())];
}

DDManagedWindow *DDAXWindowAtPoint(CGPoint point) {
    AXUIElementRef found = NULL;
    if (AXUIElementCopyElementAtPosition((__bridge AXUIElementRef)systemWideElement(),
                                         (float)point.x, (float)point.y, &found) != kAXErrorSuccess || !found) return nil;
    id element = CFBridgingRelease(found);
    BOOL isWindow = [copyAttribute(found, kAXRoleAttribute, CFStringGetTypeID()) isEqual:(__bridge NSString *)kAXWindowRole];
    return [[DDManagedWindow alloc] initWithElement:
        isWindow ? element : copyAttribute(found, kAXWindowAttribute, AXUIElementGetTypeID())];
}

DDManagedWindow *DDAXMainWindowOfApp(pid_t pid) {
    id app = CFBridgingRelease(AXUIElementCreateApplication(pid));
    AXUIElementRef element = (__bridge AXUIElementRef)app;
    id window = copyAttribute(element, kAXMainWindowAttribute, AXUIElementGetTypeID())
        ?: [copyAttribute(element, kAXWindowsAttribute, CFArrayGetTypeID()) firstObject];
    return [[DDManagedWindow alloc] initWithElement:window];
}

NSArray<DDManagedWindow *> *DDAXManageableWindowsOnScreen(CGRect visibleFrame) {
    NSMutableArray<NSDictionary *> *order = [NSMutableArray array];
    CFArrayRef cg = CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
        kCGNullWindowID);
    if (cg) {
        NSInteger idx = 0;
        for (NSDictionary *info in (__bridge NSArray *)cg) {
            if ([info[(__bridge NSString *)kCGWindowLayer] integerValue] != 0) continue;
            CGRect b = CGRectZero;
            CGRectMakeWithDictionaryRepresentation(
                (__bridge CFDictionaryRef)info[(__bridge NSString *)kCGWindowBounds], &b);
            [order addObject:@{ @"pid": info[(__bridge NSString *)kCGWindowOwnerPID] ?: @0,
                                @"cx":  @(CGRectGetMidX(b)),
                                @"cy":  @(CGRectGetMidY(b)),
                                @"idx": @(idx++) }];
        }
        CFRelease(cg);
    }

    NSMutableArray<DDManagedWindow *> *out = [NSMutableArray array];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if (app.activationPolicy != NSApplicationActivationPolicyRegular || app.terminated) continue;
        pid_t pid = app.processIdentifier;
        id appElement = CFBridgingRelease(AXUIElementCreateApplication(pid));
        for (id element in copyAttribute((__bridge AXUIElementRef)appElement, kAXWindowsAttribute, CFArrayGetTypeID())) {
            if (!isStandardWindow((__bridge AXUIElementRef)element)) continue;
            DDManagedWindow *m = [[DDManagedWindow alloc] initWithElement:element];
            CGPoint c = CGPointMake(CGRectGetMidX(m.frame), CGRectGetMidY(m.frame));
            if (!m || !CGRectContainsPoint(visibleFrame, c)) continue;
            m.zIndex = NSIntegerMax;
            double bestDist = 1e18;
            for (NSDictionary *e in order) {
                if ([e[@"pid"] intValue] != pid) continue;
                double dx = [e[@"cx"] doubleValue] - c.x, dy = [e[@"cy"] doubleValue] - c.y;
                double d = dx*dx + dy*dy;
                if (d < bestDist) { bestDist = d; m.zIndex = [e[@"idx"] integerValue]; }
            }
            [out addObject:m];
        }
    }

    [out sortUsingComparator:^NSComparisonResult(DDManagedWindow *a, DDManagedWindow *b) {
        if (a.zIndex < b.zIndex) return NSOrderedAscending;
        if (a.zIndex > b.zIndex) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return out;
}
