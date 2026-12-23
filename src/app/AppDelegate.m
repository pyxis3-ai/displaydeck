#import "AppDelegate.h"
#import "MenuGlyphs.h"
#import "MenuRows.h"
#import "DDSession.h"
#import "DDUtil.h"
#import "DisplayManager.h"
#import "Brightness.h"
#import "HiDPIInjector.h"
#import "WindowTransparency.h"
#import "WindowPiP.h"
#import "WindowManager.h"
#import "AXWindow.h"
#import "RemoteAccess.h"
#import "BrightnessBooster.h"
#import "ColorTemperature.h"
#import "Sharpen.h"
#import "Dithering.h"
#import "TextSmoothing.h"
#import "Caffeine.h"
#import <ServiceManagement/ServiceManagement.h>
#import <UserNotifications/UserNotifications.h>

static NSString *const kAutoManage        = @"AutoManageBuiltIn";
static NSString *const kShowNotifications = @"ShowNotifications";
static NSString *const kConfirmDisable    = @"ConfirmBeforeDisable";
static NSString *const kShowResolutions   = @"ShowResolutions";
static NSString *const kDisableDithering  = @"DisableDithering";
static NSString *const kDidSetupLogin     = @"DidSetupLoginItem";
static NSString *const kForcedHiDPI       = @"ForcedHiDPI";
static NSString *const kSnapShortcuts     = @"WindowSnapShortcuts";
static NSString *const kSnapDrag          = @"WindowSnapDrag";

static NSString *const kAutoManageNotifID = @"auto-manage";
static NSString *const kLargerSizesHint   = @"Larger sizes = more space, softer text";
static const CGFloat kModeTabs[] = { 112, 184 };

static NSString *sizeString(size_t width, size_t height) {
    return [NSString stringWithFormat:@"%zu \u00D7 %zu", width, height];
}

static NSAttributedString *columns(NSArray<NSString *> *values, BOOL bold) {
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    NSMutableArray<NSTextTab *> *tabs = [NSMutableArray array];
    for (size_t i = 0; i < sizeof kModeTabs / sizeof *kModeTabs; i++)
        [tabs addObject:[[NSTextTab alloc] initWithType:NSLeftTabStopType location:kModeTabs[i]]];
    style.tabStops = tabs;
    return [[NSAttributedString alloc] initWithString:[values componentsJoinedByString:@"\t"] attributes:@{
        NSFontAttributeName: bold ? [NSFont boldSystemFontOfSize:12] : [NSFont menuFontOfSize:13],
        NSParagraphStyleAttributeName: style,
    }];
}

// What a resolution item does when it is clicked.
@interface DDModeChoice : NSObject
@property (nonatomic) CGDirectDisplayID displayID;
@property (nonatomic, strong) DDDisplayMode *mode;
@end

@implementation DDModeChoice
@end

@interface AppDelegate () <UNUserNotificationCenterDelegate, NSMenuDelegate>
@property (nonatomic, strong) NSStatusItem *statusItem;
@property (nonatomic, strong) NSMenu *mainMenu;
@property (nonatomic) BOOL menuIsOpen;
@property (nonatomic, weak) NSSwitch *awakeSwitch;
@property (nonatomic, weak) NSMenu *remoteMenu;
@property (nonatomic, weak) NSTextField *relayField;
@property (nonatomic, strong) DisplayManager *displayManager;
@property (nonatomic) BOOL notificationAuthRequested;
@property (nonatomic) BOOL forceRestoreTried;
@property (nonatomic, strong) dispatch_source_t terminationSignal;
@end

@implementation AppDelegate

#pragma mark - Lifecycle

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{
        DDSharpenEnabledKey:      @YES,
        DDTransparencyEnabledKey: @YES,
        DDTransparencyBlurKey:    @YES,
        kShowNotifications:       @YES,
        kConfirmDisable:          @YES,
        kShowResolutions:         @YES,
        kSnapShortcuts:           @YES,
        kSnapDrag:                @YES,
    }];
    self.displayManager = DisplayManager.shared;
    UNUserNotificationCenter.currentNotificationCenter.delegate = self;
    [self quitCleanlyWhenTerminated];
    [self enableLoginItemOnFirstRun];
    [self setupStatusItem];

    __weak __typeof(self) weakSelf = self;
    WindowTransparency.shared.onChange = ^{ [weakSelf refreshOpenMenu]; };
    WindowTransparency.shared.onFailure = ^(NSString *message) {
        [weakSelf postNotification:@"Transparency" body:message];
    };
    [WindowTransparency.shared loadBackend];
    [WindowTransparency.shared startLiveUpdates];
    [Sharpen.shared reapply];
    [ColorTemperature.shared reapply];
    [WindowManager.shared setHotkeysEnabled:DDPreference(kSnapShortcuts)];
    [WindowManager.shared setDragSnapEnabled:DDPreference(kSnapDrag)];

    RemoteAccess.shared.onChange = ^{ [weakSelf refreshRemoteMenu]; };
    RemoteAccess.shared.onFailure = ^(NSString *message) {
        [weakSelf postNotification:@"Remote Access" body:message];
    };
    [RemoteAccess.shared restoreIfEnabled];
    [RemoteAccess.shared refreshPeers];

    [self.displayManager startMonitoringWithChangeHandler:^{ [weakSelf displaysChanged]; }];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(didWake:)
                                                           name:NSWorkspaceDidWakeNotification object:nil];
    [self settleDisplays];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [ColorTemperature.shared restoreAll];
    [WindowPiP.shared restoreAll];
    [WindowTransparency.shared restoreWindowsForQuit];
    if (DDPreference(kDisableDithering)) [Dithering setDisabled:NO];
    [RemoteAccess.shared shutdown];
    [self.displayManager stopAnyForcedHiDPI];
}

// `kill` and a Homebrew upgrade send SIGTERM, which by default would leave
// other apps' windows and the panel the way DisplayDeck changed them.
- (void)quitCleanlyWhenTerminated {
    signal(SIGTERM, SIG_IGN);
    self.terminationSignal = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.terminationSignal, ^{ [NSApp terminate:nil]; });
    dispatch_resume(self.terminationSignal);
}

- (void)didWake:(NSNotification *)notification {
    (void)notification;
    // A monitor unplugged during sleep is only noticed a moment after waking.
    [self.displayManager scheduleChangeNotificationAfter:2];
}

- (void)displaysChanged {
    [self.displayManager pruneStaleVirtualDisplays];
    [self.displayManager realignForcedDisplay];
    [Brightness.shared invalidateServiceCache];
    [BrightnessBooster.shared reapply];
    [ColorTemperature.shared reapply];
    [self settleDisplays];
    [self refreshOpenMenu];
}

- (void)settleDisplays {
    if (DDPreference(kDisableDithering)) [Dithering setDisabled:YES];
    [self disableBuiltInIfWanted];
    __weak __typeof(self) weakSelf = self;
    [self.displayManager recoverBuiltInWithCompletion:^(BOOL recovered) {
        if (recovered)
            [weakSelf postNotification:@"Built-in Display Re-enabled" body:@"No external monitor detected."
                            identifier:kAutoManageNotifID];
        else
            [weakSelf postNotification:@"Built-in Display Is Still Off"
                                  body:@"macOS did not turn it back on. Close and open the lid, or log out and back in."
                            identifier:kAutoManageNotifID];
    }];
    [self restoreForcedHiDPIIfNeeded];
}

