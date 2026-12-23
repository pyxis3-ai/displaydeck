#import "WindowTransparency.h"
#import "DDUtil.h"
#import "protocol.h"
#import <AppKit/AppKit.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/un.h>
#include <unistd.h>

extern int csr_check(uint32_t mask);
static const uint32_t kCSRAllowTaskForPID = 1 << 2;

NSString *const DDTransparencyEnabledKey = @"TransparencyEnabled";
NSString *const DDTransparencyBlurKey    = @"FrostedBlur";
static NSString *const kStoreKey   = @"TransparencyByApp";
static NSString *const kAllAppsKey = @"*";

static NSString *const kInstallDir  = @"/Library/DisplayDeck";
static NSString *const kLoaderPath  = @"/Library/DisplayDeck/loader";

static const int kMaxBlurRadius = 28;
static const float kOpaque = 0.999f;
static const NSTimeInterval kSyncInterval = 2.0;

@interface WindowTransparency ()
@property (nonatomic, strong) NSMutableSet<NSNumber *> *pinnedWindowIDs;
@property (nonatomic, copy) NSDictionary<NSNumber *, NSNumber *> *appliedAlpha;
@property (nonatomic, strong) NSTimer *syncTimer;
@property (nonatomic) BOOL applyFailing;
@property (nonatomic) BOOL loadingBackend;
@end

@implementation DDWindow
@end

@implementation DDAppWindows
@end

@implementation WindowTransparency

+ (instancetype)shared {
    static WindowTransparency *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[WindowTransparency alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _pinnedWindowIDs = [NSMutableSet set];
        _appliedAlpha = @{};
    }
    return self;
}

#pragma mark - Dock helper

+ (NSString *)unsupportedReason {
    if (csr_check(kCSRAllowTaskForPID) != 0) return @"Needs System Integrity Protection off";
    char arguments[1024] = "";
    size_t length = sizeof arguments;
    sysctlbyname("kern.bootargs", arguments, &length, NULL, 0);
    if (!strstr(arguments, "-arm64e_preview_abi")) return @"Needs the -arm64e_preview_abi boot argument";
    return nil;
}

static int connectToBackend(void) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    // The Dock can restart at any moment; writing to it then must not kill this app.
    int on = 1;
    struct timeval limit = { .tv_sec = 1 };
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit);
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    snprintf(address.sun_path, sizeof address.sun_path, DD_SA_SOCKET_PATH_FORMAT, NSUserName().UTF8String);
    if (connect(fd, (struct sockaddr *)&address, sizeof address) == 0) return fd;
    close(fd);
    return -1;
}

static BOOL backendResponds(void) {
    int fd = connectToBackend();
    if (fd < 0) return NO;
    close(fd);
    return YES;
}

- (BOOL)backendAvailable {
    return backendResponds();
}

static NSString *bundledFile(NSString *name) {
    return [[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"sa"] stringByAppendingPathComponent:name];
}

// One rule per user of this Mac, by number so that it survives a renamed account.
static NSString *sudoersPath(void) {
    return [NSString stringWithFormat:@"/etc/sudoers.d/displaydeck-%d", getuid()];
}

static BOOL helperIsInstalled(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    for (NSString *name in @[@"loader", @"payload"])
        if (![files contentsEqualAtPath:bundledFile(name) andPath:[kInstallDir stringByAppendingPathComponent:name]]) return NO;
    return [files fileExistsAtPath:sudoersPath()];
}

static BOOL installHelper(NSError **error) {
    NSString *rule = [NSString stringWithFormat:@"#%d ALL=(root) NOPASSWD: %@", getuid(), kLoaderPath];
    // A sudoers file with a mistake in it can lock everyone out of sudo, so it
    // is checked before it is put in place.
    return DDRunPrivilegedShell([NSString stringWithFormat:
        @"set -e\n"
        @"/usr/bin/install -d -o root -g wheel -m 755 %@\n"
        @"/usr/bin/install -o root -g wheel -m 755 %@ %@ %@\n"
        @"rule=$(/usr/bin/mktemp)\n"
        @"echo %@ > \"$rule\"\n"
        @"/usr/sbin/visudo -cqf \"$rule\"\n"
        @"/usr/bin/install -o root -g wheel -m 440 \"$rule\" %@\n"
        // Releases up to 2.8.22 had a single rule, for whoever installed last.
        @"/bin/rm -f \"$rule\" /etc/sudoers.d/displaydeck",
        kInstallDir, DDShellQuote(bundledFile(@"loader")), DDShellQuote(bundledFile(@"payload")), kInstallDir,
        DDShellQuote(rule), sudoersPath()], error);
}

