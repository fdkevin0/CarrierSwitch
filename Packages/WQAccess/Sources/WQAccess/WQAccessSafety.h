// Portable implementation helpers for WQAccess; no privileged access is performed here.
#ifndef WQ_ACCESS_SAFETY_H
#define WQ_ACCESS_SAFETY_H
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/file.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct __SecTask *WQSecTaskRef;
extern WQSecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(WQSecTaskRef task, CFStringRef entitlement, CFErrorRef *error);
extern CFStringRef SecTaskCopySigningIdentifier(WQSecTaskRef task, CFErrorRef *error);

static const char *const WQCacheSaved = ".wq-caches-preserved";
static const char *const WQCacheLock = ".wq-caches-lock";

static inline NSString *WQCanonicalVarPath(NSString *path) {
    return ([path isEqualToString:@"/var"] || [path hasPrefix:@"/var/"])
        ? [@"/private" stringByAppendingString:path] : path;
}

static inline NSString *WQNormPath(NSString *path) {
    return WQCanonicalVarPath((path ?: @"").stringByStandardizingPath);
}

static inline int64_t WQSandboxConsume(const char *token) {
    typedef int64_t (*consume_fn)(const char *);
    static consume_fn consume;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ consume = (consume_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_consume"); });
    return consume ? consume(token) : -1;
}

static inline void WQSandboxRelease(int64_t handle) {
    typedef int (*release_fn)(int64_t);
    static release_fn release;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ release = (release_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_release"); });
    if (release && handle >= 0) release(handle);
}

static inline int WQOpenDirectoryNoLinks(NSString *path) {
    path = WQCanonicalVarPath(path);
    if (![path hasPrefix:@"/"] || [path rangeOfString:@"\0"].location != NSNotFound) { errno = EINVAL; return -1; }
    for (NSString *part in [path componentsSeparatedByString:@"/"]) {
        if ([part isEqualToString:@"."] || [part isEqualToString:@".."]) { errno = EINVAL; return -1; }
    }
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return -1;
    char real[MAXPATHLEN];
    if (fcntl(fd, F_GETPATH, real) != 0) { int err = errno; close(fd); errno = err; return -1; }
    NSString *got = [NSFileManager.defaultManager stringWithFileSystemRepresentation:real length:strlen(real)];
    if (!got || ![got.precomposedStringWithCanonicalMapping isEqualToString:path.precomposedStringWithCanonicalMapping]) {
        close(fd); errno = ELOOP; return -1;
    }
    return fd;
}

static inline int WQOpenRegularAt(int parent, const char *name, int flags, mode_t mode) {
    if (flags & O_TRUNC) { errno = EINVAL; return -1; }
    struct stat st;
    if (fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) == 0) {
        if (!S_ISREG(st.st_mode)) { errno = EINVAL; return -1; }
    } else if (errno != ENOENT || !(flags & O_CREAT)) return -1;
    int fd = openat(parent, name, flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode);
    if (fd < 0) return -1;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        int err = !S_ISREG(st.st_mode) ? EINVAL : errno;
        close(fd); errno = err; return -1;
    }
    return fd;
}

// Restores Caches from .wq-caches-preserved when a prior swap was interrupted.
// Never deletes a real Caches directory; only unlinks a leftover symlink.
static inline BOOL WQCacheSwapRecover(int library) {
    struct stat saved, current;
    BOOL hasSaved = fstatat(library, WQCacheSaved, &saved, AT_SYMLINK_NOFOLLOW) == 0;
    if (!hasSaved && errno != ENOENT) return NO;
    if (hasSaved) {
        if (!S_ISDIR(saved.st_mode)) { errno = EINVAL; return NO; }
        BOOL hasCaches = fstatat(library, "Caches", &current, AT_SYMLINK_NOFOLLOW) == 0;
        if (!hasCaches && errno != ENOENT) return NO;
        if (hasCaches) {
            if (!S_ISLNK(current.st_mode)) { errno = EEXIST; return NO; }
            if (unlinkat(library, "Caches", 0) != 0) return NO;
        }
        if (renameatx_np(library, WQCacheSaved, library, "Caches", RENAME_EXCL) != 0) return NO;
    }
    return YES;
}

static inline BOOL WQRecoverCacheSwapAtPath(NSString *libraryPath) {
    int library = WQOpenDirectoryNoLinks(libraryPath);
    if (library < 0) return errno == ENOENT;
    struct stat st;
    if (fstatat(library, WQCacheSaved, &st, AT_SYMLINK_NOFOLLOW) != 0) { close(library); return YES; }
    int lock = WQOpenRegularAt(library, WQCacheLock, O_RDWR | O_CREAT, 0600);
    BOOL ok = lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) == 0 && WQCacheSwapRecover(library);
    int err = errno;
    if (lock >= 0) close(lock);
    close(library);
    if (!ok) errno = err;
    return ok;
}

