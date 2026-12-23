#import "MenuGlyphs.h"

static const NSSize kGlyphSize = { 24, 16 };

static NSImage *symbol(NSString *name, NSImageSymbolConfiguration *configuration) {
    return [[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil]
            imageWithSymbolConfiguration:configuration];
}

static NSImage *templateSymbol(NSString *name, CGFloat size, NSFontWeight weight) {
    NSImage *image = symbol(name, [NSImageSymbolConfiguration configurationWithPointSize:size weight:weight]);
    image.template = YES;
    return image;
}

NSImage *DDSymbol(NSString *name) {
    return templateSymbol(name, 13, NSFontWeightRegular);
}

NSImage *DDSubmenuArrow(void) {
    return templateSymbol(@"chevron.right", 10, NSFontWeightBold);
}

NSImage *DDTintedSymbol(NSString *name, NSColor *color) {
    return symbol(name, [[NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightSemibold]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[color]]]);
}

static NSImage *glyph(void (^draw)(NSRect bounds)) {
    NSImage *image = [NSImage imageWithSize:kGlyphSize flipped:NO drawingHandler:^BOOL(NSRect bounds) {
        draw(bounds);
        return YES;
    }];
    image.template = YES;
    return image;
}

static void setInk(CGFloat alpha) {
    [[NSColor colorWithWhite:0 alpha:alpha] set];
}

static NSRect drawScreen(NSRect bounds) {
    NSRect screen = NSInsetRect(bounds, 1.5, 1.5);
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:screen xRadius:2.5 yRadius:2.5];
    setInk(0.30);
    [outline fill];
    setInk(0.55);
    [outline stroke];
    return screen;
}

// `unit` has y pointing down, drawing has it pointing up.
static NSRect partOfScreen(NSRect screen, CGRect unit) {
    return NSMakeRect(screen.origin.x + unit.origin.x * screen.size.width,
                      screen.origin.y + (1 - CGRectGetMaxY(unit)) * screen.size.height,
                      unit.size.width * screen.size.width, unit.size.height * screen.size.height);
}

static NSBezierPath *tile(NSRect screen, CGRect unit) {
    return [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(partOfScreen(screen, unit), 0.75, 0.75)
                                           xRadius:1.5 yRadius:1.5];
}

NSImage *DDGlyphSymbol(NSString *name) {
    NSImage *image = DDSymbol(name);
    return glyph(^(NSRect bounds) {
        [image drawInRect:NSMakeRect(NSMidX(bounds) - image.size.width / 2, NSMidY(bounds) - image.size.height / 2,
                                     image.size.width, image.size.height)];
    });
}

NSImage *DDSnapGlyph(DDSnap layout) {
    if (layout == DDSnapRestore) return DDGlyphSymbol(@"arrow.uturn.backward");
    CGRect unit = layout == DDSnapCenter ? CGRectMake(0.22, 0.2, 0.56, 0.6) : DDSnapUnitRect(layout);
    return glyph(^(NSRect bounds) {
        NSRect screen = drawScreen(bounds);
        setInk(1);
        [tile(screen, unit) fill];
    });
}

// An arrowhead cut out of the middle of `window`.
static void cutArrow(NSBezierPath *window, CGFloat dx, CGFloat dy) {
    NSPoint c = NSMakePoint(NSMidX(window.bounds), NSMidY(window.bounds));
    CGFloat tip = 1.75, half = 2.5;
    [window moveToPoint:NSMakePoint(c.x + dx * tip, c.y + dy * tip)];
    [window lineToPoint:NSMakePoint(c.x - dx * tip + dy * half, c.y - dy * tip + dx * half)];
    [window lineToPoint:NSMakePoint(c.x - dx * tip - dy * half, c.y - dy * tip - dx * half)];
    [window closePath];
    window.windingRule = NSWindingRuleEvenOdd;
}

NSImage *DDArrangeGlyph(DDArrange command) {
    if (command == DDArrangeCycle)   return DDGlyphSymbol(@"arrow.triangle.2.circlepath");
    if (command == DDArrangeRestore) return DDGlyphSymbol(@"arrow.uturn.backward");

    return glyph(^(NSRect bounds) {
        NSRect screen = drawScreen(bounds);
        setInk(1);
        for (DDSnap quarter = DDSnapTopLeft; quarter <= DDSnapBottomRight; quarter++)
            [tile(screen, DDSnapUnitRect(quarter)) fill];
        if (command == DDArrangeGrid) return;

        CGRect middle = CGRectMake(0.19, 0.19, 0.62, 0.62);
        setInk(0.30);
        NSRectFill(partOfScreen(screen, middle));
        NSBezierPath *window = tile(screen, middle);
        if (command == DDArrangeRotateNext) cutArrow(window, 1, 0);
        if (command == DDArrangeRotatePrev) cutArrow(window, -1, 0);
        if (command == DDArrangePromote)    cutArrow(window, 0, 1);
        setInk(1);
        [window fill];
    });
}