- (void)enableLoginItemOnFirstRun {
    if (DDPreference(kDidSetupLogin)) return;
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kDidSetupLogin];
    [self setLoginItemEnabled:YES];
}

- (void)setLoginItemEnabled:(BOOL)enabled {
    SMAppService *service = SMAppService.mainAppService;
    if (enabled == (service.status == SMAppServiceStatusEnabled)) return;
    NSError *error = nil;
    if (!(enabled ? [service registerAndReturnError:&error] : [service unregisterAndReturnError:&error]))
        DDLog(@"could not change Launch at Login: %@", error);
}

#pragma mark - Telling and asking the user

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    (void)center; (void)notification;
    completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound);
}

- (void)postNotification:(NSString *)title body:(NSString *)body {
    [self postNotification:title body:body identifier:NSUUID.UUID.UUIDString];
}

- (void)postNotification:(NSString *)title body:(NSString *)body identifier:(NSString *)identifier {
    if (!DDPreference(kShowNotifications)) return;

    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = title;
    content.body  = body;
    content.sound = UNNotificationSound.defaultSound;
    UNNotificationRequest *request =
        [UNNotificationRequest requestWithIdentifier:identifier content:content trigger:nil];
    UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
    if (self.notificationAuthRequested) {
        [center addNotificationRequest:request withCompletionHandler:nil];
        return;
    }
    self.notificationAuthRequested = YES;
    [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                          completionHandler:^(BOOL granted, NSError *error) {
        if (error) DDLog(@"notifications are not available: %@", error);
        if (granted) [center addNotificationRequest:request withCompletionHandler:nil];
    }];
}

- (BOOL)ask:(NSString *)question info:(NSString *)info style:(NSAlertStyle)style
     action:(NSString *)action cancel:(NSString *)cancel {
    [NSApp activate];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = question;
    alert.informativeText = info;
    alert.alertStyle = style;
    [alert addButtonWithTitle:action];
    [alert addButtonWithTitle:cancel];
    return [alert runModal] == NSAlertFirstButtonReturn;
}

- (void)logOut {
    NSError *error = nil;
    if (DDLogOut(&error)) return;
    DDLog(@"could not log out: %@", error);
    [self postNotification:@"Could Not Log Out" body:error.localizedDescription];
}

- (void)offerRestartWithMessage:(NSString *)message {
    if (![self ask:message info:@"The change applies only after a restart. Would you like to restart now?"
             style:NSAlertStyleInformational action:@"Restart Now" cancel:@"Later"]) return;
    NSError *error = nil;
    if (DDRestart(&error)) return;
    DDLog(@"could not restart: %@", error);
    [self postNotification:@"Could Not Restart" body:error.localizedDescription];
}

#pragma mark - Status item and menu

- (void)setupStatusItem {
    self.statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    NSStatusBarButton *button = self.statusItem.button;
    button.toolTip = @"DisplayDeck - click to keep awake, right-click for the menu";
    button.imageScaling = NSImageScaleProportionallyDown;
    button.target = self;
    button.action = @selector(statusItemClicked:);
    [button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];

    self.mainMenu = [self makeMenu];
    // Wide enough that every slider keeps a usable length.
    self.mainMenu.minimumWidth = 320;
    self.mainMenu.delegate = self;

    __weak __typeof(self) weakSelf = self;
    Caffeine.shared.onChange = ^{
        [weakSelf updateStatusIcon];
        weakSelf.awakeSwitch.state = Caffeine.shared.active ? NSControlStateValueOn : NSControlStateValueOff;
    };
    [self updateStatusIcon];
}

- (void)updateStatusIcon {
    NSImage *icon = [NSImage imageWithSystemSymbolName:Caffeine.shared.active ? @"mug.fill" : @"mug"
                              accessibilityDescription:@"DisplayDeck"];
    icon.template = YES;
    CGFloat height = MAX(15, MIN(18, round(NSStatusBar.systemStatusBar.thickness * 0.58)));
    icon.size = NSMakeSize(round(icon.size.width * height / icon.size.height), height);
    self.statusItem.button.image = icon;
}

- (void)statusItemClicked:(id)sender {
    (void)sender;
    NSEvent *event = NSApp.currentEvent;
    if (event.type != NSEventTypeRightMouseUp && !(event.modifierFlags & NSEventModifierFlagControl)) {
        [Caffeine.shared toggle];
        return;
    }
    // Let the status item open it, so it lands wherever macOS puts
    // menu-bar menus and the icon highlights like every other one.
    self.statusItem.menu = self.mainMenu;
    [self.statusItem.button performClick:nil];
    self.statusItem.menu = nil;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu == self.mainMenu) [self fillMainMenu];
    else                       [self fillSettingsMenu:menu];
}

- (void)menuWillOpen:(NSMenu *)menu {
    if (menu != self.mainMenu) return;
    self.menuIsOpen = YES;
    [RemoteAccess.shared refreshPeers];
}

- (void)menuDidClose:(NSMenu *)menu {
    if (menu == self.mainMenu) self.menuIsOpen = NO;
}

- (void)refreshOpenMenu {
    if (self.menuIsOpen && !self.relayField.currentEditor) [self fillMainMenu];
}

- (NSMenu *)makeMenu {
    NSMenu *menu = [[NSMenu alloc] init];
    menu.autoenablesItems = NO;
    return menu;
}

- (NSMenuItem *)itemWithTitle:(NSString *)title image:(NSImage *)image action:(SEL)action object:(id)object {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    item.image = image;
    item.representedObject = object;
    return item;
}

- (NSMenuItem *)itemWithTitle:(NSString *)title symbol:(NSString *)symbol submenu:(NSMenu *)submenu {
    NSMenuItem *item = [self itemWithTitle:title image:DDSymbol(symbol) action:nil object:nil];
    item.submenu = submenu;
    return item;
}

- (NSMenuItem *)infoItem:(NSString *)title image:(NSImage *)image {
    NSMenuItem *item = [self itemWithTitle:title image:image action:nil object:nil];
    item.enabled = NO;
    return item;
}

- (NSMenuItem *)prefItem:(NSString *)title key:(NSString *)key image:(NSImage *)image {
    NSMenuItem *item = [self itemWithTitle:title image:image action:@selector(prefItemClicked:) object:key];
    item.state = DDPreference(key) ? NSControlStateValueOn : NSControlStateValueOff;
    return item;
}

- (DDRowToggle *)prefToggle:(NSString *)key symbol:(NSString *)symbol onSymbol:(NSString *)onSymbol
                    tooltip:(NSString *)tooltip {
    DDRowToggle *toggle = [DDRowToggle toggleWithSymbol:symbol onSymbol:onSymbol on:DDPreference(key) tag:0 target:self
                                                 action:@selector(prefToggleClicked:) tooltip:tooltip];
    toggle.identifier = key;
    return toggle;
}

- (void)prefItemClicked:(NSMenuItem *)sender {
    [self setPref:sender.representedObject to:!DDPreference(sender.representedObject)];
}

- (void)prefToggleClicked:(DDRowToggle *)sender {
    [self setPref:sender.identifier to:sender.on];
}

