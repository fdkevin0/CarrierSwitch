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
WQ_DEFINE_LOCK(wq_recovery_log_lock)

#pragma mark - Log

static NSMutableString *gLog;
static NSLock *gLogLock;
static NSUInteger gLogDropped;   // lines removed from the start, under gLogLock
#ifdef WQ_ACCESS_TESTING
static const NSUInteger kWQLogMaxLength = 4096;
#else
static const NSUInteger kWQLogMaxLength = 1024 * 1024;
#endif

void wq_log(NSString *format, ...)
{
    // Callers read errno after logging (e.g. EEXIST after a rename); NSLog
    // and the string work below can overwrite it.
    int savedErrno = errno;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gLog = [NSMutableString new]; gLogLock = [NSLock new]; });
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[wqfiles] %@", line);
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

// The group container's path as the container manager knows it: the one
// worse_query's token is issued for. nil when it can't be asked.
static NSString *wq_cm_group_path(NSString *group)
{
    void *mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!mgr) return nil;
    void *(*create)(void) = (void *(*)(void))dlsym(mgr, "container_query_create");
    void (*setClass)(void *, uint64_t) = (void (*)(void *, uint64_t))dlsym(mgr, "container_query_set_class");
    void (*setGroups)(void *, xpc_object_t) = (void (*)(void *, xpc_object_t))dlsym(mgr, "container_query_set_group_identifiers");
    void (*iterate)(void *, bool (^)(void *)) = (void (*)(void *, bool (^)(void *)))dlsym(mgr, "container_query_iterate_results_sync");
    void (*freeQuery)(void *) = (void (*)(void *))dlsym(mgr, "container_query_free");
    const char *(*getPath)(void *) = (const char *(*)(void *))dlsym(mgr, "container_object_get_path");
    __block NSString *found = nil;
    if (create && setClass && setGroups && iterate && freeQuery && getPath) {
        void *query = create();
        if (query) {
            setClass(query, 7);   // app group container
            setGroups(query, xpc_string_create(group.UTF8String));
            iterate(query, ^bool(void *object) {
                const char *path = object ? getPath(object) : NULL;
                if (path && path[0]) { found = @(path); return false; }
                return true;
            });
            freeQuery(query);
        }
    }
    dlclose(mgr);
    return found.length ? found : nil;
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
    // worse_query does not exist before iOS 26: asking costs queries and logs
    // a scary "token didn't say which folder" line for a route that cannot
    // work. Go straight to the container manager / NSFileManager answer.
    BOOL canAskTokens = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26;
    // 1. The folder access tokens are really issued for decides (#65).
    //    Under LiveContainer, NSFileManager's answer is a stand-in for every
    //    group except the one LiveContainer itself uses.
    NSString *tokenRoot = canAskTokens ? wq_token_group_root(group) : nil;
    if (tokenRoot && wq_is_dir(tokenRoot)) {
        root = tokenRoot;
        if (!path.length) wq_log(@"App group %@: NSFileManager gives no folder; access tokens are issued for %@", group, tokenRoot);
        else if (![tokenRoot isEqualToString:WQCanonicalVarPath(path)])
            wq_log(@"App group %@: access tokens are issued for %@; using it instead of %@", group, tokenRoot, path);
        else wq_log(@"App group %@: access tokens are issued for its folder", group);
    } else if (tokenRoot) {
        wq_log(@"App group %@: tokens are issued for %@, but it can't be reached (%@)", group, tokenRoot, wq_errno(errno));
    } else if (canAskTokens) {
        wq_log(@"App group %@: an access token didn't say which folder it is for", group);
    }
    // 2. Without a usable token answer: the container manager's path.
    if (!root) {
        NSString *managed = WQCanonicalVarPath(wq_cm_group_path(group) ?: @"");
        if (wq_is_dir(managed)) {
            root = managed;
            wq_log(@"App group %@: using the container manager's folder %@", group, managed);
        }
    }
    // 3. Last resort: NSFileManager's answer, mapped out of a LiveContainer
    //    stand-in when it has that shape.
    if (!root) {
        root = WQGroupRootForPath(path);
        if (root && ![root isEqualToString:path]) {
            if (wq_is_dir(root)) wq_log(@"App group %@: LiveContainer stand-in %@; using the group folder %@", group, path, root);
            else root = path;
        }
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
    if (!mgr) {
        mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
        if (!mgr) return -2;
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
    }
    if (!create || !setClass || !setGroups || !setFlags || !setPart || !single || !freeQuery || !copyToken || !consume) return -2;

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
        static int described;
        if (token && consumeIt && described < 3) {
            described++;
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

static BOOL wq_system_areas_reachable(void)
{
    // worse_query reaches System Data, the system groups and the App Groups
    // parent only on iOS 27; on iOS 26 it reaches the individual app,
    // extension, daemon and app group containers. hotd0g never reaches
    // /private/var/containers (its roots are all under /private/var/mobile),
    // so where worse_query doesn't exist (iOS 16-18, patched 27.3 beta 2+)
    // these areas must not be offered either. OS check only: the UI asks on
    // the main thread, before the App Group has been resolved.
    return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 && wq_worse_query_supported_os();
}

// What Library looks like when the Caches swap can't be undone, for the Log:
// the swap marker, the preserved folder and what Caches is now.
static NSString *wq_cache_state(int library)
{
    struct stat st;
    NSString *marker = fstatat(library, WQCacheMarker, &st, AT_SYMLINK_NOFOLLOW) == 0 ? @"present" : @"none";
    NSString *saved = fstatat(library, WQCacheSaved, &st, AT_SYMLINK_NOFOLLOW) == 0
        ? (S_ISDIR(st.st_mode) ? @"folder" : @"not a folder") : @"none";
    NSString *caches;
    if (fstatat(library, "Caches", &st, AT_SYMLINK_NOFOLLOW) != 0) {
        caches = errno == ENOENT ? @"missing" : wq_errno(errno);
    } else if (S_ISLNK(st.st_mode)) {
        char link[1024];
        ssize_t n = readlinkat(library, "Caches", link, sizeof(link) - 1);
        link[n > 0 ? n : 0] = 0;
        caches = [@"link to " stringByAppendingString:@(link) ?: @"?"];
    } else {
        caches = S_ISDIR(st.st_mode) ? @"folder" : @"not a folder";
    }
    return [NSString stringWithFormat:@"swap marker %@, preserved Caches %@, Caches %@", marker, saved, caches];
}

// Logged in full the first time and whenever the reason or state changes;
// repeats (every token request fails the same way) are only counted.
static void wq_log_recovery_failure(NSString *libraryPath, int error, NSString *state)
{
    static NSString *last;
    static NSUInteger repeats;
    NSString *line = [NSString stringWithFormat:@"%@ (%@; %@)", libraryPath, wq_errno(error), state];
    @synchronized (wq_recovery_log_lock()) {
        if (last && [line isEqualToString:last]) {
            repeats++;
            if (repeats % 25 == 0) wq_log(@"token cache recovery still failing (%lu more times)", (unsigned long)repeats);
            return;
        }
        last = line;
        repeats = 0;
    }
    wq_log(@"token cache recovery failed: %@; preserved contents retained. Every folder outside WQ Files is refused until this is repaired: Settings → Reset Access Cache.", line);
}

static int64_t wq_query(NSString *target, BOOL altFlags)
{
    // worse_query does not exist before iOS 26. Never touch its App Group
    // cache swap there: on iOS 17/18 hotd0g is the only route.
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26) return -1;
    NSString *group = wq_app_group();
    if (!group) return -1;
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *root = wq_group_root(group);
    if (!root) return -1;
    NSString *libraryPath = [root stringByAppendingPathComponent:@"Library"];
    if (![files createDirectoryAtPath:libraryPath withIntermediateDirectories:YES attributes:nil error:nil]) return -4;
    int library = WQOpenDirectoryNoLinks(libraryPath);
    if (library < 0) return -4;
    int lock = WQOpenRegularAt(library, ".wq-caches-lock", O_RDWR | O_CREAT, 0600);
    if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB) != 0) {
        // A lock that isn't a regular file (a link or folder another app left)
        // never opens: report it like a blocked cache so wq_grant's automatic
        // repair moves it aside (review DR-08). A busy lock is just busy.
        BOOL malformed = lock < 0 && (errno == EINVAL || errno == ELOOP || errno == EISDIR);
        if (malformed) wq_log(@"grant: the access cache lock in the App Group isn't a regular file (%@)", wq_errno(errno));
        if (lock >= 0) close(lock);
        close(library);
        return malformed ? -5 : -4;
    }
    int64_t handle = -4;
    @try {
        // Keep the exact Caches swap point required by worse_query, but preserve
        // its original inode and nested contents. Next acquisition recovers an
        // interrupted swap from the durable marker, before doing another query.
        if (WQCacheSwapBegin(library, target)) handle = wq_query_token(group, altFlags);
        else {
            // Library/Caches isn't in a state a query can start from, e.g. a
            // link another worse_query app sharing the App Group left behind
            // (LiveContainer, issue #65). wq_grant repairs it and asks again.
            handle = -5;
            static NSString *lastState;
            NSString *state = [NSString stringWithFormat:@"%@ (%@)", wq_cache_state(library), wq_errno(errno)];
            if (![state isEqualToString:lastState]) {
                lastState = state;
                wq_log(@"grant: the access cache in the App Group can't start a query: %@", state);
            }
        }
    } @catch (NSException *exception) {
        wq_log(@"token query exception: %@", exception.reason);
        handle = -9;
    } @finally {
        if (!WQCacheSwapRecover(library)) {
            int error = errno;
            wq_log_recovery_failure(libraryPath, error, wq_cache_state(library));
            if (handle >= 0) wq_release_handle(handle);
            // -5 stays: the cache couldn't even start a query, and that is
            // the state wq_grant repairs. -8 would hide it from the repair.
            if (handle != -5) handle = -8;
        }
        close(lock);
        close(library);
    }
    return handle;
}

