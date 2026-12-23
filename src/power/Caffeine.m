#import "Caffeine.h"
#import "DDUtil.h"
#import <IOKit/pwr_mgt/IOPMLib.h>

static NSString *const kActiveKey = @"CaffeineActive";
static NSString *const kExpiryKey = @"CaffeineExpiry";

@interface Caffeine ()
@property (nonatomic) IOPMAssertionID assertionID;
@property (nonatomic, readwrite) BOOL active;
@property (nonatomic, readwrite, nullable) NSDate *expiry;
@property (nonatomic, strong, nullable) dispatch_source_t timer;
@end

@implementation Caffeine

+ (instancetype)shared {
    static Caffeine *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[Caffeine alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _assertionID = kIOPMNullAssertionID;
        [self restoreState];
    }
    return self;
}

- (void)restoreState {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d boolForKey:kActiveKey]) return;
    NSDate *exp = [d objectForKey:kExpiryKey];
    if (exp && [exp timeIntervalSinceNow] <= 0) {
        [self persist];
        return;
    }
    [self activateForDuration:exp ? [exp timeIntervalSinceNow] : 0];
}

- (void)activateForDuration:(NSTimeInterval)duration {
    if (!self.active) {
        IOReturn r = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep,
            kIOPMAssertionLevelOn,
            CFSTR("DisplayDeck keep awake"),
            &_assertionID);
        if (r != kIOReturnSuccess) {
            DDLog(@"could not keep this Mac awake (IOReturn 0x%X)", r);
            return;
        }
        self.active = YES;
    }

    [self clearExpiry];
    if (duration > 0) {
        self.expiry = [NSDate dateWithTimeIntervalSinceNow:duration];
        // Wall-clock time, because an NSTimer stands still while the Mac sleeps.
        self.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(self.timer, dispatch_walltime(NULL, (int64_t)(duration * NSEC_PER_SEC)),
                                  DISPATCH_TIME_FOREVER, NSEC_PER_SEC);
        __weak __typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(self.timer, ^{ [weakSelf deactivate]; });
        dispatch_resume(self.timer);
    }
    [self persist];
    [self changed];
}

- (void)clearExpiry {
    if (self.timer) dispatch_source_cancel(self.timer);
    self.timer = nil;
    self.expiry = nil;
}

- (void)deactivate {
    [self clearExpiry];
    if (self.active) {
        IOPMAssertionRelease(self.assertionID);
        self.assertionID = kIOPMNullAssertionID;
        self.active = NO;
    }
    [self persist];
    [self changed];
}

- (void)toggle {
    if (self.active) [self deactivate];
    else             [self activateForDuration:0];
}

- (void)persist {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:self.active forKey:kActiveKey];
    if (self.expiry) [d setObject:self.expiry forKey:kExpiryKey];
    else             [d removeObjectForKey:kExpiryKey];
}

- (void)changed {
    if (self.onChange) self.onChange();
}

@end
