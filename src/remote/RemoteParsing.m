#import "RemoteParsing.h"

static BOOL matches(NSString *value, NSString *pattern) {
    return [value rangeOfString:[NSString stringWithFormat:@"^(?:%@)\\z", pattern]
                        options:NSRegularExpressionSearch].location != NSNotFound;
}

// 0 when `text` is not a port number.
static int parsePort(NSString *text) {
    int port = matches(text, @"[0-9]{1,5}") ? text.intValue : 0;
    return port <= UINT16_MAX ? port : 0;
}

@implementation DDRelay

+ (instancetype)relayWithUser:(NSString *)user host:(NSString *)host port:(NSString *)port {
    int number = parsePort(port);
    BOOL validHost = matches(host, @"[A-Za-z0-9_][A-Za-z0-9._-]*") || matches(host, @"[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*");
    if (!validHost || !matches(user, @"[A-Za-z0-9_][A-Za-z0-9._-]*") || number == 0) return nil;
    DDRelay *relay = [[self alloc] init];
    relay->_user = [user copy];
    relay->_host = [host copy];
    relay->_port = number;
    return relay;
}

+ (instancetype)relayWithEndpoint:(NSString *)endpoint {
    NSString *user = @"tunnel", *port = @"22";
    NSString *host = [endpoint stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSRange at = [host rangeOfString:@"@"];
    if (at.location != NSNotFound) {
        user = [host substringToIndex:at.location];
        host = [host substringFromIndex:NSMaxRange(at)];
    }
    NSRange bracket = [host rangeOfString:@"]"], colon = [host rangeOfString:@":" options:NSBackwardsSearch];
    BOOL bracketed = [host hasPrefix:@"["] && bracket.location != NSNotFound;
    BOOL bareIPv6 = !bracketed && [host componentsSeparatedByString:@":"].count > 2;
    if (colon.location != NSNotFound && !bareIPv6 && (!bracketed || colon.location == NSMaxRange(bracket))) {
        port = [host substringFromIndex:NSMaxRange(colon)];
        host = [host substringToIndex:colon.location];
    }
    if ([host hasPrefix:@"["] && [host hasSuffix:@"]"]) host = [host substringWithRange:NSMakeRange(1, host.length - 2)];
    return [self relayWithUser:user host:host port:port];
}

- (NSString *)endpoint {
    NSString *host = [self.host containsString:@":"] ? [NSString stringWithFormat:@"[%@]", self.host] : self.host;
    return [NSString stringWithFormat:@"%@@%@:%d", self.user, host, self.port];
}

- (NSString *)destination {
    return [NSString stringWithFormat:@"%@@%@", self.user, self.host];
}

@end

@implementation DDPeer

+ (NSArray<DDPeer *> *)peersFromListing:(NSString *)listing {
    NSMutableArray<DDPeer *> *peers = [NSMutableArray array];
    for (NSString *line in [listing componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSArray<NSString *> *fields = [line componentsSeparatedByString:@"\t"];
        if (fields.count < 4 || parsePort(fields[1]) == 0) continue;
        DDPeer *peer = [[DDPeer alloc] init];
        peer->_name    = fields[0].length ? fields[0] : @"Mac";
        peer->_sshPort = parsePort(fields[1]);
        peer->_vncPort = parsePort(fields[2]);
        peer->_online  = [fields[3] isEqualToString:@"1"];
        [peers addObject:peer];
    }
    return peers;
}

@end

static NSArray<NSString *> *linesOf(NSString *output) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in [output componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (trimmed.length) [lines addObject:trimmed];
    }
    return lines;
}

static BOOL isVerboseLine(NSString *line) {
    for (NSString *prefix in @[@"debug1:", @"Authenticated to ", @"Transferred: ", @"Bytes per second: "])
        if ([line hasPrefix:prefix]) return YES;
    return NO;
}

NSString *DDFriendlySSHError(NSString *output) {
    NSArray<NSArray<NSString *> *> *known = @[
        @[@"remote port forwarding failed", @"Relay port already in use"],
        @[@"could not resolve",             @"Relay host not found"],
        @[@"permission denied",             @"Relay rejected the key"],
        @[@"host key verification failed",  @"Relay host key changed"],
        @[@"dd-list-peers: ",               @"dd-list-peers is missing on the relay"],
        @[@"connection refused",            @"Relay unreachable"],
        @[@"timed out",                     @"Relay unreachable"],
        @[@"no route to host",              @"Relay unreachable"],
        @[@"network is unreachable",        @"Relay unreachable"],
    ];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in linesOf(output)) if (!isVerboseLine(line)) [lines addObject:line];
    NSString *text = [lines componentsJoinedByString:@"\n"];
    for (NSArray<NSString *> *pair in known)
        if ([text localizedCaseInsensitiveContainsString:pair[0]]) return pair[1];
    // Warnings come first; what ended the connection comes last.
    return lines.lastObject;
}

NSUInteger DDAcceptedForwards(NSString *output) {
    NSUInteger count = 0;
    for (NSString *line in linesOf(output))
        if ([line hasPrefix:@"debug1: remote forward success for:"]) count++;
    return count;
}
