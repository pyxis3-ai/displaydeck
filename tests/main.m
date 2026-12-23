#import <Cocoa/Cocoa.h>
#import "ColorTemperature.h"
#import "DDUtil.h"
#import "DisplayManager.h"
#import "DisplayStore.h"
#import "RemoteParsing.h"
#import "WindowManager.h"
#import "protocol.h"

@interface DisplayManager (Tests)
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, DDDisplayInfo *> *disabledInfos;
- (void)saveDisabledInfos;
@end

static int failures = 0, checks = 0;

#define CHECK(condition, ...) do { \
    checks++; \
    if (!(condition)) { \
        failures++; \
        fprintf(stderr, "%s:%d: %s: %s\n", __FILE__, __LINE__, #condition, [NSString stringWithFormat:@"" __VA_ARGS__].UTF8String); \
    } \
} while (0)

static NSString *randomString(NSString *alphabet, NSUInteger longest) {
    NSMutableString *string = [NSMutableString string];
    for (uint32_t i = arc4random_uniform((uint32_t)longest + 1); i > 0; i--)
        [string appendFormat:@"%C", [alphabet characterAtIndex:arc4random_uniform((uint32_t)alphabet.length)]];
    return string;
}

static void testRelayEndpoints(void) {
    NSDictionary<NSString *, NSString *> *accepted = @{
        @"example.com":              @"tunnel@example.com:22",
        @" me@example.com:2222\n":   @"me@example.com:2222",
        @"10.0.0.1:443":             @"tunnel@10.0.0.1:443",
        @"my_relay":                 @"tunnel@my_relay:22",
        @"fe80::1":                  @"tunnel@[fe80::1]:22",
        @"me@[2001:db8::1]:2222":    @"me@[2001:db8::1]:2222",
        @"[::1]":                    @"tunnel@[::1]:22",
    };
    for (NSString *input in accepted) {
        DDRelay *relay = [DDRelay relayWithEndpoint:input];
        CHECK([relay.endpoint isEqualToString:accepted[input]], @"%@ -> %@", input, relay.endpoint);
    }
    for (NSString *input in @[@"", @"@host", @"me@", @"host:", @"host:0", @"host:65536", @"host:99999999999", @"host:ssh",
                              @"-oProxyCommand=x", @"-l@host", @"a b", @"host;reboot", @"$(id)@host", @"me@host@other",
                              @"host\nother", @"[::1", @"[host]x", @"[]"])
        CHECK([DDRelay relayWithEndpoint:input] == nil, @"%@", input);

    NSCharacterSet *unsafe = [NSCharacterSet characterSetWithCharactersInString:@" \t\n;|&$`'\"\\()<>*?!#~%@[]"];
    for (int i = 0; i < 20000; i++) {
        NSString *input = randomString(@"ab1.-_:@[]$;'\" \n%", 12);
        DDRelay *relay = [DDRelay relayWithEndpoint:input];
        if (!relay) continue;
        CHECK([relay.host rangeOfCharacterFromSet:unsafe].location == NSNotFound && ![relay.host hasPrefix:@"-"] &&
              [relay.user rangeOfCharacterFromSet:unsafe].location == NSNotFound && ![relay.user hasPrefix:@"-"], @"%@", input);
        CHECK([[DDRelay relayWithEndpoint:relay.endpoint].endpoint isEqualToString:relay.endpoint], @"%@", input);
    }
}

static void testPeerListing(void) {
    NSArray<DDPeer *> *peers = [DDPeer peersFromListing:
        @"studio\t22596\t24596\t1\n\t22001\t\t0\nbroken line\nx\tnot-a-port\t1\t1\nx\t70000\t1\t1\n"];
    CHECK(peers.count == 2, @"%lu", peers.count);
    CHECK([peers[0].name isEqualToString:@"studio"] && peers[0].sshPort == 22596 && peers[0].vncPort == 24596 && peers[0].online);
    CHECK([peers[1].name isEqualToString:@"Mac"] && peers[1].vncPort == 0 && !peers[1].online);
    CHECK([DDPeer peersFromListing:@""].count == 0);
}

