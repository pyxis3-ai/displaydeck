#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DDSnap) {
    DDSnapLeftHalf = 0,
    DDSnapRightHalf,
    DDSnapTopHalf,
    DDSnapBottomHalf,
    DDSnapTopLeft,
    DDSnapTopRight,
    DDSnapBottomLeft,
    DDSnapBottomRight,
    DDSnapLeftThird,
    DDSnapCenterThird,
    DDSnapRightThird,
    DDSnapLeftTwoThirds,
    DDSnapRightTwoThirds,
    DDSnapMaximize,
    DDSnapCenter,
    DDSnapRestore,
};
enum { DDSnapCount = DDSnapRestore + 1 };

typedef NS_ENUM(NSInteger, DDArrange) {
    DDArrangeGrid = 0,
    DDArrangeCentered,
    DDArrangeCycle,
    DDArrangePromote,
    DDArrangeRotateNext,
    DDArrangeRotatePrev,
    DDArrangeRestore,
};
enum { DDArrangeCount = DDArrangeRestore + 1 };

// How a command is listed in the menu and which key runs it: with Control and
// Option for snapping, plus Shift for arranging.
typedef struct {
    const char *title;
    uint16_t keyCode;
    unichar menuKey;
    BOOL startsGroup;
} DDWindowCommand;

// Indexed by DDSnap and DDArrange.
extern const DDWindowCommand DDSnapCommands[DDSnapCount];
extern const DDWindowCommand DDArrangeCommands[DDArrangeCount];

// The part of the screen a layout fills, from 0 to 1 with y pointing down.
// DDSnapCenter and DDSnapRestore depend on the window and have none.
CGRect DDSnapUnitRect(DDSnap layout);
CGRect DDSnapRect(DDSnap layout, CGRect visibleFrame);
// Moved, whatever happened to its size: macOS gives a window it had tiled its
// earlier size back when you drag it. Resizing leaves the opposite edge in place.
BOOL DDFrameMoved(CGRect from, CGRect to);

@interface WindowManager : NSObject

+ (instancetype)shared;

- (void)snap:(DDSnap)layout;
- (void)arrange:(DDArrange)command;

- (void)setHotkeysEnabled:(BOOL)enabled;
- (void)setDragSnapEnabled:(BOOL)enabled;

@end

NS_ASSUME_NONNULL_END