static BOOL runTask(NSString *path, NSArray<NSString *> *arguments) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:path];
    task.arguments = arguments;
    task.standardOutput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:NULL]) return NO;
    [task waitUntilExit];
    return task.terminationStatus == 0;
}

static BOOL inject(int attempts) {
    for (int i = 0; i < attempts; i++) {
        if (i) usleep(300000);
        runTask(@"/usr/bin/sudo", @[@"-n", kLoaderPath]);
        if (backendResponds()) return YES;
    }
    return NO;
}

static BOOL restartDockAndInject(void) {
    pid_t dock = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"].firstObject.processIdentifier;
    if (dock > 0 && kill(dock, SIGTERM) != 0) return NO;
    // Until it is gone, the old Dock would answer in place of the new one.
    for (int i = 0; i < 50 && dock > 0 && kill(dock, 0) == 0; i++) usleep(100000);
    return inject(20);
}

- (void)loadBackend {
    if (self.loadingBackend || WindowTransparency.unsupportedReason) return;
    BOOL installed = helperIsInstalled(), running = backendResponds();
    if (installed && running) return;

    NSError *error = nil;
    if (!installed && !installHelper(&error)) {
        if (!DDErrorIsCancellation(error))
            [self failed:[NSString stringWithFormat:@"The Dock helper was not installed: %@", error.localizedDescription]];
        return;
    }
    // A payload already in the Dock stays there until the Dock restarts.
    [self loadInBackground:^BOOL { return (!running && inject(3)) || restartDockAndInject(); }
                 onFailure:^{ [self failed:@"The Dock helper did not load."]; }];
}

- (void)failed:(NSString *)message {
    DDLog(@"%@", message);
    if (self.onFailure) self.onFailure(message);
}

- (void)loadInBackground:(BOOL (^)(void))load onFailure:(void (^)(void))onFailure {
    self.loadingBackend = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL loaded = load();
        dispatch_async(dispatch_get_main_queue(), ^{
            self.loadingBackend = NO;
            if (loaded) [self syncWindows];
            else        onFailure();
            if (self.onChange) self.onChange();
        });
    });
}

#pragma mark - Windows

