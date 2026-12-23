#import "WindowManager.h"
#import "AXWindow.h"
#import "DDUtil.h"
#import <Carbon/Carbon.h>

const DDWindowCommand DDSnapCommands[DDSnapCount] = {
    [DDSnapLeftHalf]       = { "Left Half",        kVK_LeftArrow,  NSLeftArrowFunctionKey,  NO },
    [DDSnapRightHalf]      = { "Right Half",       kVK_RightArrow, NSRightArrowFunctionKey, NO },
    [DDSnapTopHalf]        = { "Top Half",         kVK_UpArrow,    NSUpArrowFunctionKey,    NO },
    [DDSnapBottomHalf]     = { "Bottom Half",      kVK_DownArrow,  NSDownArrowFunctionKey,  NO },
    [DDSnapTopLeft]        = { "Top Left",         kVK_ANSI_U,     'u',  YES },
    [DDSnapTopRight]       = { "Top Right",        kVK_ANSI_I,     'i',  NO },
    [DDSnapBottomLeft]     = { "Bottom Left",      kVK_ANSI_J,     'j',  NO },
    [DDSnapBottomRight]    = { "Bottom Right",     kVK_ANSI_K,     'k',  NO },
    [DDSnapLeftThird]      = { "Left Third",       kVK_ANSI_D,     'd',  YES },
    [DDSnapCenterThird]    = { "Center Third",     kVK_ANSI_F,     'f',  NO },
    [DDSnapRightThird]     = { "Right Third",      kVK_ANSI_G,     'g',  NO },
    [DDSnapLeftTwoThirds]  = { "Left Two-Thirds",  kVK_ANSI_E,     'e',  NO },
    [DDSnapRightTwoThirds] = { "Right Two-Thirds", kVK_ANSI_T,     't',  NO },
    [DDSnapMaximize]       = { "Maximize",         kVK_Return,     '\r', YES },
    [DDSnapCenter]         = { "Center",           kVK_ANSI_C,     'c',  NO },
    [DDSnapRestore]        = { "Restore",          kVK_ANSI_Z,     'z',  NO },
};

const DDWindowCommand DDArrangeCommands[DDArrangeCount] = {
    [DDArrangeGrid]       = { "Grid 2×2",           kVK_ANSI_G,     'g',  NO },
    [DDArrangeCentered]   = { "Centered over Grid", kVK_ANSI_C,     'c',  NO },
    [DDArrangeCycle]      = { "Cycle Layout",       kVK_Space,      ' ',  YES },
    [DDArrangePromote]    = { "Promote to Main",    kVK_Return,     '\r', NO },
    [DDArrangeRotateNext] = { "Center Next",        kVK_RightArrow, NSRightArrowFunctionKey, NO },
    [DDArrangeRotatePrev] = { "Center Previous",    kVK_LeftArrow,  NSLeftArrowFunctionKey,  NO },
    [DDArrangeRestore]    = { "Restore",            kVK_ANSI_Z,     'z',  NO },
};

CGRect DDSnapUnitRect(DDSnap layout) {
    const CGFloat half = 0.5, third = 1.0 / 3;
    switch (layout) {
        case DDSnapLeftHalf:       return CGRectMake(0,         0,    half,      1);
        case DDSnapRightHalf:      return CGRectMake(half,      0,    half,      1);
        case DDSnapTopHalf:        return CGRectMake(0,         0,    1,         half);
        case DDSnapBottomHalf:     return CGRectMake(0,         half, 1,         half);
        case DDSnapTopLeft:        return CGRectMake(0,         0,    half,      half);
        case DDSnapTopRight:       return CGRectMake(half,      0,    half,      half);
        case DDSnapBottomLeft:     return CGRectMake(0,         half, half,      half);
        case DDSnapBottomRight:    return CGRectMake(half,      half, half,      half);
        case DDSnapLeftThird:      return CGRectMake(0,         0,    third,     1);
        case DDSnapCenterThird:    return CGRectMake(third,     0,    third,     1);
        case DDSnapRightThird:     return CGRectMake(2 * third, 0,    third,     1);
        case DDSnapLeftTwoThirds:  return CGRectMake(0,         0,    2 * third, 1);
        case DDSnapRightTwoThirds: return CGRectMake(third,     0,    2 * third, 1);
        case DDSnapMaximize:       return CGRectMake(0,         0,    1,         1);
        case DDSnapCenter:
        case DDSnapRestore:        break;
    }
    return CGRectNull;
}

CGRect DDSnapRect(DDSnap layout, CGRect visible) {
    CGRect unit = DDSnapUnitRect(layout);
    return CGRectMake(visible.origin.x + unit.origin.x * visible.size.width,
                      visible.origin.y + unit.origin.y * visible.size.height,
                      unit.size.width * visible.size.width, unit.size.height * visible.size.height);
}

