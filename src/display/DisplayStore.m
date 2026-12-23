#import "DisplayStore.h"
#import "DisplayManager.h"
#import <ColorSync/ColorSync.h>

static NSString *uuidForDisplay(CGDirectDisplayID displayID) {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(displayID);
    if (!uuid) return nil;
    NSString *string = CFBridgingRelease(CFUUIDCreateString(NULL, uuid));
    CFRelease(uuid);
    return string;
}

@implementation DisplayStore {
    NSString *_key;
    NSMutableDictionary<NSString *, NSNumber *> *_values;
}

- (instancetype)initWithDefaultsKey:(NSString *)key {
    self = [super init];
    if (self) {
        _key = [key copy];
        _values = [[NSUserDefaults.standardUserDefaults dictionaryForKey:key] mutableCopy] ?: [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)save {
    [NSUserDefaults.standardUserDefaults setObject:_values forKey:_key];
}

- (NSString *)keyForDisplay:(CGDirectDisplayID)displayID {
    CGDirectDisplayID panel = [DisplayManager.shared panelForDisplay:displayID];
    NSString *uuid = uuidForDisplay(panel), *number = @(panel).stringValue;
    // Releases up to 2.8.22 saved values under the display ID. Only a connected
    // display has a UUID, so each value moves the first time its display is seen.
    if (uuid && _values[number]) {
        _values[uuid] = _values[uuid] ?: _values[number];
        _values[number] = nil;
        [self save];
    }
    return uuid;
}

- (NSNumber *)valueForDisplay:(CGDirectDisplayID)displayID {
    NSString *uuid = [self keyForDisplay:displayID];
    return uuid ? _values[uuid] : nil;
}

- (void)setValue:(NSNumber *)value forDisplay:(CGDirectDisplayID)displayID {
    NSString *uuid = [self keyForDisplay:displayID];
    if (!uuid) return;
    _values[uuid] = value;
    [self save];
}

@end
