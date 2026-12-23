#import "MenuRows.h"
#import "DDUtil.h"
#import "MenuGlyphs.h"

static const CGFloat kRowWidth = 150;
static const CGFloat kRowHeight = 24;
static const CGFloat kFieldRowHeight = 30;
static const CGFloat kEdgeInset = 14;
static const CGFloat kIconSize = 16;
static const CGFloat kAccessoryWidth = 18;
static const CGFloat kSliderLabelWidth = 74;
// Where macOS draws its own submenu arrow, so the rows built here match it.
static const CGFloat kSubmenuArrowInset = 20;

@implementation DDRowToggle {
    NSString *_offSymbol, *_onSymbol;
    BOOL _onHighlight;
}

+ (instancetype)toggleWithSymbol:(NSString *)offSymbol onSymbol:(NSString *)onSymbol on:(BOOL)on tag:(NSInteger)tag
                          target:(id)target action:(SEL)action tooltip:(NSString *)tooltip {
    DDRowToggle *toggle = [self buttonWithImage:[[NSImage alloc] init] target:target action:action];
    toggle->_offSymbol = [offSymbol copy];
    toggle->_onSymbol = [onSymbol copy];
    toggle.bordered = NO;
    toggle.imagePosition = NSImageOnly;
    [toggle setButtonType:NSButtonTypePushOnPushOff];
    toggle.tag = tag;
    toggle.toolTip = tooltip;
    toggle.on = on;
    return toggle;
}

- (BOOL)on {
    return self.state == NSControlStateValueOn;
}

- (void)setOn:(BOOL)on {
    self.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    [self updateImage];
}

- (void)setOnHighlight:(BOOL)onHighlight {
    _onHighlight = onHighlight;
    [self updateImage];
}

- (void)updateImage {
    NSColor *color = _onHighlight ? NSColor.selectedMenuItemTextColor
                   : self.on ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
    self.image = DDTintedSymbol(self.on ? _onSymbol : _offSymbol, color);
}

- (BOOL)sendAction:(SEL)action to:(id)target {
    [self updateImage];
    return [super sendAction:action to:target];
}

@end

@interface DDRowSlider : NSSlider
@property (nonatomic, strong) NSTextField *valueLabel;
@end

@implementation DDRowSlider

- (void)updateLabel {
    self.valueLabel.stringValue = [NSString stringWithFormat:@"%d%%", (int)lround(self.doubleValue * 100)];
}

- (void)setDoubleValue:(double)value {
    [super setDoubleValue:value];
    [self updateLabel];
}

- (BOOL)sendAction:(SEL)action to:(id)target {
    [self updateLabel];
    return [super sendAction:action to:target];
}

@end

@interface DDMenuRow ()
@property (nonatomic, strong) NSImageView *icon;
@property (nonatomic, strong) NSTextField *label;
@property (nonatomic, strong, nullable) NSImageView *arrow;
@property (nonatomic, strong, nullable) NSMenu *submenu;
@property (nonatomic, strong, nullable) DDRowSlider *slider;
@property (nonatomic, strong, nullable) NSTextField *field;
@property (nonatomic, strong, nullable) NSSwitch *switchControl;
@property (nonatomic) double resetValue;
@property (nonatomic, copy, nullable) void (^onClick)(void);
@property (nonatomic) BOOL hovered;
@end

@implementation DDMenuRow

- (instancetype)initWithHeight:(CGFloat)height {
    self = [super initWithFrame:NSMakeRect(0, 0, kRowWidth, height)];
    if (self) {
        self.autoresizingMask = NSViewWidthSizable;
        [self.heightAnchor constraintEqualToConstant:height].active = YES;
    }
    return self;
}

