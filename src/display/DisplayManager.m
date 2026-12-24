#import "DisplayManager.h"
#import "DDUtil.h"
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <bsm/audit.h>
#include <bsm/audit_session.h>
#include <sys/sysctl.h>

static const NSTimeInterval kDDCoalesceInterval = 0.5;
static const NSTimeInterval kDDVirtualOnlineTimeout = 15.0;
static const NSTimeInterval kDDEnableTimeout = 1.0;
static const double kDDAspectTolerance = 0.005;
static const double kDDHiDPIScales[] = {0.5, 0.625, 0.75, 0.875, 1.0, 1.125, 1.25, 1.3125, 1.35, 1.5, 1.75, 2.0};
static const size_t kDDHiDPIScaleCount = sizeof(kDDHiDPIScales) / sizeof(*kDDHiDPIScales);
static const size_t kDDMinLogicalW = 800;

typedef struct { uint32_t width; uint32_t height; } SLVirtualDisplaySize;

static const SLVirtualDisplaySize kDDLargestFramebuffer = { 10240, 5760 };

@interface SLVirtualDisplayMode : NSObject
- (instancetype)initWithSizeInPixels:(SLVirtualDisplaySize)pixels
                        sizeInPoints:(SLVirtualDisplaySize)points
                         refreshRate:(float)refreshRate
                               error:(NSError **)error;
@end

@interface SLVirtualDisplayConfiguration : NSObject
+ (instancetype)configurationWithDisplayInfo:(NSDictionary *)displayInfo;
@end

@interface SLVirtualDisplaySettings : NSObject
- (instancetype)initWithNativeMode:(SLVirtualDisplayMode *)nativeMode
                     preferredMode:(SLVirtualDisplayMode *)preferredMode
                     optionalModes:(NSArray<SLVirtualDisplayMode *> *)optionalModes
                         rotations:(NSUInteger)rotations
                             error:(NSError **)error;
@end

@interface SLVirtualDisplay : NSObject
- (instancetype)initWithConfiguration:(SLVirtualDisplayConfiguration *)config error:(NSError **)error;
- (BOOL)applySettings:(SLVirtualDisplaySettings *)settings error:(NSError **)error;
- (void)destroy;
@property (nonatomic, readonly) CGDirectDisplayID displayID;
@end

extern CFDictionaryRef CoreDisplay_DisplayCreateInfoDictionary(CGDirectDisplayID display) CF_RETURNS_RETAINED;