- (void)setPref:(NSString *)key to:(BOOL)value {
    [NSUserDefaults.standardUserDefaults setBool:value forKey:key];
    if ([@[DDSharpenEnabledKey, DDSharpenAutomaticKey, DDSharpenShaderKey, DDSharpenShaderOnBatteryKey] containsObject:key])
        [Sharpen.shared reapply];
    if ([@[DDTransparencyEnabledKey, DDTransparencyBlurKey] containsObject:key])
        [WindowTransparency.shared preferencesChanged];
    if ([key isEqual:kAutoManage])       [self disableBuiltInIfWanted];
    if ([key isEqual:kDisableDithering]) [Dithering setDisabled:value];
    if ([key isEqual:kSnapDrag])         [WindowManager.shared setDragSnapEnabled:value];
    if ([key isEqual:kSnapShortcuts])    [WindowManager.shared setHotkeysEnabled:value];
    // These change what other rows show.
    if ([@[DDSharpenEnabledKey, DDSharpenAutomaticKey] containsObject:key]) [self refreshOpenMenu];
}

- (void)fillMainMenu {
    NSMenu *menu = self.mainMenu;
    [menu removeAllItems];

    [menu addItem:[self keepAwakeItem]];
    for (DDDisplayInfo *display in [self.displayManager allDisplays]) [self addDisplay:display toMenu:menu];

    [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Window"]];
    [self addWindowItemsToMenu:menu];
    [menu addItem:[self remoteItem]];

    [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Transparency"]];
    [self addTransparencyToMenu:menu];

    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItem:[self textSmoothingItem]];
    NSMenu *settings = [self makeMenu];
    settings.delegate = self;
    [menu addItem:[self itemWithTitle:@"Settings" symbol:@"gearshape" submenu:settings]];

    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quit = [self itemWithTitle:@"Quit" image:DDSymbol(@"power") action:@selector(terminate:) object:nil];
    quit.target = NSApp;
    quit.keyEquivalent = @"q";
    [menu addItem:quit];
    DDFinishMenu(menu);
}

- (void)fillSettingsMenu:(NSMenu *)menu {
    [menu removeAllItems];
    [menu addItem:[self prefItem:@"Show Notifications" key:kShowNotifications image:DDSymbol(@"bell")]];
    [menu addItem:[self prefItem:@"Confirm Before Disabling a Display" key:kConfirmDisable
                           image:DDSymbol(@"exclamationmark.shield")]];
    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *login = [self itemWithTitle:@"Launch at Login" image:DDSymbol(@"arrow.up.forward.app")
                                     action:@selector(toggleLoginItem:) object:nil];
    login.state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled
        ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:login];

    [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Help & Support"]];
    NSString *issues = @"https://github.com/pyxis3-ai/displaydeck/issues/new";
    [menu addItem:[self itemWithTitle:@"Support DisplayDeck…" image:DDSymbol(@"heart") action:@selector(openLink:)
                               object:@"https://donate.stripe.com/3cI6oI7Gh1PG0eV8MJ5kk00"]];
    [menu addItem:[self itemWithTitle:@"Report a Bug…" image:DDSymbol(@"ladybug") action:@selector(openLink:)
                               object:[issues stringByAppendingString:@"?labels=bug&title=Bug%3A+"]]];
    [menu addItem:[self itemWithTitle:@"Request a Feature…" image:DDSymbol(@"lightbulb") action:@selector(openLink:)
                               object:[issues stringByAppendingString:@"?labels=enhancement&title=Feature%3A+"]]];
    DDFinishMenu(menu);
}

- (void)openLink:(NSMenuItem *)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:sender.representedObject]];
}

- (void)toggleLoginItem:(NSMenuItem *)sender {
    (void)sender;
    SMAppService *service = SMAppService.mainAppService;
    [self setLoginItemEnabled:service.status != SMAppServiceStatusEnabled];
    if (service.status == SMAppServiceStatusRequiresApproval) [SMAppService openSystemSettingsLoginItems];
}

#pragma mark - Keep awake