static void testSSHErrors(void) {
    CHECK([DDFriendlySSHError(@"Error: remote port forwarding failed for listen port 1") isEqualToString:@"Relay port already in use"]);
    CHECK([DDFriendlySSHError(@"tunnel@x: Permission denied (publickey).") isEqualToString:@"Relay rejected the key"]);
    CHECK([DDFriendlySSHError(@"\n  something else \n") isEqualToString:@"something else"]);
    CHECK(DDFriendlySSHError(@" \n") == nil);
    CHECK([DDFriendlySSHError(@"Warning: Permanently added 'x' to the list of known hosts.\nConnection closed by 1.2.3.4 port 22\n"
                              @"debug1: Exit status -1") isEqualToString:@"Connection closed by 1.2.3.4 port 22"]);
    CHECK([DDFriendlySSHError(@"sh: 1: /usr/local/bin/dd-list-peers: not found") isEqualToString:@"dd-list-peers is missing on the relay"]);
    CHECK([DDFriendlySSHError(@"Authenticated to 1.2.3.4 ([1.2.3.4]:22) using \"publickey\".\n"
                              @"Connection to 1.2.3.4 closed by remote host.\nTransferred: sent 2592, received 2640 bytes, in 3.0 seconds\n"
                              @"Bytes per second: sent 855.3, received 871.1") isEqualToString:@"Connection to 1.2.3.4 closed by remote host."]);
    CHECK(DDFriendlySSHError(@"debug1: connect to address ::1 port 1: Connection refused") == nil);

    NSString *accepted = @"debug1: remote forward success for: listen 22001, connect localhost:22\n";
    CHECK(DDAcceptedForwards(@"debug1: Authentication succeeded (publickey).\n") == 0);
    CHECK(DDAcceptedForwards(accepted) == 1 && DDAcceptedForwards([accepted stringByAppendingString:accepted]) == 2);
}

static void testQuoting(void) {
    for (int i = 0; i < 40; i++) {
        NSString *value = randomString(@"a '\"\\$`!*;\n%é", 12);
        NSTask *task = [[NSTask alloc] init];
        NSPipe *script = [NSPipe pipe], *pipe = [NSPipe pipe];
        task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
        task.standardInput = script;
        task.standardOutput = pipe;
        CHECK([task launchAndReturnError:NULL]);
        [script.fileHandleForWriting writeData:
            [[NSString stringWithFormat:@"printf %%s %@", DDShellQuote(value)] dataUsingEncoding:NSUTF8StringEncoding]];
        [script.fileHandleForWriting closeFile];
        NSData *output = [pipe.fileHandleForReading readDataToEndOfFile];
        CHECK([output isEqualToData:[value dataUsingEncoding:NSUTF8StringEncoding]], @"%@", value);

        NSString *source = [NSString stringWithFormat:@"return \"%@\"", DDAppleScriptEscape(value)];
        NSString *result = [[[NSAppleScript alloc] initWithSource:source] executeAndReturnError:NULL].stringValue;
        CHECK([result isEqualToString:value], @"%@ -> %@", value, result);
    }
}

static void testSnapLayouts(void) {
    CGRect screen = CGRectMake(-1920, 25, 1920, 1055);
    CHECK(CGRectEqualToRect(DDSnapRect(DDSnapMaximize, screen), screen));
    CHECK(CGRectEqualToRect(DDSnapRect(DDSnapBottomRight, screen), CGRectMake(-960, 552.5, 960, 527.5)));
    CHECK(CGRectEqualToRect(DDSnapRect(DDSnapTopHalf, screen), CGRectMake(-1920, 25, 1920, 527.5)));
    const DDSnap covers[][3] = {
        { DDSnapLeftHalf, DDSnapRightHalf, DDSnapRestore }, { DDSnapTopHalf, DDSnapBottomHalf, DDSnapRestore },
        { DDSnapLeftThird, DDSnapCenterThird, DDSnapRightThird }, { DDSnapLeftTwoThirds, DDSnapRightThird, DDSnapRestore },
        { DDSnapLeftThird, DDSnapRightTwoThirds, DDSnapRestore },
    };
    for (size_t i = 0; i < sizeof covers / sizeof *covers; i++) {
        CGFloat area = 0;
        for (int j = 0; j < 3; j++) {
            if (covers[i][j] == DDSnapRestore) continue;
            CGRect unit = DDSnapUnitRect(covers[i][j]);
            area += unit.size.width * unit.size.height;
        }
        CHECK(fabs(area - 1) < 1e-9, @"cover %zu fills %f", i, area);
    }
}

static void testDraggedFrames(void) {
    CGRect start = CGRectMake(100, 100, 800, 600);
    CHECK(DDFrameMoved(start, CGRectMake(20, 100, 800, 600)));
    CHECK(DDFrameMoved(start, CGRectMake(40, 130, 500, 400)), @"a tiled window that got its earlier size back");
    CHECK(!DDFrameMoved(start, start));
    CHECK(!DDFrameMoved(start, CGRectMake(20, 100, 880, 600)), @"resized from the left");
    CHECK(!DDFrameMoved(start, CGRectMake(20, 50, 880, 650)), @"resized from the top left corner");
    CHECK(!DDFrameMoved(start, CGRectMake(100, 100, 900, 700)), @"resized from the bottom right corner");
}

