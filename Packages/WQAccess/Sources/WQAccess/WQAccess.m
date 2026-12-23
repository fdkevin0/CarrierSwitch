//
//  WQAccess.m
//  WQ Files
//
//  Sandbox extension technique: worse_query by Taj C (forcequit),
//  https://github.com/forcequitOS/worse_query, GPL-3.0-or-later.
//
//  Notes from testing on 27.0.1:
//  - An extension covers the folder it was issued for. A container root
//    extension was not enough to open a file two levels down for writing, so
//    writes always ask for the file's own folder first.
//  - /var/containers/Shared/SystemGroup itself gets no token; its children do.
//

#import "WQAccess.h"
#import "WQAccessSafety.h"
#import "WQHotdog.h"
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <stdatomic.h>
#import <string.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <unistd.h>
#import <xpc/xpc.h>

#define WQ_DEFINE_LOCK(name) \
    static id name(void) { \
        static id lock; \
        static dispatch_once_t once; \
        dispatch_once(&once, ^{ lock = [NSObject new]; }); \
        return lock; \
    }

WQ_DEFINE_LOCK(wq_group_roots_lock)

#pragma mark - Log

static NSMutableString *gLog;
static NSLock *gLogLock;
static NSUInteger gLogDropped;   // lines removed from the start, under gLogLock
static const NSUInteger kWQLogMaxLength = 1024 * 1024;

static void wq_log_init(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLog = [NSMutableString new];
        gLogLock = [NSLock new];
    });
}

void wq_log(NSString *format, ...)
{
    // Callers read errno after logging (e.g. EEXIST after a rename); NSLog
    // and the string work below can overwrite it.
    int savedErrno = errno;
    wq_log_init();
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[wqaccess] %@", line);
    [gLogLock lock];
    [gLog appendFormat:@"%@\n", line];
    // Bounded: a long session (or a loop of handled errors) must not grow
    // the log without end. The oldest lines go, whole lines only.
    if (gLog.length > kWQLogMaxLength + kWQLogMaxLength / 4) {
        NSRange cut = [gLog rangeOfString:@"\n" options:0 range:NSMakeRange(gLog.length - kWQLogMaxLength, kWQLogMaxLength)];
        NSUInteger end = cut.location == NSNotFound ? gLog.length - kWQLogMaxLength : NSMaxRange(cut);
        gLogDropped += [[gLog substringToIndex:end] componentsSeparatedByString:@"\n"].count - 1;
        [gLog deleteCharactersInRange:NSMakeRange(0, end)];
    }
    [gLogLock unlock];
    errno = savedErrno;
}

NSString *wq_log_text(void)
{
    wq_log_init();
    [gLogLock lock];
    NSString *text = [gLog copy] ?: @"";
    NSUInteger dropped = gLogDropped;
    [gLogLock unlock];
    return dropped ? [NSString stringWithFormat:@"(%lu earlier lines left out)\n%@", (unsigned long)dropped, text] : text;
}

static NSString *wq_errno(int err) { return [NSString stringWithFormat:@"%s (errno %d)", strerror(err), err]; }

#pragma mark - App group

typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

static int64_t wq_query_token_ex(NSString *group, BOOL altFlags, BOOL consumeIt, NSString **covered);

// The App Group folder a token is issued for, read from an unused token
// (its last field is ".../AppGroup/<UUID>/Library/Caches"). Under
// LiveContainer this is the only reliable answer: the container manager
// gives no path and LiveContainer's stand-in can be anywhere (#65).
static NSString *wq_token_group_root(NSString *group)
{
    for (int alt = 0; alt < 2; alt++) {
        NSString *covered = nil;
        (void)wq_query_token_ex(group, alt == 1, NO, &covered);
        NSString *root = WQGroupRootFromTokenPath(covered);
        if (root) return root;
    }
    return nil;
}

static BOOL wq_is_dir(NSString *path)
{
    struct stat st;
    return path.length && lstat(path.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode);
}