static NSArray *ddAllModeRefs(CGDirectDisplayID displayID) {
    return CFBridgingRelease(CGDisplayCopyAllDisplayModes(displayID,
        (__bridge CFDictionaryRef)@{ (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES }));
}

@implementation DDDisplayInfo
@end

@implementation DDDisplayMode

- (void)setModeRef:(CGDisplayModeRef)modeRef {
    if (_modeRef == modeRef) return;
    if (_modeRef) CGDisplayModeRelease(_modeRef);
    _modeRef = modeRef ? CGDisplayModeRetain(modeRef) : NULL;
}

- (void)dealloc {
    if (_modeRef) CGDisplayModeRelease(_modeRef);
}

@end

static DDDisplayMode *ddDescribeMode(CGDisplayModeRef ref) {
    DDDisplayMode *mode = [[DDDisplayMode alloc] init];
    mode.modeRef       = ref;
    mode.pixelWidth    = CGDisplayModeGetPixelWidth(ref);
    mode.pixelHeight   = CGDisplayModeGetPixelHeight(ref);
    mode.logicalWidth  = CGDisplayModeGetWidth(ref);
    mode.logicalHeight = CGDisplayModeGetHeight(ref);
    mode.refreshRate   = CGDisplayModeGetRefreshRate(ref);
    mode.isHiDPI       = mode.pixelWidth > mode.logicalWidth;
    return mode;
}

static DDDisplayMode *ddCurrentMode(CGDirectDisplayID displayID) {
    CGDisplayModeRef ref = CGDisplayCopyDisplayMode(displayID);
    if (!ref) return nil;
    DDDisplayMode *mode = ddDescribeMode(ref);
    CGDisplayModeRelease(ref);
    return mode;
}

static NSString *ddSizeKey(size_t width, size_t height) {
    return [NSString stringWithFormat:@"%zu_%zu", width, height];
}

static NSComparisonResult ddLargestFirst(double a, double b) {
    return a > b ? NSOrderedAscending : a < b ? NSOrderedDescending : NSOrderedSame;
}

typedef CGError (^DisplayConfigBlock)(CGDisplayConfigRef config);

static NSString *const kDisabledDisplaysKey = @"DDDisabledDisplays";

@interface DisplayManager ()
@property (nonatomic, copy) DisplayChangeBlock changeHandler;
@property (nonatomic) NSTimeInterval changeDue;
@property (nonatomic) NSInteger changeToken;
@property (nonatomic, strong) SLVirtualDisplay *virtualDisplay;
@property (nonatomic) CGDirectDisplayID forcedPhysical;
@property (nonatomic, strong) DDDisplayMode *forcedTarget;
@property (nonatomic, strong) DDDisplayMode *preForceMode;
@property (nonatomic, strong) NSDictionary<NSNumber *, NSValue *> *preForceTopology;
@property (nonatomic) BOOL applyingForce;
@property (nonatomic) BOOL recovering;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, DDDisplayInfo *> *disabledInfos;
@end

// macOS drops a "disabled" state when the login session ends, so what was
// saved in another session no longer describes any display.
static NSString *ddLoginSession(void) {
    char boot[64] = "";
    size_t length = sizeof boot;
    sysctlbyname("kern.bootsessionuuid", boot, &length, NULL, 0);
    auditinfo_addr_t info = {0};
    getaudit_addr(&info, sizeof info);
    return [NSString stringWithFormat:@"%s/%d", boot, info.ai_asid];
}

static void displayReconfigCallback(__unused CGDirectDisplayID display, CGDisplayChangeSummaryFlags flags, void *userInfo) {
    if (flags & kCGDisplayBeginConfigurationFlag) return;
    DisplayManager *mgr = (__bridge DisplayManager *)userInfo;
    dispatch_async(dispatch_get_main_queue(), ^{ [mgr scheduleChangeNotificationAfter:kDDCoalesceInterval]; });
}

@implementation DisplayManager

- (instancetype)init {
    if ((self = [super init])) {
        _disabledInfos = [NSMutableDictionary dictionary];
        [self loadDisabledInfos];
    }
    return self;
}

- (void)loadDisabledInfos {
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:kDisabledDisplaysKey];
    // Releases up to 2.8.22 saved the displays without the session. Only the
    // built-in, which recovery depends on, is worth trusting then.
    BOOL sessionKnown = saved[@"session"] != nil;
    if (sessionKnown && ![saved[@"session"] isEqual:ddLoginSession()]) return;
    NSDictionary<NSString *, NSDictionary *> *displays = sessionKnown ? saved[@"displays"] : saved;
    for (NSString *key in displays) {
        NSDictionary *d = displays[key];
        if (!sessionKnown && ![d[@"builtin"] boolValue]) continue;
        DDDisplayInfo *info = [[DDDisplayInfo alloc] init];
        info.displayID = (CGDirectDisplayID)key.longLongValue;
        info.name      = d[@"name"];
        info.isBuiltIn = [d[@"builtin"] boolValue];
        info.mode      = [[DDDisplayMode alloc] init];
        info.mode.pixelWidth    = [d[@"pw"] unsignedLongValue];
        info.mode.pixelHeight   = [d[@"ph"] unsignedLongValue];
        info.mode.logicalWidth  = [d[@"lw"] unsignedLongValue];
        info.mode.logicalHeight = [d[@"lh"] unsignedLongValue];
        info.mode.refreshRate   = [d[@"hz"] doubleValue];
        info.mode.isHiDPI       = [d[@"hidpi"] boolValue];
        self.disabledInfos[@(info.displayID)] = info;
    }
}

- (void)saveDisabledInfos {
    NSMutableDictionary *displays = [NSMutableDictionary dictionary];
    for (NSNumber *idNum in self.disabledInfos) {
        DDDisplayInfo *i = self.disabledInfos[idNum];
        displays[idNum.stringValue] = @{
            @"name": i.name, @"builtin": @(i.isBuiltIn),
            @"pw": @(i.mode.pixelWidth), @"ph": @(i.mode.pixelHeight),
            @"lw": @(i.mode.logicalWidth), @"lh": @(i.mode.logicalHeight),
            @"hz": @(i.mode.refreshRate), @"hidpi": @(i.mode.isHiDPI),
        };
    }
    [NSUserDefaults.standardUserDefaults setObject:@{ @"session": ddLoginSession(), @"displays": displays }
                                            forKey:kDisabledDisplaysKey];
}

DD_SHARED_INSTANCE

+ (CGSize)maxHiDPIFramebuffer {
    static CGSize cap;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        uint64_t budget = dev ? dev.recommendedMaxWorkingSetSize : 0;
        const uint64_t GB = 1024ULL * 1024 * 1024;
        if      (budget >= 16 * GB) cap = CGSizeMake(kDDLargestFramebuffer.width, kDDLargestFramebuffer.height);
        else if (budget >=  8 * GB) cap = CGSizeMake(7680, 4800);
        else if (budget >=  4 * GB) cap = CGSizeMake(6400, 4000);
        else                        cap = CGSizeMake(5120, 2880);
    });
    return cap;
}

