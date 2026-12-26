// Temporary, opt-in, read-only native transcript observation. No send/split calls.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <unistd.h>
#import <os/log.h>

static void BBProbeWriteReport(NSDictionary *report, NSString *root) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *path = [root stringByAppendingPathComponent:@"result.json"];
    NSData *output = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
    BOOL ok = output && [output writeToFile:path options:NSDataWritingAtomic error:nil];
    if (ok && ![fm setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:path error:nil]) {
        [fm removeItemAtPath:path error:nil];
        ok = NO;
    }
    os_log(OS_LOG_DEFAULT, "BB_NATIVE_ORDER_PROBE write_ok=%{public}d", ok);
}

static id BBProbeObject(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) return nil;
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 2 || signature.methodReturnType[0] != '@') return nil;
    NSInvocation *call = [NSInvocation invocationWithMethodSignature:signature];
    call.target = object; call.selector = selector;
    [call invoke];
    __unsafe_unretained id value = nil;
    [call getReturnValue:&value];
    return value;
}

static NSNumber *BBProbeNumber(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) return nil;
    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 2 ||
        !strchr("qQiIBcC", signature.methodReturnType[0]) || signature.methodReturnLength > 8) return nil;
    NSInvocation *call = [NSInvocation invocationWithMethodSignature:signature];
    call.target = object; call.selector = selector;
    [call invoke];
    unsigned long long value = 0;
    [call getReturnValue:&value];
    return @(value);
}

static id BBProbeTime(id object) {
    id date = BBProbeObject(object, @"time");
    return [date isKindOfClass:[NSDate class]] ? @([date timeIntervalSince1970]) : [NSNull null];
}

static BOOL BBProbeValidRequest(id request) {
    if (![request isKindOfClass:[NSDictionary class]]) return NO;
    id chat = request[@"chatGuid"], anchors = request[@"anchors"];
    if (![chat isKindOfClass:[NSString class]] || ![chat length] || [chat length] > 256 ||
        ![anchors isKindOfClass:[NSArray class]] || [anchors count] != 8) return NO;
    NSMutableSet *unique = [NSMutableSet set];
    for (id guid in anchors) {
        if (![guid isKindOfClass:[NSString class]] || ![[NSUUID alloc] initWithUUIDString:guid]) return NO;
        [unique addObject:guid];
    }
    return unique.count == 8;
}

static NSDictionary *BBProbeOrderedItems(NSArray *items, NSArray *anchors) {
    if (![items isKindOfClass:[NSArray class]]) return @{@"available": @NO};
    NSUInteger start = items.count > 512 ? items.count - 512 : 0;
    NSMutableArray *sequence = [NSMutableArray array];
    NSMutableIndexSet *seen = [NSMutableIndexSet indexSet];
    for (NSUInteger index = start; index < items.count; index++) {
        id item = items[index];
        id message = BBProbeObject(item, @"message");
        id underlying = BBProbeObject(item, @"_item");
        id guid = BBProbeObject(message, @"guid") ?: BBProbeObject(underlying, @"guid");
        if (![guid isKindOfClass:[NSString class]]) continue;
        NSUInteger slot = [anchors indexOfObject:guid];
        if (slot == NSNotFound) continue;
        [seen addIndex:slot];
        [sequence addObject:@{@"native_index": @(index), @"target_slot": @(slot),
            @"item_class": NSStringFromClass([item class]), @"item_time": BBProbeTime(item),
            @"message_time": BBProbeTime(message), @"underlying_time": BBProbeTime(underlying)}];
    }
    return @{@"available": @YES, @"loaded_item_count": @(items.count),
        @"scanned_start": @(start), @"scan_truncated": @(start != 0),
        @"targets_seen": @(seen.count), @"all_targets_present": @(seen.count == anchors.count),
        @"sequence": sequence};
}

static NSDictionary *BBProbeMessage(id message, NSString *expected, NSUInteger slot) {
    if (!message) return @{@"target_slot": @(slot), @"present": @NO};
    id guid = BBProbeObject(message, @"guid");
    if (![guid isKindOfClass:[NSString class]] || ![guid isEqualToString:expected]) {
        return @{@"target_slot": @(slot), @"present": @NO, @"identity_mismatch": @YES};
    }
    id item = BBProbeObject(message, @"_imMessageItem");
    return @{@"target_slot": @(slot), @"present": @YES,
        @"message_class": NSStringFromClass([message class]), @"message_time": BBProbeTime(message),
        @"underlying_time": BBProbeTime(item),
        @"native_message_id": BBProbeNumber(message, @"messageID") ?: [NSNull null],
        @"is_from_me": BBProbeNumber(message, @"isFromMe") ?: [NSNull null],
        @"is_sent": BBProbeNumber(message, @"isSent") ?: [NSNull null],
        @"is_delivered": BBProbeNumber(message, @"isDelivered") ?: [NSNull null]};
}