- (instancetype)initWithIcon:(NSImage *)icon label:(NSString *)label submenu:(NSMenu *)submenu {
    self = [self initWithHeight:kRowHeight];
    if (!self) return nil;
    _submenu = submenu;
    _icon = [[NSImageView alloc] init];
    _icon.image = icon;
    _icon.imageScaling = NSImageScaleProportionallyDown;
    [self add:_icon width:kIconSize];
    _label = [NSTextField labelWithString:label];
    _label.font = [NSFont menuFontOfSize:13];
    _label.lineBreakMode = NSLineBreakByTruncatingTail;
    [self add:_label width:0];
    [NSLayoutConstraint activateConstraints:@[
        [_icon.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:kEdgeInset],
        [_icon.heightAnchor constraintEqualToConstant:kIconSize],
        [_label.leadingAnchor constraintEqualToAnchor:_icon.trailingAnchor constant:8],
    ]];
    if (submenu) {
        _arrow = [NSImageView imageViewWithImage:DDSubmenuArrow()];
        _arrow.contentTintColor = NSColor.labelColor;
        [self add:_arrow width:0];
        [_arrow.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-kSubmenuArrowInset].active = YES;
    }
    return self;
}

// Centred vertically; a width of 0 leaves it to the view.
- (void)add:(NSView *)view width:(CGFloat)width {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:view];
    [view.centerYAnchor constraintEqualToAnchor:self.centerYAnchor].active = YES;
    if (width) [view.widthAnchor constraintEqualToConstant:width].active = YES;
}

+ (instancetype)switchRow:(NSString *)label symbol:(NSString *)symbol on:(BOOL)on
                   target:(id)target action:(SEL)action submenu:(NSMenu *)submenu accessory:(NSButton *)accessory {
    DDMenuRow *row = [[self alloc] initWithIcon:DDSymbol(symbol) label:label submenu:submenu];
    NSSwitch *control = [[NSSwitch alloc] init];
    control.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    control.controlSize = NSControlSizeMini;
    control.target = target;
    control.action = action;
    [row add:control width:0];
    row.switchControl = control;
    [NSLayoutConstraint activateConstraints:@[
        row.arrow ? [control.trailingAnchor constraintEqualToAnchor:row.arrow.leadingAnchor constant:-9]
                  : [control.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-kEdgeInset],
        [control.leadingAnchor constraintGreaterThanOrEqualToAnchor:row.label.trailingAnchor constant:10],
    ]];
    if (accessory) {
        [row add:accessory width:kAccessoryWidth];
        [accessory.trailingAnchor constraintEqualToAnchor:control.leadingAnchor constant:-8].active = YES;
    }
    return row;
}

+ (instancetype)sliderRow:(NSString *)label icon:(NSImage *)icon
                    value:(double)value min:(double)min max:(double)max tag:(NSInteger)tag
                   target:(id)target action:(SEL)action
              accessories:(NSArray<NSButton *> *)accessories submenu:(NSMenu *)submenu {
    DDMenuRow *row = [[self alloc] initWithIcon:icon label:label submenu:submenu];
    [row.label.widthAnchor constraintEqualToConstant:kSliderLabelWidth].active = YES;

    NSTextField *percent = [NSTextField labelWithString:@""];
    percent.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    percent.textColor = NSColor.secondaryLabelColor;
    percent.alignment = NSTextAlignmentRight;
    [percent setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    DDRowSlider *slider = [DDRowSlider sliderWithValue:value minValue:min maxValue:max target:target action:action];
    slider.controlSize = NSControlSizeSmall;
    slider.tag = tag;
    slider.valueLabel = percent;
    [slider updateLabel];
    row.slider = slider;
    [row add:slider width:0];
    [row add:percent width:0];

    // Buttons sit against the right edge and the slider takes whatever is left.
    CGFloat edge = -kEdgeInset - (submenu ? kSubmenuArrowInset : 0);
    NSLayoutXAxisAnchor *right = row.trailingAnchor;
    for (NSButton *accessory in accessories.reverseObjectEnumerator) {
        [row add:accessory width:kAccessoryWidth];
        [accessory.trailingAnchor constraintEqualToAnchor:right
                                                 constant:right == row.trailingAnchor ? edge : -4].active = YES;
        right = accessory.leadingAnchor;
    }
    [NSLayoutConstraint activateConstraints:@[
        [slider.leadingAnchor constraintEqualToAnchor:row.label.trailingAnchor constant:8],
        [percent.leadingAnchor constraintEqualToAnchor:slider.trailingAnchor constant:8],
        [percent.widthAnchor constraintGreaterThanOrEqualToConstant:30],
        [percent.trailingAnchor constraintEqualToAnchor:right constant:accessories.count ? -7 : edge],
    ]];
    return row;
}

+ (instancetype)actionRow:(NSString *)label symbol:(NSString *)symbol accessory:(NSButton *)accessory
                  onClick:(void (^)(void))onClick {
    DDMenuRow *row = [[self alloc] initWithIcon:DDSymbol(symbol) label:label submenu:nil];
    row.onClick = onClick;
    [row add:accessory width:kAccessoryWidth];
    [accessory.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-kEdgeInset].active = YES;
    return row;
}

+ (instancetype)fieldRow:(NSString *)value placeholder:(NSString *)placeholder target:(id)target action:(SEL)action {
    DDMenuRow *row = [[self alloc] initWithHeight:kFieldRowHeight];
    NSTextField *field = [NSTextField textFieldWithString:value];
    field.placeholderString = placeholder;
    field.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    field.controlSize = NSControlSizeSmall;
    field.bezelStyle = NSTextFieldRoundedBezel;
    field.target = target;
    field.action = action;
    row.field = field;
    [row add:field width:0];
    [NSLayoutConstraint activateConstraints:@[
        [field.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:kEdgeInset],
        [field.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-kEdgeInset],
    ]];
    return row;
}

- (void)setIconTarget:(id)target action:(SEL)action tooltip:(NSString *)tooltip {
    NSButton *button = [NSButton buttonWithTitle:@"" target:target action:action];
    button.transparent = YES;
    button.toolTip = tooltip;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [button.centerXAnchor constraintEqualToAnchor:self.icon.centerXAnchor],
        [button.centerYAnchor constraintEqualToAnchor:self.icon.centerYAnchor],
        [button.widthAnchor constraintEqualToConstant:22],
        [button.heightAnchor constraintEqualToConstant:22],
    ]];
}

