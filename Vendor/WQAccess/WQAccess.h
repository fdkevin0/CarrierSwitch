//
//  WQAccess.h
//  WQ Files (trimmed access-grant subset for CarrierSwitch)
//
//  GPL-3.0-or-later.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

void wq_log(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
NSString *wq_log_text(void);

typedef NS_ENUM(NSInteger, WQAccessRoute) {
    WQAccessRouteAuto = 0,
    WQAccessRoutePreferHotdog = 1,
    WQAccessRouteWorseQueryOnly = 2,
};
WQAccessRoute wq_access_route(void);
void wq_set_access_route(WQAccessRoute route);

BOOL wq_worse_query_available(void);
BOOL wq_worse_query_supported_os(void);
NSString *_Nullable wq_app_group(void);
BOOL wq_grant(NSString *path);
BOOL wq_reset_access_cache(NSString *_Nullable *_Nullable errorText);

NS_ASSUME_NONNULL_END
