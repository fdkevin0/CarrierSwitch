import Darwin
import Foundation
import WQAccess

enum CarrierPaths {
    static let bundleLinks = "/private/var/mobile/Library/Carrier Bundles/BundleLinks"
    static let carrier1 = "Carrier1Bundle.bundle"
    static let carrier2 = "Carrier2Bundle.bundle"
    static let cmcc = "/System/Library/Carrier Bundles/iPhone/46000"
    static let cmccNamed = "/System/Library/Carrier Bundles/iPhone/CMCC_cn.bundle"
    static let cmhk = "/System/Library/Carrier Bundles/iPhone/45412"
    static let cmhkNamed = "/System/Library/Carrier Bundles/iPhone/CMCC_hk.bundle"
    static let ctm = "/System/Library/Carrier Bundles/iPhone/45501"
    static let ctmNamed = "/System/Library/Carrier Bundles/iPhone/CTM_mo.bundle"
    static let nonPublic = "/System/Library/Carrier Bundles/iPhone/NonPublicNetwork.bundle"
}

enum DirectoryMode {
    static let writable: UInt32 = 0o755
    static let locked: UInt32 = 0o555
    static let writeBitsMask: UInt32 = 0o222
    static let permissionMask: UInt32 = 0o777
    static let specialBitsMask: UInt32 = 0o7000
    static let fullModeMask: UInt32 = 0o7777

    static func isLocked(_ mode: UInt32) -> Bool {
        (mode & writeBitsMask) == 0
    }

    static func format(_ mode: UInt32) -> String {
        String(format: "%04o", mode)
    }
}

enum CarrierSlot: Int, CaseIterable, Identifiable, Codable, Sendable {
    case one = 1
    case two = 2

    var id: Int { rawValue }
    var other: CarrierSlot { self == .one ? .two : .one }
    var linkName: String { self == .one ? CarrierPaths.carrier1 : CarrierPaths.carrier2 }
}

enum LinkKind: Equatable, Sendable {
    case missing, symbolicLink, directory, regularFile, other
}

enum EngineError: Equatable, Sendable {
    case invalidPath(String), invalidLinkName(String), invalidBackupName(String)
    case directoryMissing, directoryNotFolder, accessDenied(String)
    case linkMissing(String), linkNotSymlink(String)
    case backupExists(String), backupNotFound(String), targetMissing(String)
    case unlockFailed(String), backupRenameFailed(String), symlinkCreateFailed(String)
    case linkActivateFailed(String), verifyMismatch(String), restoreFailed(String)
    case deleteFailed(deleted: Int, total: Int), chmodFailed(String)
}

enum EngineWarning: Equatable, Sendable {
    case unverifiedTarget(String), pruneSkipped(String)
    case pruneItemFailed(name: String, reason: String), deleteItemFailed(name: String, reason: String)
    case lockFailed(String), modeRestoreFailed(String)
    case rollbackLinkChanged(String), rollbackFailed(String)
}

struct BackupItem: Equatable, Identifiable, Sendable {
    var id: String { name }
    let name: String
    let target: String
    let automatic: Bool
    let savedAt: Date
}

struct WorkspaceStatus: Equatable, Sendable {
    let directoryPath: String
    let linkName: String
    var directoryExists = false
    var directoryReadable = false
    var accessReady = false
    var accessError: EngineError?
    var directoryMode: UInt32 = 0
    var linkKind: LinkKind = .missing
    var linkTarget: String?
    var linkTargetExists = false
    var linkTargetIsDirectory = false
    var backups: [BackupItem] = []
    var hotdogStatus: String
    var hotdogCarrierState: WQHotdogCarrierState
    var worseQueryAvailable: Bool
    var appGroupIdentifier: String?

    var directoryLocked: Bool { directoryReadable && DirectoryMode.isLocked(directoryMode) }
    var directoryModeString: String { directoryExists ? DirectoryMode.format(directoryMode) : "—" }
}

