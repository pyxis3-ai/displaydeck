#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

// One saved number per physical display. macOS hands display IDs out again to
// other monitors, so values are keyed by the display's UUID.
@interface DisplayStore : NSObject

- (instancetype)initWithDefaultsKey:(NSString *)key;
- (nullable NSNumber *)valueForDisplay:(CGDirectDisplayID)displayID;
- (void)setValue:(nullable NSNumber *)value forDisplay:(CGDirectDisplayID)displayID;

@end

NS_ASSUME_NONNULL_END