+ (NSArray<NSValue *> *)hidpiLogicalSizesForPanel:(CGSize)panelPixels {
    if (panelPixels.width <= 0 || panelPixels.height <= 0) return @[];
    CGSize fbCap = [self maxHiDPIFramebuffer];
    NSMutableOrderedSet<NSValue *> *sizes = [NSMutableOrderedSet orderedSet];
    for (size_t i = 0; i < kDDHiDPIScaleCount; i++) {
        size_t lw = (size_t)round(panelPixels.width  * kDDHiDPIScales[i] / 2.0) * 2;
        size_t lh = (size_t)round(panelPixels.height * kDDHiDPIScales[i] / 2.0) * 2;
        if (lw < kDDMinLogicalW || lh == 0) continue;
        if (lw * 2 > (size_t)fbCap.width || lh * 2 > (size_t)fbCap.height) continue;
        [sizes addObject:@(NSMakeSize(lw, lh))];
    }
    return sizes.array;
}

+ (NSArray<DDDisplayMode *> *)fastestModes:(NSArray<DDDisplayMode *> *)modes withStandard:(BOOL)standard {
    NSMutableDictionary<NSString *, DDDisplayMode *> *fastest = [NSMutableDictionary dictionary];
    NSMutableOrderedSet<NSString *> *sizes = [NSMutableOrderedSet orderedSet], *shown = [NSMutableOrderedSet orderedSet];
    for (DDDisplayMode *mode in modes) {
        NSString *size = [NSString stringWithFormat:@"%zux%zu_%d", mode.logicalWidth, mode.logicalHeight, mode.isHiDPI];
        [sizes addObject:size];
        if (mode.isCurrent || (mode.logicalWidth >= 1024 && (mode.isHiDPI || standard))) [shown addObject:size];
        DDDisplayMode *other = fastest[size];
        if (!other || mode.refreshRate > other.refreshRate ||
            (mode.refreshRate == other.refreshRate && mode.pixelWidth > other.pixelWidth)) fastest[size] = mode;
    }
    [sizes intersectOrderedSet:shown];
    return [fastest objectsForKeys:sizes.array notFoundMarker:[[DDDisplayMode alloc] init]];
}

- (BOOL)performDisplayConfig:(DisplayConfigBlock)block error:(NSError **)error {
    CGDisplayConfigRef config;
    NSString *phase = @"begin";
    CGError err = CGBeginDisplayConfiguration(&config);
    if (err == kCGErrorSuccess) {
        phase = @"prepare";
        err = block(config);
        if (err == kCGErrorSuccess) {
            phase = @"commit";
            err = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
        } else {
            CGCancelDisplayConfiguration(config);
        }
    }
    if (err == kCGErrorSuccess) return YES;
    DDLog(@"could not %@ the display configuration (CGError %d)", phase, err);
    return DDFail(error, @"Could not %@ the display configuration (CGError %d).", phase, err);
}

- (BOOL)isVirtualDisplayID:(CGDirectDisplayID)displayID {
    return self.virtualDisplay && self.virtualDisplay.displayID == displayID;
}

- (CGDirectDisplayID)panelForDisplay:(CGDirectDisplayID)displayID {
    return [self isVirtualDisplayID:displayID] ? self.forcedPhysical : displayID;
}

- (BOOL)mirrorsAnotherPanel:(CGDirectDisplayID)displayID {
    CGDirectDisplayID source = CGDisplayMirrorsDisplay(displayID);
    return source != kCGNullDirectDisplay && ![self isVirtualDisplayID:source];
}

- (NSString *)nameForDisplayID:(CGDirectDisplayID)displayID {
    for (NSScreen *screen in NSScreen.screens)
        if (DDScreenDisplayID(screen) == displayID) return screen.localizedName;

    // A panel mirroring a forced-HiDPI virtual display has no screen but still
    // has a product name. The built-in's is the unhelpful "Color LCD".
    if (CGDisplayIsBuiltin(displayID)) return @"Built-in Display";
    NSDictionary *info = CFBridgingRelease(CoreDisplay_DisplayCreateInfoDictionary(displayID));
    NSDictionary<NSString *, NSString *> *names = info[@"DisplayProductName"];
    return names[@"en_US"] ?: names.allValues.firstObject ?: @"External Display";
}

// A disabled display leaves the online list. One that is online but missing
// from CGGetActiveDisplayList is on and mirroring another.
- (NSArray<DDDisplayInfo *> *)allDisplays {
    NSMutableArray<DDDisplayInfo *> *result = [NSMutableArray array];
    BOOL reappeared = NO;

    for (NSNumber *didNum in DDQueryDisplayList(CGGetOnlineDisplayList)) {
        CGDirectDisplayID did = didNum.unsignedIntValue;
        if ([self isVirtualDisplayID:did]) continue;
        if (self.disabledInfos[didNum]) {
            [self.disabledInfos removeObjectForKey:didNum];
            reappeared = YES;
        }

        DDDisplayInfo *info = [[DDDisplayInfo alloc] init];
        info.displayID = did;
        info.name      = [self nameForDisplayID:did];
        info.isBuiltIn = CGDisplayIsBuiltin(did);
        info.isActive  = YES;
        info.mode      = ddCurrentMode(did);
        [result addObject:info];
    }

    if (reappeared) [self saveDisabledInfos];
    [result addObjectsFromArray:self.disabledInfos.allValues];
    return result;
}