static const CGFloat kEdgeThreshold = 14.0;
static const CGFloat kCornerBand    = 140.0;
static const CGFloat kTitlebarHeight = 32.0;
static const CGFloat kArrangeMainFraction = 0.62;

static CGRect centered(CGSize size, CGRect frame) {
    return CGRectMake(CGRectGetMidX(frame) - size.width / 2, CGRectGetMidY(frame) - size.height / 2,
                      size.width, size.height);
}

static CGPoint center(CGRect frame) {
    return CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
}

static BOOL nearlyEqual(CGRect a, CGRect b) {
    return fabs(a.origin.x - b.origin.x) < 2 && fabs(a.origin.y - b.origin.y) < 2 &&
           fabs(a.size.width - b.size.width) < 2 && fabs(a.size.height - b.size.height) < 2;
}

#pragma mark - Screens (Cocoa's y points up from the primary screen's bottom)

static CGRect flipped(CGRect frame) {
    frame.origin.y = NSMaxY(NSScreen.screens.firstObject.frame) - CGRectGetMaxY(frame);
    return frame;
}

static CGPoint mouseLocation(void) {
    return flipped((CGRect){ NSEvent.mouseLocation, CGSizeZero }).origin;
}

static NSScreen *screenAt(CGPoint point) {
    // The pointer can rest exactly on a screen's far edge, which is outside its rectangle.
    for (CGFloat slack = 0; slack <= 1; slack++)
        for (NSScreen *screen in NSScreen.screens)
            if (CGRectContainsPoint(CGRectInset(flipped(screen.frame), -slack, -slack), point)) return screen;
    return NSScreen.mainScreen;
}

static CGRect visibleFrameAt(CGPoint point) {
    return flipped(screenAt(point).visibleFrame);
}

BOOL DDFrameMoved(CGRect from, CGRect to) {
    return (CGRectGetMinX(from) != CGRectGetMinX(to) && CGRectGetMaxX(from) != CGRectGetMaxX(to)) ||
           (CGRectGetMinY(from) != CGRectGetMinY(to) && CGRectGetMaxY(from) != CGRectGetMaxY(to));
}

@interface WindowManager () {
    EventHotKeyRef _hotkeys[DDSnapCount + DDArrangeCount];
    EventHandlerRef _hotkeyHandler;
    BOOL _hotkeysOn;
}
@property (nonatomic, strong) NSMutableDictionary<DDManagedWindow *, NSValue *> *restoreFrames;

@property (nonatomic, strong, nullable) NSArray<DDManagedWindow *> *arrangeSnapshot;
@property (nonatomic, strong, nullable) DDManagedWindow *mainWindow;
@property (nonatomic) DDArrange activeLayout;

@property (nonatomic, copy, nullable) NSArray *dragMonitors;
@property (nonatomic) CGPoint dragStart;
@property (nonatomic) BOOL dragLookedUp;
@property (nonatomic, strong, nullable) DDManagedWindow *draggedWindow;
@property (nonatomic) BOOL draggedWindowMoved;
@property (nonatomic, strong, nullable) NSNumber *pendingLayout;
@property (nonatomic, strong) NSWindow *preview;
@end

@implementation WindowManager

+ (instancetype)shared {
    static WindowManager *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[WindowManager alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _restoreFrames = [NSMutableDictionary dictionary];
        DDAXLimitWaits();
    }
    return self;
}

#pragma mark - Snapping

- (void)snap:(DDSnap)layout {
    if (!DDAXTrusted()) { DDAXRequestTrust(); return; }
    DDManagedWindow *window = DDAXFocusedWindow();
    if (window) [self snapWindow:window to:layout from:window.frame];
}

- (void)snapWindow:(DDManagedWindow *)window to:(DDSnap)layout from:(CGRect)current {
    if (layout == DDSnapRestore) {
        NSValue *saved = self.restoreFrames[window];
        if (!saved) return;
        [self.restoreFrames removeObjectForKey:window];
        [window moveTo:saved.rectValue];
        return;
    }
    CGRect visible = visibleFrameAt(center(current));
    CGRect target = layout == DDSnapCenter ? centered(current.size, visible) : DDSnapRect(layout, visible);
    if (nearlyEqual(current, target)) return;
    self.restoreFrames[window] = [NSValue valueWithRect:current];
    [window moveTo:target];
}

#pragma mark - Arranging every window on a screen

