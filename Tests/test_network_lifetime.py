"""Compile the real supported controllers against synthetic socket/scheduler edges.
No connections, injected frameworks, Messages data, or running helpers are used.
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(os.environ.get('BB_HELPER_SOURCE_ROOT', Path(__file__).resolve().parents[1]))
SOCKET = r'''
#import <Foundation/Foundation.h>
@protocol GCDAsyncSocketDelegate
- (void)socketDidDisconnect:(id)sock withError:(NSError *)error;
- (void)socket:(id)sock didConnectToHost:(NSString *)host port:(UInt16)port;
- (void)socket:(id)sock didReadData:(NSData *)data withTag:(long)tag;
@end
@interface GCDAsyncSocket : NSObject
@property(nonatomic, weak) id delegate;
@property NSUInteger reads;
@property NSUInteger writes;
- (id)initWithDelegate:(id)delegate delegateQueue:(dispatch_queue_t)queue;
- (BOOL)connectToHost:(NSString *)host onPort:(uint16_t)port error:(NSError **)error;
- (void)readDataWithTimeout:(NSTimeInterval)t tag:(long)tag;
- (void)readDataToData:(NSData *)data withTimeout:(NSTimeInterval)t maxLength:(NSUInteger)n tag:(long)tag;
- (void)writeData:(NSData *)data withTimeout:(NSTimeInterval)t tag:(long)tag;
- (void)disconnect;
+ (NSData *)LFData;
@end
'''
HARNESS = r'''
#import <Foundation/Foundation.h>
#import <unistd.h>
#import "GCDAsyncSocket.h"
static NSMutableArray *sockets, *retries;
static BOOL failConnect;
static NSUInteger received;
static void TestAfter(dispatch_time_t time, dispatch_queue_t queue, dispatch_block_t block) {
    [retries addObject:[block copy]];
}
#define dispatch_after TestAfter
#import "NetworkController.m"
@implementation GCDAsyncSocket
- (id)initWithDelegate:(id)delegate delegateQueue:(dispatch_queue_t)queue {
    self = [super init]; self.delegate = delegate; [sockets addObject:self]; return self;
}
- (BOOL)connectToHost:(NSString *)host onPort:(uint16_t)port error:(NSError **)error { return !failConnect; }
- (void)readDataWithTimeout:(NSTimeInterval)t tag:(long)tag { self.reads++; }
- (void)readDataToData:(NSData *)data withTimeout:(NSTimeInterval)t maxLength:(NSUInteger)n tag:(long)tag { self.reads++; }
- (void)writeData:(NSData *)data withTimeout:(NSTimeInterval)t tag:(long)tag { self.writes++; }
- (void)disconnect {}
+ (NSData *)LFData { return [@"\n" dataUsingEncoding:NSUTF8StringEncoding]; }
@end
#ifndef FACETIME
@implementation BlueBubblesHelper
+ (instancetype)sharedInstance { static BlueBubblesHelper *helper; if (!helper) helper = [self new]; return helper; }
- (void)handleMessage:(id)sender message:(NSString *)message { received++; }
@end
#endif
#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "check failed line %d: %s\n", __LINE__, #condition); return 1; } } while (0)
static void runRetries(void) {
    NSArray *pending = [retries copy]; [retries removeAllObjects];
    for (dispatch_block_t block in pending) block();
}
int main(int argc, const char **argv) { @autoreleasepool {
    sockets = [NSMutableArray new]; retries = [NSMutableArray new];
    NetworkController *controller = [NetworkController new];
#ifdef FACETIME
    controller.messageReceivedBlock = ^(id sender, NSString *message) { received++; };
#endif
    int scenario = atoi(argv[1]);
    if (scenario == 0) {
        [controller connect]; [controller connect];
        CHECK(sockets.count == 1);
    } else if (scenario == 1) {
        [controller connect]; GCDAsyncSocket *old = sockets.lastObject;
        [controller socketDidDisconnect:old withError:nil];
        [controller socketDidDisconnect:old withError:nil];
        CHECK(retries.count == 1); runRetries(); CHECK(sockets.count == 2);
        [controller socketDidDisconnect:old withError:nil]; CHECK(retries.count == 0);
    } else if (scenario == 2) {
        [controller connect]; GCDAsyncSocket *old = sockets.lastObject;
        [controller socketDidDisconnect:old withError:nil]; [controller connect];
        CHECK(sockets.count == 2); runRetries(); CHECK(sockets.count == 2);
    } else if (scenario == 3 || scenario == 4) {
        [controller connect]; GCDAsyncSocket *old = sockets.lastObject;
        [controller socketDidDisconnect:old withError:nil]; runRetries();
        GCDAsyncSocket *current = sockets.lastObject;
        NSUInteger oldReads = old.reads, currentReads = current.reads;
        if (scenario == 3) {
            [controller socket:old didReadData:[@"{}\n" dataUsingEncoding:NSUTF8StringEncoding] withTag:1];
            CHECK(old.reads == oldReads && current.reads == currentReads && received == 0);
        } else {
            [controller socket:old didConnectToHost:@"localhost" port:45670];
            CHECK(current.writes == 0);
        }
    } else if (scenario == 5) {
        failConnect = YES; [controller connect]; CHECK(retries.count == 1);
        failConnect = NO; runRetries(); CHECK(sockets.count == 2);
        CHECK(((GCDAsyncSocket *)sockets.lastObject).reads == 1);
    }
#ifdef FACETIME
    else if (scenario == 6) {
        [controller connect]; GCDAsyncSocket *old = sockets.lastObject;
        [controller socketDidDisconnect:old withError:nil]; [controller disconnect];
        runRetries(); CHECK(sockets.count == 1);
        [controller socketDidDisconnect:old withError:nil]; CHECK(retries.count == 0);
        [controller connect]; CHECK(sockets.count == 2);
    } else if (scenario == 7) {
        [controller connect]; controller.messageReceivedBlock = nil;
        [controller socket:sockets.lastObject didReadData:[@"{}" dataUsingEncoding:NSUTF8StringEncoding] withTag:1];
    }
#endif
    return 0;
} }
'''

class NetworkLifetimeTests(unittest.TestCase):
    def test_controllers(self):
        for kind, folder in [('messages', 'Messages/MacOS-11+/BlueBubblesHelper'),
                             ('facetime', 'FaceTime/MacOS-11+/BlueBubblesFaceTimeHelper')]:
            target = Path(tempfile.mkdtemp(prefix=f'bb-network-{kind}-', dir='/private/tmp'))
            for name in ['NetworkController.h', 'NetworkController.m']:
                shutil.copyfile(ROOT / folder / name, target / name)
            (target / 'GCDAsyncSocket.h').write_text('#pragma once\n' + SOCKET)
            (target / 'Logging.h').write_text('#define DLog(...) do {} while (0)\n')
            (target / 'BlueBubblesHelper.h').write_text('''#import <Foundation/Foundation.h>
@interface BlueBubblesHelper : NSObject
+ (instancetype)sharedInstance;
- (void)handleMessage:(id)sender message:(NSString *)message;
@end
''')
            (target / 'main.m').write_text(HARNESS)
            (target / 'Info.plist').write_text('''<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.bubblebeam.network</string></dict></plist>
''')
            args = ['clang', '-fobjc-arc', '-fblocks', '-framework', 'Foundation', '-I', str(target),
                    '-Wl,-sectcreate,__TEXT,__info_plist,' + str(target / 'Info.plist')]
            if kind == 'facetime': args += ['-DFACETIME=1']
            subprocess.run(args + [str(target / 'main.m'), '-o', str(target / 'test')], check=True, capture_output=True)
            for scenario in range(8 if kind == 'facetime' else 6):
                with self.subTest(kind=kind, scenario=scenario):
                    result = subprocess.run([str(target / 'test'), str(scenario)], capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)

if __name__ == '__main__': unittest.main()
