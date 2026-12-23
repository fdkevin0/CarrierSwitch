import Darwin
import Foundation
import WQAccess

enum CarrierPaths {
    static let bundleLinks = "/private/var/mobile/Library/Carrier Bundles/BundleLinks"
    static let carrier1 = "Carrier1Bundle.bundle", carrier2 = "Carrier2Bundle.bundle"
    private static let root = "/System/Library/Carrier Bundles/iPhone/"
    static let cmcc = root + "46000", cmccNamed = root + "CMCC_cn.bundle"
    static let cmhk = root + "45412", cmhkNamed = root + "CMCC_hk.bundle"
    static let ctm = root + "45501", ctmNamed = root + "CTM_mo.bundle"
    static let nonPublic = root + "NonPublicNetwork.bundle"
}

enum DirectoryMode {
    static let writable: UInt32 = 0o755, locked: UInt32 = 0o555
    static func isLocked(_ mode: UInt32) -> Bool { (mode & 0o222) == 0 }
    static func format(_ mode: UInt32) -> String { String(format: "%04o", mode) }
}

enum CarrierSlot: Int, CaseIterable, Identifiable, Codable, Sendable {
    case one = 1, two = 2
    var id: Int { rawValue }
    var other: CarrierSlot { self == .one ? .two : .one }
    var linkName: String { self == .one ? CarrierPaths.carrier1 : CarrierPaths.carrier2 }
    var title: String { String(localized: .sim(rawValue)) }
}

enum LinkKind: Equatable, Sendable {
    case missing, symbolicLink, directory, regularFile, other
    var localizedTitle: String {
        switch self {
        case .missing: String(localized: .missing)
        case .symbolicLink: String(localized: .symbolicLink)
        case .directory: String(localized: .directory)
        case .regularFile: String(localized: .regularFile)
        case .other: String(localized: .other)
        }
    }
}

enum EngineError: Equatable, Sendable {
    case invalidPath(String), invalidLinkName(String), invalidBackupName(String)
    case directoryMissing, linkNotSymlink(String)
    case backupExists(String), backupNotFound(String), targetMissing(String)
    case unlockFailed(String), failed(String)

    func localizedMessage(slot: CarrierSlot) -> String {
        func suffix(_ s: String) -> String { s.isEmpty ? "" : " (\(s))" }
        return switch self {
        case .invalidPath(let d): String(localized: .invalidTargetOrDirectoryPath) + suffix(d)
        case .invalidLinkName: String(localized: .unsupportedSlotLinkName)
        case .invalidBackupName: String(localized: .invalidBackupFilename)
        case .directoryMissing: String(localized: .bundleLinksDirectoryNotFound)
        case .linkNotSymlink: String(localized: .isNotASymbolicLinkNoChangesWereMade(slot.linkName))
        case .backupExists(let d): String(localized: .backupFileAlreadyExists) + suffix(d)
        case .backupNotFound: String(localized: .backupNotFoundOrIsNoLongerAValidSymbolicLink)
        case .targetMissing(let d): String(localized: .targetCarrierBundleNotFound) + suffix(d)
        case .unlockFailed(let d): String(localized: .couldNotTemporarilyUnlockBundleLinks) + suffix(d)
        case .failed(let message): message
        }
    }
}

enum EngineWarning: Equatable, Sendable {
    case unverifiedTarget(String), notice(String)
    var localizedMessage: String {
        switch self {
        case .unverifiedTarget(let d): String(localized: .targetCouldNotBePreVerifiedSymlinkWasWrittenInOrder(d))
        case .notice(let m): m
        }
    }
}

struct BackupItem: Equatable, Identifiable, Sendable {
    var id: String { name }
    let name: String, target: String, automatic: Bool, savedAt: Date
}

struct WorkspaceStatus: Equatable, Sendable {
    let directoryPath: String, linkName: String
    var directoryExists = false, accessReady = false, linkTargetExists = false, linkTargetIsDirectory = false
    var accessError: EngineError?
    var directoryMode: UInt32 = 0
    var linkKind: LinkKind = .missing
    var linkTarget: String?
    var backups: [BackupItem] = []

    var directoryLocked: Bool { accessReady && DirectoryMode.isLocked(directoryMode) }
    var directoryModeString: String { directoryExists ? DirectoryMode.format(directoryMode) : "—" }
}

