#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// One channel per serial worker. A long-lived stream never queues touches.
@interface SPAndroidChannel : NSObject
- (nullable instancetype)initWithPort:(int)port token:(NSString *)token;
- (nullable NSData *)call:(NSData *)request touch:(BOOL)touch;
- (void)stream:(NSData *)request
       receive:(void (^)(NSData *))receive
      continueWhile:(BOOL (^)(void))active;
@end

// HTTP/2 chunks can split the length header or contain multiple gRPC records.
@interface SPAndroidRecords : NSObject
- (instancetype)initWithReceiver:(void (^)(NSData *))receiver;
- (BOOL)append:(NSData *)data;
@end

NS_ASSUME_NONNULL_END