- (NSArray<DDDisplayMode *> *)modesForDisplay:(CGDirectDisplayID)displayID {
    DDDisplayMode *current = ddCurrentMode(displayID);
    uint32_t currentFlags = current ? CGDisplayModeGetIOFlags(current.modeRef) : 0;
    NSMutableArray<DDDisplayMode *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in ddAllModeRefs(displayID)) {
        CGDisplayModeRef ref = (__bridge CGDisplayModeRef)item;
        DDDisplayMode *mode = ddDescribeMode(ref);
        uint32_t flags = CGDisplayModeGetIOFlags(ref);
        NSString *key = [NSString stringWithFormat:@"%zu_%zu_%zu_%zu_%.2f_%u", mode.pixelWidth, mode.pixelHeight,
                         mode.logicalWidth, mode.logicalHeight, mode.refreshRate, flags];
        if ([seen containsObject:key]) continue;
        [seen addObject:key];
        mode.isCurrent = mode.pixelWidth == current.pixelWidth && mode.pixelHeight == current.pixelHeight &&
                         mode.logicalWidth == current.logicalWidth && mode.logicalHeight == current.logicalHeight &&
                         flags == currentFlags && fabs(mode.refreshRate - current.refreshRate) < 0.01;
        [result addObject:mode];
    }
    [result sortUsingComparator:^NSComparisonResult(DDDisplayMode *a, DDDisplayMode *b) {
        return ddLargestFirst(a.logicalWidth, b.logicalWidth) ?: ddLargestFirst(a.logicalHeight, b.logicalHeight)
            ?: ddLargestFirst(a.isHiDPI, b.isHiDPI) ?: ddLargestFirst(a.refreshRate, b.refreshRate)
            ?: ddLargestFirst(a.pixelWidth, b.pixelWidth);
    }];
    return result;
}

- (DDDisplayInfo *)builtInDisplay {
    for (DDDisplayInfo *d in [self allDisplays])
        if (d.isBuiltIn) return d;
    return nil;
}

// With no display left, macOS adds a placeholder ("unkn", "virt") of its own.
- (BOOL)isRealExternal:(CGDirectDisplayID)did {
    uint32_t vendor = CGDisplayVendorNumber(did);
    return !CGDisplayIsBuiltin(did) && ![self isVirtualDisplayID:did] && vendor != 0 && vendor != 'unkn';
}

- (NSArray<NSNumber *> *)externalDisplays {
    NSMutableArray<NSNumber *> *externals = [NSMutableArray array];
    for (NSNumber *didNum in DDQueryDisplayList(CGGetOnlineDisplayList))
        if ([self isRealExternal:didNum.unsignedIntValue]) [externals addObject:didNum];
    return externals;
}

- (BOOL)hasAwakeExternalDisplay {
    for (NSNumber *didNum in [self externalDisplays])
        if (!CGDisplayIsAsleep(didNum.unsignedIntValue)) return YES;
    return NO;
}

static CGSize ddWidestStandardMode(CGDirectDisplayID displayID, BOOL tallest) {
    CGSize best = CGSizeZero;
    for (id item in ddAllModeRefs(displayID)) {
        CGDisplayModeRef mode = (__bridge CGDisplayModeRef)item;
        CGFloat width = CGDisplayModeGetPixelWidth(mode), height = CGDisplayModeGetPixelHeight(mode);
        if (width != CGDisplayModeGetWidth(mode) || height != CGDisplayModeGetHeight(mode)) continue;
        if (width > best.width ||
            (width == best.width && (tallest ? height > best.height : height < best.height)))
            best = CGSizeMake(width, height);
    }
    if (best.width > 0) return best;
    DDDisplayMode *current = ddCurrentMode(displayID);
    return CGSizeMake(current.pixelWidth, current.pixelHeight);
}

- (CGSize)nativePanelPixelsForDisplay:(CGDirectDisplayID)displayID {
    return ddWidestStandardMode(displayID, YES);
}

// A notched panel offers each width twice, with and without the strip beside
// the notch.
- (CGSize)unnotchedPanelPixelsForDisplay:(CGDirectDisplayID)displayID {
    return ddWidestStandardMode(displayID, NO);
}

- (BOOL)disableDisplay:(CGDirectDisplayID)displayID error:(NSError **)error {
    DDDisplayInfo *info = nil;
    for (DDDisplayInfo *d in [self allDisplays])
        if (d.displayID == displayID && d.isActive) info = d;
    if (!info) return DDFail(error, @"The display is no longer connected.");

    if (![self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
        return CGSConfigureDisplayEnabled(config, displayID, false);
    } error:error]) return NO;

    info.isActive = NO;
    self.disabledInfos[@(displayID)] = info;
    [self saveDisabledInfos];
    return YES;
}