struct OperationResult: Equatable, Sendable {
    var error: EngineError?
    var status: WorkspaceStatus
    var backupName: String?, previousTarget: String?, resultingTarget: String?, savedCurrentAs: String?
    var directoryModeBefore: UInt32 = 0
    var rollbackAttempted = false, rollbackSucceeded = false
    var warnings: [EngineWarning] = []

    var ok: Bool { error == nil }
    var directoryModeAfter: UInt32 { status.directoryMode }
    var lockedAfter: Bool { DirectoryMode.isLocked(status.directoryMode) }

    init(error: EngineError? = nil, status: WorkspaceStatus, modeBefore: UInt32 = 0) {
        self.error = error; self.status = status; self.directoryModeBefore = modeBefore
    }

    func formattedFailure(slot: CarrierSlot) -> String {
        var parts = [error?.localizedMessage(slot: slot) ?? String(localized: .operationFailed)]
        if rollbackAttempted {
            parts.append(rollbackSucceeded
                ? String(localized: .changesWereRolledBackAutomatically)
                : String(localized: .automaticRollbackDidNotCompleteVerifyTheCurrentSymlink))
        }
        if !warnings.isEmpty { parts.append(warnings.map(\.localizedMessage).joined(separator: "\n")) }
        if case .unlockFailed = error {
            parts.append(String(localized: .bundleLinksIsCurrentlyReadOnlyRestorePermissionsToInAFileManagerAndDisableLockAfterSwitchBeforeRetrying(DirectoryMode.format(DirectoryMode.writable))))
        }
        return parts.joined(separator: "\n\n")
    }
}