static void testCommandTables(void) {
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (int i = 0; i < DDSnapCount + DDArrangeCount; i++) {
        DDWindowCommand command = i < DDSnapCount ? DDSnapCommands[i] : DDArrangeCommands[i - DDSnapCount];
        CHECK(command.title && command.menuKey, @"command %d is missing", i);
        NSString *key = [NSString stringWithFormat:@"%d %d", i < DDSnapCount, command.keyCode];
        CHECK(![keys containsObject:key], @"%s shares its key", command.title);
        [keys addObject:key];
    }
}

static void testHiDPISizes(void) {
    for (NSValue *panel in @[@(NSMakeSize(1920, 1080)), @(NSMakeSize(2560, 1440)), @(NSMakeSize(3440, 1440)),
                             @(NSMakeSize(3840, 2160)), @(NSMakeSize(2560, 1600))]) {
        NSArray<NSValue *> *sizes = [DisplayManager hidpiLogicalSizesForPanel:panel.sizeValue];
        CHECK(sizes.count > 0, @"none for %@", panel);
        CHECK([NSSet setWithArray:sizes].count == sizes.count, @"repeats for %@", panel);
        double aspect = panel.sizeValue.width / panel.sizeValue.height;
        for (NSValue *size in sizes) {
            CHECK(fabs(size.sizeValue.width / size.sizeValue.height / aspect - 1) < 0.02, @"%@ for %@", size, panel);
            CHECK(size.sizeValue.width * 2 <= 10240 && size.sizeValue.height * 2 <= 5760, @"%@ for %@", size, panel);
        }
    }
    CHECK([DisplayManager hidpiLogicalSizesForPanel:CGSizeZero].count == 0);
}

static DDDisplayMode *mode(size_t width, double rate, BOOL hiDPI, BOOL current) {
    DDDisplayMode *mode = [[DDDisplayMode alloc] init];
    mode.logicalWidth = width;
    mode.logicalHeight = width / 2;
    mode.pixelWidth = hiDPI ? width * 2 : width;
    mode.refreshRate = rate;
    mode.isHiDPI = hiDPI;
    mode.isCurrent = current;
    return mode;
}

static void testFastestModes(void) {
    NSArray<DDDisplayMode *> *all = @[mode(2560, 144, NO, NO), mode(1920, 59.94, YES, NO), mode(1920, 60, YES, YES),
                                      mode(1920, 120, YES, NO), mode(1280, 60, YES, NO), mode(800, 240, YES, NO)];
    NSArray<DDDisplayMode *> *listed = [DisplayManager fastestModes:all withStandard:YES];
    NSArray<DDDisplayMode *> *expected = @[all[0], all[3], all[4]], *hiDPIOnly = @[all[3], all[4]];
    CHECK([listed isEqualToArray:expected], @"%@", [listed valueForKey:@"refreshRate"]);
    CHECK([[DisplayManager fastestModes:all withStandard:NO] isEqualToArray:hiDPIOnly]);

    NSArray<DDDisplayMode *> *standard = @[mode(1920, 120, NO, NO), mode(1920, 60, NO, YES)];
    CHECK([[DisplayManager fastestModes:standard withStandard:NO] isEqualToArray:@[ standard[0] ]], @"the size in use must stay listed");
}

static void testMergedChangeNotifications(void) {
    DisplayManager *manager = [[DisplayManager alloc] init];
    __block int calls = 0;
    __block NSTimeInterval lastCall = 0;
    NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
    [manager startMonitoringWithChangeHandler:^{ calls++; lastCall = NSProcessInfo.processInfo.systemUptime - start; }];
    [manager scheduleChangeNotificationAfter:0.4];
    [manager scheduleChangeNotificationAfter:0.1];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.8]];
    CHECK(calls == 1 && lastCall >= 0.4, @"%d calls, the last after %.2f s", calls, lastCall);
}

static void testNightSchedule(void) {
    const double expected[][2] = { {0, 1}, {5.99, 1}, {6, 1}, {7, 0.5}, {8, 0}, {12, 0}, {18, 0}, {19, 0.5}, {20, 1}, {23.9, 1} };
    for (size_t i = 0; i < sizeof expected / sizeof *expected; i++)
        CHECK(fabs([ColorTemperature nightStrengthAtHour:expected[i][0]] - expected[i][1]) < 1e-6, @"at %g", expected[i][0]);
    for (double hour = 0; hour < 23.95; hour += 0.05)
        CHECK(fabsf([ColorTemperature nightStrengthAtHour:hour] - [ColorTemperature nightStrengthAtHour:hour + 0.05]) < 0.03f, @"jumps at %g", hour);
}