BOOL wq_reset_access_cache(NSString **errorText)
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

static NSMutableDictionary<NSString *, NSNumber *> *gGrants;
static NSMutableArray<NSString *> *gGrantOrder;   // oldest first
// The kernel limits how many sandbox extensions a process may hold. Keep a
// bounded working set and release the oldest; released paths are simply
// granted again when they are next used.
static const NSUInteger kMaxGrants = 192;

#ifdef WQ_ACCESS_TESTING
static void (^wq_test_release_hook)(int64_t handle);
static int64_t (^wq_test_acquire_hook)(NSString *key);
#endif

static void wq_release_handle(int64_t handle)
{
#ifdef WQ_ACCESS_TESTING
    void (^releaseHook)(int64_t) = wq_test_release_hook;   // held while it runs
    if (releaseHook) { releaseHook(handle); return; }
#endif
    typedef int (*ext_release_fn)(int64_t);
    static ext_release_fn release;
    if (!release) release = (ext_release_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_release");
    if (release && handle >= 0) release(handle);
}
// Two locks (review Dec 19). gGrantLock guards only the cache (gGrants,
// gGrantOrder, gGrantGeneration) and is held for a lookup or a store, never
// while access is requested: a cached folder, or a route change, no longer
// waits behind a hotd0g request with 3 or 8 s XPC waits. gGrantAcquireLock
// keeps requests one at a time, as before: worse_query swaps the App Group's
// Caches folder under a non-blocking flock (a second query at the same time
// would fail as "busy"), and the remembered query flags and the cache repair
// rely on it. Order: gGrantAcquireLock, then gGrantLock; never the reverse.
static NSRecursiveLock *gGrantLock;
static NSRecursiveLock *gGrantAcquireLock;
// Bumped by a route change: a grant requested before it is not stored.
static uint64_t gGrantGeneration;

static void wq_grants_init(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gGrants = [NSMutableDictionary new];
        gGrantOrder = [NSMutableArray new];
        gGrantLock = [NSRecursiveLock new];
        gGrantAcquireLock = [NSRecursiveLock new];
    });
}

