#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// macOS's own font smoothing setting. Apps read it when they start, so a
// change shows after logging back in.
@interface TextSmoothing : NSObject

// macOS 27 draws text the same at every level; only on and off differ there.
+ (BOOL)hasLevels;

// 1 (light) to 3 (strong). Takes effect at once when smoothing is on.
@property (class, nonatomic) NSInteger level;
@property (class, nonatomic) BOOL enabled;

@end

NS_ASSUME_NONNULL_END