- (NSMenuItem *)keepAwakeItem {
    Caffeine *caffeine = Caffeine.shared;
    NSMenu *menu = [self makeMenu];
    if (caffeine.expiry) {
        NSString *time = [NSDateFormatter localizedStringFromDate:caffeine.expiry
            dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle];
        [menu addItem:[self infoItem:[@"Awake until " stringByAppendingString:time] image:nil]];
    }
    [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Keep Awake For"]];
    for (NSArray *duration in @[@[@"15 minutes", @900], @[@"30 minutes", @1800], @[@"1 hour", @3600],
                                @[@"2 hours", @7200], @[@"5 hours", @18000]])
        [menu addItem:[self itemWithTitle:duration[0] image:DDSymbol(@"timer")
                                   action:@selector(keepAwakeFor:) object:duration[1]]];
    DDMenuRow *row = [DDMenuRow switchRow:@"Keep Awake" symbol:@"mug" on:caffeine.active target:caffeine
                                   action:@selector(toggle) submenu:menu accessory:nil];
    self.awakeSwitch = row.switchControl;
    return [row menuItem];
}

- (void)keepAwakeFor:(NSMenuItem *)sender {
    [Caffeine.shared activateForDuration:[sender.representedObject doubleValue]];
}

#pragma mark - Displays

- (void)addDisplay:(DDDisplayInfo *)display toMenu:(NSMenu *)menu {
    BOOL forced = [self.displayManager isHiDPIForcedForDisplay:display.displayID];
    NSString *suffix = forced            ? @"  \u00B7  HiDPI forced"
                     : !display.isActive ? @"  \u00B7  off"
                     : display.isHiDPI   ? @"  \u00B7  HiDPI" : @"";
    [menu addItem:[NSMenuItem sectionHeaderWithTitle:[display.name stringByAppendingString:suffix]]];

    if (!display.isActive) {
        if (display.logicalWidth > 0) {
            NSMutableString *line = [sizeString(display.logicalWidth, display.logicalHeight) mutableCopy];
            if (display.isHiDPI) [line appendString:@"  HiDPI"];
            if (display.refreshRate > 0) [line appendFormat:@" %.0fHz", display.refreshRate];
            [menu addItem:[self infoItem:line image:DDSymbol(@"display")]];
        }
        [menu addItem:[self itemWithTitle:@"Enable Display" image:DDSymbol(@"power")
                                   action:@selector(enableDisplay:) object:display]];
        return;
    }

    [self addAdjustmentsForDisplay:display toMenu:menu];
    if (forced) {
        DDDisplayMode *target = [self.displayManager forcedTargetForDisplay:display.displayID];
        [menu addItem:[self resolutionItemShowing:sizeString(target.logicalWidth, target.logicalHeight)
                                          submenu:[self forcedModesMenuForDisplay:display.displayID current:target]]];
        return;
    }
    [menu addItem:[self resolutionItemShowing:sizeString(display.logicalWidth, display.logicalHeight)
                                      submenu:[self modesMenuForDisplay:display.displayID]]];
    if (!display.isBuiltIn) {
        [menu addItem:[self itemWithTitle:@"Disable Display" image:DDSymbol(@"power")
                                   action:@selector(disableDisplayClicked:) object:display]];
        return;
    }
    // One row for both: click it to turn the display off now, or use its
    // button to have that happen whenever an external display connects.
    DDRowToggle *automatic = [self prefToggle:kAutoManage symbol:@"a.circle" onSymbol:@"a.circle.fill"
                                      tooltip:@"Turn off automatically when an external display connects"];
    __weak __typeof(self) weakSelf = self;
    [menu addItem:[[DDMenuRow actionRow:@"Disable Display" symbol:@"power" accessory:automatic onClick:^{
        [weakSelf disableDisplay:display];
    }] menuItem]];
}

- (void)addAdjustmentsForDisplay:(DDDisplayInfo *)display toMenu:(NSMenu *)menu {
    CGDirectDisplayID displayID = display.displayID;
    if ([Brightness.shared supportsBrightness:displayID]) {
        int percent = [Brightness.shared brightnessPercentForDisplay:displayID];
        double boost = [BrightnessBooster.shared boostForDisplay:displayID];
        double most = [BrightnessBooster.shared maxBoostForDisplay:displayID];
        NSArray<DDRowToggle *> *automatic = ![Brightness.shared supportsAutoBrightness:displayID] ? @[] : @[
            [DDRowToggle toggleWithSymbol:@"a.circle" onSymbol:@"a.circle.fill"
                                       on:[Brightness.shared autoBrightnessEnabled:displayID] tag:displayID
                                   target:self action:@selector(toggleAutoBrightness:) tooltip:@"Auto-brightness"]];
        [menu addItem:[[DDMenuRow sliderRow:@"Brightness" icon:DDSymbol(@"sun.max")
            value:boost > 1.0 ? boost : percent < 0 ? 1.0 : percent / 100.0 min:0.1 max:most tag:displayID
            target:self action:@selector(brightnessSliderChanged:) accessories:automatic submenu:nil] menuItem]];
    }

    DDMenuRow *warmth = [DDMenuRow sliderRow:@"Warmth" icon:DDSymbol(@"thermometer.sun")
        value:[ColorTemperature.shared warmthForDisplay:displayID] min:0 max:1 tag:displayID
        target:self action:@selector(warmthSliderChanged:) accessories:@[
            [DDRowToggle toggleWithSymbol:@"moon" onSymbol:@"moon.fill" on:ColorTemperature.shared.autoEnabled tag:0
                                   target:self action:@selector(toggleAutoWarmth:) tooltip:@"Auto-warm at night"]]
        submenu:nil];
    [warmth setIconResetsSliderTo:0 tooltip:@"Click to reset Warmth"];
    [menu addItem:[warmth menuItem]];

    DDMenuRow *contrast = [DDMenuRow sliderRow:@"Contrast" icon:DDSymbol(@"circle.righthalf.filled")
        value:[ColorTemperature.shared contrastForDisplay:displayID] min:0 max:1 tag:displayID
        target:self action:@selector(contrastSliderChanged:)
        accessories:display.isBuiltIn && [Dithering isAvailable] ? @[
            [self prefToggle:kDisableDithering symbol:@"circle.dotted" onSymbol:@"circle.dotted.circle.fill"
                     tooltip:@"Disable panel dithering (keeps every pixel still)"]] : @[]
        submenu:nil];
    [contrast setIconResetsSliderTo:0 tooltip:@"Click to reset Contrast"];
    [menu addItem:[contrast menuItem]];

    // Mirrored displays show one screen, which is sharpened as a whole.
    if ([self.displayManager mirrorsAnotherPanel:displayID]) return;
    BOOL sharpenOn = DDPreference(DDSharpenEnabledKey);
    DDMenuRow *sharpen = [DDMenuRow sliderRow:@"Sharpen" icon:DDSymbol(sharpenOn ? @"diamond.fill" : @"diamond")
        value:[Sharpen.shared amountForDisplay:displayID] min:0 max:1 tag:displayID
        target:self action:@selector(sharpenSliderChanged:) accessories:@[
            [self prefToggle:DDSharpenAutomaticKey symbol:@"a.circle" onSymbol:@"a.circle.fill"
                     tooltip:@"Auto-sharpen for the current resolution"],
            [self prefToggle:DDSharpenShaderKey symbol:@"camera.filters" onSymbol:@"camera.filters"
                     tooltip:@"Shader mode (captures the screen)"]]
        submenu:[self sharpenMenu]];
    [sharpen setIconTarget:self action:@selector(toggleSharpen:)
                   tooltip:sharpenOn ? @"Click to turn Sharpen off" : @"Click to turn Sharpen on"];
    [menu addItem:[sharpen menuItem]];
}

- (NSMenu *)sharpenMenu {
    NSMenu *menu = [self makeMenu];
    [menu addItem:[self prefItem:@"Sharpen Enabled" key:DDSharpenEnabledKey image:DDSymbol(@"diamond")]];
    [menu addItem:[self prefItem:@"Keep Shader Mode on Battery" key:DDSharpenShaderOnBatteryKey
                           image:DDSymbol(@"battery.75percent")]];
    [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Edge Width"]];
    [self addLevels:@[@"Fine", @"Medium", @"Wide"] current:Sharpen.shared.radius
             action:@selector(setSharpenRadius:) toMenu:menu];
    return menu;
}

// Items tagged from 1, with the current one ticked.
- (void)addLevels:(NSArray<NSString *> *)titles current:(NSInteger)current action:(SEL)action toMenu:(NSMenu *)menu {
    for (NSString *title in titles) {
        NSMenuItem *item = [self itemWithTitle:title image:nil action:action object:nil];
        item.tag = (NSInteger)[titles indexOfObject:title] + 1;
        item.state = item.tag == current ? NSControlStateValueOn : NSControlStateValueOff;
        [menu addItem:item];
    }
}

- (void)brightnessSliderChanged:(NSSlider *)sender {
    if (fabs(sender.doubleValue - 1.0) < 0.04) sender.doubleValue = 1.0;
    double value = sender.doubleValue;
    CGDirectDisplayID displayID = (CGDirectDisplayID)sender.tag;
    [Brightness.shared setBrightnessPercent:(uint8_t)lround(MIN(value, 1.0) * 100) forDisplay:displayID];
    [BrightnessBooster.shared setBoost:(float)MAX(value, 1.0) forDisplay:displayID];
}

- (void)toggleAutoBrightness:(DDRowToggle *)sender {
    [Brightness.shared setAutoBrightness:sender.on forDisplay:(CGDirectDisplayID)sender.tag];
}

- (void)warmthSliderChanged:(NSSlider *)sender {
    [ColorTemperature.shared setWarmth:sender.floatValue forDisplay:(CGDirectDisplayID)sender.tag];
}

- (void)toggleAutoWarmth:(DDRowToggle *)sender {
    ColorTemperature.shared.autoEnabled = sender.on;
}

- (void)contrastSliderChanged:(NSSlider *)sender {
    [ColorTemperature.shared setContrast:sender.floatValue forDisplay:(CGDirectDisplayID)sender.tag];
}

- (void)sharpenSliderChanged:(NSSlider *)sender {
    [Sharpen.shared setAmount:sender.floatValue forDisplay:(CGDirectDisplayID)sender.tag];
}

- (void)setSharpenRadius:(NSMenuItem *)sender {
    Sharpen.shared.radius = sender.tag;
}

- (void)toggleSharpen:(id)sender {
    (void)sender;
    [self setPref:DDSharpenEnabledKey to:!DDPreference(DDSharpenEnabledKey)];
}

- (void)disableBuiltInIfWanted {
    if (!DDPreference(kAutoManage) || ![self.displayManager hasAwakeExternalDisplay]) return;
    DDDisplayInfo *builtIn = [self.displayManager builtInDisplay];
    if (!builtIn.isActive || [self.displayManager isHiDPIForcedForDisplay:builtIn.displayID]) return;
    if ([self.displayManager disableDisplay:builtIn.displayID error:NULL])
        [self postNotification:@"Built-in Display Disabled" body:@"External monitor detected."
                    identifier:kAutoManageNotifID];
}

- (void)disableDisplayClicked:(NSMenuItem *)sender {
    [self disableDisplay:sender.representedObject];
}

- (void)disableDisplay:(DDDisplayInfo *)display {
    BOOL anotherIsOn = NO;
    for (DDDisplayInfo *d in [self.displayManager allDisplays])
        anotherIsOn |= d.displayID != display.displayID && d.isActive && !CGDisplayIsAsleep(d.displayID);
    if (!anotherIsOn) {
        [self postNotification:@"Cannot Disable" body:@"Refusing to disable the only active display."];
        return;
    }

    BOOL strandRisk = display.isBuiltIn && [self.displayManager hasAwakeExternalDisplay];
    if (strandRisk || DDPreference(kConfirmDisable)) {
        NSString *info = strandRisk
            ? @"While an external display is connected, macOS can only re-enable the built-in after you log out and back in - there is no in-app way to undo it."
            : @"You can re-enable it from this menu.";
        if (![self ask:[NSString stringWithFormat:@"Disable “%@”?", display.name] info:info
                 style:NSAlertStyleWarning action:@"Disable" cancel:@"Cancel"]) return;
    }

    NSError *error = nil;
    if ([self.displayManager disableDisplay:display.displayID error:&error])
        [self postNotification:@"Display Disabled"
                          body:[NSString stringWithFormat:@"%@ has been disabled.", display.name]];
    else
        [self postNotification:@"Disable Failed" body:error.localizedDescription];
}

- (void)enableDisplay:(NSMenuItem *)sender {
    DDDisplayInfo *display = sender.representedObject;
    if ([self.displayManager enableDisplay:display.displayID]) {
        [self postNotification:@"Display Enabled"
                          body:[NSString stringWithFormat:@"%@ has been enabled.", display.name]];
        return;
    }
    if ([self ask:[NSString stringWithFormat:@"Couldn’t re-enable “%@”", display.name]
             info:@"macOS can only re-enable a display that was turned off while another display is connected by restarting your login session. Click “Log Out…” to do that now and restore it. You’ll be prompted to save any open work first."
            style:NSAlertStyleWarning action:@"Log Out…" cancel:@"Cancel"]) [self logOut];
}

#pragma mark - Resolutions

- (NSMenuItem *)resolutionItemShowing:(NSString *)size submenu:(NSMenu *)submenu {
    return [self itemWithTitle:[@"Resolution   " stringByAppendingString:size]
                        symbol:@"rectangle.on.rectangle" submenu:submenu];
}

- (void)addModeHeader:(NSArray<NSString *> *)titles toMenu:(NSMenu *)menu {
    NSMenuItem *header = [self infoItem:@"" image:nil];
    header.attributedTitle = columns(titles, YES);
    [menu addItem:header];
    [menu addItem:[NSMenuItem separatorItem]];
}

- (NSMenuItem *)itemForMode:(DDDisplayMode *)mode onDisplay:(CGDirectDisplayID)displayID type:(NSString *)type
                       best:(BOOL)best current:(BOOL)current action:(SEL)action {
    NSString *rate = mode.refreshRate > 0 ? [NSString stringWithFormat:@"%.0fHz", mode.refreshRate] : @"-";
    if (best) rate = [rate stringByAppendingString:@"  ★"];
    NSString *size = sizeString(mode.logicalWidth, mode.logicalHeight);
    DDModeChoice *choice = [[DDModeChoice alloc] init];
    choice.displayID = displayID;
    choice.mode = mode;
    NSMenuItem *item = [self itemWithTitle:@"" image:nil action:action object:choice];
    item.attributedTitle = columns(type ? @[size, type, rate] : @[size, rate], current);
    item.enabled = !current;
    item.state = current ? NSControlStateValueOn : NSControlStateValueOff;
    return item;
}

- (NSMenu *)forcedModesMenuForDisplay:(CGDirectDisplayID)displayID current:(DDDisplayMode *)current {
    NSMenu *menu = [self makeMenu];
    [self addModeHeader:@[@"Looks Like", @"Rate"] toMenu:menu];

    // While forced, the panel reports the forced size as one of its own, which
    // drops it from the options; put it back so the current size shows ticked.
    NSMutableArray<DDDisplayMode *> *modes = [NSMutableArray array];
    BOOL listed = NO;
    for (DDDisplayMode *mode in [self.displayManager forceHiDPIOptionsForDisplay:displayID]) {
        BOOL same = mode.logicalWidth == current.logicalWidth && mode.logicalHeight == current.logicalHeight;
        if (!listed && (same || mode.logicalWidth < current.logicalWidth)) {
            [modes addObject:current];
            listed = YES;
        }
        if (!same) [modes addObject:mode];
    }
    if (!listed) [modes addObject:current];

    size_t panelWidth = (size_t)[self.displayManager unnotchedPanelPixelsForDisplay:displayID].width;
    BOOL hasExact = NO;
    for (DDDisplayMode *mode in modes) {
        // Two rendered pixels per panel pixel: the mirror needs no resampling.
        BOOL exact = mode.logicalWidth * 2 == panelWidth;
        hasExact |= exact;
        [menu addItem:[self itemForMode:mode onDisplay:displayID type:nil best:exact current:mode == current
                                 action:@selector(forceHiDPIClicked:)]];
    }
    [menu addItem:[NSMenuItem separatorItem]];
    if (hasExact) [menu addItem:[self infoItem:@"★ = pixel-exact (crispest)" image:nil]];
    [menu addItem:[self infoItem:kLargerSizesHint image:nil]];
    [menu addItem:[self infoItem:@"Comes back after a restart or reconnect" image:nil]];
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItem:[self itemWithTitle:@"Stop Forced HiDPI" image:DDSymbol(@"arrow.uturn.backward")
                               action:@selector(stopForcedHiDPI:) object:@(displayID)]];
    return menu;
}

- (NSMenu *)modesMenuForDisplay:(CGDirectDisplayID)displayID {
    NSMenu *menu = [self makeMenu];
    [self addModeHeader:@[@"Looks Like", @"Type", @"Rate"] toMenu:menu];

    NSArray<DDDisplayMode *> *modes = [self listedModesForDisplay:displayID];
    CGSize native = [self.displayManager nativePanelPixelsForDisplay:displayID];
    DDDisplayMode *nativeMode = nil;
    for (DDDisplayMode *mode in modes) {
        if (mode.pixelWidth != (size_t)native.width || mode.pixelHeight != (size_t)native.height) continue;
        if (!nativeMode || (mode.isHiDPI && !nativeMode.isHiDPI)) nativeMode = mode;
    }
    for (DDDisplayMode *mode in modes)
        [menu addItem:[self itemForMode:mode onDisplay:displayID type:mode.isHiDPI ? @"HiDPI" : @"Standard"
                                   best:mode == nativeMode current:mode.isCurrent action:@selector(switchMode:)]];

    // Sizes the panel does not offer itself, reached by forcing HiDPI through a
    // virtual display. Same list, so there is one place to pick a size.
    NSArray<DDDisplayMode *> *forced = [self.displayManager forceHiDPIOptionsForDisplay:displayID];
    if (forced.count) [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Force HiDPI"]];
    for (DDDisplayMode *mode in forced)
        [menu addItem:[self itemForMode:mode onDisplay:displayID type:@"Forced" best:NO current:NO
                                 action:@selector(forceHiDPIClicked:)]];

    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItem:[self infoItem:@"★ = panel-native (crispest)" image:nil]];
    [menu addItem:[self infoItem:kLargerSizesHint image:nil]];
    if (forced.count) [menu addItem:[self infoItem:@"Forced sizes come back after a restart" image:nil]];
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItem:[self prefItem:@"Show Non-HiDPI Resolutions" key:kShowResolutions image:DDSymbol(@"eye")]];
    BOOL installed = [HiDPIInjector isInstalledForDisplay:displayID];
    [menu addItem:[self itemWithTitle:installed ? @"Remove Extra HiDPI Resolutions…" : @"Install Extra HiDPI Resolutions…"
                                image:DDSymbol(@"sparkles")
                               action:installed ? @selector(removeExtraResolutions:) : @selector(installExtraResolutions:)
                               object:@(displayID)]];
    return menu;
}

