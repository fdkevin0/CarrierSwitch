#import "CarrierTelephony.h"
#import <objc/message.h>

@implementation CSDataSlotDetection
@end

static id _Nullable CSKey(id obj, NSString *key) {
    if (!obj) return nil;
    @try { return [obj valueForKey:key]; } @catch (__unused NSException *e) { return nil; }
}

static NSInteger CSInt(id v) { return ([v isKindOfClass:NSNumber.class] || [v isKindOfClass:NSString.class]) ? [v integerValue] : 0; }
static BOOL CSBool(id v) { return [v isKindOfClass:NSNumber.class] && [v boolValue]; }

static CSDataSlotDetection *CSMake(NSInteger slot, NSString *source, NSString *detail) {
    CSDataSlotDetection *d = [CSDataSlotDetection new];
    d.slot = slot; d.source = source ?: @""; d.detail = detail ?: @"";
    return d;
}

static id _Nullable CSInvoke(id target, NSString *selName, NSError **outError) {
    SEL sel = NSSelectorFromString(selName);
    NSMethodSignature *sig = [target respondsToSelector:sel] ? [target methodSignatureForSelector:sel] : nil;
    if (!sig || sig.numberOfArguments != 3 || sig.methodReturnType[0] != '@') return nil;
    @try { return ((id (*)(id, SEL, NSError **))objc_msgSend)(target, sel, outError); }
    @catch (__unused NSException *e) { return nil; }
}

NSInteger CSFindDescriptorSlot(id _Nullable node, NSString *serviceID, NSUInteger depth) {
    if (!node || depth > 6 || [node isKindOfClass:NSString.class] ||
        [node isKindOfClass:NSNumber.class] || [node isKindOfClass:NSData.class]) return 0;
    if ([node isKindOfClass:NSDictionary.class]) {
        for (id k in (NSDictionary *)node) {
            NSInteger s = CSFindDescriptorSlot(k, serviceID, depth + 1) ?: CSFindDescriptorSlot(node[k], serviceID, depth + 1);
            if (s) return s;
        }
        return 0;
    }
    if ([node isKindOfClass:NSArray.class] || [node isKindOfClass:NSSet.class]) {
        for (id child in (id<NSFastEnumeration>)node) {
            NSInteger s = CSFindDescriptorSlot(child, serviceID, depth + 1);
            if (s) return s;
        }
        return 0;
    }
    id ident = CSKey(node, @"identifier");
    if ([ident isKindOfClass:NSString.class] && [ident isEqualToString:serviceID]) {
        NSInteger s = CSInt(CSKey(node, @"instance"));
        if (s == 1 || s == 2) return s;
    }
    id children = CSKey(node, @"descriptors");
    return (children && children != node) ? CSFindDescriptorSlot(children, serviceID, depth + 1) : 0;
}

NSInteger CSSlotFromServiceID(NSString *sid) {
    const char *s = sid.length == 16 ? sid.UTF8String : NULL;
    if (!s || strlen(s) != 16) return 0;
    for (int i = 0; i < 16; i++) if (!isxdigit((unsigned char)s[i])) return 0;
    unsigned long v = strtoul(s + 8, NULL, 16);
    return (v == 1 || v == 2) ? (NSInteger)v : 0;
}

CSDataSlotDetection *CSDetectActiveDataSlot(void) {
    NSString *lastError = nil;
    id client = nil;
    @try { client = [NSClassFromString(@"CoreTelephonyClient") new]; } @catch (NSException *e) { lastError = e.reason; }

    if (client) {
        NSError *err = nil;
        id cur = CSInvoke(client, @"getCurrentDataSubscriptionContextSync:", &err);
        NSInteger slot = CSInt(CSKey(cur, @"slotID"));
        if ((slot == 1 || slot == 2) && CSBool(CSKey(cur, @"isSimPresent"))) return CSMake(slot, @"current-data-context", @"");
        if (err) lastError = err.localizedDescription;

        err = nil;
        id raw = CSKey(CSInvoke(client, @"getSubscriptionInfoWithError:", &err), @"subscriptions");
        if (err) lastError = err.localizedDescription;
        NSArray *subs = [raw isKindOfClass:NSArray.class] ? raw : [raw isKindOfClass:NSSet.class] ? [raw allObjects]
            : [raw isKindOfClass:NSDictionary.class] ? [raw allValues] : nil;

        NSInteger present = 0, only = 0;
        for (id ctx in subs) {
            NSInteger s = CSInt(CSKey(ctx, @"slotID"));
            if ((s != 1 && s != 2) || !CSBool(CSKey(ctx, @"isSimPresent"))) continue;
            present++; only = s;
            if (CSBool(CSKey(ctx, @"userDataPreferred"))) return CSMake(s, @"data-preferred-subscription", @"");
        }
        if (present == 1) return CSMake(only, @"single-present-subscription", @"");
    }

    static id info;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ @try { info = [NSClassFromString(@"CTTelephonyNetworkInfo") new]; } @catch (__unused NSException *e) {} });
    id sid = CSKey(info, @"dataServiceIdentifier");
    if ([sid isKindOfClass:NSString.class] && [sid length] > 0) {
        NSInteger s = CSFindDescriptorSlot(CSKey(info, @"descriptors"), sid, 0);
        if (s == 1 || s == 2) return CSMake(s, @"network-info-descriptor", @"");
        s = CSSlotFromServiceID(sid);
        if (s == 1 || s == 2) return CSMake(s, @"service-identifier-instance", @"");
    }
    return CSMake(0, @"unknown", lastError ?: @"no data subscription context");
}