- (void)setIconResetsSliderTo:(double)value tooltip:(NSString *)tooltip {
    self.resetValue = value;
    [self setIconTarget:self action:@selector(resetSlider:) tooltip:tooltip];
}

- (void)resetSlider:(id)sender {
    (void)sender;
    self.slider.doubleValue = self.resetValue;
    [self.slider sendAction:self.slider.action to:self.slider.target];
}

- (NSMenuItem *)menuItem {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:self.label.stringValue ?: @"" action:nil keyEquivalent:@""];
    item.view = self;
    item.submenu = self.submenu;
    return item;
}

#pragma mark - Highlighting, for rows that act like an item

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (!self.onClick) return;
    for (NSTrackingArea *area in self.trackingAreas) [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
          owner:self userInfo:nil]];
}

- (void)setHovered:(BOOL)hovered {
    _hovered = hovered;
    self.label.textColor = hovered ? NSColor.selectedMenuItemTextColor : NSColor.labelColor;
    self.icon.contentTintColor = hovered ? NSColor.selectedMenuItemTextColor : nil;
    for (NSView *view in self.subviews)
        if ([view isKindOfClass:DDRowToggle.class]) [(DDRowToggle *)view setOnHighlight:hovered];
    self.needsDisplay = YES;
}

- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    self.hovered = YES;
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    self.hovered = NO;
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.onClick) self.hovered = NO;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!self.hovered) return;
    [NSColor.selectedContentBackgroundColor setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 5, 0) xRadius:8 yRadius:8] fill];
}

- (void)mouseUp:(NSEvent *)event {
    if (!self.onClick) {
        [super mouseUp:event];
        return;
    }
    DDAfterMenuCloses(self.enclosingMenuItem.menu, self.onClick);
}

@end

void DDFinishMenu(NSMenu *menu) {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
    // macOS 27 hides menu item images unless each item opts in.
    if (@available(macOS 27.0, *))
        for (NSMenuItem *item in menu.itemArray)
            if (item.image) item.preferredImageVisibility = NSMenuItemImageVisibilityVisible;
#endif
    CGFloat width = menu.size.width;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu) DDFinishMenu(item.submenu);
        if (![item.view isKindOfClass:DDMenuRow.class]) continue;
        [item.view setFrameSize:NSMakeSize(width, item.view.frame.size.height)];
        [item.view layoutSubtreeIfNeeded];
    }
}
