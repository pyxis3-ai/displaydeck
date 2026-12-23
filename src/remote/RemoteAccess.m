#import "RemoteAccess.h"
#import "DDUtil.h"
#import <AppKit/AppKit.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>

static NSString *const kEnabledKey    = @"RemoteAccessEnabled";
static NSString *const kRelayHostKey  = @"RemoteRelayHost";
static NSString *const kRelayUserKey  = @"RemoteRelayUser";
static NSString *const kRelayPortKey  = @"RemoteRelayPort";
static NSString *const kKeepAwakeKey  = @"RemoteKeepAwake";
static NSString *const kPortOffsetKey = @"RemotePortOffset";

static NSString *const kTunnelKey    = @"remote_id_ed25519";
static NSString *const kDiscoveryKey = @"remote_discovery_ed25519";

enum { kSSHService = 22, kScreenSharingService = 5900 };
static const NSTimeInterval kFirstRetryDelay = 2.0, kLongestRetryDelay = 30.0;
static const NSTimeInterval kForwardTimeout = 15.0;
static const NSUInteger kOutputLimit = 64 * 1024;

@interface RemoteAccess ()
@property (nonatomic) BOOL connected;
@property (nonatomic, copy, nullable) NSString *lastError;
@property (nonatomic, copy) NSArray<DDPeer *> *peers;
@property (nonatomic, copy, nullable) NSString *peersError;
@property (nonatomic, copy) NSString *peerListing;
@property (nonatomic, strong, nullable) NSTask *tunnel;
@property (nonatomic, strong, nullable) NSTask *peerRequest;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSTask *> *forwards;
@property (nonatomic, strong, nullable) NSTimer *retryTimer;
@property (nonatomic) NSTimeInterval retryDelay;
@property (nonatomic) IOPMAssertionID sleepAssertion;
@end

