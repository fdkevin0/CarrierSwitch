#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CSDataSlotDetection : NSObject
/// 1 or 2 when identified, 0 when unknown.
@property (nonatomic, assign) NSInteger slot;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, copy) NSString *detail;
@end

/// Probes CoreTelephony for the SIM slot currently providing cellular data.
FOUNDATION_EXPORT CSDataSlotDetection *CSDetectActiveDataSlot(void);

/// Pure parsing helpers exposed for unit testing.
FOUNDATION_EXPORT NSInteger CSSlotFromServiceID(NSString *sid);
FOUNDATION_EXPORT NSInteger CSFindDescriptorSlot(id _Nullable node, NSString *serviceID, NSUInteger depth);

NS_ASSUME_NONNULL_END