// One mode per size: the current one, or else the fastest and sharpest.
- (NSArray<DDDisplayMode *> *)listedModesForDisplay:(CGDirectDisplayID)displayID {
    NSMutableArray<DDDisplayMode *> *listed = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *positions = [NSMutableDictionary dictionary];
    for (DDDisplayMode *mode in [self.displayManager modesForDisplay:displayID]) {
        if (!mode.isCurrent && ((!mode.isHiDPI && !DDPreference(kShowResolutions)) || mode.logicalWidth < 1024)) continue;
        NSString *key = [NSString stringWithFormat:@"%zux%zu_%d", mode.logicalWidth, mode.logicalHeight, mode.isHiDPI];
        NSNumber *position = positions[key];
        if (!position) {
            positions[key] = @(listed.count);
            [listed addObject:mode];
            continue;
        }
        DDDisplayMode *other = listed[position.unsignedIntegerValue];
        BOOL better = mode.refreshRate > other.refreshRate ||
                      (mode.refreshRate == other.refreshRate && mode.pixelWidth > other.pixelWidth);
        if (mode.isCurrent || (better && !other.isCurrent)) listed[position.unsignedIntegerValue] = mode;
    }
    return listed;
}

- (void)switchMode:(NSMenuItem *)sender {
    DDModeChoice *choice = sender.representedObject;
    DDDisplayMode *mode = choice.mode;
    NSError *error = nil;
    if (![self.displayManager setMode:mode forDisplay:choice.displayID error:&error]) {
        [self postNotification:@"Resolution Change Failed" body:error.localizedDescription];
        return;
    }
    NSMutableString *body = [sizeString(mode.logicalWidth, mode.logicalHeight) mutableCopy];
    [body appendString:mode.isHiDPI ? @" HiDPI" : @" Standard"];
    if (mode.refreshRate > 0) [body appendFormat:@" %.0fHz", mode.refreshRate];
    [self postNotification:@"Resolution Changed" body:body];
}