static inline BOOL WQCacheSwapReset(int library, NSMutableArray<NSString *> *done) {
    struct stat st;
    if (fstatat(library, "Caches", &st, AT_SYMLINK_NOFOLLOW) == 0) {
        if (S_ISLNK(st.st_mode)) {
            if (unlinkat(library, "Caches", 0) != 0) return NO;
            [done addObject:@"removed Caches link"];
        } else if (!S_ISDIR(st.st_mode)) {
            NSString *aside = [@".wq-caches-reset-" stringByAppendingString:NSUUID.UUID.UUIDString];
            if (renameatx_np(library, "Caches", library, aside.fileSystemRepresentation, RENAME_EXCL) != 0) return NO;
            [done addObject:[@"moved non-folder Caches to " stringByAppendingString:aside]];
        }
    } else if (errno != ENOENT) return NO;
    if (fstatat(library, WQCacheSaved, &st, AT_SYMLINK_NOFOLLOW) == 0) {
        BOOL cachesFree = fstatat(library, "Caches", &st, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT;
        NSString *dest = cachesFree ? @"Caches" : [@".wq-caches-reset-" stringByAppendingString:NSUUID.UUID.UUIDString];
        if (renameatx_np(library, WQCacheSaved, library, dest.fileSystemRepresentation, RENAME_EXCL) != 0) return NO;
        [done addObject:cachesFree ? @"restored preserved Caches" : [@"moved preserved Caches to " stringByAppendingString:dest]];
    } else if (errno != ENOENT) return NO;
    if (fstatat(library, "Caches", &st, AT_SYMLINK_NOFOLLOW) != 0) {
        if (errno != ENOENT || mkdirat(library, "Caches", 0755) != 0) return NO;
        [done addObject:@"created Caches"];
    } else if (!S_ISDIR(st.st_mode)) { errno = EINVAL; return NO; }
    return YES;
}

static inline int WQCacheLockOpenForRepair(int library, NSMutableArray<NSString *> *done) {
    int lock = WQOpenRegularAt(library, WQCacheLock, O_RDWR | O_CREAT, 0600);
    if (lock >= 0) return lock;
    struct stat st;
    if (fstatat(library, WQCacheLock, &st, AT_SYMLINK_NOFOLLOW) != 0) return -1;
    if (S_ISREG(st.st_mode)) { errno = EBUSY; return -1; }
    NSString *name = [@".wq-caches-lock-quarantine-" stringByAppendingString:NSUUID.UUID.UUIDString];
    if (renameatx_np(library, WQCacheLock, library, name.fileSystemRepresentation, RENAME_EXCL) != 0) return -1;
    [done addObject:[@"quarantined non-regular lock to " stringByAppendingString:name]];
    return WQOpenRegularAt(library, WQCacheLock, O_RDWR | O_CREAT | O_EXCL, 0600);
}

static inline BOOL WQCacheSwapBegin(int library, NSString *target) {
    if (!WQCacheSwapRecover(library)) return NO;
    struct stat st;
    if (fstatat(library, "Caches", &st, AT_SYMLINK_NOFOLLOW) != 0) {
        if (errno != ENOENT || mkdirat(library, "Caches", 0755) != 0 ||
            fstatat(library, "Caches", &st, AT_SYMLINK_NOFOLLOW) != 0) return NO;
    }
    if (!S_ISDIR(st.st_mode)) { errno = EINVAL; return NO; }
    if (renameatx_np(library, "Caches", library, WQCacheSaved, RENAME_EXCL) != 0) return NO;
    return symlinkat(target.fileSystemRepresentation, library, "Caches") == 0;
}

static inline NSString *WQGroupRootForPath(NSString *path) {
    if (!path.length) return nil;
    NSRange lc = [path rangeOfString:@"/LiveContainer/Data/AppGroup/"];
    if (lc.location == NSNotFound) return path;
    NSString *real = [path substringToIndex:lc.location];
    return [WQCanonicalVarPath(real.stringByDeletingLastPathComponent)
            isEqualToString:@"/private/var/mobile/Containers/Shared/AppGroup"] ? real : path;
}

static inline NSString *WQGroupRootFromTokenPath(NSString *path) {
    if (!path.length) return nil;
    NSString *p = WQCanonicalVarPath(path);
    if (![p hasSuffix:@"/Library/Caches"]) return nil;
    NSString *root = [p substringToIndex:p.length - @"/Library/Caches".length];
    if (![root.stringByDeletingLastPathComponent isEqualToString:@"/private/var/mobile/Containers/Shared/AppGroup"]) return nil;
    NSString *name = root.lastPathComponent;
    return (name.length && ![name isEqualToString:@"."] && ![name isEqualToString:@".."]) ? root : nil;
}

static inline NSString *WQSiriClientBundleID(NSString *applicationIdentifier, NSString *signingIdentifier) {
    if (applicationIdentifier.length) {
        NSRange dot = [applicationIdentifier rangeOfString:@"."];
        if (dot.location == NSNotFound) return applicationIdentifier;
        NSString *bundle = [applicationIdentifier substringFromIndex:NSMaxRange(dot)];
        return bundle.length ? bundle : nil;
    }
    return signingIdentifier.length ? signingIdentifier : nil;
}

static inline BOOL WQSiriIDLooksLikeSignulous(NSString *bundleID) {
    if (!bundleID.length) return NO;
    static NSRegularExpression *re;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"^app\\.[a-z]+[0-9]+\\.[a-z]+[0-9]+$"
                                                       options:0
                                                         error:nil];
    });
    return [re firstMatchInString:bundleID options:0 range:NSMakeRange(0, bundleID.length)] != nil;
}

// Patched in iOS 27.3 beta 2 (build 24C5049d; beta 1 was 24C5037i).
static inline BOOL WQWorseQueryPatchedBuild(NSString *build) {
    const char *s = build.UTF8String;
    if (!s) return NO;
    int major = 0, number = 0, digits = 0;
    while (*s >= '0' && *s <= '9') { major = major * 10 + (*s++ - '0'); digits++; }
    if (!digits || *s < 'A' || *s > 'Z') return NO;
    char train = *s++;
    digits = 0;
    while (*s >= '0' && *s <= '9' && digits < 6) { number = number * 10 + (*s++ - '0'); digits++; }
    if (!digits) return NO;
    if (major != 24) return major > 24;
    if (train != 'C') return train > 'C';
    return !(number >= 5000 && number < 5049);
}

#endif
