#import "ColorTemperature.h"
#import "DDUtil.h"
#import "DisplayStore.h"
#include <math.h>

static NSString *const kAutoKey = @"DDWarmthAuto";
static const double kNeutralKelvin = 6500.0;
static const double kWarmestKelvin = 3400.0;
static const float  kNightDefault = 0.6f;
enum { kRampSize = 256 };

@interface ColorTemperature ()
@property (nonatomic, strong) DisplayStore *warmths;
@property (nonatomic, strong) DisplayStore *contrasts;
@property (nonatomic, strong) NSSet<NSNumber *> *ramped;
@end

@implementation ColorTemperature

+ (float)nightStrengthAtHour:(double)hour {
    if (hour < 6.0 || hour >= 20.0) return 1.0f;
    if (hour < 8.0)                 return (float)(1.0 - (hour - 6.0) / 2.0);
    if (hour < 18.0)                return 0.0f;
    return (float)((hour - 18.0) / 2.0);
}

static float nightStrengthNow(void) {
    NSDateComponents *now = [NSCalendar.currentCalendar
        components:NSCalendarUnitHour | NSCalendarUnitMinute fromDate:NSDate.date];
    return [ColorTemperature nightStrengthAtHour:now.hour + now.minute / 60.0];
}

+ (instancetype)shared {
    static ColorTemperature *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[ColorTemperature alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _warmths = [[DisplayStore alloc] initWithDefaultsKey:@"DDWarmth"];
        _contrasts = [[DisplayStore alloc] initWithDefaultsKey:@"DDContrast"];
        [NSTimer scheduledTimerWithTimeInterval:60 target:self selector:@selector(reapply) userInfo:nil repeats:YES];
    }
    return self;
}

- (BOOL)autoEnabled {
    NSNumber *v = [[NSUserDefaults standardUserDefaults] objectForKey:kAutoKey];
    return v ? v.boolValue : YES;
}

- (void)setAutoEnabled:(BOOL)autoEnabled {
    [[NSUserDefaults standardUserDefaults] setBool:autoEnabled forKey:kAutoKey];
    [self reapply];
}

static void temperatureGains(double kelvin, double *r, double *g, double *b) {
    double t = kelvin / 100.0, R, G, B;
    if (t <= 66) R = 255; else R = 329.698727446 * pow(t - 60, -0.1332047592);
    if (t <= 66) G = 99.4708025861 * log(t) - 161.1195681661;
    else         G = 288.1221695283 * pow(t - 60, -0.0755148492);
    if (t >= 66) B = 255; else if (t <= 19) B = 0;
    else         B = 138.5177312231 * log(t - 10) - 305.0447927307;
    *r = fmin(255, fmax(0, R)) / 255.0;
    *g = fmin(255, fmax(0, G)) / 255.0;
    *b = fmin(255, fmax(0, B)) / 255.0;
}

- (void)fillRampForDisplay:(CGDirectDisplayID)displayID
                       red:(CGGammaValue *)r green:(CGGammaValue *)g blue:(CGGammaValue *)b {
    float warmth = [self effectiveWarmthForDisplay:displayID];
    double kelvin = kNeutralKelvin - warmth * (kNeutralKelvin - kWarmestKelvin);
    // Gains relative to the neutral point, so no warmth means no tint at all
    // (the fitted curve is a touch off white at 6500K).
    double rg = 1.0, gg = 1.0, bg = 1.0;
    if (warmth > 0.001f) {
        double rn, gn, bn;
        temperatureGains(kNeutralKelvin, &rn, &gn, &bn);
        temperatureGains(kelvin, &rg, &gg, &bg);
        rg = fmin(1.0, rg / rn); gg = fmin(1.0, gg / gn); bg = fmin(1.0, bg / bn);
    }
    double contrast = [self contrastForDisplay:displayID];
    for (uint32_t i = 0; i < kRampSize; i++) {
        double v = (double)i / (kRampSize - 1);
        v += contrast * (v * v * (3.0 - 2.0 * v) - v);
        r[i] = v * rg;
        g[i] = v * gg;
        b[i] = v * bg;
    }
}

- (float)effectiveWarmthForDisplay:(CGDirectDisplayID)displayID {
    float warmth = [self warmthForDisplay:displayID];
    if (!self.autoEnabled) return warmth;
    return (warmth > 0 ? warmth : kNightDefault) * nightStrengthNow();
}

- (float)warmthForDisplay:(CGDirectDisplayID)displayID {
    return [self.warmths valueForDisplay:displayID].floatValue;
}

- (float)contrastForDisplay:(CGDirectDisplayID)displayID {
    return [self.contrasts valueForDisplay:displayID].floatValue;
}

- (void)setWarmth:(float)warmth forDisplay:(CGDirectDisplayID)displayID {
    [self.warmths setValue:warmth > 0.001f ? @(warmth) : nil forDisplay:displayID];
    [self reapply];
}

- (void)setContrast:(float)contrast forDisplay:(CGDirectDisplayID)displayID {
    [self.contrasts setValue:contrast > 0.001f ? @(contrast) : nil forDisplay:displayID];
    [self reapply];
}

- (void)reapply {
    NSSet<NSNumber *> *online = [NSSet setWithArray:DDQueryDisplayList(CGGetOnlineDisplayList)];
    NSSet<NSNumber *> *wanted = [online objectsPassingTest:^BOOL(NSNumber *did, BOOL *stop) {
        (void)stop;
        return [self effectiveWarmthForDisplay:did.unsignedIntValue] > 0.001f ||
               [self contrastForDisplay:did.unsignedIntValue] > 0.001f;
    }];

    // Restoring resets every display to its profile, which flashes. Only do it
    // when a display that had a ramp no longer wants one.
    NSMutableSet<NSNumber *> *finished = [self.ramped mutableCopy];
    [finished intersectSet:online];
    [finished minusSet:wanted];
    if (!self.ramped || finished.count) CGDisplayRestoreColorSyncSettings();

    for (NSNumber *did in wanted) {
        CGDirectDisplayID display = did.unsignedIntValue;
        CGGammaValue r[kRampSize], g[kRampSize], b[kRampSize];
        [self fillRampForDisplay:display red:r green:g blue:b];
        CGSetDisplayTransferByTable(display, kRampSize, r, g, b);
    }
    self.ramped = wanted;
}

- (void)restoreAll {
    CGDisplayRestoreColorSyncSettings();
    self.ramped = nil;
}

@end