static NSString *wq_norm(NSString *path)
{
    NSString *p = path.stringByStandardizingPath;
    if ([p hasPrefix:@"/var/"]) p = [@"/private" stringByAppendingString:p];
    return p;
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

static NSString *const kWQAccessRoutePref = @"WQAccessRoute";

WQAccessRoute wq_access_route(void)
{
    NSInteger v = [NSUserDefaults.standardUserDefaults integerForKey:kWQAccessRoutePref];
    if (v < WQAccessRouteAuto || v > WQAccessRouteWorseQueryOnly) return WQAccessRouteAuto;
    return (WQAccessRoute)v;
}

static NSString *wq_access_route_label(WQAccessRoute route)
{
    return route == WQAccessRoutePreferHotdog ? @"prefer hotd0g"
         : route == WQAccessRouteWorseQueryOnly ? @"worse_query only" : @"automatic";
}

static void wq_grants_clear(void)
{
    wq_grants_init();
    [gGrantLock lock];
    for (NSNumber *handle in gGrants.allValues) wq_release_handle(handle.longLongValue);
    [gGrants removeAllObjects];
    [gGrantOrder removeAllObjects];
    gGrantGeneration++;
    [gGrantLock unlock];
}

void wq_set_access_route(WQAccessRoute route)
{
    BOOL changed = route != wq_access_route();
    [NSUserDefaults.standardUserDefaults setInteger:route forKey:kWQAccessRoutePref];
    wq_log(@"grant: access route set to %@", wq_access_route_label(route));
    if (!changed) return;
    // What the other route granted or listed must not answer for this one:
    // folders opened before kept working through the old route's handles, so
    // a comparison of the two routes was wrong until the app was restarted.
    // A request running now finishes under the old route: the generation
    // keeps its grant out of the cache.
    wq_grants_clear();
    wq_hotdog_reset();
}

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

#ifdef WQ_ACCESS_TESTING
// Tests override the platform answer so one build can exercise both routes.
// Default "available" keeps every older scan fixture on its original path.
static int wq_test_worse_query_available_override = 1;
static NSArray<NSString *> *(^wq_test_hotdog_enumerator)(NSString *);
static BOOL (^wq_test_grant_hook)(NSString *path);

void wq_test_set_worse_query_available(BOOL available)
{
    wq_test_worse_query_available_override = available ? 1 : 0;
}

void wq_test_set_hotdog_enumerator(NSArray<NSString *> *(^enumerator)(NSString *))
{
    wq_test_hotdog_enumerator = [enumerator copy];
}
#endif

// Whether worse_query can work here at all. It does not exist before iOS 26,
// needs an App Group for its token cache, and Apple patched it in iOS 27.3
// beta 2. Where this is NO, hotd0g is the only route and a full inode scan
// would find folders it cannot open.
BOOL wq_worse_query_available(void)
{
#ifdef WQ_ACCESS_TESTING
    if (wq_test_worse_query_available_override >= 0)
        return wq_test_worse_query_available_override == 1;
#endif
    if (!wq_worse_query_supported_os()) return NO;
    return wq_app_group() != nil;
}

BOOL wq_worse_query_supported_os(void)
{
#ifdef WQ_ACCESS_TESTING
    if (wq_test_worse_query_available_override >= 0)
        return wq_test_worse_query_available_override == 1;
#endif
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSString *version = NSProcessInfo.processInfo.operatingSystemVersionString ?: @"older iOS";
            wq_log(@"grant: %@ is below iOS 26, where worse_query does not exist; only hotd0g is used (selected route: %@)",
                   version, wq_access_route_label(wq_access_route()));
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
#ifdef WQ_ACCESS_TESTING
    if (wq_test_grant_hook) {
        BOOL granted = wq_test_grant_hook(path);
        errno = saved;
        return granted;
    }
#endif
    BOOL granted = wq_grant_unchecked(path);
    errno = saved;
    return granted;
}

// Called with gGrantLock held, right before a new grant is stored.
static void wq_grants_make_room(void)
{
    while (gGrantOrder.count >= kMaxGrants) {
        NSString *oldest = gGrantOrder.firstObject;
        wq_release_handle(gGrants[oldest].longLongValue);
        [gGrants removeObjectForKey:oldest];
        [gGrantOrder removeObjectAtIndex:0];
    }
}

// Whether `key` is granted; a hit becomes the most recently used. Also
// reports the generation, for a request about to start.
static BOOL wq_grant_cached(NSString *key, uint64_t *generation)
{
    [gGrantLock lock];
    BOOL known = gGrants[key] != nil;
    if (known) {
        [gGrantOrder removeObject:key];   // most recently used goes last
        [gGrantOrder addObject:key];
    }
    if (generation) *generation = gGrantGeneration;
    [gGrantLock unlock];
    return known;
}

// Stores a new grant, unless the route changed since its request began
// (then it is released and NO returned). Room is made only now that there
// is a grant (see wq_grants_make_room).
static BOOL wq_grant_store(NSString *key, int64_t handle, uint64_t generation)
{
    [gGrantLock lock];
    BOOL current = generation == gGrantGeneration;
    BOOL duplicate = current && gGrants[key] != nil;
    if (current && !duplicate) {
        wq_grants_make_room();
        gGrants[key] = @(handle);
        [gGrantOrder addObject:key];
    }
    [gGrantLock unlock];
    if (!current || duplicate) wq_release_handle(handle);
    return current;
}

// Requests access to `key`: a handle, or a negative code. Called with
// gGrantAcquireLock held, never gGrantLock.
static int64_t wq_grant_acquire(NSString *key)
{
#ifdef WQ_ACCESS_TESTING
    int64_t (^acquireHook)(NSString *) = wq_test_acquire_hook;   // held while it runs
    if (acquireHook) return acquireHook(key);
#endif
    struct stat st;
    WQAccessRoute route = wq_access_route();
    BOOL worsened = wq_worse_query_available();
    // On iOS 17/18 worse_query is unavailable, so the "worse_query only"
    // preference cannot be honored; hotd0g is the only way to open anything.
    // (Same rule as wq_direct_container_children: the preference only counts
    // where worse_query can work.)
    BOOL hotdog = wq_hotdog_supports(key) && (!worsened || route != WQAccessRouteWorseQueryOnly);
    if (lstat(key.fileSystemRepresentation, &st) != 0) {
        int statError = errno;
        int64_t handle = -1;
        // worse_query needs an existing, statable target. hotd0g does not:
        // LocalStorage can walk from a reachable ancestor by inode, and the
        // Photos provider only needs the requested path. Do not let the early
        // lstat gate prevent exactly the denied paths hotd0g is meant to reach.
        if ((statError == EPERM || statError == EACCES) && hotdog)
            handle = wq_hotdog_grant_handle(key);
        return handle;
    }
    int64_t handle = -1;
    BOOL triedHotdog = NO;
    // On iOS 18/17 (and anywhere worse_query is patched away) hotd0g is the
    // only working route, so try it first and don't spend a query on
    // worse_query. Prefer hotd0g always tries it first.
    if (hotdog && (route == WQAccessRoutePreferHotdog || !worsened)) {
        handle = wq_hotdog_grant_handle(key);
        triedHotdog = YES;
    }
    // iOS 26 needs the alternative query flags; try the likely ones first so
    // a grant costs one query, and the other set only when that fails. A
    // token can also be issued and consumed yet not open the target (seen on
    // 27.0.1 with an AltStore app group): check, and then try the other flags.
    // The set that works is remembered for the rest of the run.
    if (handle < 0 && worsened) {
        static int preferAlt = -1;
        BOOL altFirst = preferAlt >= 0 ? (BOOL)preferAlt : !wq_system_areas_reachable();
        BOOL ranWorseQuery = NO;
        handle = wq_query(key, altFirst);
        ranWorseQuery = YES;
        // A broken access cache refuses every folder until it is repaired: do
        // what Settings → Reset Access Cache does (nothing is deleted; anything
        // in the way is renamed aside), at most once a minute, and ask again.
        if (handle == -5) {
            static CFAbsoluteTime lastRepair;
            if (CFAbsoluteTimeGetCurrent() - lastRepair > 60) {
                lastRepair = CFAbsoluteTimeGetCurrent();
                NSString *error = nil;
                BOOL repaired = wq_reset_access_cache(&error);
                wq_log(@"grant: access cache repaired automatically%@", repaired ? @"" : [@" — FAILED: " stringByAppendingString:error ?: @"?"]);
                if (repaired) handle = wq_query(key, altFirst);
            }
        }
        BOOL usedAlt = altFirst;
        if (handle >= 0 && !wq_grant_opens(key)) {
            static BOOL logged;
            if (!logged) {
                logged = YES;
                wq_log(@"grant: the token for %@ doesn't open it (%@ query flags); trying the other flags", key,
                       altFirst ? @"alternative" : @"standard");
            }
            wq_release_handle(handle);
            handle = -8;
        }
        if (handle < 0 && handle != -1 && handle != -2) {
            int64_t alt = wq_query(key, !altFirst);
            if (alt >= 0 && !wq_grant_opens(key)) {
                wq_release_handle(alt);
                alt = -8;
            }
            if (alt >= 0) {
                handle = alt;
                usedAlt = !altFirst;
            }
        }
        // Decided once, by the first grant that works: some targets refuse to
        // open for their own reasons, and a per-target fallback already covers
        // the rest, so flipping the preference back and forth only costs queries.
        if (ranWorseQuery && handle >= 0 && preferAlt < 0) {
            preferAlt = usedAlt;
            if (usedAlt != !wq_system_areas_reachable())
                wq_log(@"grant: the %@ query flags work on this device", usedAlt ? @"alternative" : @"standard");
        }
    }
    // Second route when worse_query can't reach a path it should: hotd0g.
    // Only in Automatic (Prefer hotd0g already tried it first; worse_query
    // only disables it), for existing targets (lstat above already returned
    // for missing ones) under the roots it covers, and only after worse_query
    // failed, so the success path and its timing are unchanged. This is what
    // keeps WQ Files working on iOS 27.3, where worse_query is patched.
    if (handle < 0 && hotdog && !triedHotdog) {
        static dispatch_once_t announced;
        dispatch_once(&announced, ^{ wq_log(@"grant: worse_query refused a reachable path; trying hotd0g"); });
        handle = wq_hotdog_grant_handle(key);
    }
    return handle;
}

static BOOL wq_grant_unchecked(NSString *path)
{
    wq_grants_init();
    NSString *key = wq_norm(path);
    if (wq_grant_cached(key, NULL)) return YES;
    // A route change while the request ran makes its grant stale: asked
    // again once, under the new route.
    for (int attempt = 0; attempt < 2; attempt++) {
        [gGrantAcquireLock lock];
        uint64_t generation = 0;
        // A caller that asked for the same folder may have got it meanwhile.
        if (wq_grant_cached(key, &generation)) {
            [gGrantAcquireLock unlock];
            return YES;
        }
        int64_t handle = wq_grant_acquire(key);
        // Stored before the next request starts, so a caller waiting for
        // the same folder finds it in the cache.
        BOOL stored = handle >= 0 && wq_grant_store(key, handle, generation);
        [gGrantAcquireLock unlock];
        if (handle < 0) return NO;   // failures are retried next time
        if (stored) return YES;
    }
    return NO;
}