- (NSArray<DDAppWindows *> *)appsWithWindows {
    CGWindowListOption opts = kCGWindowListOptionAll |
                             kCGWindowListExcludeDesktopElements;
    CFArrayRef list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID);
    if (!list) return @[];

    NSDictionary<NSString *, NSNumber *> *store = [self store];
    NSMutableDictionary<NSNumber *, NSRunningApplication *> *running = [NSMutableDictionary dictionary];
    for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications)
        running[@(a.processIdentifier)] = a;

    pid_t selfPID = NSProcessInfo.processInfo.processIdentifier;
    NSMutableDictionary<NSNumber *, DDAppWindows *> *byPID = [NSMutableDictionary dictionary];
    NSMutableArray<DDAppWindows *> *order = [NSMutableArray array];

    CFIndex count = CFArrayGetCount(list);
    for (CFIndex i = 0; i < count; i++) {
        NSDictionary *info = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);

        uint32_t wid = [(NSNumber *)info[(__bridge NSString *)kCGWindowNumber] unsignedIntValue];
        BOOL isPinned = [self.pinnedWindowIDs containsObject:@(wid)];

        NSNumber *layer = info[(__bridge NSString *)kCGWindowLayer];
        if (layer.intValue != 0 && !isPinned) continue;

        NSNumber *pidNum = info[(__bridge NSString *)kCGWindowOwnerPID];
        if (!pidNum || pidNum.intValue == selfPID) continue;

        CGRect bounds = CGRectZero;
        CGRectMakeWithDictionaryRepresentation(
            (__bridge CFDictionaryRef)info[(__bridge NSString *)kCGWindowBounds], &bounds);
        if (bounds.size.width < 80 || bounds.size.height < 80) continue;

        float alpha = [(NSNumber *)info[(__bridge NSString *)kCGWindowAlpha] floatValue];
        if (alpha <= 0.0f) continue;

        NSRunningApplication *owner = running[pidNum];
        BOOL onScreen = [info[(__bridge NSString *)kCGWindowIsOnscreen] boolValue];
        if (!onScreen && owner.activationPolicy != NSApplicationActivationPolicyRegular) continue;

        DDWindow *w = [[DDWindow alloc] init];
        w.windowID = wid;
        w.alpha    = alpha;

        DDAppWindows *app = byPID[pidNum];
        if (!app) {
            app = [[DDAppWindows alloc] init];
            app.pid     = pidNum.intValue;
            app.name    = info[(__bridge NSString *)kCGWindowOwnerName] ?: @"Unknown";
            app.key     = owner.bundleIdentifier ?: app.name;
            app.alpha   = (store[app.key] ?: store[kAllAppsKey] ?: @1).floatValue;
            app.windows = @[];
            byPID[pidNum] = app;
            [order addObject:app];
        }
        if (isPinned) app.pinned = YES;
        app.windows = [app.windows arrayByAddingObject:w];
    }
    CFRelease(list);

    [order sortUsingComparator:^NSComparisonResult(DDAppWindows *a, DDAppWindows *b) {
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
    return order;
}

static BOOL sendMessage(DDSAMessage message) {
    message.length = DD_SA_MESSAGE_LENGTH;
    int fd = connectToBackend();
    if (fd < 0) return NO;
    ssize_t sent = send(fd, &message, sizeof message, 0);
    close(fd);
    return sent == sizeof message;
}

static BOOL applyBlur(float alpha, uint32_t windowID) {
    int32_t radius = DDPreference(DDTransparencyBlurKey) ? (int32_t)lroundf((1.0f - alpha) * kMaxBlurRadius) : 0;
    return sendMessage((DDSAMessage){ .opcode = DDSAWindowBlur, .window = windowID, .blurRadius = radius });
}

static BOOL applyAlpha(float alpha, uint32_t windowID) {
    return sendMessage((DDSAMessage){ .opcode = DDSAWindowAlpha, .window = windowID, .alpha = alpha }) &&
           (!DDPreference(DDTransparencyBlurKey) || applyBlur(alpha, windowID));
}

static BOOL applyLevel(CGWindowLevelKey level, uint32_t windowID) {
    return sendMessage((DDSAMessage){ .opcode = DDSAWindowLevel, .window = windowID, .level = CGWindowLevelForKey(level) });
}

- (NSDictionary<NSString *, NSNumber *> *)store {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:kStoreKey] ?: @{};
}

- (float)alphaForAllApps {
    return ([self store][kAllAppsKey] ?: @1).floatValue;
}

- (void)setApplyFailing:(BOOL)applyFailing {
    if (applyFailing && !_applyFailing) DDLog(@"window transparency changes are not taking effect");
    _applyFailing = applyFailing;
}

// Brings every window in line with its app's stored alpha: windows that
// appeared since the last pass, and ones the backend did not actually change.
- (void)syncWindows {
    [self updateSyncTimer];
    if ([self store].count == 0 && self.appliedAlpha.count == 0) return;
    BOOL failing = NO, enabled = DDPreference(DDTransparencyEnabledKey);
    NSMutableDictionary<NSNumber *, NSNumber *> *applied = [NSMutableDictionary dictionary];
    for (DDAppWindows *app in [self appsWithWindows]) {
        float target = enabled ? app.alpha : 1.0f;
        for (DDWindow *w in app.windows) {
            NSNumber *prev = self.appliedAlpha[@(w.windowID)];
            if (!prev && target >= kOpaque) continue;
            if (prev && fabsf(prev.floatValue - target) < 0.005f) {
                applied[@(w.windowID)] = prev;
                if (fabsf(w.alpha - target) <= 0.02f) continue;
                failing = YES;
            }
            if (applyAlpha(target, w.windowID)) applied[@(w.windowID)] = @(target);
            else                                failing = YES;
        }
    }
    self.appliedAlpha = applied;
    self.applyFailing = failing;
}

