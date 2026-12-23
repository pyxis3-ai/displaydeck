#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Apps with unsaved work still get to ask about it.
BOOL DDLogOut(NSError **error);
BOOL DDRestart(NSError **error);

NS_ASSUME_NONNULL_END
