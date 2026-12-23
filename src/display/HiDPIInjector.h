#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface HiDPIInjector : NSObject

// The "looks like" sizes that installing adds.
+ (NSArray<NSValue *> *)resolutionsForDisplay:(CGDirectDisplayID)displayID;
+ (BOOL)isInstalledForDisplay:(CGDirectDisplayID)displayID;
+ (BOOL)installForDisplay:(CGDirectDisplayID)displayID error:(NSError **)error;
+ (BOOL)uninstallForDisplay:(CGDirectDisplayID)displayID error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