static void BBRunNativeOrderProbe(void) {
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:@"group5-native-order"];
    NSString *requestPath = [root stringByAppendingPathComponent:@"request.json"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *rootAttributes = [fm attributesOfItemAtPath:root error:nil];
    NSDictionary *attributes = [fm attributesOfItemAtPath:requestPath error:nil];
    if (![rootAttributes[NSFileType] isEqual:NSFileTypeDirectory] ||
        [rootAttributes[NSFileOwnerAccountID] unsignedIntValue] != getuid() ||
        [rootAttributes[NSFilePosixPermissions] unsignedIntValue] != 0700 ||
        ![attributes[NSFileType] isEqual:NSFileTypeRegular] ||
        [attributes[NSFileOwnerAccountID] unsignedIntValue] != getuid() ||
        [attributes[NSFilePosixPermissions] unsignedIntValue] != 0600 ||
        [attributes[NSFileSize] unsignedLongLongValue] > 4096) return;
    NSData *bytes = [NSData dataWithContentsOfFile:requestPath];
    id request = bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
    if (!BBProbeValidRequest(request)) return;
    // Consume this exact trigger before native lookups: one run per explicit arm.
    if (![fm removeItemAtPath:requestPath error:nil]) return;
    NSArray *anchors = request[@"anchors"];
    NSMutableDictionary *report = [@{@"schema": @1, @"target_count": @(anchors.count)} mutableCopy];
    @try {
        id registry = BBProbeObject(NSClassFromString(@"IMChatRegistry"), @"sharedInstance");
        SEL lookup = NSSelectorFromString(@"existingChatWithGUID:");
        id chat = [registry respondsToSelector:lookup]
            ? ((id (*)(id, SEL, id))objc_msgSend)(registry, lookup, request[@"chatGuid"]) : nil;
        if (!chat || ![BBProbeObject(chat, @"guid") isEqual:request[@"chatGuid"]]) {
            report[@"error"] = @"exact_chat_unavailable";
        } else {
            report[@"before"] = BBProbeOrderedItems(BBProbeObject(chat, @"chatItems"), anchors);
            id history = BBProbeObject(NSClassFromString(@"IMChatHistoryController"), @"sharedInstance");
            SEL load = NSSelectorFromString(@"loadMessageWithGUID:completionBlock:");
            if (![history respondsToSelector:load]) {
                report[@"error"] = @"exact_message_loader_unavailable";
            } else {
                NSMutableArray *rows = [NSMutableArray array];
                NSMutableArray *nativeMessages = [NSMutableArray array];
                for (NSUInteger i = 0; i < anchors.count; i++) [rows addObject:[NSNull null]];
                for (NSUInteger i = 0; i < anchors.count; i++) [nativeMessages addObject:[NSNull null]];
                __block NSUInteger remaining = anchors.count;
                __block BOOL finished = NO;
                void (^finish)(BOOL) = ^(BOOL timedOut) {
                    if (finished) return;
                    finished = YES;
                    report[@"timed_out"] = @(timedOut);
                    report[@"messages"] = rows;
                    @try { report[@"after"] = BBProbeOrderedItems(BBProbeObject(chat, @"chatItems"), anchors); }
                    @catch (NSException *exception) { report[@"order_error"] = @YES; }
                    // This is a comparator observation, not an assertion that
                    // compare: is the visible transcript's authoritative order.
                    if (remaining == 0) {
                        NSMutableArray *slots = [NSMutableArray array];
                        BOOL comparable = YES;
                        SEL compare = NSSelectorFromString(@"compare:");
                        for (NSUInteger index = 0; index < nativeMessages.count; index++) {
                            id m = nativeMessages[index];
                            NSMethodSignature *s = [m methodSignatureForSelector:compare];
                            if (m == [NSNull null] || !s || s.numberOfArguments != 3 || s.methodReturnType[0] != 'q') {
                                comparable = NO; break;
                            }
                            [slots addObject:@(index)];
                        }
                        if (comparable) {
                            @try {
                                [slots sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
                                    long long value = ((long long (*)(id, SEL, id))objc_msgSend)(nativeMessages[a.unsignedIntegerValue], compare, nativeMessages[b.unsignedIntegerValue]);
                                    return value < 0 ? NSOrderedAscending : (value > 0 ? NSOrderedDescending : NSOrderedSame);
                                }];
                                report[@"native_message_compare_slots"] = slots;
                            } @catch (NSException *exception) { report[@"compare_error"] = @YES; }
                        }
                    }
                    BBProbeWriteReport(report, root);
                };
                // Arm termination before any native request can throw or call back.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ finish(YES); });
                @try {
                for (NSUInteger i = 0; i < anchors.count; i++) {
                    NSString *expected = anchors[i];
                    void (^completion)(id) = ^(id message) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (finished || rows[i] != [NSNull null]) return;
                            @try {
                                rows[i] = BBProbeMessage(message, expected, i);
                                if ([rows[i][@"present"] boolValue]) nativeMessages[i] = message;
                            }
                            @catch (NSException *exception) { rows[i] = @{@"target_slot": @(i), @"lookup_error": @YES}; }
                            remaining--;
                            if (remaining == 0) finish(NO);
                        });
                    };
                    ((void (*)(id, SEL, id, id))objc_msgSend)(history, load, expected, completion);
                }
                } @catch (NSException *exception) {
                    report[@"error"] = @"native_lookup_exception";
                    finish(NO);
                }
                return;
            }
        }
    } @catch (NSException *exception) { report[@"error"] = @"native_lookup_exception"; }
    BBProbeWriteReport(report, root);
}