- (void)forceHiDPIClicked:(NSMenuItem *)sender {
    DDModeChoice *choice = sender.representedObject;
    // Changing size while forced: let go of the current one first.
    if ([self.displayManager isHiDPIForcedForDisplay:choice.displayID])
        [self.displayManager stopForcedHiDPIForDisplay:choice.displayID error:NULL];
    if (![self forceHiDPIOnDisplay:choice.displayID mode:choice.mode]) return;

    DDDisplayMode *mode = choice.mode;
    [NSUserDefaults.standardUserDefaults setObject:@{
        @"vendor": @(CGDisplayVendorNumber(choice.displayID)), @"model": @(CGDisplayModelNumber(choice.displayID)),
        @"width": @(mode.logicalWidth), @"height": @(mode.logicalHeight) } forKey:kForcedHiDPI];
    [self postNotification:@"HiDPI Forced" body:[NSString stringWithFormat:@"HiDPI enabled for %@ at %@.",
        [self.displayManager nameForDisplayID:choice.displayID], sizeString(mode.logicalWidth, mode.logicalHeight)]];
}

- (BOOL)forceHiDPIOnDisplay:(CGDirectDisplayID)displayID mode:(DDDisplayMode *)mode {
    self.forceRestoreTried = YES;
    NSError *error = nil;
    if ([self.displayManager forceHiDPIForDisplay:displayID atMode:mode error:&error]) return YES;
    DDLog(@"could not force HiDPI on display 0x%X: %@", displayID, error.localizedDescription);
    [self postNotification:@"Force HiDPI Failed" body:error.localizedDescription];
    return NO;
}

// The forced size is remembered per monitor model and put back at launch and
// when that monitor reconnects, until the user stops it.
- (void)restoreForcedHiDPIIfNeeded {
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:kForcedHiDPI];
    if (!saved) return;
    DDDisplayInfo *match = nil;
    for (DDDisplayInfo *display in [self.displayManager allDisplays]) {
        if ([self.displayManager isHiDPIForcedForDisplay:display.displayID]) return;
        if (display.isActive && CGDisplayVendorNumber(display.displayID) == [saved[@"vendor"] unsignedIntValue] &&
            CGDisplayModelNumber(display.displayID) == [saved[@"model"] unsignedIntValue]) match = display;
    }
    if (!match) self.forceRestoreTried = NO;
    if (!match || self.forceRestoreTried) return;

    for (DDDisplayMode *mode in [self.displayManager forceHiDPIOptionsForDisplay:match.displayID]) {
        if (mode.logicalWidth != [saved[@"width"] unsignedLongValue] ||
            mode.logicalHeight != [saved[@"height"] unsignedLongValue]) continue;
        [self forceHiDPIOnDisplay:match.displayID mode:mode];
        return;
    }
}

- (void)stopForcedHiDPI:(NSMenuItem *)sender {
    CGDirectDisplayID displayID = [sender.representedObject unsignedIntValue];
    NSString *name = [self.displayManager nameForDisplayID:displayID];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kForcedHiDPI];
    NSError *error = nil;
    if ([self.displayManager stopForcedHiDPIForDisplay:displayID error:&error])
        [self postNotification:@"HiDPI Stopped"
                          body:[NSString stringWithFormat:@"Restored native rendering for %@.", name]];
    else
        [self postNotification:@"Stop Forced HiDPI Failed" body:error.localizedDescription];
}

- (void)installExtraResolutions:(NSMenuItem *)sender {
    CGDirectDisplayID displayID = [sender.representedObject unsignedIntValue];
    NSString *name = [self.displayManager nameForDisplayID:displayID];
    NSMutableString *sizes = [NSMutableString string];
    for (NSValue *size in [HiDPIInjector resolutionsForDisplay:displayID])
        [sizes appendFormat:@"  \u2022 %@\n", sizeString((size_t)size.sizeValue.width, (size_t)size.sizeValue.height)];

    if (![self ask:[NSString stringWithFormat:@"Install extra HiDPI resolutions on “%@”?", name]
              info:[NSString stringWithFormat:
                    @"Writes /Library/Displays/…/DisplayVendorID-%x/DisplayProductID-%x "
                    @"with these logical resolutions as native HiDPI modes:\n\n%@\n"
                    @"Requires your admin password and a restart to activate. You can undo "
                    @"via the same menu afterwards.",
                    CGDisplayVendorNumber(displayID), CGDisplayModelNumber(displayID), sizes]
             style:NSAlertStyleInformational action:@"Install" cancel:@"Cancel"]) return;

    NSError *error = nil;
    if ([HiDPIInjector installForDisplay:displayID error:&error])
        [self offerRestartWithMessage:[NSString stringWithFormat:@"Extra HiDPI resolutions installed for “%@”.", name]];
    else
        [self extraResolutionsFailed:@"Install Failed" error:error];
}