static void testDisplayStore(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    CGDirectDisplayID display = CGMainDisplayID();
    NSString *offline = @"4000000000";
    [defaults setObject:@{ @(display).stringValue: @0.25, offline: @0.5 } forKey:@"TestStore"];
    DisplayStore *store = [[DisplayStore alloc] initWithDefaultsKey:@"TestStore"];
    CHECK([[store valueForDisplay:display] isEqual:@0.25], @"a value saved under a display ID was lost");

    [store setValue:@0.75 forDisplay:display];
    NSDictionary *saved = [defaults dictionaryForKey:@"TestStore"];
    CHECK([saved[offline] isEqual:@0.5], @"the value of a display that is not connected was lost");
    CHECK(saved[@(display).stringValue] == nil && saved.count == 2, @"%@", saved);
    CHECK([[[[DisplayStore alloc] initWithDefaultsKey:@"TestStore"] valueForDisplay:display] isEqual:@0.75]);

    [defaults setObject:@{ @(display).stringValue: @0.1, [saved keysOfEntriesPassingTest:^BOOL(NSString *key, id value, BOOL *stop) {
        (void)value; (void)stop;
        return ![key isEqualToString:offline];
    }].anyObject: @0.75 } forKey:@"TestStore"];
    store = [[DisplayStore alloc] initWithDefaultsKey:@"TestStore"];
    CHECK([[store valueForDisplay:display] isEqual:@0.75], @"an outdated value replaced the current one");
    CHECK([defaults dictionaryForKey:@"TestStore"].count == 1, @"the outdated value was kept");

    [store setValue:nil forDisplay:display];
    CHECK([store valueForDisplay:display] == nil && [defaults dictionaryForKey:@"TestStore"].count == 0);
}

static BOOL listsDisabledDisplay(CGDirectDisplayID displayID) {
    for (DDDisplayInfo *display in [[[DisplayManager alloc] init] allDisplays])
        if (display.displayID == displayID && !display.isActive) return YES;
    return NO;
}

static void testDisabledDisplaysEndWithTheSession(void) {
    NSString *key = @"DDDisabledDisplays";
    NSDictionary *display = @{ @"name": @"Old Monitor", @"builtin": @NO, @"pw": @1920, @"ph": @1080,
                               @"lw": @1920, @"lh": @1080, @"hz": @60, @"hidpi": @NO };
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:@{ @"77": display } forKey:key];
    CHECK(!listsDisabledDisplay(77), @"an external one saved without a session");
    NSMutableDictionary *builtIn = [display mutableCopy];
    builtIn[@"builtin"] = @YES;
    [defaults setObject:@{ @"78": builtIn } forKey:key];
    CHECK(listsDisabledDisplay(78), @"the built-in one saved without a session, which recovery needs");
    [defaults setObject:@{ @"session": @"another", @"displays": @{ @"77": display } } forKey:key];
    CHECK(!listsDisabledDisplay(77), @"saved in another session");

    [defaults removeObjectForKey:key];
    DisplayManager *manager = [[DisplayManager alloc] init];
    DDDisplayInfo *info = [[DDDisplayInfo alloc] init];
    info.displayID = 77;
    info.name = @"Monitor";
    manager.disabledInfos[@77] = info;
    [manager saveDisabledInfos];
    CHECK(listsDisabledDisplay(77), @"saved in this session");
}

static void testDockMessageLayout(void) {
    CHECK(sizeof(DDSAMessage) == 11 && DD_SA_MESSAGE_LENGTH == 9);
    CHECK(offsetof(DDSAMessage, opcode) == 2 && offsetof(DDSAMessage, window) == 3 && offsetof(DDSAMessage, alpha) == 7);
}

int main(void) {
    @autoreleasepool {
        // With a bundle around it this would write to that app's saved settings.
        if (NSBundle.mainBundle.bundleIdentifier) {
            fprintf(stderr, "refusing to run as %s\n", NSBundle.mainBundle.bundleIdentifier.UTF8String);
            return 2;
        }
        testRelayEndpoints();
        testPeerListing();
        testSSHErrors();
        testQuoting();
        testSnapLayouts();
        testDraggedFrames();
        testCommandTables();
        testHiDPISizes();
        testFastestModes();
        testMergedChangeNotifications();
        testNightSchedule();
        testDisplayStore();
        testDisabledDisplaysEndWithTheSession();
        testDockMessageLayout();
        [NSUserDefaults.standardUserDefaults removePersistentDomainForName:NSProcessInfo.processInfo.processName];
        printf("%d checks, %d failed\n", checks, failures);
    }
    return failures ? 1 : 0;
}
