#import "CarrierTelephony.h"
#import <objc/message.h>
#import <objc/runtime.h>

@implementation CSDataSlotDetection
@end

static CSDataSlotDetection *CSMakeDetection(NSInteger slot, NSString *source, NSString *detail)
{
    CSDataSlotDetection *d = [CSDataSlotDetection new];
    d.slot = slot;
    d.source = source ?: @"";
    d.detail = detail ?: @"";
    return d;
}

static id _Nullable CSKey(id obj, NSString *key)
{
    if (!obj) return nil;
    @try { return [obj valueForKey:key]; } @catch (__unused NSException *e) { return nil; }
}

static NSInteger CSInt(id val)
{
    if ([val isKindOfClass:NSNumber.class]) return [val integerValue];
    if ([val isKindOfClass:NSString.class]) return [(NSString *)val integerValue];
    return 0;
}

static BOOL CSBool(id val)
{
    return [val isKindOfClass:NSNumber.class] && [val boolValue];
}

static id _Nullable CSInvokePrivate(id target, NSString *selName, NSError **outError, NSString **outExc)
{
    SEL sel = NSSelectorFromString(selName);
    if (!target || ![target respondsToSelector:sel]) return nil;
    NSMethodSignature *sig = [target methodSignatureForSelector:sel];
    if (!sig || sig.numberOfArguments != 3 || sig.methodReturnType[0] != '@') return nil;
    @try {
        return ((id (*)(id, SEL, NSError **))objc_msgSend)(target, sel, outError);
    } @catch (NSException *e) {
        if (outExc) *outExc = e.reason ?: @"exception";
        return nil;
    }
}

static NSInteger CSFindDescriptorSlot(id node, NSString *serviceID, NSUInteger depth)
{
    if (!node || depth > 6 || [node isKindOfClass:NSString.class] ||
        [node isKindOfClass:NSNumber.class] || [node isKindOfClass:NSData.class]) return 0;

    if ([node isKindOfClass:NSDictionary.class]) {
        for (id k in (NSDictionary *)node) {
            NSInteger s = CSFindDescriptorSlot(k, serviceID, depth + 1)
                       ?: CSFindDescriptorSlot(((NSDictionary *)node)[k], serviceID, depth + 1);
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
    if ([ident isKindOfClass:NSString.class] && [(NSString *)ident isEqualToString:serviceID]) {
        NSInteger s = CSInt(CSKey(node, @"instance"));
        if (s == 1 || s == 2) return s;
    }
    id children = CSKey(node, @"descriptors");
    return (children && children != node) ? CSFindDescriptorSlot(children, serviceID, depth + 1) : 0;
}

static NSInteger CSSlotFromServiceID(NSString *sid)
{
    if (sid.length != 16) return 0;
    static NSCharacterSet *nonHex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ nonHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet]; });
    if ([sid rangeOfCharacterFromSet:nonHex].location != NSNotFound) return 0;
    unsigned int v = 0;
    NSScanner *sc = [NSScanner scannerWithString:[sid substringFromIndex:8]];
    return ([sc scanHexInt:&v] && sc.isAtEnd && (v == 1 || v == 2)) ? (NSInteger)v : 0;
}

CSDataSlotDetection *CSDetectActiveDataSlot(void)
{
    NSMutableArray<NSString *> *failures = [NSMutableArray array];
    Class clientClass = NSClassFromString(@"CoreTelephonyClient");
    id client = nil;
    if (clientClass) {
        @try { client = [[clientClass alloc] init]; }
        @catch (NSException *e) { [failures addObject:e.reason ?: @"client init exception"]; }
    } else {
        [failures addObject:@"CoreTelephonyClient unavailable"];
    }

    if (client) {
        NSError *err = nil; NSString *exc = nil;
        id cur = CSInvokePrivate(client, @"getCurrentDataSubscriptionContextSync:", &err, &exc);
        NSInteger slot = CSInt(CSKey(cur, @"slotID"));
        if ((slot == 1 || slot == 2) && CSBool(CSKey(cur, @"isSimPresent"))) {
            return CSMakeDetection(slot, @"current-data-context", @"");
        }
        if (exc ?: err.localizedDescription) [failures addObject:exc ?: err.localizedDescription];

        err = nil; exc = nil;
        id raw = CSKey(CSInvokePrivate(client, @"getSubscriptionInfoWithError:", &err, &exc), @"subscriptions");
        if (exc ?: err.localizedDescription) [failures addObject:exc ?: err.localizedDescription];
        NSArray *subs = [raw isKindOfClass:NSArray.class] ? raw
                      : [raw isKindOfClass:NSSet.class] ? [(NSSet *)raw allObjects]
                      : [raw isKindOfClass:NSDictionary.class] ? [(NSDictionary *)raw allValues] : nil;

        NSInteger presentCount = 0, onlySlot = 0;
        for (id ctx in subs) {
            NSInteger s = CSInt(CSKey(ctx, @"slotID"));
            if ((s != 1 && s != 2) || !CSBool(CSKey(ctx, @"isSimPresent"))) continue;
            presentCount++;
            onlySlot = s;
            if (CSBool(CSKey(ctx, @"userDataPreferred"))) return CSMakeDetection(s, @"data-preferred-subscription", @"");
        }
        if (presentCount == 1) return CSMakeDetection(onlySlot, @"single-present-subscription", @"");
        if (presentCount > 1) [failures addObject:@"multiple subscriptions, no data-preferred flag"];
    }

    static id sharedInfo;
    static dispatch_once_t infoOnce;
    dispatch_once(&infoOnce, ^{
        Class cls = NSClassFromString(@"CTTelephonyNetworkInfo");
        if (cls) { @try { sharedInfo = [[cls alloc] init]; } @catch (__unused NSException *e) {} }
    });
    id sid = CSKey(sharedInfo, @"dataServiceIdentifier");
    if ([sid isKindOfClass:NSString.class] && [(NSString *)sid length] > 0) {
        NSInteger s = CSFindDescriptorSlot(CSKey(sharedInfo, @"descriptors"), sid, 0);
        if (s == 1 || s == 2) return CSMakeDetection(s, @"network-info-descriptor", @"");
        s = CSSlotFromServiceID(sid);
        if (s == 1 || s == 2) return CSMakeDetection(s, @"service-identifier-instance", @"");
    }

    return CSMakeDetection(0, @"unknown", failures.count ? [failures componentsJoinedByString:@"; "] : @"no data subscription context");
}