- (void)removeExtraResolutions:(NSMenuItem *)sender {
    CGDirectDisplayID displayID = [sender.representedObject unsignedIntValue];
    NSString *name = [self.displayManager nameForDisplayID:displayID];
    if (![self ask:[NSString stringWithFormat:@"Remove extra HiDPI resolutions for “%@”?", name]
              info:@"Requires your admin password. A restart is needed to fully return to the macOS defaults."
             style:NSAlertStyleWarning action:@"Remove" cancel:@"Cancel"]) return;

    NSError *error = nil;
    if ([HiDPIInjector uninstallForDisplay:displayID error:&error])
        [self offerRestartWithMessage:[NSString stringWithFormat:@"Extra HiDPI resolutions removed for “%@”.", name]];
    else
        [self extraResolutionsFailed:@"Remove Failed" error:error];
}

- (void)extraResolutionsFailed:(NSString *)title error:(NSError *)error {
    if (DDErrorIsCancellation(error)) return;
    DDLog(@"%@: %@", title, error.localizedDescription);
    [self postNotification:title body:error.localizedDescription];
}

#pragma mark - Windows

- (void)addWindowItemsToMenu:(NSMenu *)menu {
    if (!DDAXTrusted()) {
        NSMenuItem *grant = [self itemWithTitle:@"Enable Snapping…" image:DDSymbol(@"macwindow.badge.plus")
                                         action:@selector(grantWindowAccess:) object:nil];
        grant.toolTip = @"Grant Accessibility permission to snap windows";
        [menu addItem:grant];
        return;
    }

    NSMenu *snap = [self makeMenu], *arrange = [self makeMenu];
    for (DDSnap i = 0; i < DDSnapCount; i++)
        [self addCommand:DDSnapCommands[i] tag:i image:DDSnapGlyph(i) action:@selector(snapWindow:)
               modifiers:0 toMenu:snap];
    [snap addItem:[NSMenuItem separatorItem]];
    [snap addItem:[self prefItem:@"Snap by Dragging" key:kSnapDrag image:DDGlyphSymbol(@"hand.draw")]];
    [snap addItem:[self prefItem:@"Keyboard Shortcuts (⌃⌥)" key:kSnapShortcuts image:DDGlyphSymbol(@"keyboard")]];
    for (DDArrange i = 0; i < DDArrangeCount; i++)
        [self addCommand:DDArrangeCommands[i] tag:i image:DDArrangeGlyph(i) action:@selector(arrangeWindows:)
               modifiers:NSEventModifierFlagShift toMenu:arrange];
    [menu addItem:[self itemWithTitle:@"Snap Window" symbol:@"macwindow.on.rectangle" submenu:snap]];
    [menu addItem:[self itemWithTitle:@"Arrange Windows" symbol:@"square.grid.2x2" submenu:arrange]];
}