- (BOOL)enableDisplay:(CGDirectDisplayID)displayID {
    [self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
        return CGSConfigureDisplayEnabled(config, displayID, true);
    } error:NULL];
    // The reported result is not reliable either way, so the display list decides.
    return [self waitForDisplayOnline:displayID timeout:kDDEnableTimeout];
}

- (void)recoverBuiltInWithCompletion:(void (^)(BOOL recovered))completion {
    if (self.recovering) return;
    self.recovering = YES;
    [self recoverBuiltInAttempt:0 completion:completion];
}

- (void)recoverBuiltInAttempt:(NSUInteger)attempt completion:(void (^)(BOOL recovered))completion {
    static const NSTimeInterval waits[] = { 0, 5, 10 };
    static const NSUInteger waitCount = sizeof waits / sizeof *waits;

    CGDirectDisplayID displayID = [self builtInDisplay].displayID;
    BOOL (^stranded)(void) = ^BOOL {
        DDDisplayInfo *builtIn = [self builtInDisplay];
        return builtIn && !builtIn.isActive && ![self hasAwakeExternalDisplay];
    };
    if (!stranded()) {
        self.recovering = NO;
        if (attempt > 0 && [self builtInDisplay].isActive) completion(YES);
        return;
    }
    [self enableDisplay:displayID];
    if (!stranded()) {
        self.recovering = NO;
        completion(YES);
        return;
    }
    if (attempt == waitCount) {
        self.recovering = NO;
        DDLog(@"the built-in display did not come back on");
        completion(NO);
        return;
    }
    // On some Macs, the base M3 MacBooks above all, the panel only comes back
    // after the displays have been to sleep.
    if (attempt == 1 && [self externalDisplays].count == 0) [self cycleDisplaySleep];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waits[attempt] * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self recoverBuiltInAttempt:attempt + 1 completion:completion]; });
}

- (void)cycleDisplaySleep {
    NSError *error = nil;
    if (![NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/pmset"]
                                     arguments:@[@"displaysleepnow"] error:&error terminationHandler:nil]) {
        DDLog(@"could not put the displays to sleep: %@", error);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        IOPMAssertionID activity = kIOPMNullAssertionID;
        IOPMAssertionDeclareUserActivity(CFSTR("DisplayDeck display recovery"), kIOPMUserActiveLocal, &activity);
    });
}

- (BOOL)setMode:(DDDisplayMode *)mode forDisplay:(CGDirectDisplayID)displayID error:(NSError **)error {
    if (!mode.modeRef) return DDFail(error, @"Invalid display mode.");

    return [self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
        return CGConfigureDisplayWithDisplayMode(config, displayID, mode.modeRef, NULL);
    } error:error];
}

- (BOOL)waitForDisplayOnline:(CGDirectDisplayID)displayID timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!CGDisplayIsOnline(displayID) && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    return CGDisplayIsOnline(displayID);
}

- (SLVirtualDisplay *)createVirtualDisplayAtMode:(DDDisplayMode *)target
                                   sourceDisplay:(CGDirectDisplayID)sourceID
                                           error:(NSError **)error {
    NSError *failure = nil;
    SLVirtualDisplaySize points = { (uint32_t)target.logicalWidth, (uint32_t)target.logicalHeight };
    SLVirtualDisplaySize pixels = { points.width * 2, points.height * 2 };
    SLVirtualDisplayMode *mode = [[NSClassFromString(@"SLVirtualDisplayMode") alloc]
        initWithSizeInPixels:pixels sizeInPoints:points
                 refreshRate:(target.refreshRate > 0 ? (float)target.refreshRate : 60.0f) error:&failure];
    SLVirtualDisplaySettings *settings = !mode ? nil : [[NSClassFromString(@"SLVirtualDisplaySettings") alloc]
        initWithNativeMode:mode preferredMode:mode optionalModes:@[mode] rotations:0 error:&failure];
    NSDictionary *info = CFBridgingRelease(CoreDisplay_DisplayCreateInfoDictionary(sourceID));
    SLVirtualDisplayConfiguration *config = !info ? nil :
        [NSClassFromString(@"SLVirtualDisplayConfiguration") configurationWithDisplayInfo:info];

    SLVirtualDisplay *display = nil;
    if (settings && config) {
        // The configuration copies the real panel's size limit, which is below
        // the 2x framebuffer that has to be rendered here.
        Ivar limit = class_getInstanceVariable([config class], "_maximumSizeInPixels");
        if (limit) *(SLVirtualDisplaySize *)((char *)(__bridge void *)config + ivar_getOffset(limit)) = kDDLargestFramebuffer;
        display = [[NSClassFromString(@"SLVirtualDisplay") alloc] initWithConfiguration:config error:&failure];
    }
    if (display && [display applySettings:settings error:&failure] &&
        display.displayID != kCGNullDirectDisplay) return display;

    [display destroy];
    DDFail(error, @"Could not create the virtual display: %@",
           failure.localizedDescription ?: @"not supported by this macOS version");
    return nil;
}