static BOOL localPortAccepts(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return NO;
    struct sockaddr_in address = { .sin_family = AF_INET, .sin_port = htons((uint16_t)port),
                                   .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    BOOL accepted = connect(fd, (struct sockaddr *)&address, sizeof address) == 0;
    close(fd);
    return accepted;
}

static NSString *supportFile(NSString *name) {
    NSURL *base = [NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory
        inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:NULL];
    NSURL *folder = [base URLByAppendingPathComponent:@"DisplayDeck"];
    [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    return [folder URLByAppendingPathComponent:name].path;
}

static NSString *computerName(void) {
    return NSHost.currentHost.localizedName ?: NSUserName();
}

static NSString *publicKey(NSString *keyName) {
    NSString *path = supportFile(keyName);
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ssh-keygen"];
        // dd-list-peers on the relay takes the Mac's name from this comment.
        NSString *purpose = [keyName isEqualToString:kTunnelKey] ? @"remote" : @"discovery";
        task.arguments = @[@"-t", @"ed25519", @"-N", @"", @"-q", @"-f", path,
                           @"-C", [NSString stringWithFormat:@"displaydeck-%@-%@", purpose, computerName()]];
        NSError *error = nil;
        if ([task launchAndReturnError:&error]) [task waitUntilExit];
        if (error || task.terminationStatus != 0) DDLog(@"could not create the ssh key %@: %@", keyName, error);
    }
    NSString *key = [NSString stringWithContentsOfFile:[path stringByAppendingPathExtension:@"pub"]
                                              encoding:NSUTF8StringEncoding error:NULL];
    return [key stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

@implementation RemoteAccess

+ (instancetype)shared {
    static RemoteAccess *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[RemoteAccess alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _retryDelay = kFirstRetryDelay;
        _forwards = [NSMutableDictionary dictionary];
        _peers = @[];
        [self loadRelay];
        [self endLeftoverTunnels];
    }
    return self;
}

// After a crash its ssh processes live on and hold on to the relay ports.
- (void)endLeftoverTunnels {
    NSString *pattern = [NSString stringWithFormat:@"^/usr/bin/ssh -i .*/DisplayDeck/%@ .* -N -T ", kTunnelKey];
    NSTask *task = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/usr/bin/pkill"]
        arguments:@[@"-U", @(getuid()).stringValue, @"-f", pattern] error:NULL terminationHandler:nil];
    [task waitUntilExit];
}

#pragma mark - Settings

- (void)loadRelay {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *host = [defaults stringForKey:kRelayHostKey];
    _relay = !host.length ? nil : [DDRelay relayWithUser:[defaults stringForKey:kRelayUserKey] ?: @""
                                                    host:host port:[defaults stringForKey:kRelayPortKey] ?: @""];
}

- (BOOL)setRelayEndpoint:(NSString *)endpoint {
    DDRelay *relay = [DDRelay relayWithEndpoint:endpoint];
    if (!relay && [endpoint stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return NO;
    // The menu's field also reports an unchanged address when it loses focus.
    if (relay == self.relay || [relay.endpoint isEqualToString:self.relay.endpoint]) return YES;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:relay.host forKey:kRelayHostKey];
    [defaults setObject:relay.user forKey:kRelayUserKey];
    [defaults setObject:relay ? @(relay.port).stringValue : nil forKey:kRelayPortKey];
    _relay = relay;

    [self stopTunnel];
    [self.peerRequest terminate];
    self.peerRequest = nil;
    [self stopForwards];
    self.peers = @[];
    self.peerListing = nil;
    self.peersError = nil;
    [self startTunnel];
    [self refreshPeers];
    [self changed];
    return YES;
}

- (BOOL)isEnabled {
    return [NSUserDefaults.standardUserDefaults boolForKey:kEnabledKey];
}

- (BOOL)keepAwake {
    NSNumber *saved = [NSUserDefaults.standardUserDefaults objectForKey:kKeepAwakeKey];
    return saved ? saved.boolValue : YES;
}

- (void)setKeepAwake:(BOOL)keepAwake {
    [NSUserDefaults.standardUserDefaults setBool:keepAwake forKey:kKeepAwakeKey];
    [self updateSleepAssertion];
}

- (void)updateSleepAssertion {
    BOOL want = self.isEnabled && self.keepAwake;
    if (want && self.sleepAssertion == kIOPMNullAssertionID) {
        IOReturn result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep,
            kIOPMAssertionLevelOn, CFSTR("DisplayDeck Remote Access"), &_sleepAssertion);
        if (result != kIOReturnSuccess) DDLog(@"could not keep this Mac awake for remote access (IOReturn 0x%X)", result);
    } else if (!want && self.sleepAssertion != kIOPMNullAssertionID) {
        IOPMAssertionRelease(self.sleepAssertion);
        self.sleepAssertion = kIOPMNullAssertionID;
    }
}

// The relay's authorized_keys names these ports, so once picked they must stay
// the same even if the Mac is renamed.
- (int)portOffset {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![defaults objectForKey:kPortOffsetKey])
        [defaults setInteger:(NSInteger)(computerName().hash % 1500) forKey:kPortOffsetKey];
    return (int)[defaults integerForKey:kPortOffsetKey];
}

- (int)sshPort { return 22000 + self.portOffset; }
- (int)vncPort { return 24000 + self.portOffset; }

- (NSString *)authorizedKeysLines {
    NSString *tunnel = publicKey(kTunnelKey), *discovery = publicKey(kDiscoveryKey);
    if (!tunnel || !discovery) return nil;
    return [NSString stringWithFormat:
        @"restrict,port-forwarding,command=\"/usr/sbin/nologin\",permitlisten=\"%d\",permitlisten=\"%d\" %@\n"
        @"restrict,command=\"/usr/local/bin/dd-list-peers\" %@",
        self.sshPort, self.vncPort, tunnel, discovery];
}

- (void)changed {
    if (self.onChange) self.onChange();
}

- (void)failed:(NSString *)message {
    DDLog(@"remote access: %@", message);
    if (self.onFailure) self.onFailure(message);
}

#pragma mark - ssh

- (NSArray<NSString *> *)relayArgumentsWithKey:(NSString *)keyName options:(NSArray<NSString *> *)options {
    NSArray<NSString *> *common = @[
        @"-i", supportFile(keyName),
        @"-o", @"IdentitiesOnly=yes",
        @"-o", @"BatchMode=yes",
        // A connection shared through the user's ssh settings would log in
        // with whichever of the two keys opened it.
        @"-o", @"ControlPath=none",
        @"-o", @"StrictHostKeyChecking=accept-new",
        // ssh splits this option at spaces, and the path has one.
        @"-o", [NSString stringWithFormat:@"UserKnownHostsFile=\"%@\"", supportFile(@"known_hosts")],
        @"-o", @"ConnectTimeout=15",
        @"-o", @"ServerAliveInterval=30",
        @"-o", @"ServerAliveCountMax=3",
        @"-p", @(self.relay.port).stringValue,
    ];
    return [[common arrayByAddingObjectsFromArray:options] arrayByAddingObject:self.relay.destination];
}

// Runs ssh and hands back the end of what it printed, once it exits and, if
// asked, each time there is more.
- (nullable NSTask *)launchSSH:(NSArray<NSString *> *)arguments
                       progress:(void (^ _Nullable)(NSTask *task, NSString *output))progress
                     completion:(void (^)(NSTask *task, NSString *output))completion {
    NSTask *task = [[NSTask alloc] init];
    NSPipe *pipe = [NSPipe pipe];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ssh"];
    task.arguments = arguments;
    task.standardInput  = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = pipe;
    task.standardError  = pipe;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
        [self failed:[NSString stringWithFormat:@"Could not start ssh: %@", error.localizedDescription]];
        return nil;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableData *output = [NSMutableData data];
        NSString *(^text)(void) = ^{ return [[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding] ?: @""; };
        for (NSData *chunk; (chunk = pipe.fileHandleForReading.availableData).length;) {
            [output appendData:chunk];
            if (output.length > kOutputLimit)
                [output replaceBytesInRange:NSMakeRange(0, output.length - kOutputLimit) withBytes:NULL length:0];
            if (!progress) continue;
            NSString *soFar = text();
            dispatch_async(dispatch_get_main_queue(), ^{ progress(task, soFar); });
        }
        [task waitUntilExit];
        NSString *everything = text();
        dispatch_async(dispatch_get_main_queue(), ^{ completion(task, everything); });
    });
    return task;
}

