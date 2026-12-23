#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

// A small button that is on or off, in a row's trailing slots.
@interface DDRowToggle : NSButton
@property (nonatomic) BOOL on;
+ (instancetype)toggleWithSymbol:(NSString *)offSymbol onSymbol:(NSString *)onSymbol on:(BOOL)on tag:(NSInteger)tag
                          target:(id)target action:(SEL)action tooltip:(NSString *)tooltip;
@end

// A menu row with controls in it: an icon and a label on the left, controls
// against the right edge, or against the submenu arrow when there is one.
@interface DDMenuRow : NSView

+ (instancetype)switchRow:(NSString *)label symbol:(NSString *)symbol on:(BOOL)on
                   target:(id)target action:(SEL)action
                  submenu:(nullable NSMenu *)submenu accessory:(nullable NSButton *)accessory;

// Values are fractions shown as percentages. `tag` is the slider's tag.
+ (instancetype)sliderRow:(NSString *)label icon:(nullable NSImage *)icon
                    value:(double)value min:(double)min max:(double)max tag:(NSInteger)tag
                   target:(id)target action:(SEL)action
              accessories:(NSArray<NSButton *> *)accessories submenu:(nullable NSMenu *)submenu;

// Behaves like an ordinary item: it highlights under the pointer and runs
// `onClick`, but leaves room for a button at its right.
+ (instancetype)actionRow:(NSString *)label symbol:(NSString *)symbol accessory:(NSButton *)accessory
                  onClick:(void (^)(void))onClick;

+ (instancetype)fieldRow:(NSString *)value placeholder:(NSString *)placeholder target:(id)target action:(SEL)action;

@property (nonatomic, readonly, nullable) NSTextField *field;
@property (nonatomic, readonly, nullable) NSSwitch *switchControl;

// Lets the icon double as a button.
- (void)setIconTarget:(id)target action:(SEL)action tooltip:(NSString *)tooltip;
- (void)setIconResetsSliderTo:(double)value tooltip:(NSString *)tooltip;

- (NSMenuItem *)menuItem;

@end

// Call once a menu is filled: stretches its rows to its width and makes its images show.
void DDFinishMenu(NSMenu *menu);

NS_ASSUME_NONNULL_END
