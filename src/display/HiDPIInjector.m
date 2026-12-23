#import "HiDPIInjector.h"
#import "DisplayManager.h"
#import "DDUtil.h"
#include <arpa/inet.h>

static NSString *overridePath(NSString *library, CGDirectDisplayID displayID) {
    return [NSString stringWithFormat:@"%@/Displays/Contents/Resources/Overrides/DisplayVendorID-%x/DisplayProductID-%x",
            library, CGDisplayVendorNumber(displayID), CGDisplayModelNumber(displayID)];
}

static NSData *scaledResolutionEntry(CGSize logical) {
    uint32_t framebuffer[2] = { htonl((uint32_t)logical.width * 2), htonl((uint32_t)logical.height * 2) };
    return [NSData dataWithBytes:framebuffer length:sizeof framebuffer];
}

@implementation HiDPIInjector

+ (NSArray<NSValue *> *)resolutionsForDisplay:(CGDirectDisplayID)displayID {
    return [DisplayManager hidpiLogicalSizesForPanel:[DisplayManager.shared nativePanelPixelsForDisplay:displayID]];
}

+ (BOOL)isInstalledForDisplay:(CGDirectDisplayID)displayID {
    return [NSFileManager.defaultManager fileExistsAtPath:overridePath(@"/Library", displayID)];
}

// An override in /Library hides Apple's own one for the same display, so
// Apple's entries are carried over.
+ (NSDictionary *)overrideForDisplay:(CGDirectDisplayID)displayID {
    NSURL *appleURL = [NSURL fileURLWithPath:overridePath(@"/System/Library", displayID)];
    NSMutableDictionary *override = [NSMutableDictionary dictionary];
    [override addEntriesFromDictionary:[NSDictionary dictionaryWithContentsOfURL:appleURL error:NULL] ?: @{}];
    NSMutableOrderedSet<NSData *> *entries =
        [NSMutableOrderedSet orderedSetWithArray:override[@"scale-resolutions"] ?: @[]];
    for (NSValue *size in [self resolutionsForDisplay:displayID])
        [entries addObject:scaledResolutionEntry(size.sizeValue)];

    override[@"DisplayVendorID"]   = @(CGDisplayVendorNumber(displayID));
    override[@"DisplayProductID"]  = @(CGDisplayModelNumber(displayID));
    override[@"scale-resolutions"] = entries.array;
    return override;
}

+ (BOOL)installForDisplay:(CGDirectDisplayID)displayID error:(NSError **)error {
    if (CGDisplayVendorNumber(displayID) == 0 || CGDisplayModelNumber(displayID) == 0) {
        if (error) *error = DDError(@"The display reports no vendor or product ID, so no override can target it.");
        return NO;
    }
    NSData *plist = [NSPropertyListSerialization dataWithPropertyList:[self overrideForDisplay:displayID]
                                                               format:NSPropertyListXMLFormat_v1_0 options:0 error:error];
    if (!plist) return NO;

    NSString *path = overridePath(@"/Library", displayID);
    return DDRunPrivilegedShell([NSString stringWithFormat:
        @"set -e\n"
        @"/usr/bin/install -d -o root -g wheel -m 0755 %@\n"
        @"/bin/cat > %@ <<'DISPLAYDECK_EOF'\n%@DISPLAYDECK_EOF\n"
        @"/usr/sbin/chown root:wheel %@\n"
        @"/bin/chmod 0644 %@\n"
        @"/usr/bin/defaults write /Library/Preferences/com.apple.windowserver DisplayResolutionEnabled -bool YES",
        path.stringByDeletingLastPathComponent, path,
        [[NSString alloc] initWithData:plist encoding:NSUTF8StringEncoding], path, path], error);
}

+ (BOOL)uninstallForDisplay:(CGDirectDisplayID)displayID error:(NSError **)error {
    NSString *path = overridePath(@"/Library", displayID);
    return DDRunPrivilegedShell([NSString stringWithFormat:
        @"/bin/rm -f %@ && { /bin/rmdir %@ 2>/dev/null || true; }",
        path, path.stringByDeletingLastPathComponent], error);
}

@end