#pragma mark - Tunnel to the relay

- (void)enable {
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:kEnabledKey];
    [self enableServices];
    [self restoreIfEnabled];
}

- (void)disable {
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:kEnabledKey];
    [self updateSleepAssertion];
    [self stopTunnel];
}

- (void)restoreIfEnabled {
    [self updateSleepAssertion];
    [self startTunnel];
}

- (void)shutdown {
    [self stopTunnel];
    [self.peerRequest terminate];
    [self stopForwards];
}

- (void)startTunnel {
    if (self.tunnel || !self.isEnabled || !self.relay) return;
    if (!publicKey(kTunnelKey)) {
        self.lastError = @"Could not create this Mac's key";
        return;
    }
    self.tunnel = [self launchSSH:[self relayArgumentsWithKey:kTunnelKey options:@[
        @"-N", @"-T", @"-v", @"-o", @"ExitOnForwardFailure=yes",
        @"-R", [NSString stringWithFormat:@"%d:localhost:%d", self.sshPort, kSSHService],
        @"-R", [NSString stringWithFormat:@"%d:localhost:%d", self.vncPort, kScreenSharingService]]]
        progress:^(NSTask *task, NSString *output) {
        if (task != self.tunnel || self.connected || DDAcceptedForwards(output) < 2) return;
        self.connected = YES;
        self.lastError = nil;
        self.retryDelay = kFirstRetryDelay;
        [self changed];
    } completion:^(NSTask *task, NSString *output) {
        if (task == self.tunnel) [self tunnelEnded:output];
    }];
}

- (void)tunnelEnded:(NSString *)output {
    self.tunnel = nil;
    self.connected = NO;
    self.lastError = DDFriendlySSHError(output) ?: @"Relay closed the connection";
    DDLog(@"the tunnel ended: %@", self.lastError);
    self.retryTimer = [NSTimer timerWithTimeInterval:self.retryDelay target:self
                                            selector:@selector(startTunnel) userInfo:nil repeats:NO];
    [NSRunLoop.mainRunLoop addTimer:self.retryTimer forMode:NSRunLoopCommonModes];
    self.retryDelay = MIN(self.retryDelay * 1.6, kLongestRetryDelay);
    [self changed];
}

- (void)stopTunnel {
    NSTask *tunnel = self.tunnel;
    self.tunnel = nil;
    [tunnel terminate];
    [self.retryTimer invalidate];
    self.retryTimer = nil;
    self.retryDelay = kFirstRetryDelay;
    self.connected = NO;
    self.lastError = nil;
}

// The tunnel leads to this Mac's Remote Login and Screen Sharing, which are
// both off on a new Mac.
- (void)enableServices {
    if (localPortAccepts(kSSHService) && localPortAccepts(kScreenSharingService)) return;
    NSMutableString *script = [NSMutableString string];
    for (NSArray<NSString *> *service in @[@[@"com.openssh.sshd", @"ssh"],
                                           @[@"com.apple.screensharing", @"com.apple.screensharing"]])
        [script appendFormat:@"/bin/launchctl enable system/%@\n"
                             @"/bin/launchctl print system/%@ >/dev/null 2>&1 || "
                             @"/bin/launchctl bootstrap system /System/Library/LaunchDaemons/%@.plist\n",
                             service[0], service[0], service[1]];
    NSError *error = nil;
    if (DDRunPrivilegedShell([@"set -e\n" stringByAppendingString:script], &error)) return;
    if (!DDErrorIsCancellation(error)) DDLog(@"could not turn on Remote Login and Screen Sharing: %@", error);
    [self failed:@"Remote Login and Screen Sharing are not both on. Turn them on in System Settings > General > Sharing."];
}