struct OperationResult: Equatable, Sendable {
    var ok: Bool
    var error: EngineError?
    var status: WorkspaceStatus
    var backupName: String?
    var previousTarget: String?
    var resultingTarget: String?
    var savedCurrentAs: String?
    var directoryModeBefore: UInt32 = 0
    var directoryModeAfter: UInt32
    var lockedAfter: Bool
    var rollbackAttempted = false
    var rollbackSucceeded = false
    var warnings: [EngineWarning] = []

    init(ok: Bool, error: EngineError? = nil, status: WorkspaceStatus) {
        self.ok = ok
        self.error = error
        self.status = status
        self.directoryModeAfter = status.directoryMode
        self.lockedAfter = DirectoryMode.isLocked(status.directoryMode)
    }
}

enum CarrierEngine {
    private static let maxReplacementSuffixAttempts = 1000

    static func inspect(directoryPath: String, linkName: String) -> WorkspaceStatus {
        let dir = canonicalVar(directoryPath)
        var status = WorkspaceStatus(
            directoryPath: dir,
            linkName: linkName,
            hotdogStatus: wq_hotdog_status(),
            hotdogCarrierState: wq_hotdog_carrier_state(),
            worseQueryAvailable: wq_worse_query_available(),
            appGroupIdentifier: wq_app_group()
        )
        guard isValidPath(dir) else { status.accessError = .invalidPath(dir); return status }
        guard isValidLink(linkName) else { status.accessError = .invalidLinkName(linkName); return status }

        guard let dirStat = statNoFollow(dir) else {
            status.accessError = errno == ENOENT ? .directoryMissing : .accessDenied(errText(errno))
            return refreshedMeta(status)
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            status.accessError = .directoryNotFolder
            return status
        }

        status.directoryExists = true
        status.directoryMode = UInt32(dirStat.st_mode) & DirectoryMode.fullModeMask

        guard let names = listDir(dir) else {
            status.accessError = .accessDenied(errText(errno))
            return refreshedMeta(status)
        }
        status.accessReady = true
        status.directoryReadable = true

        let linkPath = joinPath(dir, linkName)
        if let st = statNoFollow(linkPath) {
            status.linkKind = kind(of: st.st_mode)
            if status.linkKind == .symbolicLink {
                if let target = readLink(linkPath), !target.isEmpty {
                    status.linkTarget = target
                    if let resolved = statFollow(target) {
                        status.linkTargetExists = true
                        status.linkTargetIsDirectory = (resolved.st_mode & S_IFMT) == S_IFDIR
                    } else if statNoFollow(target) != nil {
                        status.linkTargetExists = true
                        status.linkTargetIsDirectory = false
                    }
                } else {
                    status.linkKind = .other
                }
            }
        } else if errno != ENOENT {
            status.linkKind = .other
        }

        let prefix = linkName + "."
        status.backups = names
            .filter { $0.hasPrefix(prefix) && $0 != linkName }
            .compactMap { name in
                let path = joinPath(dir, name)
                guard let st = statNoFollow(path), (st.st_mode & S_IFMT) == S_IFLNK,
                      let target = readLink(path), !target.isEmpty else { return nil }
                return BackupItem(
                    name: name,
                    target: target,
                    automatic: isAutoBackup(name, link: linkName),
                    savedAt: Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec))
                )
            }
            .sorted {
                $0.savedAt != $1.savedAt
                    ? $0.savedAt > $1.savedAt
                    : $1.name.compare($0.name, options: .numeric) == .orderedAscending
            }
        return refreshedMeta(status)
    }

    static func targetPath(fromCandidates candidates: [String]) -> String? {
        resolveCandidates(candidates).path
    }

    static func switchLink(
        directoryPath: String,
        linkName: String,
        targets: [String],
        backupName: String,
        lockDirectory: Bool
    ) -> OperationResult {
        var resolvedTarget: (path: String?, unverified: Bool, reason: String) = (nil, false, "")
        return mutate(directoryPath: directoryPath, linkName: linkName, validate: { dir, before in
            if let invalid = targets.first(where: { !isValidPath($0) }) { return .invalidPath(invalid) }
            guard isValidBackupName(backupName), backupName.hasPrefix(linkName + ".") else {
                return .invalidBackupName(backupName)
            }
            guard before.linkKind != .missing else { return .linkMissing(linkName) }
            guard before.linkKind == .symbolicLink, let old = before.linkTarget, !old.isEmpty else {
                return .linkNotSymlink(linkName)
            }
            if statNoFollow(joinPath(dir, backupName)) != nil {
                return .backupExists(backupName)
            }
            resolvedTarget = resolveCandidates(targets)
            guard resolvedTarget.path != nil else { return .targetMissing(targets.joined(separator: "\n")) }
            return nil
        }) { dir, dirfd, before, result, finalMode in
            guard let target = resolvedTarget.path else {
                result.error = .targetMissing(targets.joined(separator: "\n"))
                return false
            }
            if resolvedTarget.unverified {
                result.warnings.append(.unverifiedTarget(resolvedTarget.reason))
            }

            result.backupName = backupName
            result.previousTarget = before.linkTarget

            guard let oldStat = statAt(dirfd, linkName), (oldStat.st_mode & S_IFMT) == S_IFLNK else {
                result.error = .linkNotSymlink(linkName)
                return false
            }

            // Stage new symlink first so creation failure leaves live link untouched.
            let temp = ".\(linkName).carrierswitch-\(UUID().uuidString)"
            let symErr = retryErr([dir]) { symlinkat(target, dirfd, temp) }
            if symErr != 0 {
                result.error = .symlinkCreateFailed(errText(symErr))
                return false
            }
            guard let madeStat = statAt(dirfd, temp) else {
                let err = errno
                _ = unlinkAt(dirfd, dir, temp, expected: nil)
                result.error = .symlinkCreateFailed(errText(err))
                return false
            }

            let bakErr = renameExclAt(dirfd, dir, from: linkName, to: backupName, expected: oldStat)
            if bakErr != 0 {
                _ = unlinkAt(dirfd, dir, temp, expected: madeStat)
                result.error = .backupRenameFailed(errText(bakErr))
                return false
            }

            let actErr = renameExclAt(dirfd, dir, from: temp, to: linkName, expected: madeStat)
            if actErr != 0 {
                _ = unlinkAt(dirfd, dir, temp, expected: madeStat)
                result.rollbackAttempted = true
                result.rollbackSucceeded = rollbackSwitch(dirfd, dir, linkName, backupName, oldStat, nil, &result.warnings)
                result.error = .linkActivateFailed(errText(actErr))
                return false
            }

            let readBack = readLink(joinPath(dir, linkName))
            if readBack != target {
                result.rollbackAttempted = true
                result.rollbackSucceeded = rollbackSwitch(dirfd, dir, linkName, backupName, oldStat, madeStat, &result.warnings)
                result.error = .verifyMismatch(readBack ?? "")
                return false
            }

            pruneAutoBackups(dirfd, dir, linkName, keep: backupName, warnings: &result.warnings)
            result.resultingTarget = target
            if lockDirectory { finalMode = DirectoryMode.locked }
            return true
        }
    }

    static func setBundleLinksLocked(directoryPath: String, locked: Bool, linkName: String) -> OperationResult {
        let dir = canonicalVar(directoryPath)
        let validLink = isValidLink(linkName) ? linkName : CarrierPaths.carrier1
        let before = inspect(directoryPath: dir, linkName: validLink)
        guard before.directoryExists else {
            return OperationResult(ok: false, error: .directoryMissing, status: before)
        }
        guard before.accessReady else {
            return OperationResult(ok: false, error: before.accessError ?? .accessDenied(""), status: before)
        }

        let currentMode = before.directoryMode & DirectoryMode.permissionMask
        if DirectoryMode.isLocked(currentMode) == locked {
            var noop = OperationResult(ok: true, status: before)
            noop.directoryModeBefore = currentMode
            return noop
        }

        let targetMode = locked ? DirectoryMode.locked : (currentMode | UInt32(S_IWUSR))
        let err = chmodDir(dir, mode: targetMode)
        var result = OperationResult(
            ok: err == 0,
            error: err == 0 ? nil : .chmodFailed(errText(err)),
            status: inspect(directoryPath: dir, linkName: validLink)
        )
        result.directoryModeBefore = currentMode
        return result
    }

    static func restoreBackup(
        directoryPath: String,
        linkName: String,
        backupName: String,
        restoreDirectoryMode: UInt32
    ) -> OperationResult {
        let masked = restoreDirectoryMode & DirectoryMode.permissionMask
        let requestedMode = masked == 0 ? DirectoryMode.writable : masked
        return mutate(directoryPath: directoryPath, linkName: linkName, validate: { _, before in
            guard isValidBackupName(backupName) else { return .invalidBackupName(backupName) }
            guard before.backups.contains(where: { $0.name == backupName }) else { return .backupNotFound(backupName) }
            guard before.linkKind == .symbolicLink || before.linkKind == .missing else {
                return .linkNotSymlink(linkName)
            }
            return nil
        }) { dir, dirfd, before, result, finalMode in
            guard let backupTarget = before.backups.first(where: { $0.name == backupName })?.target else {
                result.error = .backupNotFound(backupName)
                return false
            }
            result.backupName = backupName
            result.previousTarget = before.linkTarget

            if before.linkKind == .symbolicLink && before.linkTarget == backupTarget {
                result.resultingTarget = before.linkTarget
                finalMode = requestedMode
                return true
            }

            guard let bakStat = statAt(dirfd, backupName), (bakStat.st_mode & S_IFMT) == S_IFLNK else {
                result.error = .backupNotFound(backupName)
                return false
            }

            var savedName: String?
            var currentStat: stat?
            if before.linkKind == .symbolicLink {
                guard let st = statAt(dirfd, linkName), (st.st_mode & S_IFMT) == S_IFLNK else {
                    result.error = .linkNotSymlink(linkName)
                    return false
                }
                currentStat = st
                let replacement = uniqueReplacementName(dirfd, linkName)
                let err = renameExclAt(dirfd, dir, from: linkName, to: replacement, expected: st)
                if err != 0 {
                    result.error = .backupRenameFailed(errText(err))
                    return false
                }
                savedName = replacement
            }

            let err = renameExclAt(dirfd, dir, from: backupName, to: linkName, expected: bakStat)
            if err != 0 {
                if let savedName, let currentStat {
                    result.rollbackAttempted = true
                    result.rollbackSucceeded = renameExclAt(dirfd, dir, from: savedName, to: linkName, expected: currentStat) == 0
                    if !result.rollbackSucceeded { result.warnings.append(.rollbackFailed(savedName)) }
                }
                result.error = .restoreFailed(errText(err))
                return false
            }

            let readBack = readLink(joinPath(dir, linkName))
            if readBack != backupTarget {
                result.rollbackAttempted = true
                let bakBack = renameExclAt(dirfd, dir, from: linkName, to: backupName, expected: bakStat) == 0
                let curBack: Bool = if let savedName, let currentStat {
                    renameExclAt(dirfd, dir, from: savedName, to: linkName, expected: currentStat) == 0
                } else {
                    true
                }
                result.rollbackSucceeded = bakBack && curBack
                if !result.rollbackSucceeded { result.warnings.append(.rollbackFailed(linkName)) }
                result.error = .verifyMismatch(readBack ?? "")
                return false
            }

            if let savedName { pruneAutoBackups(dirfd, dir, linkName, keep: savedName, warnings: &result.warnings) }
            result.resultingTarget = backupTarget
            result.savedCurrentAs = savedName
            finalMode = requestedMode
            return true
        }
    }

    static func deleteBackups(directoryPath: String, linkName: String, backupNames: [String]) -> OperationResult {
        var seen = Set<String>()
        let unique = backupNames.filter { seen.insert($0).inserted }
        return mutate(directoryPath: directoryPath, linkName: linkName, validate: { _, before in
            guard before.linkKind == .symbolicLink else { return .linkNotSymlink(linkName) }
            guard !unique.isEmpty else { return .invalidBackupName("") }
            let listed = Set(before.backups.map(\.name))
            return unique.first(where: { !listed.contains($0) }).map { .backupNotFound($0) }
        }) { dir, dirfd, _, result, _ in
            var deleted = 0
            for name in unique {
                guard let st = statAt(dirfd, name) else {
                    result.warnings.append(.deleteItemFailed(name: name, reason: errText(errno)))
                    continue
                }
                guard (st.st_mode & S_IFMT) == S_IFLNK else {
                    result.warnings.append(.deleteItemFailed(name: name, reason: "not a symlink"))
                    continue
                }
                let err = unlinkAt(dirfd, dir, name, expected: st)
                if err == 0 {
                    deleted += 1
                } else {
                    result.warnings.append(.deleteItemFailed(name: name, reason: errText(err)))
                }
            }
            if deleted == unique.count { return true }
            result.error = .deleteFailed(deleted: deleted, total: unique.count)
            return false
        }
    }

    // MARK: - Shared Mutation & Helpers

    private static func mutate(
        directoryPath: String,
        linkName: String,
        validate: (_ dir: String, _ before: WorkspaceStatus) -> EngineError?,
        body: (_ dir: String, _ dirfd: Int32, _ before: WorkspaceStatus, _ result: inout OperationResult, _ finalMode: inout UInt32) -> Bool
    ) -> OperationResult {
        let dir = canonicalVar(directoryPath)
        guard isValidLink(linkName) else {
            return OperationResult(
                ok: false,
                error: .invalidLinkName(linkName),
                status: inspect(directoryPath: dir, linkName: CarrierPaths.carrier1)
            )
        }
        let before = inspect(directoryPath: dir, linkName: linkName)
        guard before.accessReady else {
            return OperationResult(ok: false, error: before.accessError ?? .accessDenied(""), status: before)
        }
        if let err = validate(dir, before) {
            return OperationResult(ok: false, error: err, status: before)
        }

        let originalMode = before.directoryMode
        let originalPerms = originalMode & DirectoryMode.permissionMask
        let wasLocked = DirectoryMode.isLocked(originalMode)
        if wasLocked {
            let err = chmodDir(dir, mode: originalPerms | UInt32(S_IWUSR))
            if err != 0 {
                var failed = OperationResult(ok: false, error: .unlockFailed(errText(err)), status: before)
                failed.directoryModeBefore = originalMode
                return failed
            }
        }

        let dirfd = openDirFD(dir)
        guard dirfd >= 0 else {
            let openErr = errno
            if wasLocked { _ = chmodDir(dir, mode: originalPerms) }
            var failed = OperationResult(
                ok: false,
                error: .accessDenied(errText(openErr)),
                status: inspect(directoryPath: dir, linkName: linkName)
            )
            failed.directoryModeBefore = originalMode
            return failed
        }

        var result = OperationResult(ok: false, status: before)
        result.directoryModeBefore = originalMode
        var finalMode = originalPerms
        let ok: Bool = { defer { close(dirfd) }; return body(dir, dirfd, before, &result, &finalMode) }()

        if ok {
            let writable = wasLocked ? (originalPerms | UInt32(S_IWUSR)) : originalPerms
            if finalMode != writable {
                // Verify chmod works on this route before removing write bits, so
                // a sandbox that allows locking cannot strand the user in 0555.
                if DirectoryMode.isLocked(finalMode), !wasLocked {
                    let probeErr = chmodDir(dir, mode: writable)
                    if probeErr != 0 {
                        result.warnings.append(.lockFailed(errText(probeErr)))
                    } else {
                        let err = chmodDir(dir, mode: finalMode)
                        if err != 0 { result.warnings.append(.lockFailed(errText(err))) }
                    }
                } else {
                    let err = chmodDir(dir, mode: finalMode)
                    if err != 0 {
                        result.warnings.append(
                            DirectoryMode.isLocked(finalMode)
                                ? .lockFailed(errText(err))
                                : .modeRestoreFailed(errText(err))
                        )
                    }
                }
            }
        } else if wasLocked {
            let err = chmodDir(dir, mode: originalPerms)
            if err != 0 { result.warnings.append(.modeRestoreFailed(errText(err))) }
        }

        let after = inspect(directoryPath: dir, linkName: linkName)
        result.ok = ok
        result.status = after
        result.directoryModeAfter = after.directoryMode
        result.lockedAfter = DirectoryMode.isLocked(after.directoryMode)
        return result
    }

    private static func rollbackSwitch(
        _ dirfd: Int32, _ dir: String, _ linkName: String, _ backupName: String,
        _ backupStat: stat, _ madeStat: stat?, _ warnings: inout [EngineWarning]
    ) -> Bool {
        if let cur = statAt(dirfd, linkName) {
            guard (cur.st_mode & S_IFMT) == S_IFLNK, madeStat.map({ sameEntry(cur, $0) }) == true else {
                warnings.append(.rollbackLinkChanged(linkName))
                return false
            }
            let err = unlinkAt(dirfd, dir, linkName, expected: madeStat)
            if err != 0 {
                warnings.append(.rollbackFailed(errText(err)))
                return false
            }
        } else if errno != ENOENT {
            warnings.append(.rollbackFailed(errText(errno)))
            return false
        }
        let err = renameExclAt(dirfd, dir, from: backupName, to: linkName, expected: backupStat)
        if err != 0 {
            warnings.append(.rollbackFailed(errText(err)))
            return false
        }
        return true
    }

    private static func pruneAutoBackups(_ dirfd: Int32, _ dir: String, _ link: String, keep: String, warnings: inout [EngineWarning]) {
        guard let names = listDir(dir), let ks = statAt(dirfd, keep), (ks.st_mode & S_IFMT) == S_IFLNK else {
            warnings.append(.pruneSkipped(keep))
            return
        }
        for name in names where name != keep && isAutoBackup(name, link: link) {
            guard let st = statAt(dirfd, name), (st.st_mode & S_IFMT) == S_IFLNK else { continue }
            let err = unlinkAt(dirfd, dir, name, expected: st)
            if err != 0 { warnings.append(.pruneItemFailed(name: name, reason: errText(err))) }
        }
    }

    private static func resolveCandidates(_ candidates: [String]) -> (path: String?, unverified: Bool, reason: String) {
        let valid = candidates.filter(isValidPath)
        var lastErr: Int32 = 0
        for candidate in valid {
            if statNoFollow(candidate) != nil { return (candidate, false, "") }
            lastErr = errno
        }
        guard let first = valid.first else { return (nil, false, "") }
        let parent = (first as NSString).deletingLastPathComponent
        if let entries = listDir(parent).map(Set.init) {
            return (valid.first(where: { entries.contains(($0 as NSString).lastPathComponent) }), true, errText(lastErr))
        }
        if statNoFollow(parent) == nil && errno == ENOENT { return (nil, false, "") }
        return (first, true, errText(lastErr))
    }

    private static func uniqueReplacementName(_ dirfd: Int32, _ link: String) -> String {
        let base = "\(link).carrierswitch.replaced-\(Int64(time(nil)))"
        for i in 1..<maxReplacementSuffixAttempts {
            let name = i == 1 ? base : "\(base)-\(i)"
            if statAt(dirfd, name) == nil && errno == ENOENT { return name }
        }
        return "\(link).carrierswitch.replaced-\(UUID().uuidString)"
    }

    // MARK: - POSIX Primitives

    private static func retryWithGrant<T>(_ paths: [String], ok: (T) -> Bool, _ call: () -> T) -> T {
        var value = call()
        var err = errno
        guard !ok(value), err == EACCES || err == EPERM else { return value }
        for path in paths where !path.isEmpty {
            guard wq_grant(path) else { continue }
            value = call()
            err = errno
            if ok(value) || (err != EACCES && err != EPERM) {
                errno = err
                return value
            }
        }
        errno = err
        return value
    }

    private static func retryErr(_ paths: [String], _ call: () -> Int32) -> Int32 {
        retryWithGrant(paths, ok: { $0 == 0 }, call) == 0 ? 0 : errno
    }

    private static func statNoFollow(_ path: String) -> stat? {
        var st = stat()
        let parent = (path as NSString).deletingLastPathComponent
        return retryWithGrant([parent, path], ok: { $0 == 0 }) { lstat(path, &st) } == 0 ? st : nil
    }

    private static func statFollow(_ path: String) -> stat? {
        var st = stat()
        let parent = (path as NSString).deletingLastPathComponent
        return retryWithGrant([parent, path], ok: { $0 == 0 }) { stat(path, &st) } == 0 ? st : nil
    }

    private static func joinPath(_ dir: String, _ component: String) -> String {
        (dir as NSString).appendingPathComponent(component)
    }

    private static func statAt(_ dirfd: Int32, _ name: String) -> stat? {
        var st = stat()
        return fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? st : nil
    }

    private static func readLink(_ path: String) -> String? {
        var buf = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let parent = (path as NSString).deletingLastPathComponent
        let len = retryWithGrant([parent, path], ok: { $0 > 0 }) {
            buf.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return -1 }
                return readlink(path, base, raw.count - 1)
            }
        }
        guard len > 0 && len < buf.count else { return nil }
        return String(decoding: buf.prefix(len), as: UTF8.self)
    }

    private static func listDir(_ dir: String) -> [String]? {
        guard let handle = retryWithGrant([dir], ok: { $0 != nil }, { opendir(dir) }) else { return nil }
        defer { closedir(handle) }
        var names: [String] = []
        while let entry = readdir(handle) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if name != "." && name != ".." && !name.isEmpty { names.append(name) }
        }
        return names
    }

    private static func openDirFD(_ dir: String) -> Int32 {
        retryWithGrant([dir], ok: { $0 >= 0 }) { open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
    }

    private static func chmodDir(_ dir: String, mode: UInt32) -> Int32 {
        let fd = openDirFD(dir)
        guard fd >= 0 else { return errno }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return errno }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return ENOTDIR }
        let wanted = mode_t((UInt32(st.st_mode) & DirectoryMode.specialBitsMask) | (mode & DirectoryMode.permissionMask))
        return retryErr([(dir as NSString).deletingLastPathComponent, dir]) { fchmod(fd, wanted) }
    }

    private static func renameExclAt(_ dirfd: Int32, _ dir: String, from: String, to: String, expected: stat?) -> Int32 {
        if let expected {
            guard let cur = statAt(dirfd, from) else { return errno }
            guard sameEntry(cur, expected) else { return EAGAIN }
        }
        return retryErr([dir]) { renameatx_np(dirfd, from, dirfd, to, UInt32(RENAME_EXCL)) }
    }

    private static func unlinkAt(_ dirfd: Int32, _ dir: String, _ name: String, expected: stat?) -> Int32 {
        if let expected {
            guard let cur = statAt(dirfd, name) else { return errno == ENOENT ? 0 : errno }
            guard sameEntry(cur, expected) else { return EAGAIN }
        }
        let err = retryErr([dir]) { unlinkat(dirfd, name, 0) }
        return err == ENOENT ? 0 : err
    }

    private static func refreshedMeta(_ status: WorkspaceStatus) -> WorkspaceStatus {
        var s = status
        s.hotdogStatus = wq_hotdog_status()
        s.hotdogCarrierState = wq_hotdog_carrier_state()
        return s
    }

    private static func canonicalVar(_ p: String) -> String {
        (p == "/var" || p.hasPrefix("/var/")) ? "/private" + p : p
    }

    private static func errText(_ err: Int32) -> String {
        err != 0 ? strerror(err).map { String(cString: $0) } ?? "unknown" : "unknown"
    }

    private static func sameEntry(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && (a.st_mode & S_IFMT) == (b.st_mode & S_IFMT)
    }

    private static func isValidLink(_ s: String) -> Bool {
        CarrierSlot.allCases.contains { $0.linkName == s }
    }

    private static func isValidPath(_ p: String) -> Bool {
        !p.isEmpty && p.hasPrefix("/") && !p.contains("\0") && !p.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    private static func isValidBackupName(_ s: String) -> Bool {
        !s.isEmpty && !s.contains("/") && !s.contains("\0") && s != "." && s != ".."
    }

    private static func isAutoBackup(_ s: String, link: String) -> Bool {
        (s.hasPrefix("\(link).carrierswitch-") && s.hasSuffix(".bak")) || s.hasPrefix("\(link).carrierswitch.replaced-")
    }

    private static func kind(of m: mode_t) -> LinkKind {
        switch m & S_IFMT {
        case S_IFLNK: .symbolicLink
        case S_IFDIR: .directory
        case S_IFREG: .regularFile
        default: .other
        }
    }
}
