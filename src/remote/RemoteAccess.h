#import <Foundation/Foundation.h>
#import "RemoteParsing.h"

NS_ASSUME_NONNULL_BEGIN

// Main thread only.
@interface RemoteAccess : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly, getter=isEnabled) BOOL enabled;
@property (nonatomic, readonly, getter=isConnected) BOOL connected;
@property (nonatomic, copy, readonly, nullable) NSString *lastError;
@property (nonatomic) BOOL keepAwake;
@property (nonatomic, readonly, nullable) DDRelay *relay;
@property (nonatomic, readonly) int sshPort;
@property (nonatomic, readonly) int vncPort;
@property (nonatomic, copy, readonly) NSArray<DDPeer *> *peers;
@property (nonatomic, copy, readonly, nullable) NSString *peersError;

// Something the menu shows has changed.
@property (nonatomic, copy, nullable) void (^onChange)(void);
// Something the user asked for did not work.
@property (nonatomic, copy, nullable) void (^onFailure)(NSString *message);

- (void)enable;
- (void)disable;
- (void)restoreIfEnabled;
- (void)shutdown;

// Empty removes the relay. NO when it is not a usable address.
- (BOOL)setRelayEndpoint:(NSString *)endpoint;
// The authorized_keys lines to add on the relay, creating the keys if needed.
- (nullable NSString *)authorizedKeysLines;

- (void)refreshPeers;
- (void)screenSharePeer:(DDPeer *)peer;
- (void)sshPeer:(DDPeer *)peer;
- (void)sftpPeer:(DDPeer *)peer;

@end

NS_ASSUME_NONNULL_END