- (BOOL)forceHiDPIForDisplay:(CGDirectDisplayID)displayID atMode:(DDDisplayMode *)mode error:(NSError **)error {
    if (self.applyingForce || self.forcedPhysical != kCGNullDirectDisplay)
        return DDFail(error, @"HiDPI is already forced on a display. Stop it first: macOS allows one at a time.");
    if (!CGDisplayIsActive(displayID))
        return DDFail(error, @"HiDPI cannot be forced on a display that is off or mirrored.");

    self.applyingForce = YES;
    BOOL ok = NO;
    @try {
        ok = [self mirrorDisplay:displayID ontoVirtualAtMode:mode error:error];
    } @finally {
        if (!ok) [self destroyVirtualDisplay];
        self.applyingForce = NO;
    }
    return ok;
}

- (BOOL)mirrorDisplay:(CGDirectDisplayID)displayID ontoVirtualAtMode:(DDDisplayMode *)target error:(NSError **)error {
    CGRect bounds = CGDisplayBounds(displayID);
    NSMutableDictionary<NSNumber *, NSValue *> *topology = [NSMutableDictionary dictionary];
    for (NSNumber *didNum in DDQueryDisplayList(CGGetActiveDisplayList))
        topology[didNum] = [NSValue valueWithPoint:CGDisplayBounds(didNum.unsignedIntValue).origin];
    DDDisplayMode *previous = ddCurrentMode(displayID);

    self.virtualDisplay = [self createVirtualDisplayAtMode:target sourceDisplay:displayID error:error];
    if (!self.virtualDisplay) return NO;
    CGDirectDisplayID virtualID = self.virtualDisplay.displayID;
    if (![self waitForDisplayOnline:virtualID timeout:kDDVirtualOnlineTimeout])
        return DDFail(error, @"The virtual display did not come online.");

    [self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
        return CGConfigureDisplayOrigin(config, virtualID, (int32_t)CGRectGetMaxX(bounds), (int32_t)bounds.origin.y);
    } error:NULL];

    if (!CGDisplayIsActive(displayID)) return DDFail(error, @"The display disconnected before HiDPI could be forced.");
    if (![self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
        return CGConfigureDisplayMirrorOfDisplay(config, displayID, virtualID);
    } error:error]) return NO;

    [self pinVirtual:virtualID toMode:target];
    if (![self virtual:virtualID isAtMode:target]) {
        [self releasePanel:displayID mode:previous topology:topology error:NULL];
        return DDFail(error, @"The virtual display did not accept the requested size, so the pointer would be misaligned.");
    }

    [self matchGammaFromDisplay:displayID toDisplay:virtualID];
    [self layoutVirtual:virtualID atOrigin:bounds.origin physical:displayID];

    self.forcedPhysical   = displayID;
    self.forcedTarget     = target;
    self.preForceMode     = previous;
    self.preForceTopology = topology;
    DDLog(@"forced HiDPI on display 0x%X at %zu x %zu through virtual display 0x%X",
          displayID, target.logicalWidth, target.logicalHeight, virtualID);
    return YES;
}

- (void)pinVirtual:(CGDirectDisplayID)virtualID toMode:(DDDisplayMode *)target {
    id hiDPI = nil, standard = nil;
    for (id item in ddAllModeRefs(virtualID)) {
        CGDisplayModeRef ref = (__bridge CGDisplayModeRef)item;
        if (CGDisplayModeGetWidth(ref) != target.logicalWidth || CGDisplayModeGetHeight(ref) != target.logicalHeight) continue;
        if (CGDisplayModeGetPixelWidth(ref) > target.logicalWidth) hiDPI = hiDPI ?: item;
        else                                                       standard = standard ?: item;
    }
    id mode = hiDPI ?: standard;
    if (!mode) return;
    [self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
        return CGConfigureDisplayWithDisplayMode(config, virtualID, (__bridge CGDisplayModeRef)mode, NULL);
    } error:NULL];
}

- (BOOL)virtual:(CGDirectDisplayID)virtualID isAtMode:(DDDisplayMode *)target {
    DDDisplayMode *mode = ddCurrentMode(virtualID);
    return mode && mode.logicalWidth == target.logicalWidth && mode.logicalHeight == target.logicalHeight;
}

- (void)matchGammaFromDisplay:(CGDirectDisplayID)source toDisplay:(CGDirectDisplayID)target {
    enum { kGammaCapacity = 256 };
    CGGammaValue red[kGammaCapacity], green[kGammaCapacity], blue[kGammaCapacity];
    uint32_t count = 0;
    CGError err = CGGetDisplayTransferByTable(source, kGammaCapacity, red, green, blue, &count);
    if (err == kCGErrorSuccess) err = CGSetDisplayTransferByTable(target, count, red, green, blue);
    if (err != kCGErrorSuccess) DDLog(@"could not copy gamma from 0x%X to 0x%X (CGError %d)", source, target, err);
}