#pragma mark - Other Macs

- (void)refreshPeers {
    if (!self.relay || self.peerRequest || !publicKey(kDiscoveryKey)) return;
    self.peerRequest = [self launchSSH:[self relayArgumentsWithKey:kDiscoveryKey options:@[@"-T"]]
                              progress:nil completion:^(NSTask *task, NSString *listing) {
        if (task != self.peerRequest) return;
        self.peerRequest = nil;
        if ([listing isEqualToString:self.peerListing]) return;
        self.peerListing = listing;
        BOOL listed = task.terminationStatus == 0;
        self.peersError = listed ? nil : DDFriendlySSHError(listing) ?: @"Relay closed the connection";
        if (listed) self.peers = [DDPeer peersFromListing:listing];
        else        DDLog(@"could not list the Macs on the relay: %@", self.peersError);
        [self changed];
    }];
}

- (void)screenSharePeer:(DDPeer *)peer {
    if (!self.relay || !publicKey(kTunnelKey)) return;
    NSNumber *port = @(peer.vncPort);
    if (!self.forwards[port]) {
        self.forwards[port] = [self launchSSH:[self relayArgumentsWithKey:kTunnelKey options:@[
            @"-N", @"-T", @"-o", @"ExitOnForwardFailure=yes",
            @"-L", [NSString stringWithFormat:@"%@:localhost:%@", port, port]]]
            progress:nil completion:^(NSTask *task, NSString *output) {
            if (task != self.forwards[port]) return;
            [self.forwards removeObjectForKey:port];
            [self failed:[NSString stringWithFormat:@"Screen sharing with %@ ended: %@", peer.name,
                          DDFriendlySSHError(output) ?: @"Relay closed the connection"]];
        }];
    }
    [self openScreenSharingOnPort:port before:[NSDate dateWithTimeIntervalSinceNow:kForwardTimeout]];
}

- (void)openScreenSharingOnPort:(NSNumber *)port before:(NSDate *)deadline {
    if (!self.forwards[port]) return;
    if (localPortAccepts(port.intValue)) {
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[NSString stringWithFormat:@"vnc://localhost:%@", port]]];
        return;
    }
    if (deadline.timeIntervalSinceNow <= 0) {
        [self failed:@"The relay did not answer in time."];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self openScreenSharingOnPort:port before:deadline];
    });
}

- (void)stopForwards {
    NSArray<NSTask *> *running = self.forwards.allValues;
    [self.forwards removeAllObjects];
    for (NSTask *forward in running) [forward terminate];
}

// `-J` would not do: ssh runs the jump with the user's default keys and port
// 22, not this app's relay key and port, so the hop is a ProxyCommand.
- (void)runInTerminal:(NSString *)program portFlag:(NSString *)portFlag peer:(DDPeer *)peer {
    if (!self.relay || !publicKey(kTunnelKey)) return;
    NSString *(^commandLine)(NSArray<NSString *> *) = ^(NSArray<NSString *> *arguments) {
        NSMutableArray<NSString *> *quoted = [NSMutableArray array];
        for (NSString *argument in arguments) [quoted addObject:DDShellQuote(argument)];
        return [quoted componentsJoinedByString:@" "];
    };
    NSArray<NSString *> *hop = [self relayArgumentsWithKey:kTunnelKey options:@[@"-W", @"%h:%p"]];
    NSString *command = commandLine(@[
        program, @"-i", supportFile(kTunnelKey), @"-o", @"IdentitiesOnly=yes",
        @"-o", [@"ProxyCommand=/usr/bin/ssh " stringByAppendingString:commandLine(hop)],
        portFlag, @(peer.sshPort).stringValue, [NSUserName() stringByAppendingString:@"@localhost"]]);

    NSString *source = [NSString stringWithFormat:
        @"tell application \"Terminal\"\nactivate\ndo script \"%@\"\nend tell", DDAppleScriptEscape(command)];
    NSDictionary *error = nil;
    if (![[[NSAppleScript alloc] initWithSource:source] executeAndReturnError:&error])
        [self failed:[NSString stringWithFormat:@"Could not open Terminal: %@", error[NSAppleScriptErrorMessage]]];
}

- (void)sshPeer:(DDPeer *)peer {
    [self runInTerminal:@"ssh" portFlag:@"-p" peer:peer];
}

- (void)sftpPeer:(DDPeer *)peer {
    [self runInTerminal:@"sftp" portFlag:@"-P" peer:peer];
}

@end
