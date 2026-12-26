#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CSDataSlotDetection : NSObject
@property (nonatomic, assign) NSInteger slot;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, copy) NSString *detail;
@end

FOUNDATION_EXPORT CSDataSlotDetection *CSDetectActiveDataSlot(void);
FOUNDATION_EXPORT NSString *_Nullable CSCurrentDataServiceIdentifier(void);
FOUNDATION_EXPORT NSInteger CSFindDescriptorSlot(id _Nullable node, NSString *serviceID, NSUInteger depth);

NS_ASSUME_NONNULL_END