- (NSArray<DDDisplayMode *> *)forceHiDPIOptionsForDisplay:(CGDirectDisplayID)displayID {
    if (!NSClassFromString(@"SLVirtualDisplay")) return @[];
    CGSize physical = [self unnotchedPanelPixelsForDisplay:displayID];
    if (physical.width <= 0 || physical.height <= 0) return @[];
    double panelAspect = physical.width / physical.height;

    NSArray<DDDisplayMode *> *panelModes = [self modesForDisplay:displayID];

    NSMutableSet<NSString *> *taken = [NSMutableSet set];
    for (DDDisplayMode *m in panelModes)
        if (m.isHiDPI) [taken addObject:ddSizeKey(m.logicalWidth, m.logicalHeight)];

    NSMutableDictionary<NSString *, DDDisplayMode *> *byPixel = [NSMutableDictionary dictionary];
    for (DDDisplayMode *m in panelModes) {
        if (m.isHiDPI || m.pixelHeight == 0) continue;
        if (fabs((double)m.pixelWidth / m.pixelHeight - panelAspect) / panelAspect > kDDAspectTolerance) continue;
        if (m.logicalWidth * 2 > kDDLargestFramebuffer.width || m.logicalHeight * 2 > kDDLargestFramebuffer.height) continue;
        if ([taken containsObject:ddSizeKey(m.logicalWidth, m.logicalHeight)]) continue;
        NSString *pixels = ddSizeKey(m.pixelWidth, m.pixelHeight);
        DDDisplayMode *other = byPixel[pixels];
        if (!other || m.refreshRate > other.refreshRate) byPixel[pixels] = m;
    }
    NSMutableArray<DDDisplayMode *> *options = [byPixel.allValues mutableCopy];
    for (DDDisplayMode *m in options) [taken addObject:ddSizeKey(m.logicalWidth, m.logicalHeight)];

    double fastestRate = 0;
    for (DDDisplayMode *m in panelModes)
        if (m.pixelWidth == (size_t)physical.width && m.pixelHeight == (size_t)physical.height)
            fastestRate = MAX(fastestRate, m.refreshRate);

    for (NSValue *size in [DisplayManager hidpiLogicalSizesForPanel:physical]) {
        size_t width = (size_t)size.sizeValue.width, height = (size_t)size.sizeValue.height;
        if ([taken containsObject:ddSizeKey(width, height)]) continue;
        DDDisplayMode *mode = [[DDDisplayMode alloc] init];
        mode.pixelWidth  = mode.logicalWidth  = width;
        mode.pixelHeight = mode.logicalHeight = height;
        mode.refreshRate = fastestRate;
        [options addObject:mode];
    }

    [options sortUsingComparator:^NSComparisonResult(DDDisplayMode *a, DDDisplayMode *b) {
        return ddLargestFirst(a.pixelWidth * a.pixelHeight, b.pixelWidth * b.pixelHeight)
            ?: ddLargestFirst(a.refreshRate, b.refreshRate);
    }];
    return options;
}

- (DDDisplayMode *)forcedTargetForDisplay:(CGDirectDisplayID)displayID {
    return (self.forcedPhysical == displayID) ? self.forcedTarget : nil;
}

- (BOOL)layoutVirtual:(CGDirectDisplayID)virtualID atOrigin:(CGPoint)origin physical:(CGDirectDisplayID)physical {
    return [self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
        int32_t x = (int32_t)origin.x, y = (int32_t)origin.y;
        CGError e = CGConfigureDisplayOrigin(config, virtualID, x, y);
        x += (int32_t)CGDisplayBounds(virtualID).size.width;
        for (NSNumber *didNum in DDQueryDisplayList(CGGetActiveDisplayList)) {
            CGDirectDisplayID other = didNum.unsignedIntValue;
            if (e != kCGErrorSuccess) return e;
            if (other == physical || other == virtualID) continue;
            e = CGConfigureDisplayOrigin(config, other, x, y);
            x += (int32_t)CGDisplayBounds(other).size.width;
        }
        return e;
    } error:NULL];
}

- (BOOL)releasePanel:(CGDirectDisplayID)panel
                mode:(DDDisplayMode *)mode
            topology:(NSDictionary<NSNumber *, NSValue *> *)topology
               error:(NSError **)error {
    return [self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
        CGError e = CGConfigureDisplayMirrorOfDisplay(config, panel, kCGNullDirectDisplay);
        if (e == kCGErrorSuccess && mode.modeRef)
            e = CGConfigureDisplayWithDisplayMode(config, panel, mode.modeRef, NULL);
        return e == kCGErrorSuccess ? [self restoreTopology:topology toConfig:config] : e;
    } error:error];
}