enum CarrierEngine {
    static func inspect(directoryPath: String, linkName: String) -> WorkspaceStatus {
        let dir = canonicalVar(directoryPath)
        var status = WorkspaceStatus(directoryPath: dir, linkName: linkName)
        guard isValidPath(dir) else { status.accessError = .invalidPath(dir); return status }
        guard isValidLink(linkName) else { status.accessError = .invalidLinkName(linkName); return status }
        guard let dirStat = statPath(dir) else {
            status.accessError = errno == ENOENT ? .directoryMissing : failedError(String(localized: .permissionDeniedForBundleLinks), errno)
            return status
        }
        guard isType(dirStat, S_IFDIR) else { status.accessError = .failed(String(localized: .bundleLinksPathIsNotADirectory)); return status }

        status.directoryExists = true
        status.directoryMode = UInt32(dirStat.st_mode) & 0o7777
        guard let names = listDir(dir) else {
            status.accessError = failedError(String(localized: .permissionDeniedForBundleLinks), errno); return status
        }
        status.accessReady = true

        let linkPath = joinPath(dir, linkName)
        if let st = statPath(linkPath) {
            status.linkKind = kind(of: st.st_mode)
            if status.linkKind == .symbolicLink, let target = readLink(linkPath), !target.isEmpty {
                status.linkTarget = target
                if let resolved = statPath(target, follow: true) {
                    status.linkTargetExists = true; status.linkTargetIsDirectory = isType(resolved, S_IFDIR)
                } else if statPath(target) != nil {
                    status.linkTargetExists = true
                }
            } else if status.linkKind == .symbolicLink {
                status.linkKind = .other
            }
        } else if errno != ENOENT {
            status.linkKind = .other
        }

        let prefix = linkName + "."
        status.backups = names.filter { $0.hasPrefix(prefix) && $0 != linkName }.compactMap { name in
            let path = joinPath(dir, name)
            guard let st = statPath(path), isType(st, S_IFLNK), let target = readLink(path), !target.isEmpty else { return nil }
            return BackupItem(name: name, target: target, automatic: isAutoBackup(name, link: linkName),
                              savedAt: Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec)))
        }.sorted { $0.savedAt != $1.savedAt ? $0.savedAt > $1.savedAt : $1.name.compare($0.name, options: .numeric) == .orderedAscending }
        return status
    }

    static func targetPath(fromCandidates candidates: [String]) -> String? { resolveCandidates(candidates).path }

    static func switchLink(directoryPath: String, linkName: String, targets: [String], backupName: String, lockDirectory: Bool) -> OperationResult {
        var resolved: (path: String?, unverified: Bool, reason: String) = (nil, false, "")
        return mutate(directoryPath, linkName, validate: { dir, before in
            if let bad = targets.first(where: { !isValidPath($0) }) { return .invalidPath(bad) }
            guard isValidBackupName(backupName), backupName.hasPrefix(linkName + ".") else { return .invalidBackupName(backupName) }
            guard before.linkKind != .missing else { return .failed(String(localized: .notFoundNoChangesWereMade(linkName))) }
            guard before.linkKind == .symbolicLink, !(before.linkTarget ?? "").isEmpty else { return .linkNotSymlink(linkName) }
            if statPath(joinPath(dir, backupName)) != nil { return .backupExists(backupName) }
            resolved = resolveCandidates(targets)
            return resolved.path == nil ? .targetMissing(targets.joined(separator: "\n")) : nil
        }) { dir, dirfd, before, result, finalMode in
            guard let target = resolved.path else { result.error = .targetMissing(targets.joined(separator: "\n")); return }
            if resolved.unverified { result.warnings.append(.unverifiedTarget(resolved.reason)) }
            result.backupName = backupName; result.previousTarget = before.linkTarget

            // Stage new symlink first so creation failure leaves the live link untouched.
            let temp = ".\(linkName).carrierswitch-\(UUID().uuidString)"
            let symErr = retryErr([dir]) { symlinkat(target, dirfd, temp) }
            guard symErr == 0 else { result.error = failedError(String(localized: .couldNotCreateTheNewSymbolicLink), symErr); return }
            guard let madeStat = statAt(dirfd, temp) else {
                let err = errno; _ = unlinkAt(dirfd, dir, temp, expected: nil)
                result.error = failedError(String(localized: .couldNotCreateTheNewSymbolicLink), err); return
            }
            activateSwap(dirfd, dir, linkName, incoming: (temp, madeStat, target, true), saveAs: backupName, result: &result)
            if result.ok && lockDirectory { finalMode = DirectoryMode.locked }
        }
    }

    static func restoreBackup(directoryPath: String, linkName: String, backupName: String, restoreDirectoryMode: UInt32) -> OperationResult {
        let masked = restoreDirectoryMode & 0o777, requestedMode = masked == 0 ? DirectoryMode.writable : masked
        return mutate(directoryPath, linkName, validate: { _, before in
            guard isValidBackupName(backupName) else { return .invalidBackupName(backupName) }
            guard before.backups.contains(where: { $0.name == backupName }) else { return .backupNotFound(backupName) }
            return (before.linkKind == .symbolicLink || before.linkKind == .missing) ? nil : .linkNotSymlink(linkName)
        }) { dir, dirfd, before, result, finalMode in
            guard let backupTarget = before.backups.first(where: { $0.name == backupName })?.target else {
                result.error = .backupNotFound(backupName); return
            }
            result.backupName = backupName; result.previousTarget = before.linkTarget
            if before.linkKind == .symbolicLink && before.linkTarget == backupTarget {
                result.resultingTarget = before.linkTarget; finalMode = requestedMode; return
            }
            guard let bakStat = statAt(dirfd, backupName), isType(bakStat, S_IFLNK) else {
                result.error = .backupNotFound(backupName); return
            }
            let saved = before.linkKind == .symbolicLink
                ? "\(linkName).carrierswitch.replaced-\(Int64(time(nil)))-\(UUID().uuidString.prefix(6))" : nil
            activateSwap(dirfd, dir, linkName, incoming: (backupName, bakStat, backupTarget, false), saveAs: saved, result: &result)
            if result.ok { result.savedCurrentAs = saved; finalMode = requestedMode }
        }
    }

    static func setBundleLinksLocked(directoryPath: String, locked: Bool, linkName: String) -> OperationResult {
        let dir = canonicalVar(directoryPath), validLink = isValidLink(linkName) ? linkName : CarrierPaths.carrier1
        let before = inspect(directoryPath: dir, linkName: validLink)
        guard before.directoryExists else { return OperationResult(error: .directoryMissing, status: before) }
        guard before.accessReady else { return OperationResult(error: before.accessError ?? .failed(String(localized: .permissionDeniedForBundleLinks)), status: before) }

        let currentMode = before.directoryMode & 0o777
        if DirectoryMode.isLocked(currentMode) == locked { return OperationResult(status: before, modeBefore: currentMode) }
        // Probe chmod before removing write bits so a sandbox cannot strand the user in 0555.
        let probeErr = locked ? chmodDir(dir, mode: currentMode) : 0
        let err = probeErr != 0 ? probeErr : chmodDir(dir, mode: locked ? DirectoryMode.locked : (currentMode | UInt32(S_IWUSR)))
        return OperationResult(error: err == 0 ? nil : failedError(String(localized: .couldNotUpdateBundleLinksPermissions), err),
                               status: inspect(directoryPath: dir, linkName: validLink), modeBefore: currentMode)
    }

    static func deleteBackups(directoryPath: String, linkName: String, backupNames: [String]) -> OperationResult {
        var seen = Set<String>()
        let unique = backupNames.filter { seen.insert($0).inserted }
        return mutate(directoryPath, linkName, validate: { _, before in
            guard before.linkKind == .symbolicLink else { return .linkNotSymlink(linkName) }
            guard !unique.isEmpty else { return .invalidBackupName("") }
            let listed = Set(before.backups.map(\.name))
            return unique.first(where: { !listed.contains($0) }).map { .backupNotFound($0) }
        }) { dir, dirfd, _, result, _ in
            var deleted = 0
            for name in unique {
                guard let st = statAt(dirfd, name) else { result.warnings.append(.notice(String(localized: .couldNotDeleteBackup(name, errText(errno))))); continue }
                guard isType(st, S_IFLNK) else { result.warnings.append(.notice(String(localized: .couldNotDeleteBackup(name, "not a symlink")))); continue }
                let err = unlinkAt(dirfd, dir, name, expected: st)
                if err == 0 { deleted += 1 } else { result.warnings.append(.notice(String(localized: .couldNotDeleteBackup(name, errText(err))))) }
            }
            if deleted != unique.count { result.error = .failed(String(localized: .deletedBackupSFailed(deleted, unique.count - deleted))) }
        }
    }

    static func diagnosticStatLines(directory: String, linkName: String) -> [String] {
        let uid = (try? FileManager.default.attributesOfItem(atPath: directory))?[.ownerAccountID] as? NSNumber
        var lines = ["directoryOwner: \(uid.map { "uid=\($0)" } ?? "unreadable"), appUid=\(getuid())"]
        var st = stat()
        if lstat(directory, &st) == 0 { lines.append("directoryFlags: \(st.st_flags)") }
        if lstat(joinPath(directory, linkName), &st) == 0 { lines.append("linkOwner: uid=\(st.st_uid), flags=\(st.st_flags)") }
        return lines
    }

    // MARK: - Unified Atomic Swap & Mutation Template

    private static func activateSwap(
        _ dirfd: Int32, _ dir: String, _ linkName: String,
        incoming: (name: String, stat: stat, target: String, isTemp: Bool),
        saveAs: String?, result: inout OperationResult
    ) {
        var oldStat: stat?
        if let saveAs {
            guard let st = statAt(dirfd, linkName), isType(st, S_IFLNK) else {
                if incoming.isTemp { _ = unlinkAt(dirfd, dir, incoming.name, expected: incoming.stat) }
                result.error = .linkNotSymlink(linkName); return
            }
            oldStat = st
            let bakErr = renameExclAt(dirfd, dir, from: linkName, to: saveAs, expected: st)
            if bakErr != 0 {
                if incoming.isTemp { _ = unlinkAt(dirfd, dir, incoming.name, expected: incoming.stat) }
                result.error = failedError(String(localized: .couldNotBackUpTheCurrentSymbolicLink), bakErr); return
            }
        }

        let actErr = renameExclAt(dirfd, dir, from: incoming.name, to: linkName, expected: incoming.stat)
        if actErr != 0 {
            if incoming.isTemp { _ = unlinkAt(dirfd, dir, incoming.name, expected: incoming.stat) }
            if let saveAs, let oldStat {
                result.rollbackAttempted = true
                result.rollbackSucceeded = renameExclAt(dirfd, dir, from: saveAs, to: linkName, expected: oldStat) == 0
                if !result.rollbackSucceeded { result.warnings.append(.notice(String(localized: .rollbackDidNotComplete(saveAs)))) }
            }
            let base = incoming.isTemp ? String(localized: .couldNotActivateTheNewSymbolicLink) : String(localized: .couldNotRestoreTheSelectedBackup)
            result.error = failedError(base, actErr); return
        }

        if readLink(joinPath(dir, linkName)) != incoming.target {
            result.rollbackAttempted = true
            var cleared = true
            if incoming.isTemp {
                if let cur = statAt(dirfd, linkName) {
                    if isType(cur, S_IFLNK), sameEntry(cur, incoming.stat) {
                        cleared = unlinkAt(dirfd, dir, linkName, expected: incoming.stat) == 0
                    } else { result.warnings.append(.notice(String(localized: .theSymlinkChangedDuringRollbackAndWasLeftUntouchedCheckBackups))); cleared = false }
                } else if errno != ENOENT { cleared = false }
            } else {
                cleared = renameExclAt(dirfd, dir, from: linkName, to: incoming.name, expected: incoming.stat) == 0
            }
            let restored = (saveAs != nil && oldStat != nil) ? renameExclAt(dirfd, dir, from: saveAs!, to: linkName, expected: oldStat!) == 0 : true
            result.rollbackSucceeded = cleared && restored
            if !result.rollbackSucceeded { result.warnings.append(.notice(String(localized: .rollbackDidNotComplete(saveAs ?? linkName)))) }
            result.error = .failed(String(localized: .verificationFailedAfterWritingRollbackWasAttempted)); return
        }

        if let saveAs { pruneAutoBackups(dirfd, dir, linkName, keep: saveAs, warnings: &result.warnings) }
        result.resultingTarget = incoming.target
    }

    private static func mutate(
        _ directoryPath: String, _ linkName: String,
        validate: (String, WorkspaceStatus) -> EngineError?,
        body: (String, Int32, WorkspaceStatus, inout OperationResult, inout UInt32) -> Void
    ) -> OperationResult {
        let dir = canonicalVar(directoryPath)
        guard isValidLink(linkName) else {
            return OperationResult(error: .invalidLinkName(linkName), status: inspect(directoryPath: dir, linkName: CarrierPaths.carrier1))
        }
        let before = inspect(directoryPath: dir, linkName: linkName)
        guard before.accessReady else { return OperationResult(error: before.accessError ?? .failed(String(localized: .permissionDeniedForBundleLinks)), status: before) }
        if let err = validate(dir, before) { return OperationResult(error: err, status: before) }

        let origMode = before.directoryMode, origPerms = origMode & 0o777, wasLocked = DirectoryMode.isLocked(origMode)
        if wasLocked {
            let err = chmodDir(dir, mode: origPerms | UInt32(S_IWUSR))
            if err != 0 { return OperationResult(error: .unlockFailed(errText(err)), status: before, modeBefore: origMode) }
        }

        let dirfd = openDirFD(dir)
        guard dirfd >= 0 else {
            let openErr = errno
            if wasLocked { _ = chmodDir(dir, mode: origPerms) }
            return OperationResult(error: failedError(String(localized: .permissionDeniedForBundleLinks), openErr),
                                   status: inspect(directoryPath: dir, linkName: linkName), modeBefore: origMode)
        }

        var result = OperationResult(status: before, modeBefore: origMode), finalMode = origPerms
        do { defer { close(dirfd) }; body(dir, dirfd, before, &result, &finalMode) }

        if result.ok {
            let writable = wasLocked ? (origPerms | UInt32(S_IWUSR)) : origPerms
            if finalMode != writable {
                // Probe chmod before removing write bits so a sandbox cannot strand the user in 0555.
                let probeErr = (DirectoryMode.isLocked(finalMode) && !wasLocked) ? chmodDir(dir, mode: writable) : 0
                let err = probeErr != 0 ? probeErr : chmodDir(dir, mode: finalMode)
                if err != 0 {
                    result.warnings.append(.notice(DirectoryMode.isLocked(finalMode)
                        ? String(localized: .operationSucceededButLockingBundleLinksFailed(errText(err)))
                        : String(localized: .couldNotRestoreDirectoryPermissions(errText(err)))))
                }
            }
        } else if wasLocked {
            let err = chmodDir(dir, mode: origPerms)
            if err != 0 { result.warnings.append(.notice(String(localized: .couldNotRestoreDirectoryPermissions(errText(err))))) }
        }

        result.status = inspect(directoryPath: dir, linkName: linkName)
        return result
    }

    private static func pruneAutoBackups(_ dirfd: Int32, _ dir: String, _ link: String, keep: String, warnings: inout [EngineWarning]) {
        guard let names = listDir(dir), let ks = statAt(dirfd, keep), isType(ks, S_IFLNK) else {
            warnings.append(.notice(String(localized: .couldNotConfirmTheNewestBackupOlderAutomaticBackupsWereKept))); return
        }
        for name in names where name != keep && isAutoBackup(name, link: link) {
            guard let st = statAt(dirfd, name), isType(st, S_IFLNK) else { continue }
            let err = unlinkAt(dirfd, dir, name, expected: st)
            if err != 0 { warnings.append(.notice(String(localized: .couldNotRemoveOldBackup(name, errText(err))))) }
        }
    }

    private static func resolveCandidates(_ candidates: [String]) -> (path: String?, unverified: Bool, reason: String) {
        let valid = candidates.filter(isValidPath)
        var lastErr: Int32 = 0
        for candidate in valid {
            if statPath(candidate) != nil { return (candidate, false, "") }
            lastErr = errno
        }
        guard let first = valid.first else { return (nil, false, "") }
        let parent = (first as NSString).deletingLastPathComponent
        if let entries = listDir(parent).map(Set.init) {
            return (valid.first(where: { entries.contains(($0 as NSString).lastPathComponent) }), true, errText(lastErr))
        }
        return (statPath(parent) == nil && errno == ENOENT) ? (nil, false, "") : (first, true, errText(lastErr))
    }

    // MARK: - POSIX Primitives

    private static func retryWithGrant<T>(_ paths: [String], ok: (T) -> Bool, _ call: () -> T) -> T {
        var value = call(); var err = errno
        guard !ok(value), err == EACCES || err == EPERM else { return value }
        for path in paths where !path.isEmpty && path != "/System" && !path.hasPrefix("/System/") && wq_grant(path) {
            value = call(); err = errno
            if ok(value) || (err != EACCES && err != EPERM) { errno = err; return value }
        }
        errno = err; return value
    }

    private static func retryErr(_ paths: [String], _ call: () -> Int32) -> Int32 { retryWithGrant(paths, ok: { $0 == 0 }, call) == 0 ? 0 : errno }

    private static func statPath(_ path: String, follow: Bool = false) -> stat? {
        var st = stat()
        return retryWithGrant([(path as NSString).deletingLastPathComponent, path], ok: { $0 == 0 }) { follow ? stat(path, &st) : lstat(path, &st) } == 0 ? st : nil
    }

    private static func statAt(_ dirfd: Int32, _ name: String) -> stat? {
        var st = stat(); return fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? st : nil
    }

    private static func readLink(_ path: String) -> String? {
        var buf = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let len = retryWithGrant([(path as NSString).deletingLastPathComponent, path], ok: { $0 > 0 }) {
            buf.withUnsafeMutableBytes { raw in raw.baseAddress.map { readlink(path, $0.assumingMemoryBound(to: CChar.self), raw.count - 1) } ?? -1 }
        }
        return (len > 0 && len < buf.count) ? String(decoding: buf.prefix(len), as: UTF8.self) : nil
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
        guard isType(st, S_IFDIR) else { return ENOTDIR }
        return retryErr([(dir as NSString).deletingLastPathComponent, dir]) { fchmod(fd, mode_t((UInt32(st.st_mode) & 0o7000) | (mode & 0o777))) }
    }

    private static func renameExclAt(_ dirfd: Int32, _ dir: String, from: String, to: String, expected: stat) -> Int32 {
        guard let cur = statAt(dirfd, from) else { return errno }
        guard sameEntry(cur, expected) else { return EAGAIN }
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

    private static func failedError(_ base: String, _ err: Int32) -> EngineError { .failed("\(base) (\(errText(err)))") }
    private static func joinPath(_ dir: String, _ c: String) -> String { (dir as NSString).appendingPathComponent(c) }
    private static func canonicalVar(_ p: String) -> String { (p == "/var" || p.hasPrefix("/var/")) ? "/private" + p : p }
    private static func errText(_ err: Int32) -> String { err != 0 ? strerror(err).map { String(cString: $0) } ?? "unknown" : "unknown" }
    private static func isType(_ st: stat, _ type: mode_t) -> Bool { (st.st_mode & S_IFMT) == type }
    private static func sameEntry(_ a: stat, _ b: stat) -> Bool { a.st_dev == b.st_dev && a.st_ino == b.st_ino && (a.st_mode & S_IFMT) == (b.st_mode & S_IFMT) }
    private static func isValidLink(_ s: String) -> Bool { CarrierSlot.allCases.contains { $0.linkName == s } }
    private static func isValidPath(_ p: String) -> Bool { !p.isEmpty && p.hasPrefix("/") && !p.contains("\0") && !p.split(separator: "/").contains { $0 == "." || $0 == ".." } }
    private static func isValidBackupName(_ s: String) -> Bool { !s.isEmpty && !s.contains("/") && !s.contains("\0") && s != "." && s != ".." }
    private static func isAutoBackup(_ s: String, link: String) -> Bool { (s.hasPrefix("\(link).carrierswitch-") && s.hasSuffix(".bak")) || s.hasPrefix("\(link).carrierswitch.replaced-") }
    private static func kind(of m: mode_t) -> LinkKind {
        switch m & S_IFMT { case S_IFLNK: .symbolicLink; case S_IFDIR: .directory; case S_IFREG: .regularFile; default: .other }
    }
}
