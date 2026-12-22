//
//  WQHotdog.h
//  WQ Files (trimmed hotd0g subset for CarrierSwitch)
//  GPL-3.0-or-later.
//

#ifndef WQHotdog_h
#define WQHotdog_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

int64_t wq_hotdog_token(NSString *path);
BOOL wq_hotdog_supports(NSString *path);
NSString *wq_hotdog_status(void);
BOOL wq_hotdog_set_carrier_url(NSURL *url);

typedef NS_ENUM(NSInteger, WQHotdogCarrierState) {
    WQHotdogCarrierMissing = 0,
    WQHotdogCarrierUnchecked,
    WQHotdogCarrierReady,
};
WQHotdogCarrierState wq_hotdog_carrier_state(void);

void wq_hotdog_reset(void);

NS_ASSUME_NONNULL_END

#endif /* WQHotdog_h */
