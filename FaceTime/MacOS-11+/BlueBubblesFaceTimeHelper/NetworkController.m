//
//  NetworkController.m
//  BLUEBUBBLESFACETIMEHELPER
//
//  Created by Samer Shihabi on 11/20/20.
//  Copyright © 2020 BlueBubbleMessaging. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "NetworkController.h"
#import "GCDAsyncSocket.h"
#import "Logging.h"

@implementation NetworkController

@synthesize messageReceivedBlock;


#pragma mark - Singleton

static id sharedInstance = nil;

+ (void)initialize {
  if (self == [NetworkController class]) {
    sharedInstance = [[self alloc] init];
  }
}

+ (NetworkController*)sharedInstance {
  return sharedInstance;
}


#pragma mark - Public methods

#define CLAMP(x, low, high) ({\
  __typeof__(x) __x = (x); \
  __typeof__(low) __low = (low);\
  __typeof__(high) __high = (high);\
  __x > __high ? __high : (__x < __low ? __low : __x);\
  })

- (void)connect {
    connectionWanted = YES;
    if (asyncSocket != nil) return;
    connectionGeneration++;
    reconnectScheduled = NO;
    // we need to get the port to open the server on (to allow multiple users to use the bundle)
    // we'll base this off the users uid (a unique id for each user, starting from 501)
    // we'll subtract 501 to get an id starting at 0, incremented for each user
    // then we add this to the base port to get a unique port for the socket
    int port = CLAMP(45670 + getuid()-501, 45670, 65535);
    DLog("BLUEBUBBLESFACETIMEHELPER: Connecting to socket on port %{public}d", port);
    // connect to socket
    asyncSocket = [[GCDAsyncSocket alloc] initWithDelegate:self delegateQueue:dispatch_get_main_queue()];
    NSError *err = nil;
    if (![asyncSocket connectToHost:@"localhost" onPort:port error:&err]) {
        // If there was an error, it's likely something like "already connected" or "no delegate set"
        DLog("BLUEBUBBLESFACETIMEHELPER: Error connecting to socket: %{public}@", err);
        [self socketDidDisconnect:asyncSocket withError:err];
        return;
    }
    // initiate the 1st read request in anticipation
    [asyncSocket readDataWithTimeout:(-1) tag:(1)];
}



- (void)disconnect {
    connectionWanted = NO;
    connectionGeneration++;
    reconnectScheduled = NO;
    GCDAsyncSocket *socket = asyncSocket;
    asyncSocket = nil;
    [socket setDelegate:nil];
    [socket disconnect];
}

- (void)sendMessage:(NSDictionary*)data {
    NSError *error;
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:data options:0 error:&error];
    NSString *message = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
    // add a newline to the message so back-to-back messages are split and sent correctly
    NSString *jsonMessage = [NSString stringWithFormat:(@"%@\r\n"), message];
    NSData* finalData = [jsonMessage dataUsingEncoding:NSUTF8StringEncoding];
    DLog("BLUEBUBBLESFACETIMEHELPER: Sending data: %{public}@", data);
    [asyncSocket writeData:(finalData) withTimeout:(-1) tag:(1)];
}

- (void)socket:(GCDAsyncSocket *)sock didConnectToHost:(NSString *)host port:(UInt16)port {
    if (!connectionWanted || sock != asyncSocket) return;
    DLog("BLUEBUBBLESFACETIMEHELPER: socket:%{public}p didConnectToHost:%{public}@ port:%{public}hu", sock, host, port);
    NSDictionary *message = @{@"event": @"ping", @"message": @"Helper Connected!"};
    [self sendMessage:message];
}

- (void)socketDidSecure:(GCDAsyncSocket *)sock {
    DLog("BLUEBUBBLESFACETIMEHELPER: socketDidSecure:%{public}p", sock);
}

// called when a message is sent to the server
- (void)socket:(GCDAsyncSocket *)sock didWriteDataWithTag:(long)tag {
    DLog("BLUEBUBBLESFACETIMEHELPER: socket:%p didWriteDataWithTag:%ld", sock, tag);
}

- (void)socket:(GCDAsyncSocket *)sock didReadData:(NSData *)data withTag:(long)tag {
    if (!connectionWanted || sock != asyncSocket) return;
    NSString* str = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    DLog("BLUEBUBBLESFACETIMEHELPER: event: %{public}@ socket:%{public}p didReadData:withTag:%{public}ld", str, sock, tag);
    // initiate a new read request for the next data item
    [sock readDataWithTimeout:(-1) tag:(1)];
    // send the data to the handler
    if (str != nil && messageReceivedBlock != nil) messageReceivedBlock(self, str);
}

- (void)socketDidDisconnect:(GCDAsyncSocket *)sock withError:(NSError *)err {
    if (!connectionWanted || sock == nil || sock != asyncSocket) return;
    [sock setDelegate:nil];
    asyncSocket = nil;
    if (reconnectScheduled) return;
    reconnectScheduled = YES;
    const NSUInteger generation = connectionGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!connectionWanted || connectionGeneration != generation || !reconnectScheduled) return;
        reconnectScheduled = NO;
        [self connect];
    });
}

@end