- (void)updateSyncTimer {
    BOOL needed = NO;
    for (NSNumber *v in [self store].allValues) if (v.floatValue < kOpaque) needed = DDPreference(DDTransparencyEnabledKey);
    if (needed == (self.syncTimer != nil)) return;
    [self.syncTimer invalidate];
    self.syncTimer = nil;
    if (!needed) return;
    self.syncTimer = [NSTimer timerWithTimeInterval:kSyncInterval target:self
                                           selector:@selector(syncWindows) userInfo:nil repeats:YES];
    self.syncTimer.tolerance = kSyncInterval / 4;
    [NSRunLoop.mainRunLoop addTimer:self.syncTimer forMode:NSRunLoopCommonModes];
}

// The Dock drops the payload when it restarts, so it may need loading again.
- (void)workspaceChanged:(NSNotification *)note {
    (void)note;
    if ([self store].count == 0 || self.loadingBackend) return;
    if (backendResponds()) [self syncWindows];
    else if (!WindowTransparency.unsupportedReason && helperIsInstalled())
        [self loadInBackground:^BOOL { return inject(1); }
                     onFailure:^{ DDLog(@"the Dock helper did not load again"); }];
}

- (void)startLiveUpdates {
    NSNotificationCenter *nc = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSNotificationName name in @[NSWorkspaceDidLaunchApplicationNotification,
                                      NSWorkspaceDidActivateApplicationNotification,
                                      NSWorkspaceActiveSpaceDidChangeNotification]) {
        [nc addObserver:self selector:@selector(workspaceChanged:) name:name object:nil];
    }
    [self syncWindows];
}

- (void)saveStore:(NSDictionary<NSString *, NSNumber *> *)store {
    [NSUserDefaults.standardUserDefaults setObject:store forKey:kStoreKey];
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:DDTransparencyEnabledKey];
    [self syncWindows];
}

- (void)setAlpha:(float)alpha forApp:(pid_t)pid {
    for (DDAppWindows *app in [self appsWithWindows]) {
        if (app.pid != pid) continue;
        NSMutableDictionary *store = [[self store] mutableCopy];
        store[app.key] = @(alpha);
        [self saveStore:store];
        return;
    }
}

- (void)setAlphaForAllApps:(float)alpha {
    [self saveStore:alpha < kOpaque ? @{ kAllAppsKey: @(alpha) } : @{}];
}

- (void)preferencesChanged {
    [self syncWindows];
    [self.appliedAlpha enumerateKeysAndObjectsUsingBlock:^(NSNumber *wid, NSNumber *alpha, BOOL *stop) {
        (void)stop;
        applyBlur(alpha.floatValue, wid.unsignedIntValue);
    }];
}

- (BOOL)setPinned:(BOOL)pinned forApp:(pid_t)pid {
    BOOL done = NO;
    for (DDAppWindows *app in [self appsWithWindows]) {
        if (app.pid != pid) continue;
        for (DDWindow *w in app.windows) {
            if (!applyLevel(pinned ? kCGFloatingWindowLevelKey : kCGNormalWindowLevelKey, w.windowID)) continue;
            done = YES;
            if (pinned) [self.pinnedWindowIDs addObject:@(w.windowID)];
            else        [self.pinnedWindowIDs removeObject:@(w.windowID)];
        }
    }
    if (!done) DDLog(@"could not change the window level of process %d", pid);
    return done;
}

- (void)restoreWindowsForQuit {
    [self.syncTimer invalidate];
    self.syncTimer = nil;
    [self.appliedAlpha enumerateKeysAndObjectsUsingBlock:^(NSNumber *wid, NSNumber *alpha, BOOL *stop) {
        (void)stop;
        if (alpha.floatValue < kOpaque) applyAlpha(1.0f, wid.unsignedIntValue);
    }];
    for (NSNumber *wid in self.pinnedWindowIDs) applyLevel(kCGNormalWindowLevelKey, wid.unsignedIntValue);
}

@end
