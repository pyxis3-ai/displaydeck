#import <Foundation/Foundation.h>
#import <ApplicationServices/ApplicationServices.h>

NS_ASSUME_NONNULL_BEGIN

// Frames use the Accessibility API's coordinates: global, y pointing down.

BOOL DDAXTrusted(void);
void DDAXRequestTrust(void);
// An app that hangs must not hang this one with it.
void DDAXLimitWaits(void);

// Another app's window. Two are equal when they are the same window on screen.
@interface DDManagedWindow : NSObject <NSCopying>
@property (nonatomic, readonly) pid_t pid;
@property (nonatomic, readonly) CGRect frame; // when this object was made

- (BOOL)getCurrentFrame:(CGRect *)frame;
- (void)moveTo:(CGRect)frame;
- (void)bringToFront;
@end

DDManagedWindow * _Nullable DDAXFocusedWindow(void);
DDManagedWindow * _Nullable DDAXWindowAtPoint(CGPoint point);
DDManagedWindow * _Nullable DDAXMainWindowOfApp(pid_t pid);
// Front to back.
NSArray<DDManagedWindow *> *DDAXManageableWindowsOnScreen(CGRect visibleFrame);

NS_ASSUME_NONNULL_END