static NSString *wq_group_root(NSString *group)
{
    if (!group) return nil;
    static NSMutableDictionary<NSString *, NSString *> *roots;
    @synchronized (wq_group_roots_lock()) {
        if (roots[group]) return roots[group];
    }
    NSString *path = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group].path;
    NSString *root = nil;
    BOOL canAskTokens = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26;
    NSString *tokenRoot = canAskTokens ? wq_token_group_root(group) : nil;
    if (tokenRoot && wq_is_dir(tokenRoot)) {
        root = tokenRoot;
    } else {
        root = WQGroupRootForPath(path);
        if (root && ![root isEqualToString:path] && !wq_is_dir(root)) root = path;
    }
    if (!root) return nil;
    @synchronized (wq_group_roots_lock()) {
        if (!roots) roots = [NSMutableDictionary new];
        roots[group] = root;
    }
    return root;
}

NSString *wq_app_group(void)
{
    static NSString *group;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *groups = nil;
        SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
        if (task) {
            CFTypeRef value = SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.security.application-groups"), NULL);
            if (value) groups = (__bridge_transfer NSArray *)value;
            CFRelease(task);
        }
        // Prefer a group whose NSFileManager folder is the one tokens are
        // issued for: under LiveContainer that is the group LiveContainer
        // itself uses (it prefers SideStore's, while the entitlement list may
        // start with AltStore's), elsewhere simply the first group (#65).
        NSMutableArray *ordered = [NSMutableArray new];
        for (id candidate in groups) {
            if (![candidate isKindOfClass:NSString.class]) continue;
            NSString *fm = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:candidate].path;
            BOOL canAsk = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26;
            NSString *token = canAsk ? wq_token_group_root(candidate) : nil;
            BOOL agrees = fm.length && token && [token isEqualToString:WQCanonicalVarPath(fm)];
            if (agrees) [ordered insertObject:candidate atIndex:0]; else [ordered addObject:candidate];
            if (agrees) break;
        }
        for (id candidate in groups)
            if ([candidate isKindOfClass:NSString.class] && ![ordered containsObject:candidate]) [ordered addObject:candidate];
        for (NSString *candidate in ordered) {
            NSString *root = wq_group_root(candidate);
            if (root) {
                group = candidate;
                // The Caches swap belongs to worse_query. On iOS 17/18 the
                // technique does not exist there, so never touch the folder.
                if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 &&
                    !WQRecoverCacheSwapAtPath([root stringByAppendingPathComponent:@"Library"]))
                    wq_log(@"App-group cache recovery requires attention; preserved contents retained: %@ (%@)", root, wq_errno(errno));
                break;
            }
        }
        wq_log(@"App group: %@ (entitled: %@)", group ?: @"NONE",
               groups.count ? [groups componentsJoinedByString:@", "] : @"none");
    });
    return group;
}

#pragma mark - worse_query

typedef void *(*cq_create_fn)(void);
typedef void (*cq_set_u64_fn)(void *, uint64_t);
typedef void (*cq_set_ids_fn)(void *, xpc_object_t);
typedef void *(*cq_result_fn)(void *);
typedef void (*cq_free_fn)(void *);
typedef char *(*cq_token_fn)(void *);
typedef int64_t (*ext_consume_fn)(const char *);
typedef const char *(*co_get_path_fn)(void *);

static void wq_release_handle(int64_t handle);

static int64_t wq_query_token(NSString *group, BOOL altFlags)
{
    return wq_query_token_ex(group, altFlags, YES, NULL);
}