- (CGError)restoreTopology:(NSDictionary<NSNumber *, NSValue *> *)topology toConfig:(CGDisplayConfigRef)config {
    int32_t rightmost = 0;
    for (NSNumber *didNum in topology) {
        CGDirectDisplayID did = didNum.unsignedIntValue;
        if (!CGDisplayIsOnline(did)) continue;
        CGPoint origin = topology[didNum].pointValue;
        CGError e = CGConfigureDisplayOrigin(config, did, (int32_t)origin.x, (int32_t)origin.y);
        if (e != kCGErrorSuccess) return e;
        rightmost = MAX(rightmost, (int32_t)(origin.x + CGDisplayBounds(did).size.width));
    }
    if (!self.virtualDisplay) return kCGErrorSuccess;
    return CGConfigureDisplayOrigin(config, self.virtualDisplay.displayID, rightmost + 256, 0);
}

- (BOOL)stopForcedHiDPIForDisplay:(CGDirectDisplayID)displayID error:(NSError **)error {
    if (self.forcedPhysical != displayID) return DDFail(error, @"HiDPI is not being forced for this display.");
    BOOL ok = [self releasePanel:displayID mode:self.preForceMode topology:self.preForceTopology error:error];
    [self destroyVirtualDisplay];
    DDLog(@"stopped forcing HiDPI on display 0x%X", displayID);
    return ok;
}

- (BOOL)isHiDPIForcedForDisplay:(CGDirectDisplayID)displayID {
    return self.forcedPhysical == displayID;
}

- (void)stopAnyForcedHiDPI {
    if (self.forcedPhysical != kCGNullDirectDisplay)
        [self stopForcedHiDPIForDisplay:self.forcedPhysical error:NULL];
}

- (void)destroyVirtualDisplay {
    self.forcedPhysical   = kCGNullDirectDisplay;
    self.forcedTarget     = nil;
    self.preForceMode     = nil;
    self.preForceTopology = nil;
    if (!self.virtualDisplay) return;
    [self.virtualDisplay destroy];
    self.virtualDisplay = nil;
    [self performDisplayConfig:^CGError(__unused CGDisplayConfigRef config) { return kCGErrorSuccess; } error:NULL];
}

- (void)realignForcedDisplay {
    CGDirectDisplayID physical = self.forcedPhysical;
    if (physical == kCGNullDirectDisplay || !CGDisplayIsActive(physical)) return;

    CGDirectDisplayID virtualID = self.virtualDisplay.displayID;
    CGPoint origin = self.preForceTopology[@(physical)].pointValue;
    BOOL mirrorOK = (CGDisplayMirrorsDisplay(physical) == virtualID);
    BOOL modeOK = [self virtual:virtualID isAtMode:self.forcedTarget];
    BOOL topologyOK = CGPointEqualToPoint(CGDisplayBounds(virtualID).origin, origin);
    if (mirrorOK && modeOK && topologyOK) return;

    DDLog(@"realigning the forced display (mirror=%d mode=%d topology=%d)", mirrorOK, modeOK, topologyOK);
    if (!mirrorOK)
        [self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
            return CGConfigureDisplayMirrorOfDisplay(config, physical, virtualID);
        } error:NULL];
    if (!modeOK) [self pinVirtual:virtualID toMode:self.forcedTarget];
    if (!topologyOK) [self layoutVirtual:virtualID atOrigin:origin physical:physical];
}

- (void)pruneStaleVirtualDisplays {
    if (self.forcedPhysical == kCGNullDirectDisplay || CGDisplayIsOnline(self.forcedPhysical)) return;
    DDLog(@"forced display 0x%X disconnected", self.forcedPhysical);
    NSDictionary<NSNumber *, NSValue *> *topology = self.preForceTopology;
    [self performDisplayConfig:^CGError(CGDisplayConfigRef config) {
        return [self restoreTopology:topology toConfig:config];
    } error:NULL];
    [self destroyVirtualDisplay];
}

- (void)startMonitoringWithChangeHandler:(DisplayChangeBlock)handler {
    self.changeHandler = handler;
    CGDisplayRegisterReconfigurationCallback(displayReconfigCallback, (__bridge void *)self);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(screenParametersChanged)
        name:NSApplicationDidChangeScreenParametersNotification object:nil];
}

- (void)screenParametersChanged {
    [self scheduleChangeNotificationAfter:kDDCoalesceInterval];
}

// Requests are merged into one at the latest time asked for.
- (void)scheduleChangeNotificationAfter:(NSTimeInterval)delay {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    self.changeDue = MAX(self.changeDue, now + delay);
    NSInteger token = ++self.changeToken;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((self.changeDue - now) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (token != self.changeToken) return;
        if (self.applyingForce) [self scheduleChangeNotificationAfter:kDDCoalesceInterval];
        else                    self.changeHandler();
    });
}

@end
