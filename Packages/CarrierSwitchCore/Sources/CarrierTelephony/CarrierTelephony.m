#import "CarrierTelephony.h"
#import <objc/message.h>

@implementation CSDataSlotDetection
@end

static id _Nullable CSKey(id obj, NSString *key) {
    if (!obj) {
        return nil;
    }
    @try {
        return [obj valueForKey:key];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

static NSInteger CSInt(id value) {
    if ([value isKindOfClass:NSNumber.class] || [value isKindOfClass:NSString.class]) {
        return [value integerValue];
    }
    return 0;
}

static BOOL CSBool(id value) {
    return [value isKindOfClass:NSNumber.class] && [value boolValue];
}

static CSDataSlotDetection *CSMake(NSInteger slot, NSString *source, NSString *detail) {
    CSDataSlotDetection *result = [CSDataSlotDetection new];
    result.slot = slot;
    result.source = source ?: @"";
    result.detail = detail ?: @"";
    return result;
}

static id _Nullable CSInvoke(id target, NSString *selName, NSError **outError) {
    SEL sel = NSSelectorFromString(selName);
    NSMethodSignature *sig = [target respondsToSelector:sel] ? [target methodSignatureForSelector:sel] : nil;
    if (!sig || sig.numberOfArguments != 3 || sig.methodReturnType[0] != '@') {
        return nil;
    }
    @try {
        return ((id (*)(id, SEL, NSError **))objc_msgSend)(target, sel, outError);
    } @catch (__unused NSException *e) {
        return nil;
    }
}

static id _Nullable CSNetworkInfo(void) {
    static id info;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @try {
            info = [NSClassFromString(@"CTTelephonyNetworkInfo") new];
        } @catch (__unused NSException *e) {}
    });
    return info;
}

NSString *_Nullable CSCurrentDataServiceIdentifier(void) {
    id sid = CSKey(CSNetworkInfo(), @"dataServiceIdentifier");
    return [sid isKindOfClass:NSString.class] && [sid length] > 0 ? sid : nil;
}

NSInteger CSFindDescriptorSlot(id _Nullable node, NSString *serviceID, NSUInteger depth) {
    if (!node || depth > 6 || [node isKindOfClass:NSString.class] ||
        [node isKindOfClass:NSNumber.class] || [node isKindOfClass:NSData.class]) {
        return 0;
    }
    if ([node isKindOfClass:NSDictionary.class]) {
        for (id key in (NSDictionary *)node) {
            NSInteger slot = CSFindDescriptorSlot(key, serviceID, depth + 1)
                ?: CSFindDescriptorSlot(node[key], serviceID, depth + 1);
            if (slot) {
                return slot;
            }
        }
        return 0;
    }
    if ([node isKindOfClass:NSArray.class] || [node isKindOfClass:NSSet.class]) {
        for (id child in (id<NSFastEnumeration>)node) {
            NSInteger slot = CSFindDescriptorSlot(child, serviceID, depth + 1);
            if (slot) {
                return slot;
            }
        }
        return 0;
    }
    id ident = CSKey(node, @"identifier");
    if ([ident isKindOfClass:NSString.class] && [ident isEqualToString:serviceID]) {
        NSInteger slot = CSInt(CSKey(node, @"instance"));
        if (slot == 1 || slot == 2) {
            return slot;
        }
    }
    id children = CSKey(node, @"descriptors");
    return (children && children != node) ? CSFindDescriptorSlot(children, serviceID, depth + 1) : 0;
}

CSDataSlotDetection *CSDetectActiveDataSlot(void) {
    NSString *lastError = nil;
    id client = nil;
    @try {
        client = [NSClassFromString(@"CoreTelephonyClient") new];
    } @catch (NSException *e) {
        lastError = e.reason;
    }

    if (client) {
        NSError *err = nil;
        id cur = CSInvoke(client, @"getCurrentDataSubscriptionContextSync:", &err);
        NSInteger slot = CSInt(CSKey(cur, @"slotID"));
        if ((slot == 1 || slot == 2) && CSBool(CSKey(cur, @"isSimPresent"))) {
            return CSMake(slot, @"current-data-context", @"");
        }
        if (err) {
            lastError = err.localizedDescription;
        }

        err = nil;
        id raw = CSKey(CSInvoke(client, @"getSubscriptionInfoWithError:", &err), @"subscriptions");
        if (err) {
            lastError = err.localizedDescription;
        }
        NSArray *subs = [raw isKindOfClass:NSArray.class] ? raw
            : [raw isKindOfClass:NSSet.class] ? [raw allObjects]
            : [raw isKindOfClass:NSDictionary.class] ? [raw allValues]
            : nil;

        NSInteger present = 0;
        NSInteger only = 0;
        for (id ctx in subs) {
            NSInteger s = CSInt(CSKey(ctx, @"slotID"));
            if ((s != 1 && s != 2) || !CSBool(CSKey(ctx, @"isSimPresent"))) {
                continue;
            }
            present++;
            only = s;
            if (CSBool(CSKey(ctx, @"userDataPreferred"))) {
                return CSMake(s, @"data-preferred-subscription", @"");
            }
        }
        if (present == 1) {
            return CSMake(only, @"single-present-subscription", @"");
        }
    }

    NSString *sid = CSCurrentDataServiceIdentifier();
    if (sid.length > 0) {
        NSInteger slot = CSFindDescriptorSlot(CSKey(CSNetworkInfo(), @"descriptors"), sid, 0);
        if (slot == 1 || slot == 2) {
            return CSMake(slot, @"network-info-descriptor", @"");
        }
    }
    return CSMake(0, @"unknown", lastError ?: @"no data subscription context");
}
