#import <Foundation/Foundation.h>
#import "BBNativeOrderProbe.inc"

@interface ProbeTestMessage : NSObject
@property NSString *guid;
@property NSDate *time;
@property long long messageID;
@property BOOL isFromMe;
@property BOOL isSent;
@property BOOL isDelivered;
@property NSString *text;
@end
@implementation ProbeTestMessage
- (id)_imMessageItem { return self; }
@end
@interface ProbeTestItem : NSObject
@property ProbeTestMessage *message;
@end
@implementation ProbeTestItem
- (id)_item { return self.message; }
- (NSDate *)time { return self.message.time; }
@end
static NSUInteger checks = 0;
static void check(BOOL condition, NSString *label) {
    checks++;
    if (!condition) { fprintf(stderr, "FAIL: %s\n", label.UTF8String); exit(1); }
}
static ProbeTestItem *item(NSString *guid) {
    ProbeTestMessage *m = [ProbeTestMessage new];
    m.guid = guid; m.time = [NSDate dateWithTimeIntervalSince1970:100];
    m.messageID = 101; m.isFromMe = YES; m.isSent = YES; m.isDelivered = YES;
    m.text = @"PRIVATE_MESSAGE_CONTENT_SHOULD_NOT_APPEAR";
    ProbeTestItem *i = [ProbeTestItem new]; i.message = m; return i;
}
static NSMutableArray *probeCallbacks;
@interface ProbeTestChat : NSObject
@property NSString *guid;
@property NSArray *chatItems;
@end
@implementation ProbeTestChat
@end
@interface IMChatRegistry : NSObject
+ (instancetype)sharedInstance;
- (id)existingChatWithGUID:(NSString *)guid;
@end
@implementation IMChatRegistry
+ (instancetype)sharedInstance {
    static IMChatRegistry *registry; if (!registry) registry = [IMChatRegistry new]; return registry;
}
- (id)existingChatWithGUID:(NSString *)guid {
    ProbeTestChat *chat = [ProbeTestChat new]; chat.guid = guid; chat.chatItems = @[]; return chat;
}
@end
@interface IMChatHistoryController : NSObject
+ (instancetype)sharedInstance;
- (void)loadMessageWithGUID:(NSString *)guid completionBlock:(void (^)(id))completion;
@end
@implementation IMChatHistoryController
+ (instancetype)sharedInstance {
    static IMChatHistoryController *history; if (!history) history = [IMChatHistoryController new]; return history;
}
- (void)loadMessageWithGUID:(NSString *)guid completionBlock:(void (^)(id))completion {
    [probeCallbacks addObject:[^{ completion([item(guid) message]); } copy]];
    if (probeCallbacks.count == 8) @throw [NSException exceptionWithName:@"SyntheticLoaderFailure" reason:@"after accepting callback" userInfo:nil];
}
@end
int main(void) { @autoreleasepool {
    NSMutableArray *anchors = [NSMutableArray array];
    for (NSUInteger i = 1; i <= 8; i++) [anchors addObject:[NSString stringWithFormat:@"00000000-0000-4000-8000-%012lu", (unsigned long)i]];
    check(BBProbeValidRequest(@{@"chatGuid": @"iMessage;-;synthetic", @"anchors": anchors}), @"valid bounded request");
    check(!BBProbeValidRequest(@{@"chatGuid": @"", @"anchors": anchors}), @"empty chat rejected");
    check(!BBProbeValidRequest(@{@"chatGuid": @"x", @"anchors": @[anchors[0]]}), @"short target set rejected");
    NSMutableArray *duplicates = [anchors mutableCopy]; duplicates[7] = duplicates[0];
    check(!BBProbeValidRequest(@{@"chatGuid": @"x", @"anchors": duplicates}), @"duplicates rejected");
    NSMutableArray *invalid = [anchors mutableCopy]; invalid[7] = @"not-a-guid";
    check(!BBProbeValidRequest(@{@"chatGuid": @"x", @"anchors": invalid}), @"malformed identity rejected");
    NSDictionary *projection = BBProbeOrderedItems(@[item(anchors[1]), item(anchors[0]), item(anchors[1]), item(@"unrelated")], anchors);
    NSArray *sequence = projection[@"sequence"];
    check([sequence count] == 3, @"only exact targets included; duplicate parts retained");
    check([sequence[0][@"target_slot"] integerValue] == 1 && [sequence[1][@"target_slot"] integerValue] == 0 && [sequence[2][@"target_slot"] integerValue] == 1, @"native array order preserved without sorting");
    check(![projection[@"all_targets_present"] boolValue] && [projection[@"targets_seen"] integerValue] == 2, @"incomplete loaded window explicit");
    NSDictionary *message = BBProbeMessage([item(anchors[0]) message], anchors[0], 0);
    check([message[@"present"] boolValue] && [message[@"is_sent"] boolValue] && [message[@"is_delivered"] boolValue], @"exact message scalars projected");
    check([message[@"native_message_id"] integerValue] == 101, @"native numeric ID preserved");
    check(![BBProbeMessage([item(anchors[0]) message], anchors[1], 0)[@"present"] boolValue], @"wrong returned GUID rejected");
    NSData *encoded = [NSJSONSerialization dataWithJSONObject:@{@"projection": projection, @"message": message} options:0 error:nil];
    NSString *json = [[NSString alloc] initWithData:encoded encoding:NSUTF8StringEncoding];
    check([json rangeOfString:@"PRIVATE_MESSAGE_CONTENT"].location == NSNotFound, @"message text never emitted");
    check([json rangeOfString:anchors[0]].location == NSNotFound, @"raw target identifiers represented by slots only");
    NSMutableArray *large = [NSMutableArray array];
    for (NSUInteger i = 0; i < 520; i++) [large addObject:item(@"unrelated")];
    large[519] = item(anchors[0]);
    NSDictionary *bounded = BBProbeOrderedItems(large, anchors);
    check([bounded[@"scan_truncated"] boolValue] && [bounded[@"scanned_start"] integerValue] == 8, @"oversized window bounded and labeled");
    check([bounded[@"targets_seen"] integerValue] == 1, @"bounded tail contains exact target");
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:@"group5-native-order"];
    NSFileManager *fm = [NSFileManager defaultManager];
    check(![fm fileExistsAtPath:root], @"test root must not replace existing data");
    check([fm createDirectoryAtPath:root withIntermediateDirectories:NO attributes:@{NSFilePosixPermissions: @0700} error:nil], @"create private fixture root");
    NSString *requestPath = [root stringByAppendingPathComponent:@"request.json"];
    NSData *request = [NSJSONSerialization dataWithJSONObject:@{@"chatGuid": @"iMessage;-;synthetic", @"anchors": anchors} options:0 error:nil];
    [request writeToFile:requestPath atomically:YES];
    [fm setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:requestPath error:nil];
    probeCallbacks = [NSMutableArray array];
    BBRunNativeOrderProbe();
    NSString *resultPath = [root stringByAppendingPathComponent:@"result.json"];
    NSData *beforeCallbacks = [NSData dataWithContentsOfFile:resultPath];
    check(beforeCallbacks != nil && probeCallbacks.count == 8, @"loader exception produces one terminal result");
    for (void (^callback)(void) in probeCallbacks) callback();
    dispatch_async(dispatch_get_main_queue(), ^{
        NSData *afterCallbacks = [NSData dataWithContentsOfFile:resultPath];
        BOOL unchanged = [beforeCallbacks isEqualToData:afterCallbacks];
        [fm removeItemAtPath:root error:nil];
        check(unchanged, @"late callbacks cannot overwrite a loader-exception report");
        printf("PASS: %lu native-order checks including loader exception/replayed callbacks\n", (unsigned long)checks);
        exit(0);
    });
    dispatch_main();
} return 0; }
