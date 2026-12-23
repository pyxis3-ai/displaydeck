#import "WindowPiP.h"
#import "WindowTransparency.h"
#import "AXWindow.h"

static const CGFloat kPiPWidth = 480.0;
static const CGFloat kPiPMargin = 16.0;

@interface WindowPiP ()
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, DDManagedWindow *> *windows;
@end

@implementation WindowPiP

+ (instancetype)shared {
    static WindowPiP *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[WindowPiP alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) _windows = [NSMutableDictionary dictionary];
    return self;
}

- (BOOL)isActiveForApp:(pid_t)pid {
    return self.windows[@(pid)] != nil;
}

- (BOOL)toggleForApp:(pid_t)pid {
    DDManagedWindow *window = self.windows[@(pid)];
    if (window) {
        [window moveTo:window.frame];
        [self.windows removeObjectForKey:@(pid)];
        [WindowTransparency.shared setPinned:NO forApp:pid];
        return NO;
    }

    window = DDAXMainWindowOfApp(pid);
    if (!window) return NO;
    self.windows[@(pid)] = window;
    CGRect screen = CGDisplayBounds(CGMainDisplayID());
    CGSize size = CGSizeMake(kPiPWidth, kPiPWidth * window.frame.size.height / window.frame.size.width);
    [window moveTo:CGRectMake(CGRectGetMaxX(screen) - size.width - kPiPMargin,
                              CGRectGetMaxY(screen) - size.height - kPiPMargin, size.width, size.height)];
    [WindowTransparency.shared setPinned:YES forApp:pid];
    return YES;
}

- (void)restoreAll {
    for (NSNumber *pid in self.windows.allKeys) [self toggleForApp:pid.intValue];
}

@end
