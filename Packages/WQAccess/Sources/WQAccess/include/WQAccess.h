//
//  WQAccess.h
//  WQ Files (trimmed access-grant subset for CarrierSwitch)
//  GPL-3.0-or-later.
//

#import <Foundation/Foundation.h>
#import "WQHotdog.h"

NS_ASSUME_NONNULL_BEGIN

void wq_log(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
NSString *wq_log_text(void);
BOOL wq_worse_query_available(void);
NSString *_Nullable wq_app_group(void);
BOOL wq_grant(NSString *path);
void wq_clear_grants(void);
BOOL wq_reset_access_cache(NSString *_Nullable *_Nullable errorText);

NS_ASSUME_NONNULL_END