// `consumeIt` NO: only ask, for *covered (the path the token is issued for,
// its last field) without using the token.
static int64_t wq_query_token_ex(NSString *group, BOOL altFlags, BOOL consumeIt, NSString **covered)
{
    if (covered) *covered = nil;
    static void *mgr;
    static cq_create_fn create;
    static cq_set_u64_fn setClass, setFlags, setPart;
    static cq_set_ids_fn setGroups;
    static cq_result_fn single;
    static cq_free_fn freeQuery;
    static cq_token_fn copyToken;
    static ext_consume_fn consume;
    static co_get_path_fn resultPath;
    static dispatch_once_t loadOnce;
    dispatch_once(&loadOnce, ^{
        mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
        if (!mgr) return;
        create = (cq_create_fn)dlsym(mgr, "container_query_create");
        setClass = (cq_set_u64_fn)dlsym(mgr, "container_query_set_class");
        setGroups = (cq_set_ids_fn)dlsym(mgr, "container_query_set_group_identifiers");
        setFlags = (cq_set_u64_fn)dlsym(mgr, "container_query_operation_set_flags");
        setPart = (cq_set_u64_fn)dlsym(mgr, "container_query_operation_set_part");
        single = (cq_result_fn)dlsym(mgr, "container_query_get_single_result");
        freeQuery = (cq_free_fn)dlsym(mgr, "container_query_free");
        copyToken = (cq_token_fn)dlsym(mgr, "container_copy_sandbox_token");
        consume = (ext_consume_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_consume");
        resultPath = (co_get_path_fn)dlsym(mgr, "container_object_get_path");
    });
    if (!mgr || !create || !setClass || !setGroups || !setFlags || !setPart || !single || !freeQuery || !copyToken || !consume) return -2;

    void *query = create();
    if (!query) return -3;
    char *token = NULL;
    @try {
        setClass(query, 7);  // app group container
        xpc_object_t ident = xpc_string_create(group.UTF8String);
        setGroups(query, ident);
        setPart(query, 3);   // Library/Caches
        setFlags(query, altFlags ? 0x0000000800000000ULL : 0x0000008000000000ULL);
        void *result = single(query);
        // Once, for the Log: the container the token is issued for. It must
        // be the folder whose Library/Caches was swapped (LiveContainer, #65).
        static dispatch_once_t logged;
        if (result && resultPath) dispatch_once(&logged, ^{
            const char *p = resultPath(result);
            wq_log(@"grant: token query answers for %s", p && p[0] ? p : "(no path)");
        });
        token = result ? copyToken(result) : NULL;
        // For the Log, the first few times: what the token covers. Its fields
        // after the signature are the extension class, flags, inode and the
        // path it was issued for; the signature (first field) is left out.
        static _Atomic int described;
        if (token && consumeIt && atomic_load_explicit(&described, memory_order_relaxed) < 3 &&
            atomic_fetch_add_explicit(&described, 1, memory_order_relaxed) < 3) {
            NSString *text = @(token) ?: @"";
            NSRange cut = [text rangeOfString:@";"];
            wq_log(@"grant: token (%@ flags) covers: %@", altFlags ? @"other" : @"standard",
                   cut.location == NSNotFound ? @"(unreadable)" : [text substringFromIndex:NSMaxRange(cut)]);
        }
        if (token && covered) {
            NSString *text = @(token) ?: @"";
            NSRange last = [text rangeOfString:@";" options:NSBackwardsSearch];
            if (last.location != NSNotFound) *covered = [text substringFromIndex:NSMaxRange(last)];
        }
        if (!consumeIt) return token ? 0 : (result ? -6 : -5);
        int64_t handle = token ? consume(token) : (result ? -6 : -5);
        return token && handle < 0 ? -7 : handle;
    } @finally {
        if (token) free(token);
        freeQuery(query);
    }
}

static BOOL wq_worse_query_supported_os(void);

static int64_t wq_query(NSString *target, BOOL altFlags)
{
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26) return -1;
    NSString *group = wq_app_group();
    NSString *root = wq_group_root(group);
    if (!root) return -1;
    NSString *libraryPath = [root stringByAppendingPathComponent:@"Library"];
    if (![NSFileManager.defaultManager createDirectoryAtPath:libraryPath withIntermediateDirectories:YES attributes:nil error:nil]) return -4;
    int library = WQOpenDirectoryNoLinks(libraryPath);
    if (library < 0) return -4;
    int lock = WQOpenRegularAt(library, WQCacheLock, O_RDWR | O_CREAT, 0600);
    if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB) != 0) {
        BOOL malformed = lock < 0 && (errno == EINVAL || errno == ELOOP || errno == EISDIR);
        if (lock >= 0) close(lock);
        close(library);
        return malformed ? -5 : -4;
    }
    int64_t handle = -4;
    @try {
        if (WQCacheSwapBegin(library, target)) handle = wq_query_token(group, altFlags);
        else { handle = -5; wq_log(@"grant: access cache blocked (%@)", wq_errno(errno)); }
    } @catch (NSException *exception) {
        wq_log(@"token query exception: %@", exception.reason);
        handle = -9;
    } @finally {
        if (!WQCacheSwapRecover(library)) {
            wq_log(@"token cache recovery failed in %@ (%@)", libraryPath, wq_errno(errno));
            if (handle >= 0) wq_release_handle(handle);
            if (handle != -5) handle = -8;
        }
        close(lock);
        close(library);
    }
    return handle;
}

