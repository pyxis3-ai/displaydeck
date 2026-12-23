#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

extern CGError CGSConfigureDisplayEnabled(CGDisplayConfigRef config,
                                          CGDirectDisplayID display,
                                          bool enabled);

@interface DDDisplayInfo : NSObject
@property (nonatomic) CGDirectDisplayID displayID;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) BOOL isBuiltIn;
@property (nonatomic) BOOL isActive;
@property (nonatomic) size_t pixelWidth;
@property (nonatomic) size_t pixelHeight;
@property (nonatomic) size_t logicalWidth;
@property (nonatomic) size_t logicalHeight;
@property (nonatomic) double refreshRate;
@property (nonatomic) BOOL isHiDPI;
@end

@interface DDDisplayMode : NSObject
@property (nonatomic) size_t pixelWidth;
@property (nonatomic) size_t pixelHeight;
@property (nonatomic) size_t logicalWidth;
@property (nonatomic) size_t logicalHeight;
@property (nonatomic) double refreshRate;
@property (nonatomic) BOOL isHiDPI;
@property (nonatomic) BOOL isCurrent;
@property (nonatomic, nullable) CGDisplayModeRef modeRef;
@end

typedef void (^DisplayChangeBlock)(void);

@interface DisplayManager : NSObject

+ (instancetype)shared;

+ (NSArray<NSValue *> *)hidpiLogicalSizesForPanel:(CGSize)panelPixels;
// One mode per size and type, at the highest refresh rate it offers. Small
// sizes, and non-HiDPI ones unless wanted, are left out except for the current.
+ (NSArray<DDDisplayMode *> *)fastestModes:(NSArray<DDDisplayMode *> *)modes withStandard:(BOOL)standard;

- (NSArray<DDDisplayInfo *> *)allDisplays;
- (NSArray<DDDisplayMode *> *)modesForDisplay:(CGDirectDisplayID)displayID;
- (NSString *)nameForDisplayID:(CGDirectDisplayID)displayID;
- (nullable DDDisplayInfo *)builtInDisplay;
// Asleep ones do not count: an unplugged monitor can stay listed as asleep.
- (BOOL)hasAwakeExternalDisplay;
- (CGSize)nativePanelPixelsForDisplay:(CGDirectDisplayID)displayID;
- (CGSize)unnotchedPanelPixelsForDisplay:(CGDirectDisplayID)displayID;

// The physical display behind `displayID`: while HiDPI is forced the screen
// macOS reports is a virtual one that the real panel mirrors.
- (CGDirectDisplayID)panelForDisplay:(CGDirectDisplayID)displayID;

// Shows the same picture as another physical display.
- (BOOL)mirrorsAnotherPanel:(CGDirectDisplayID)displayID;

- (BOOL)disableDisplay:(CGDirectDisplayID)displayID error:(NSError **)error;
// Waits up to a second for the display, and answers whether it is on.
- (BOOL)enableDisplay:(CGDirectDisplayID)displayID;
// Turns the built-in display back on if it is off and no awake external one is
// left. Calls back only when there was something to do.
- (void)recoverBuiltInWithCompletion:(void (^)(BOOL recovered))completion;
- (BOOL)setMode:(DDDisplayMode *)mode forDisplay:(CGDirectDisplayID)displayID error:(NSError **)error;

- (NSArray<DDDisplayMode *> *)forceHiDPIOptionsForDisplay:(CGDirectDisplayID)displayID;
- (BOOL)forceHiDPIForDisplay:(CGDirectDisplayID)displayID
                      atMode:(DDDisplayMode *)mode
                       error:(NSError **)error;
- (BOOL)stopForcedHiDPIForDisplay:(CGDirectDisplayID)displayID error:(NSError **)error;
- (BOOL)isHiDPIForcedForDisplay:(CGDirectDisplayID)displayID;
- (nullable DDDisplayMode *)forcedTargetForDisplay:(CGDirectDisplayID)displayID;
- (void)stopAnyForcedHiDPI;
- (void)pruneStaleVirtualDisplays;
- (void)realignForcedDisplay;

- (void)startMonitoringWithChangeHandler:(DisplayChangeBlock)handler;
- (void)scheduleChangeNotificationAfter:(NSTimeInterval)delay;

@end

NS_ASSUME_NONNULL_END
