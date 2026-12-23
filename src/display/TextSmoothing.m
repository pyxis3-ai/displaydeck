#import "TextSmoothing.h"

static NSString *const kLevelKey = @"TextSmoothingLevel";
static CFStringRef const kSystemKey = CFSTR("AppleFontSmoothing");

static void saveSystemLevel(NSInteger level) {
    CFPreferencesSetValue(kSystemKey, (__bridge CFNumberRef)@(level), kCFPreferencesAnyApplication,
                          kCFPreferencesCurrentUser, kCFPreferencesCurrentHost);
    CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost);
}

@implementation TextSmoothing

+ (BOOL)hasLevels {
    return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27;
}

+ (NSInteger)level {
    NSInteger level = [NSUserDefaults.standardUserDefaults integerForKey:kLevelKey];
    return level ? MAX(1, MIN(3, level)) : 2;
}

+ (void)setLevel:(NSInteger)level {
    [NSUserDefaults.standardUserDefaults setInteger:level forKey:kLevelKey];
    if (self.enabled) saveSystemLevel(level);
}

// Unset means macOS's default, which is on.
+ (BOOL)enabled {
    id value = CFBridgingRelease(CFPreferencesCopyValue(kSystemKey, kCFPreferencesAnyApplication,
                                                        kCFPreferencesCurrentUser, kCFPreferencesCurrentHost));
    return ![value isKindOfClass:NSNumber.class] || [value integerValue] != 0;
}

+ (void)setEnabled:(BOOL)enabled {
    saveSystemLevel(enabled ? self.level : 0);
}

@end