BOOL wq_reset_access_cache(NSString *_Nullable *_Nullable errorText)
{
    NSString *group = wq_app_group();
    NSString *root = wq_group_root(group);
    if (!root) { if (errorText) *errorText = @"The App Group is missing."; return NO; }
    NSString *libraryPath = [root stringByAppendingPathComponent:@"Library"];
    [NSFileManager.defaultManager createDirectoryAtPath:libraryPath withIntermediateDirectories:YES attributes:nil error:nil];
    int library = WQOpenDirectoryNoLinks(libraryPath);
    if (library < 0) { if (errorText) *errorText = wq_errno(errno); return NO; }
    NSMutableArray<NSString *> *done = [NSMutableArray new];
    // Unlike token requests, repair moves a non-regular lock aside first.
    int lock = WQCacheLockOpenForRepair(library, done);
    if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB) != 0) {
        int err = errno;
        if (lock >= 0) close(lock);
        close(library);
        wq_log(@"access cache reset in %@: lock unavailable (%@)%@", libraryPath, wq_errno(err),
               done.count ? [@"; " stringByAppendingString:[done componentsJoinedByString:@", "]] : @"");
        if (errorText) *errorText = wq_errno(err);
        return NO;
    }
    BOOL ok = WQCacheSwapReset(library, done);
    int err = errno;
    close(lock);
    close(library);
    wq_log(@"access cache reset in %@: %@%@", libraryPath, done.count ? [done componentsJoinedByString:@", "] : @"nothing to repair",
           ok ? @"" : [@"; FAILED: " stringByAppendingString:wq_errno(err)]);
    if (!ok && errorText) *errorText = wq_errno(err);
    return ok;
}

static NSMutableDictionary<NSString *, NSNumber *> *gGrantedHandles;
static NSRecursiveLock *gGrantLock;

static void wq_release_handle(int64_t handle)
{
    typedef int (*ext_release_fn)(int64_t);
    static ext_release_fn release;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ release = (ext_release_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_release"); });
    if (release && handle >= 0) release(handle);
}

static void wq_grants_init(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gGrantedHandles = [NSMutableDictionary new]; gGrantLock = [NSRecursiveLock new]; });
}

static NSString *wq_norm(NSString *path)
{
    return WQCanonicalVarPath((path ?: @"").stringByStandardizingPath);
}

// Whether the target can now be opened. Only a sandbox denial (EPERM) counts
// as "the token didn't help": EACCES is ordinary file permissions (root-owned
// system containers), which a token never changes.
static BOOL wq_grant_opens(NSString *path)
{
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd >= 0) { close(fd); return YES; }
    return errno != EPERM;
}

static BOOL wq_grant_unchecked(NSString *path);

// A consumed hotd0g token, kept only when it really opens the target.
static int64_t wq_hotdog_grant_handle(NSString *key)
{
    int64_t handle = wq_hotdog_token(key);
    if (handle >= 0 && !wq_grant_opens(key)) {
        wq_release_handle(handle);
        return -1;
    }
    return handle;
}


