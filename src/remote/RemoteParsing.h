#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Where the relay is. Only a value that is safe to hand to ssh and to a shell
// can become one.
@interface DDRelay : NSObject
@property (nonatomic, copy, readonly) NSString *user;
@property (nonatomic, copy, readonly) NSString *host;
@property (nonatomic, readonly) int port;
@property (nonatomic, copy, readonly) NSString *endpoint;    // user@host:port
@property (nonatomic, copy, readonly) NSString *destination; // user@host

+ (nullable instancetype)relayWithUser:(NSString *)user host:(NSString *)host port:(NSString *)port;
// [user@]host[:port], with an IPv6 address in brackets when a port follows it.
+ (nullable instancetype)relayWithEndpoint:(NSString *)endpoint;
@end

// Another Mac connected to the same relay.
@interface DDPeer : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, readonly) int sshPort;
@property (nonatomic, readonly) int vncPort; // 0 when it does not share its screen
@property (nonatomic, readonly) BOOL online;

// One Mac per line: name, ssh port, vnc port and online flag, separated by tabs.
+ (NSArray<DDPeer *> *)peersFromListing:(NSString *)listing;
@end

// These read what `ssh -v` printed.
NSString * _Nullable DDFriendlySSHError(NSString *output);
NSUInteger DDAcceptedForwards(NSString *output);

NS_ASSUME_NONNULL_END
