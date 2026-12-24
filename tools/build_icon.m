#import <AppKit/AppKit.h>

static void renderAtSize(CGFloat size, NSString *path) {
    NSImage *out = [[NSImage alloc] initWithSize:NSMakeSize(size, size)];
    [out lockFocus];

    CGFloat radius = size * 0.2237;
    [[NSColor colorWithRed:0.125 green:0.133 blue:0.157 alpha:1.0] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, size, size) xRadius:radius yRadius:radius] fill];

    NSImage *symbol = [NSImage imageWithSystemSymbolName:@"display" accessibilityDescription:nil];
    NSImageSymbolConfiguration *config =
        [[NSImageSymbolConfiguration configurationWithPointSize:size * 0.55 weight:NSFontWeightRegular]
            configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor]]];
    NSImage *glyph = [symbol imageWithSymbolConfiguration:config];
    NSSize gs = glyph.size;
    [glyph drawInRect:NSMakeRect((size - gs.width) / 2.0, (size - gs.height) / 2.0, gs.width, gs.height)];

    [out unlockFocus];

    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:out.TIFFRepresentation];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    if (![png writeToFile:path atomically:YES]) {
        fprintf(stderr, "failed to write %s\n", path.UTF8String);
        exit(1);
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *dir = (argc > 1) ? @(argv[1]) : @"AppIcon.iconset";
        NSError *err = nil;
        if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&err]) {
            fprintf(stderr, "mkdir %s failed: %s\n", dir.UTF8String, err.localizedDescription.UTF8String);
            return 1;
        }

        for (NSNumber *points in @[@16, @32, @128, @256, @512])
            for (int scale = 1; scale <= 2; scale++)
                renderAtSize(points.doubleValue * scale, [dir stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"icon_%@x%@%s.png", points, points, scale == 2 ? "@2x" : ""]]);
    }
    return 0;
}
