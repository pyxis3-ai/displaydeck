#import <Cocoa/Cocoa.h>
#import "WindowManager.h"

NS_ASSUME_NONNULL_BEGIN

NSImage *DDSymbol(NSString *name);
NSImage *DDTintedSymbol(NSString *name, NSColor *color);
// The same weight and size as the arrow macOS draws on a submenu item.
NSImage *DDSubmenuArrow(void);

// Little pictures of a screen for the window menus, and a symbol of the same size.
NSImage *DDSnapGlyph(DDSnap layout);
NSImage *DDArrangeGlyph(DDArrange command);
NSImage *DDGlyphSymbol(NSString *name);

NS_ASSUME_NONNULL_END