- (void)arrange:(DDArrange)command {
    if (!DDAXTrusted()) { DDAXRequestTrust(); return; }

    if (command == DDArrangeRestore) {
        for (DDManagedWindow *window in self.arrangeSnapshot) [window moveTo:window.frame];
        self.arrangeSnapshot = nil;
        self.mainWindow = nil;
        return;
    }

    DDManagedWindow *focused = DDAXFocusedWindow();
    CGRect visible = visibleFrameAt(focused ? center(focused.frame) : mouseLocation());
    NSArray<DDManagedWindow *> *windows = DDAXManageableWindowsOnScreen(visible);
    if (windows.count == 0) return;
    BOOL arranged = self.arrangeSnapshot != nil;
    NSMutableOrderedSet<DDManagedWindow *> *snapshot = [NSMutableOrderedSet orderedSetWithArray:self.arrangeSnapshot ?: @[]];
    [snapshot addObjectsFromArray:windows];
    self.arrangeSnapshot = snapshot.array;

    DDArrange layout = DDArrangeCentered;
    if (command == DDArrangeGrid) layout = DDArrangeGrid;
    if (command == DDArrangeCycle && !(arranged && self.activeLayout == DDArrangeGrid)) layout = DDArrangeGrid;
    if (command == DDArrangePromote && focused && [windows containsObject:focused]) self.mainWindow = focused;
    if (command == DDArrangeRotateNext) [self rotateMainWindowBy:1 in:windows];
    if (command == DDArrangeRotatePrev) [self rotateMainWindowBy:-1 in:windows];
    self.activeLayout = layout;

    if (layout == DDArrangeGrid) {
        [self tile:windows in:visible];
        return;
    }
    if (!self.mainWindow || ![windows containsObject:self.mainWindow])
        self.mainWindow = focused && [windows containsObject:focused] ? focused : windows.firstObject;
    NSMutableArray<DDManagedWindow *> *others = [windows mutableCopy];
    [others removeObject:self.mainWindow];
    [self tile:others in:visible];
    CGSize size = CGSizeMake(visible.size.width * kArrangeMainFraction, visible.size.height * kArrangeMainFraction);
    [self.mainWindow moveTo:centered(size, visible)];
    [self.mainWindow bringToFront];
}

- (void)tile:(NSArray<DDManagedWindow *> *)windows in:(CGRect)visible {
    static const DDSnap one[] = { DDSnapMaximize };
    static const DDSnap two[] = { DDSnapLeftHalf, DDSnapRightHalf };
    static const DDSnap three[] = { DDSnapLeftHalf, DDSnapTopRight, DDSnapBottomRight };
    static const DDSnap four[] = { DDSnapTopLeft, DDSnapTopRight, DDSnapBottomLeft, DDSnapBottomRight };
    static const DDSnap *const layouts[] = { one, two, three, four };
    NSUInteger cells = MIN(windows.count, 4);
    for (NSUInteger i = 0; i < windows.count; i++)
        [windows[i] moveTo:DDSnapRect(layouts[cells - 1][i % cells], visible)];
}

// Goes round in the order the windows had before they were arranged, because
// bringing one to the front changes the order they are listed in.
- (void)rotateMainWindowBy:(NSInteger)step in:(NSArray<DDManagedWindow *> *)windows {
    NSMutableOrderedSet<DDManagedWindow *> *order = [NSMutableOrderedSet orderedSetWithArray:self.arrangeSnapshot];
    [order intersectSet:[NSSet setWithArray:windows]];
    [order addObjectsFromArray:windows];
    NSInteger count = (NSInteger)order.count;
    NSUInteger current = self.mainWindow ? [order indexOfObject:self.mainWindow] : NSNotFound;
    NSInteger next = current == NSNotFound ? (step > 0 ? 0 : count - 1) : ((NSInteger)current + step + count) % count;
    self.mainWindow = order[(NSUInteger)next];
}

#pragma mark - Global shortcuts

static OSStatus hotkeyPressed(EventHandlerCallRef next, EventRef event, void *context) {
    (void)next;
    EventHotKeyID hotkey;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof hotkey, NULL, &hotkey) != noErr) return eventNotHandledErr;
    WindowManager *self = (__bridge WindowManager *)context;
    NSInteger index = hotkey.id;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (index < DDSnapCount) [self snap:(DDSnap)index];
        else                     [self arrange:(DDArrange)(index - DDSnapCount)];
    });
    return noErr;
}

- (void)setHotkeysEnabled:(BOOL)enabled {
    if (enabled == _hotkeysOn) return;
    _hotkeysOn = enabled;
    if (enabled && !_hotkeyHandler) {
        EventTypeSpec pressed = { kEventClassKeyboard, kEventHotKeyPressed };
        InstallApplicationEventHandler(&hotkeyPressed, 1, &pressed, (__bridge void *)self, &_hotkeyHandler);
    }
    for (UInt32 i = 0; i < DDSnapCount + DDArrangeCount; i++) {
        if (!enabled) {
            if (_hotkeys[i]) UnregisterEventHotKey(_hotkeys[i]);
            _hotkeys[i] = NULL;
            continue;
        }
        BOOL snaps = i < DDSnapCount;
        const DDWindowCommand *command = snaps ? &DDSnapCommands[i] : &DDArrangeCommands[i - DDSnapCount];
        OSStatus status = RegisterEventHotKey(command->keyCode, controlKey | optionKey | (snaps ? 0 : shiftKey),
            (EventHotKeyID){ .signature = 'DDwm', .id = i }, GetApplicationEventTarget(), 0, &_hotkeys[i]);
        if (status != noErr) DDLog(@"the shortcut for %s is taken by another app (%d)", command->title, (int)status);
    }
}

