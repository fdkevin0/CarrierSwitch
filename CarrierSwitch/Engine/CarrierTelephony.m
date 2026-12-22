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

static NSInteger CSIntegerValue(id value)
{
    if ([value isKindOfClass:NSNumber.class]) return [value integerValue];
    if ([value isKindOfClass:NSString.class]) return [(NSString *)value integerValue];
    return 0;
}

static id _Nullable CSSafeValueForKey(id object, NSString *key)
{
    if (!object) return nil;
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

/// Safely invokes a private `-(id)sel:(NSError **)err` selector only when the
/// runtime confirms both selector presence and an object-returning, 1-arg signature.
static id _Nullable CSInvokePrivateErrorSelector(id target, SEL selector, NSError **outError, NSString **outException)
{
    if (!target || ![target respondsToSelector:selector]) return nil;
    NSMethodSignature *sig = [target methodSignatureForSelector:selector];
    if (!sig || sig.numberOfArguments != 3 || sig.methodReturnType[0] != '@') return nil;
    @try {
        typedef id (*CSObjErrFn)(id, SEL, NSError **);
        return ((CSObjErrFn)objc_msgSend)(target, selector, outError);
    } @catch (NSException *exception) {
        if (outException) *outException = exception.reason ?: @"exception";
        return nil;
    }
}

static NSInteger CSFindDescriptorSlot(id node, NSString *serviceID, NSUInteger depth)
{
    if (!node || depth > 6) return 0;
    if ([node isKindOfClass:NSString.class] || [node isKindOfClass:NSNumber.class] ||
        [node isKindOfClass:NSData.class]) return 0;

    if ([node isKindOfClass:NSDictionary.class]) {
        for (id key in (NSDictionary *)node) {
            NSInteger slot = CSFindDescriptorSlot(key, serviceID, depth + 1)
                          ?: CSFindDescriptorSlot(((NSDictionary *)node)[key], serviceID, depth + 1);
            if (slot) return slot;
        }
        return 0;
    }
    if ([node isKindOfClass:NSArray.class] || [node isKindOfClass:NSSet.class]) {
        for (id child in (id<NSFastEnumeration>)node) {
            NSInteger slot = CSFindDescriptorSlot(child, serviceID, depth + 1);
            if (slot) return slot;
        }
        return 0;
    }

    id identifier = CSSafeValueForKey(node, @"identifier");
    if ([identifier isKindOfClass:NSString.class] && [(NSString *)identifier isEqualToString:serviceID]) {
        NSInteger slot = CSIntegerValue(CSSafeValueForKey(node, @"instance"));
        if (slot == 1 || slot == 2) return slot;
    }
    id children = CSSafeValueForKey(node, @"descriptors");
    if (children && children != node) return CSFindDescriptorSlot(children, serviceID, depth + 1);
    return 0;
}

static NSInteger CSSlotFromServiceIdentifier(NSString *serviceID)
{
    if (serviceID.length != 16) return 0;
    static NSCharacterSet *nonHex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        nonHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
    });
    if ([serviceID rangeOfCharacterFromSet:nonHex].location != NSNotFound) return 0;
    unsigned int value = 0;
    NSScanner *scanner = [NSScanner scannerWithString:[serviceID substringFromIndex:8]];
    return ([scanner scanHexInt:&value] && scanner.isAtEnd && (value == 1 || value == 2)) ? (NSInteger)value : 0;
}

