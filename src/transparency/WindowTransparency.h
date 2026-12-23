#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

// Boolean preferences. Call -preferencesChanged after changing one.

// Off shows every window at 100% while keeping the stored values.
extern NSString *const DDTransparencyEnabledKey;
extern NSString *const DDTransparencyBlurKey;

@interface DDWindow : NSObject
@property (nonatomic) uint32_t windowID;
@property (nonatomic) float alpha;
@end

@interface DDAppWindows : NSObject
@property (nonatomic) pid_t pid;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *key;
@property (nonatomic) float alpha;
@property (nonatomic, strong) NSArray<DDWindow *> *windows;
@property (nonatomic) BOOL pinned;
@end

@interface WindowTransparency : NSObject

+ (instancetype)shared;

// The Dock helper started or stopped loading.
@property (nonatomic, copy, nullable) void (^onChange)(void);
@property (nonatomic, copy, nullable) void (^onFailure)(NSString *message);

// Why this Mac cannot run the Dock helper at all, or nil when it can.
+ (nullable NSString *)unsupportedReason;

@property (nonatomic, readonly) BOOL applyFailing;
@property (nonatomic, readonly) BOOL loadingBackend;
@property (nonatomic, readonly) float alphaForAllApps;

- (BOOL)backendAvailable;
// Installs the Dock helper if needed (asks for an admin password) and loads it.
- (void)loadBackend;

- (NSArray<DDAppWindows *> *)appsWithWindows;

- (void)setAlpha:(float)alpha forApp:(pid_t)pid;
- (void)setAlphaForAllApps:(float)alpha;
- (BOOL)setPinned:(BOOL)pinned forApp:(pid_t)pid;
- (void)preferencesChanged;

- (void)startLiveUpdates;
- (void)restoreWindowsForQuit;

@end

NS_ASSUME_NONNULL_END
