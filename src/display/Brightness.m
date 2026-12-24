#import "Brightness.h"
#import "DDUtil.h"
#import "DisplayStore.h"
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>

typedef CFTypeRef IOAVServiceRef;

extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service) CF_RETURNS_RETAINED;
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress,
                                    void *inputBuffer, uint32_t inputBufferSize);
extern CFDictionaryRef CoreDisplay_DisplayCreateInfoDictionary(CGDirectDisplayID display) CF_RETURNS_RETAINED;

typedef struct {
    int (*set)(CGDirectDisplayID, float);
    int (*get)(CGDirectDisplayID, float *);
    int (*canChange)(CGDirectDisplayID);
    int (*hasALC)(CGDirectDisplayID);
    int (*getALC)(CGDirectDisplayID, bool *);
    int (*setALC)(CGDirectDisplayID, bool);
} DSBrightnessFns;

static DSBrightnessFns dsBrightness(void) {
    static DSBrightnessFns f = {0};
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY);
        if (!h) return;
        f.set       = dlsym(h, "DisplayServicesSetBrightness");
        f.get       = dlsym(h, "DisplayServicesGetBrightness");
        f.canChange = dlsym(h, "DisplayServicesCanChangeBrightness");
        f.hasALC    = dlsym(h, "DisplayServicesHasAmbientLightCompensation");
        f.getALC    = dlsym(h, "DisplayServicesAmbientLightCompensationEnabled");
        f.setALC    = dlsym(h, "DisplayServicesEnableAmbientLightCompensation");
    });
    return f;
}

static const uint8_t kDDCChipAddress   = 0x37;
static const uint8_t kDDCSourceAddress = 0x51;
static const uint8_t kDDCVCPBrightness = 0x10;
static const useconds_t kDDCSettleUs   = 10000;
static const int kDDCAttempts          = 2;

@interface Brightness ()
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, id> *services;
// External monitors cannot be asked for their brightness reliably, so the
// last value sent to each one is remembered instead.
@property (nonatomic, strong) DisplayStore *externalLevels;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *pendingLevels;
@property (nonatomic, strong) dispatch_queue_t ddcQueue;
@end

@implementation Brightness

DD_SHARED_INSTANCE