CSDataSlotDetection *CSDetectActiveDataSlot(void)
{
    NSMutableArray<NSString *> *failures = [NSMutableArray array];

    // 1. Private CoreTelephonyClient subscription API (works on modern iOS where CTCarrier is masked).
    Class clientClass = NSClassFromString(@"CoreTelephonyClient");
    id client = nil;
    if (clientClass) {
        @try { client = [[clientClass alloc] init]; }
        @catch (NSException *e) { [failures addObject:e.reason ?: @"client init exception"]; }
    } else {
        [failures addObject:@"CoreTelephonyClient unavailable"];
    }

    if (client) {
        NSError *error = nil;
        NSString *exc = nil;
        id current = CSInvokePrivateErrorSelector(client, NSSelectorFromString(@"getCurrentDataSubscriptionContextSync:"), &error, &exc);
        NSInteger currentSlot = CSIntegerValue(CSSafeValueForKey(current, @"slotID"));
        id presentVal = CSSafeValueForKey(current, @"isSimPresent");
        BOOL currentPresent = [presentVal isKindOfClass:NSNumber.class] ? [presentVal boolValue] : NO;
        if ((currentSlot == 1 || currentSlot == 2) && currentPresent) {
            return CSMakeDetection(currentSlot, @"current-data-context", @"");
        }
        if (exc) [failures addObject:exc];
        else if (error) [failures addObject:error.localizedDescription ?: @"current-data error"];

        error = nil; exc = nil;
        id subInfo = CSInvokePrivateErrorSelector(client, NSSelectorFromString(@"getSubscriptionInfoWithError:"), &error, &exc);
        if (exc) [failures addObject:exc];
        else if (error) [failures addObject:error.localizedDescription ?: @"subscriptions error"];

        id rawSubs = CSSafeValueForKey(subInfo, @"subscriptions");
        NSArray *subs = [rawSubs isKindOfClass:NSArray.class] ? rawSubs
                      : [rawSubs isKindOfClass:NSSet.class] ? [(NSSet *)rawSubs allObjects]
                      : [rawSubs isKindOfClass:NSDictionary.class] ? [(NSDictionary *)rawSubs allValues]
                      : nil;
        NSInteger presentCount = 0, onlySlot = 0;
        for (id ctx in subs) {
            NSInteger slot = CSIntegerValue(CSSafeValueForKey(ctx, @"slotID"));
            if (slot != 1 && slot != 2) continue;
            id simPresent = CSSafeValueForKey(ctx, @"isSimPresent");
            if (![simPresent isKindOfClass:NSNumber.class] || ![simPresent boolValue]) continue;
            presentCount++;
            onlySlot = slot;
            id preferred = CSSafeValueForKey(ctx, @"userDataPreferred");
            if ([preferred isKindOfClass:NSNumber.class] && [preferred boolValue]) {
                return CSMakeDetection(slot, @"data-preferred-subscription", @"");
            }
        }
        if (presentCount == 1) return CSMakeDetection(onlySlot, @"single-present-subscription", @"");
        if (presentCount > 1) [failures addObject:@"multiple subscriptions, no data-preferred flag"];
    }

    // 2. Fallback: CTTelephonyNetworkInfo descriptors + dataServiceIdentifier.
    static id sharedInfo;
    static dispatch_once_t infoOnce;
    dispatch_once(&infoOnce, ^{
        Class infoClass = NSClassFromString(@"CTTelephonyNetworkInfo");
        if (infoClass) {
            @try { sharedInfo = [[infoClass alloc] init]; }
            @catch (__unused NSException *e) { sharedInfo = nil; }
        }
    });
    id serviceID = CSSafeValueForKey(sharedInfo, @"dataServiceIdentifier");
    if ([serviceID isKindOfClass:NSString.class] && [(NSString *)serviceID length] > 0) {
        NSInteger slot = CSFindDescriptorSlot(CSSafeValueForKey(sharedInfo, @"descriptors"), serviceID, 0);
        if (slot == 1 || slot == 2) return CSMakeDetection(slot, @"network-info-descriptor", @"");
        slot = CSSlotFromServiceIdentifier(serviceID);
        if (slot == 1 || slot == 2) return CSMakeDetection(slot, @"service-identifier-instance", @"");
    }

    return CSMakeDetection(0, @"unknown",
                           failures.count ? [failures componentsJoinedByString:@"; "] : @"no data subscription context");
}