#pragma mark - Snapping by dragging

- (void)setDragSnapEnabled:(BOOL)enabled {
    if (enabled == (self.dragMonitors != nil)) return;
    if (!enabled) {
        for (id monitor in self.dragMonitors) [NSEvent removeMonitor:monitor];
        self.dragMonitors = nil;
        [self endDrag];
        return;
    }
    __weak __typeof(self) weakSelf = self;
    self.dragMonitors = @[
        [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown handler:^(NSEvent *event) {
            (void)event;
            [weakSelf endDrag];
            weakSelf.dragStart = mouseLocation();
        }],
        [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDragged handler:^(NSEvent *event) {
            (void)event;
            [weakSelf mouseDragged];
        }],
        [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseUp handler:^(NSEvent *event) {
            (void)event;
            [weakSelf mouseReleased];
        }],
    ];
}

- (void)endDrag {
    self.dragLookedUp = NO;
    self.draggedWindow = nil;
    self.draggedWindowMoved = NO;
    self.pendingLayout = nil;
    [self.preview orderOut:nil];
}

static NSNumber *layoutForEdgeAt(CGPoint point) {
    CGRect screen = flipped(screenAt(point).frame);
    CGFloat top = point.y - CGRectGetMinY(screen), bottom = CGRectGetMaxY(screen) - point.y;
    if (point.x - CGRectGetMinX(screen) < kEdgeThreshold)
        return @(top < kCornerBand ? DDSnapTopLeft : bottom < kCornerBand ? DDSnapBottomLeft : DDSnapLeftHalf);
    if (CGRectGetMaxX(screen) - point.x < kEdgeThreshold)
        return @(top < kCornerBand ? DDSnapTopRight : bottom < kCornerBand ? DDSnapBottomRight : DDSnapRightHalf);
    if (top < kEdgeThreshold)    return @(DDSnapMaximize);
    if (bottom < kEdgeThreshold) return @(DDSnapBottomHalf);
    return nil;
}

- (void)mouseDragged {
    if (!self.dragLookedUp) {
        self.dragLookedUp = YES;
        DDManagedWindow *window = DDAXTrusted() ? DDAXWindowAtPoint(self.dragStart) : nil;
        CGFloat depth = self.dragStart.y - window.frame.origin.y;
        if (window && depth < kTitlebarHeight) self.draggedWindow = window;
    }
    if (!self.draggedWindow) return;

    CGPoint mouse = mouseLocation();
    NSNumber *layout = layoutForEdgeAt(mouse);
    // Dragging a tab, a selection or an edge of the window starts in the same
    // place but does not move the window.
    CGRect frame;
    if (layout && !self.draggedWindowMoved && [self.draggedWindow getCurrentFrame:&frame])
        self.draggedWindowMoved = DDFrameMoved(self.draggedWindow.frame, frame);
    self.pendingLayout = self.draggedWindowMoved ? layout : nil;
    if (self.pendingLayout) [self showPreview:DDSnapRect(layout.integerValue, visibleFrameAt(mouse))];
    else                    [self.preview orderOut:nil];
}

- (void)mouseReleased {
    DDManagedWindow *window = self.draggedWindow;
    NSNumber *layout = self.pendingLayout;
    [self endDrag];
    if (!window || !layout) return;
    self.restoreFrames[window] = [NSValue valueWithRect:window.frame];
    [window moveTo:DDSnapRect(layout.integerValue, visibleFrameAt(mouseLocation()))];
}

- (void)showPreview:(CGRect)frame {
    if (!self.preview) {
        NSView *view = [[NSView alloc] init];
        view.wantsLayer = YES;
        view.layer.backgroundColor = [NSColor.systemBlueColor colorWithAlphaComponent:0.22].CGColor;
        view.layer.borderColor = [NSColor.systemBlueColor colorWithAlphaComponent:0.9].CGColor;
        view.layer.borderWidth = 2.0;
        view.layer.cornerRadius = 10.0;
        self.preview = DDOverlayWindow(NSZeroRect, NSStatusWindowLevel, view);
    }
    [self.preview setFrame:flipped(frame) display:YES];
    [self.preview orderFrontRegardless];
}

@end
