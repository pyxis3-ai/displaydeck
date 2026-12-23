#import "BrightnessBooster.h"
#import "DDUtil.h"
#import "DisplayManager.h"
#import "DisplayStore.h"
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>

NSNotificationName const DDOverlayWindowsChanged = @"DDOverlayWindowsChanged";

// Below this a headroom reading is noise, not real HDR range.
static const float kMeaningfulHeadroom = 1.05f;

static BOOL fullScreenSystemOverlayActive(CGDirectDisplayID displayID) {
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,
                                                 kCGNullWindowID);
    if (!list) return NO;
    CGRect bounds = CGDisplayBounds(displayID);
    BOOL active = NO;
    for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
        NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);
        if ([info[(__bridge NSString *)kCGWindowLayer] intValue] <= 0) continue;
        if (![info[(__bridge NSString *)kCGWindowOwnerName] isEqualToString:@"Dock"]) continue;
        CGRect b = CGRectZero;
        CGRectMakeWithDictionaryRepresentation(
            (__bridge CFDictionaryRef)info[(__bridge NSString *)kCGWindowBounds], &b);
        if (b.size.width >= bounds.size.width * 0.9 &&
            b.size.height >= bounds.size.height * 0.9) { active = YES; break; }
    }
    CFRelease(list);
    return active;
}

@interface DDBoost : NSObject
@property (nonatomic) CGDirectDisplayID displayID;
@property (nonatomic) float boost;
@property (nonatomic) float observedPeak;
@property (nonatomic) BOOL suspended;
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) CAMetalLayer *layer;
@property (nonatomic, strong) id<MTLCommandQueue> queue;
@property (nonatomic, strong) CADisplayLink *link;
- (void)renderTick;
- (void)teardown;
@end

@implementation DDBoost
- (void)renderTick {
    @autoreleasepool {
        id<CAMetalDrawable> drawable = [self.layer nextDrawable];
        if (!drawable) return;

        BOOL covered = fullScreenSystemOverlayActive(self.displayID);
        if (covered != self.suspended) {
            self.suspended = covered;
            self.window.alphaValue = covered ? 0.0 : 1.0;
        }

        NSScreen *screen = DDScreenForDisplay(self.displayID);
        self.observedPeak = MAX(self.observedPeak, (float)screen.maximumExtendedDynamicRangeColorComponentValue);

        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = drawable.texture;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.colorAttachments[0].clearColor = MTLClearColorMake(self.boost, self.boost, self.boost, 1.0);
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> cb = [self.queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
        [e endEncoding];
        [cb presentDrawable:drawable];
        [cb commit];
    }
}
- (void)teardown {
    [self.link invalidate];
    self.link = nil;
    [self.window orderOut:nil];
    self.window = nil;
}
@end

@interface BrightnessBooster ()
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, DDBoost *> *boosts;
@property (nonatomic, strong) DisplayStore *learnedHeadroom;
@end

@implementation BrightnessBooster

+ (instancetype)shared {
    static BrightnessBooster *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[BrightnessBooster alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _device = MTLCreateSystemDefaultDevice();
        _boosts = [NSMutableDictionary dictionary];
        _learnedHeadroom = [[DisplayStore alloc] initWithDefaultsKey:@"DDBoostHeadroom"];
    }
    return self;
}

- (float)maxBoostForDisplay:(CGDirectDisplayID)displayID {
    if ([DisplayManager.shared mirrorsAnotherPanel:displayID]) return 1.0f;
    // A forced-HiDPI virtual display has no HDR headroom to boost into.
    float potential = (float)DDScreenForDisplay(displayID).maximumPotentialExtendedDynamicRangeColorComponentValue;
    if (potential <= 1.0f) return 1.0f;

    float peak = self.boosts[@(displayID)].observedPeak;
    if (peak <= kMeaningfulHeadroom) peak = [self.learnedHeadroom valueForDisplay:displayID].floatValue;
    return peak > kMeaningfulHeadroom ? peak : potential;
}

- (float)boostForDisplay:(CGDirectDisplayID)displayID {
    DDBoost *b = self.boosts[@(displayID)];
    return b ? b.boost : 1.0f;
}

- (void)removeBoostForDisplay:(CGDirectDisplayID)displayID {
    DDBoost *boost = self.boosts[@(displayID)];
    if (!boost) return;
    if (boost.observedPeak > kMeaningfulHeadroom &&
        boost.observedPeak > [self.learnedHeadroom valueForDisplay:displayID].floatValue)
        [self.learnedHeadroom setValue:@(boost.observedPeak) forDisplay:displayID];
    [boost teardown];
    [self.boosts removeObjectForKey:@(displayID)];
}

- (void)setBoost:(float)factor forDisplay:(CGDirectDisplayID)displayID {
    // Mirrored displays show one screen, which only its source may boost.
    if (factor <= 1.001f || [DisplayManager.shared mirrorsAnotherPanel:displayID]) {
        [self removeBoostForDisplay:displayID];
        return;
    }

    NSScreen *screen = DDScreenForDisplay(displayID);
    if (!self.device || !screen) return;

    DDBoost *b = self.boosts[@(displayID)];
    if (!b) {
        b = [[DDBoost alloc] init];
        b.displayID = displayID;
        b.queue = [self.device newCommandQueue];
        [self buildWindowFor:b screen:screen];
        self.boosts[@(displayID)] = b;
    }
    b.boost = factor;
    [b renderTick];
}

- (void)buildWindowFor:(DDBoost *)b screen:(NSScreen *)screen {
    NSView *v = [[NSView alloc] initWithFrame:(NSRect){.size = screen.frame.size}];
    v.wantsLayer = YES;

    CAMetalLayer *ml = [CAMetalLayer layer];
    ml.device = self.device;
    ml.pixelFormat = MTLPixelFormatRGBA16Float;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    ml.colorspace = cs;
    CGColorSpaceRelease(cs);
    ml.wantsExtendedDynamicRangeContent = YES;
    ml.framebufferOnly = NO;
    ml.opaque = NO;
    ml.compositingFilter = @"multiplyBlendMode";
    ml.frame = v.bounds;
    ml.contentsScale = screen.backingScaleFactor;
    // One flat colour multiplied over the screen: a tiny drawable stretched
    // across it looks the same as a full-size one and costs almost no memory.
    ml.drawableSize = CGSizeMake(16, 16);
    v.layer = ml;
    // Above the Sharpen overlay, so sharpening happens first and the boost
    // multiplies the result instead of being flattened to SDR by it.
    b.window = DDOverlayWindow(screen.frame, NSScreenSaverWindowLevel + 1, v);
    [b.window orderFrontRegardless];
    b.layer  = ml;
    b.link   = [v displayLinkWithTarget:b selector:@selector(renderTick)];
    // The picture never changes; it is only redrawn so macOS keeps the HDR range on.
    b.link.preferredFrameRateRange = CAFrameRateRangeMake(8, 15, 10);
    [b.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    [NSNotificationCenter.defaultCenter postNotificationName:DDOverlayWindowsChanged object:nil];
}

- (void)reapply {
    for (NSNumber *idNum in self.boosts.allKeys) {
        float factor = self.boosts[idNum].boost;
        [self removeBoostForDisplay:idNum.unsignedIntValue];
        [self setBoost:factor forDisplay:idNum.unsignedIntValue];
    }
}

@end