- (instancetype)init {
    if ((self = [super init])) {
        _services = [NSMutableDictionary dictionary];
        _externalLevels = [[DisplayStore alloc] initWithDefaultsKey:@"DDExternalBrightness"];
        _pendingLevels = [NSMutableDictionary dictionary];
        _ddcQueue = dispatch_queue_create("com.local.DisplayDeck.ddc", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (IOAVServiceRef)resolveAVServiceFor:(CGDirectDisplayID)displayID CF_RETURNS_RETAINED {
    NSDictionary *info = CFBridgingRelease(CoreDisplay_DisplayCreateInfoDictionary(displayID));
    NSString *location = info[@"IODisplayLocation"];
    if (location.length == 0) return NULL;

    io_registry_entry_t root = IORegistryGetRootEntry(kIOMainPortDefault);
    io_iterator_t iter = 0;
    kern_return_t kr = IORegistryEntryCreateIterator(root, kIOServicePlane, kIORegistryIterateRecursively, &iter);
    IOObjectRelease(root);
    if (kr != KERN_SUCCESS) return NULL;

    IOAVServiceRef found = NULL;
    BOOL foundParent = NO, foundService = NO;
    io_service_t svc;
    while (!foundService && (svc = IOIteratorNext(iter)) != MACH_PORT_NULL) {
        io_string_t path;
        io_name_t name;
        if (!foundParent) {
            foundParent = IORegistryEntryGetPath(svc, kIOServicePlane, path) == KERN_SUCCESS &&
                          strcmp(path, location.UTF8String) == 0;
        } else if (IORegistryEntryGetName(svc, name) == KERN_SUCCESS && strcmp(name, "DCPAVServiceProxy") == 0) {
            foundService = [CFBridgingRelease(IORegistryEntrySearchCFProperty(svc, kIOServicePlane, CFSTR("Location"),
                kCFAllocatorDefault, kIORegistryIterateRecursively)) isEqual:@"External"];
            if (foundService) found = IOAVServiceCreateWithService(kCFAllocatorDefault, svc);
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);
    return found;
}

- (id)serviceFor:(CGDirectDisplayID)displayID {
    id cached = self.services[@(displayID)];
    if (!cached) {
        cached = CFBridgingRelease([self resolveAVServiceFor:displayID]);
        self.services[@(displayID)] = cached;
    }
    return cached;
}

static IOReturn ddWriteBrightness(IOAVServiceRef service, uint8_t percent) {
    uint8_t packet[6] = { 0x84, 0x03, kDDCVCPBrightness, 0, percent };
    packet[5] = 0x6E ^ kDDCSourceAddress ^ packet[0] ^ packet[1] ^ packet[2] ^ packet[3] ^ packet[4];

    IOReturn result = kIOReturnError;
    for (int i = 0; i < kDDCAttempts && result != kIOReturnSuccess; i++) {
        usleep(kDDCSettleUs);
        result = IOAVServiceWriteI2C(service, kDDCChipAddress, kDDCSourceAddress, packet, sizeof packet);
    }
    return result;
}

// A monitor takes far longer to accept a level than a slider takes to move, so
// only the newest level per display is ever waiting.
- (void)sendBrightness:(uint8_t)percent toExternal:(CGDirectDisplayID)displayID {
    id service = [self serviceFor:displayID];
    if (!service) return;
    NSNumber *key = @(displayID);
    @synchronized (self.pendingLevels) {
        BOOL waiting = self.pendingLevels[key] != nil;
        self.pendingLevels[key] = @(percent);
        if (waiting) return;
    }
    dispatch_async(self.ddcQueue, ^{
        NSNumber *level;
        @synchronized (self.pendingLevels) {
            level = self.pendingLevels[key];
            [self.pendingLevels removeObjectForKey:key];
        }
        IOReturn result = ddWriteBrightness((__bridge IOAVServiceRef)service, level.unsignedCharValue);
        if (result != kIOReturnSuccess) {
            DDLog(@"display 0x%X did not accept brightness %@ (IOReturn 0x%X)", displayID, level, result);
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [self.externalLevels setValue:level forDisplay:displayID]; });
    });
}

- (BOOL)supportsBrightness:(CGDirectDisplayID)displayID {
    if (CGDisplayIsBuiltin(displayID)) {
        DSBrightnessFns f = dsBrightness();
        return f.set && f.canChange && f.canChange(displayID) != 0;
    }
    return [self serviceFor:displayID] != nil;
}

- (int)brightnessPercentForDisplay:(CGDirectDisplayID)displayID {
    if (!CGDisplayIsBuiltin(displayID)) {
        NSNumber *last = [self.externalLevels valueForDisplay:displayID];
        return last ? last.intValue : -1;
    }
    DSBrightnessFns f = dsBrightness();
    if (!f.get) return -1;
    float v = -1;
    if (f.get(displayID, &v) != 0) return -1;
    return (int)lroundf(MAX(0.0f, MIN(1.0f, v)) * 100.0f);
}

- (void)invalidateServiceCache {
    [self.services removeAllObjects];
}

- (BOOL)supportsAutoBrightness:(CGDirectDisplayID)displayID {
    DSBrightnessFns f = dsBrightness();
    return f.hasALC && f.getALC && f.setALC && f.hasALC(displayID);
}

- (BOOL)autoBrightnessEnabled:(CGDirectDisplayID)displayID {
    DSBrightnessFns f = dsBrightness();
    if (!f.getALC) return NO;
    bool enabled = false;
    return f.getALC(displayID, &enabled) == 0 && enabled;
}

- (void)setAutoBrightness:(BOOL)enabled forDisplay:(CGDirectDisplayID)displayID {
    DSBrightnessFns f = dsBrightness();
    if (f.setALC) f.setALC(displayID, enabled);
}

- (void)setBrightnessPercent:(uint8_t)percent forDisplay:(CGDirectDisplayID)displayID {
    percent = MIN(percent, 100);
    if (!CGDisplayIsBuiltin(displayID)) {
        [self sendBrightness:percent toExternal:displayID];
        return;
    }
    DSBrightnessFns f = dsBrightness();
    int result = f.set ? f.set(displayID, percent / 100.0f) : -1;
    if (result != 0) DDLog(@"the built-in display did not accept brightness %d (%d)", percent, result);
}

@end