// Whether worse_query can work here at all. It does not exist before iOS 26,
// needs an App Group for its token cache, and Apple patched it in iOS 27.3
// beta 2. Where this is NO, hotd0g is the only route and a full inode scan
// would find folders it cannot open.
BOOL wq_worse_query_available(void)
{
    if (!wq_worse_query_supported_os()) return NO;
    return wq_app_group() != nil;
}

static BOOL wq_worse_query_supported_os(void)
{
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSString *version = NSProcessInfo.processInfo.operatingSystemVersionString ?: @"older iOS";
            wq_log(@"grant: %@ is below iOS 26, where worse_query does not exist; only hotd0g is used", version);
        });
        return NO;
    }
    static BOOL patched;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        char build[32] = {0};
        size_t len = sizeof build - 1;
        BOOL have = sysctlbyname("kern.osversion", build, &len, NULL, 0) == 0;
        patched = have && WQWorseQueryPatchedBuild(@(build));
    });
    return !patched;
}

// Callers ask for a grant after a denied call and then still branch on that
// call's errno (ENOENT = "nothing there"). The grant's own probes must not
// replace it: a refused folder would otherwise read as a missing one.
BOOL wq_grant(NSString *path)
{
    int saved = errno;
    BOOL granted = wq_grant_unchecked(path);
    errno = saved;
    return granted;
}

static int64_t wq_grant_acquire(NSString *key)
{
    struct stat st;
    BOOL worsened = wq_worse_query_available();
    BOOL hotdog = wq_hotdog_supports(key);
    if (lstat(key.fileSystemRepresentation, &st) != 0) {
        return ((errno == EPERM || errno == EACCES) && hotdog) ? wq_hotdog_grant_handle(key) : -1;
    }
    int64_t handle = -1;
    BOOL triedHotdog = NO;
    if (hotdog && !worsened) {
        handle = wq_hotdog_grant_handle(key);
        triedHotdog = YES;
    }
    if (handle < 0 && worsened) {
        static int preferAlt = -1;
        BOOL altFirst = preferAlt >= 0 ? (BOOL)preferAlt : (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27);
        handle = wq_query(key, altFirst);
        if (handle == -5) {
            static CFAbsoluteTime lastRepair;
            if (CFAbsoluteTimeGetCurrent() - lastRepair > 60) {
                lastRepair = CFAbsoluteTimeGetCurrent();
                if (wq_reset_access_cache(NULL)) handle = wq_query(key, altFirst);
            }
        }
        BOOL usedAlt = altFirst;
        if (handle >= 0 && !wq_grant_opens(key)) { wq_release_handle(handle); handle = -8; }
        if (handle < 0 && handle != -1 && handle != -2) {
            int64_t alt = wq_query(key, !altFirst);
            if (alt >= 0 && !wq_grant_opens(key)) { wq_release_handle(alt); alt = -8; }
            if (alt >= 0) { handle = alt; usedAlt = !altFirst; }
        }
        if (handle >= 0 && preferAlt < 0) preferAlt = usedAlt;
    }
    if (handle < 0 && hotdog && !triedHotdog) handle = wq_hotdog_grant_handle(key);
    return handle;
}

void wq_clear_grants(void)
{
    wq_grants_init();
    NSArray<NSNumber *> *handles = nil;
    [gGrantLock lock];
    handles = [gGrantedHandles.allValues copy];
    [gGrantedHandles removeAllObjects];
    [gGrantLock unlock];
    for (NSNumber *handle in handles) {
        wq_release_handle(handle.longLongValue);
    }
}

static BOOL wq_grant_unchecked(NSString *path)
{
    wq_grants_init();
    NSString *key = wq_norm(path);
    [gGrantLock lock];
    if (gGrantedHandles[key] != nil) { [gGrantLock unlock]; return YES; }
    int64_t handle = wq_grant_acquire(key);
    BOOL ok = handle >= 0;
    if (ok) gGrantedHandles[key] = @(handle);
    [gGrantLock unlock];
    return ok;
}