- (void)addCommand:(DDWindowCommand)command tag:(NSInteger)tag image:(NSImage *)image action:(SEL)action
         modifiers:(NSEventModifierFlags)modifiers toMenu:(NSMenu *)menu {
    if (command.startsGroup) [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *item = [self itemWithTitle:@(command.title) image:image action:action object:nil];
    item.tag = tag;
    item.keyEquivalent = [NSString stringWithCharacters:&command.menuKey length:1];
    item.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagOption | modifiers;
    [menu addItem:item];
}

- (void)snapWindow:(NSMenuItem *)sender {
    [WindowManager.shared snap:sender.tag];
}

- (void)arrangeWindows:(NSMenuItem *)sender {
    [WindowManager.shared arrange:sender.tag];
}

- (void)grantWindowAccess:(id)sender {
    (void)sender;
    DDAXRequestTrust();
}

#pragma mark - Transparency

- (void)addTransparencyToMenu:(NSMenu *)menu {
    WindowTransparency *transparency = WindowTransparency.shared;
    NSString *unsupported = WindowTransparency.unsupportedReason;
    if (unsupported || transparency.loadingBackend) {
        [menu addItem:[self infoItem:unsupported ?: @"Loading…"
                               image:DDSymbol(unsupported ? @"exclamationmark.triangle" : @"circle.dotted")]];
        return;
    }
    if (![transparency backendAvailable]) {
        [menu addItem:[self itemWithTitle:@"Load Dock Helper…" image:DDSymbol(@"exclamationmark.triangle")
                                   action:@selector(loadTransparency:) object:nil]];
        return;
    }

    NSArray<DDAppWindows *> *apps = [transparency appsWithWindows];
    if (apps.count == 0) [menu addItem:[self infoItem:@"No windows" image:DDSymbol(@"macwindow")]];
    if (transparency.applyFailing)
        [menu addItem:[self infoItem:@"Changes aren't applying" image:DDSymbol(@"exclamationmark.triangle")]];
    for (DDAppWindows *app in apps) {
        DDMenuRow *row = [DDMenuRow sliderRow:app.name
            icon:[NSRunningApplication runningApplicationWithProcessIdentifier:app.pid].icon
            value:app.alpha min:0.2 max:1 tag:app.pid target:self action:@selector(opacitySliderChanged:) accessories:@[
                [DDRowToggle toggleWithSymbol:@"pip.enter" onSymbol:@"pip.exit" on:[WindowPiP.shared isActiveForApp:app.pid]
                    tag:app.pid target:self action:@selector(togglePiP:) tooltip:@"Picture in Picture"],
                [DDRowToggle toggleWithSymbol:@"pin" onSymbol:@"pin.fill" on:app.pinned
                    tag:app.pid target:self action:@selector(togglePin:) tooltip:@"Keep on Top"]]
            submenu:nil];
        [row setIconResetsSliderTo:1 tooltip:@"Click to reset to 100%"];
        [menu addItem:[row menuItem]];
    }

    [menu addItem:[NSMenuItem separatorItem]];
    DDMenuRow *all = [DDMenuRow sliderRow:@"All Apps" icon:DDSymbol(@"square.on.square")
        value:transparency.alphaForAllApps min:0.2 max:1 tag:0
        target:self action:@selector(allOpacitySliderChanged:) accessories:@[
            [self prefToggle:DDTransparencyBlurKey symbol:@"drop" onSymbol:@"drop.fill" tooltip:@"Frosted glass blur"],
            [self prefToggle:DDTransparencyEnabledKey symbol:@"eye.slash" onSymbol:@"eye"
                     tooltip:@"Transparency on or off"]]
        submenu:nil];
    [all setIconTarget:self action:@selector(resetAllOpacity:) tooltip:@"Click to reset every app to 100%"];
    [menu addItem:[all menuItem]];
}

- (void)loadTransparency:(id)sender {
    (void)sender;
    [WindowTransparency.shared loadBackend];
}

- (void)opacitySliderChanged:(NSSlider *)sender {
    [WindowTransparency.shared setAlpha:sender.floatValue forApp:(pid_t)sender.tag];
}

- (void)allOpacitySliderChanged:(NSSlider *)sender {
    [WindowTransparency.shared setAlphaForAllApps:sender.floatValue];
}

- (void)resetAllOpacity:(id)sender {
    (void)sender;
    [WindowTransparency.shared setAlphaForAllApps:1];
    [self refreshOpenMenu];
}

- (void)togglePin:(DDRowToggle *)sender {
    if (![WindowTransparency.shared setPinned:sender.on forApp:(pid_t)sender.tag]) sender.on = !sender.on;
}

- (void)togglePiP:(DDRowToggle *)sender {
    if (DDAXTrusted()) {
        sender.on = [WindowPiP.shared toggleForApp:(pid_t)sender.tag];
        return;
    }
    DDAXRequestTrust();
    sender.on = NO;
}

#pragma mark - Text smoothing

- (NSMenuItem *)textSmoothingItem {
    NSMenu *levels = nil;
    if (TextSmoothing.hasLevels) {
        levels = [self makeMenu];
        [self addLevels:@[@"Light", @"Medium", @"Strong"] current:TextSmoothing.level
                 action:@selector(setTextSmoothingLevel:) toMenu:levels];
    }
    NSButton *logOut = [NSButton buttonWithImage:DDTintedSymbol(@"rectangle.portrait.and.arrow.right", NSColor.secondaryLabelColor)
                                          target:self action:@selector(logOutToApply:)];
    logOut.bordered = NO;
    logOut.toolTip = @"Text Smoothing changes apply after you log back in. Click to log out.";
    return [[DDMenuRow switchRow:@"Text Smoothing" symbol:@"textformat.size" on:TextSmoothing.enabled target:self
                          action:@selector(textSmoothingToggled:) submenu:levels accessory:logOut] menuItem];
}

- (void)textSmoothingToggled:(NSSwitch *)sender {
    TextSmoothing.enabled = sender.state == NSControlStateValueOn;
}

- (void)setTextSmoothingLevel:(NSMenuItem *)sender {
    TextSmoothing.level = sender.tag;
}

- (void)logOutToApply:(id)sender {
    (void)sender;
    DDAfterMenuCloses(self.mainMenu, ^{
        if ([self ask:@"Log out now?" info:@"Text Smoothing changes apply after you log back in. Apps with unsaved work will ask you about it first."
                style:NSAlertStyleWarning action:@"Log Out" cancel:@"Cancel"]) [self logOut];
    });
}

#pragma mark - Remote access

- (NSMenuItem *)remoteItem {
    NSMenu *menu = [self makeMenu];
    self.remoteMenu = menu;
    [self fillRemoteMenu:menu];
    return [[DDMenuRow switchRow:@"Remote Access" symbol:@"network" on:RemoteAccess.shared.isEnabled target:self
                          action:@selector(remoteAccessToggled:) submenu:menu accessory:nil] menuItem];
}

- (void)refreshRemoteMenu {
    if (!self.menuIsOpen || self.relayField.currentEditor) return;
    [self.remoteMenu removeAllItems];
    [self fillRemoteMenu:self.remoteMenu];
    DDFinishMenu(self.remoteMenu);
}

- (void)fillRemoteMenu:(NSMenu *)menu {
    RemoteAccess *remote = RemoteAccess.shared;
    [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Relay"]];
    DDMenuRow *relay = [DDMenuRow fieldRow:remote.relay.endpoint ?: @"" placeholder:@"tunnel@host:22"
                                    target:self action:@selector(relayFieldChanged:)];
    self.relayField = relay.field;
    [menu addItem:[relay menuItem]];

    NSString *state, *symbol;
    if (!remote.relay)          { state = @"Set the relay above"; symbol = @"exclamationmark.triangle"; }
    else if (!remote.isEnabled) { state = @"Off";                 symbol = @"circle"; }
    else if (remote.connected)  { state = @"Connected";           symbol = @"circle.fill"; }
    else if (remote.lastError)  { state = remote.lastError;       symbol = @"exclamationmark.triangle"; }
    else                        { state = @"Connecting…";         symbol = @"circle.dotted"; }
    [menu addItem:[self infoItem:state image:DDSymbol(symbol)]];
    if (remote.relay)
        [menu addItem:[self infoItem:[NSString stringWithFormat:@"This Mac, ssh %d, vnc %d", remote.sshPort, remote.vncPort]
                               image:DDSymbol(@"desktopcomputer")]];
    [menu addItem:[self itemWithTitle:@"Copy This Mac's Relay Key" image:DDSymbol(@"key")
                               action:@selector(copyRelayKey:) object:nil]];
    NSMenuItem *awake = [self itemWithTitle:@"Keep Awake While On" image:DDSymbol(@"powersleep")
                                     action:@selector(toggleRemoteKeepAwake:) object:nil];
    awake.state = remote.keepAwake ? NSControlStateValueOn : NSControlStateValueOff;
    [menu addItem:awake];

    [menu addItem:[NSMenuItem sectionHeaderWithTitle:@"Connect to a Mac"]];
    if (remote.peersError)
        [menu addItem:[self infoItem:remote.peersError image:DDSymbol(@"exclamationmark.triangle")]];
    else if (remote.peers.count == 0)
        [menu addItem:[self infoItem:@"No Macs found" image:DDSymbol(@"magnifyingglass")]];
    for (DDPeer *peer in remote.peers) {
        BOOL isThisMac = peer.sshPort == remote.sshPort;
        [menu addItem:[self infoItem:isThisMac ? [peer.name stringByAppendingString:@" (this Mac)"] : peer.name
                               image:DDSymbol(peer.online ? @"circle.fill" : @"circle")]];
        if (isThisMac) continue;
        if (peer.vncPort)
            [menu addItem:[self itemWithTitle:@"Screen Share" image:DDSymbol(@"display")
                                       action:@selector(connectScreenShare:) object:peer]];
        [menu addItem:[self itemWithTitle:@"SSH" image:DDSymbol(@"terminal")
                                   action:@selector(connectSSH:) object:peer]];
        [menu addItem:[self itemWithTitle:@"Files" image:DDSymbol(@"folder")
                                   action:@selector(connectSFTP:) object:peer]];
    }
    [menu addItem:[self itemWithTitle:@"Refresh" image:DDSymbol(@"arrow.clockwise")
                               action:@selector(refreshPeers:) object:nil]];
}

- (void)remoteAccessToggled:(NSSwitch *)sender {
    if (sender.state != NSControlStateValueOn) {
        [RemoteAccess.shared disable];
        [self refreshRemoteMenu];
        return;
    }
    // Turning it on may ask for a password, which cannot be typed while a menu is open.
    DDAfterMenuCloses(self.mainMenu, ^{ [RemoteAccess.shared enable]; });
}

- (void)relayFieldChanged:(NSTextField *)sender {
    if (![RemoteAccess.shared setRelayEndpoint:sender.stringValue]) NSBeep();
}

- (void)copyRelayKey:(id)sender {
    (void)sender;
    NSString *lines = RemoteAccess.shared.authorizedKeysLines;
    if (!lines) {
        [self postNotification:@"Remote Access" body:@"Could not create this Mac's key."];
        return;
    }
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:lines forType:NSPasteboardTypeString];
}

- (void)toggleRemoteKeepAwake:(id)sender {
    (void)sender;
    RemoteAccess.shared.keepAwake = !RemoteAccess.shared.keepAwake;
}

- (void)connectScreenShare:(NSMenuItem *)sender {
    [RemoteAccess.shared screenSharePeer:sender.representedObject];
}

- (void)connectSSH:(NSMenuItem *)sender {
    [RemoteAccess.shared sshPeer:sender.representedObject];
}

- (void)connectSFTP:(NSMenuItem *)sender {
    [RemoteAccess.shared sftpPeer:sender.representedObject];
}

- (void)refreshPeers:(id)sender {
    (void)sender;
    [RemoteAccess.shared refreshPeers];
}

@end
