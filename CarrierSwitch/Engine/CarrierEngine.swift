import Darwin
import Foundation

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

enum LinkKind: Equatable {
    case missing
    case symbolicLink
    case directory
    case regularFile
    case other
}

enum EngineError: Equatable {
    case invalidPath(String)
    case invalidLinkName(String)
    case invalidBackupName(String)
    case directoryMissing
    case directoryNotFolder
    case accessDenied(String)
    case linkMissing(String)
    case linkNotSymlink(String)
    case backupExists(String)
    case backupNotFound(String)
    case targetMissing(String)
    case unlockFailed(String)
    case backupRenameFailed(String)
    case symlinkCreateFailed(String)
    case linkActivateFailed(String)
    case verifyMismatch(String)
    case restoreFailed(String)
    case deleteFailed(deleted: Int, total: Int)
    case chmodFailed(String)
}

enum EngineWarning: Equatable {
    case unverifiedTarget(String)
    case pruneSkipped(String)
    case pruneItemFailed(name: String, reason: String)
    case lockFailed(String)
    case modeRestoreFailed(String)
    case rollbackLinkChanged(String)
    case rollbackFailed(String)
    case deleteItemFailed(name: String, reason: String)
}

struct BackupItem: Equatable, Identifiable {
    var id: String { name }
    let name: String
    let target: String
    let automatic: Bool
    let savedAt: time_t
}

struct WorkspaceStatus: Equatable {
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
    var hotdogCarrierState: Int
    var worseQueryAvailable: Bool
    var appGroupIdentifier: String?

    var directoryLocked: Bool { directoryReadable && (directoryMode & 0o222) == 0 }
    var directoryModeString: String { directoryExists ? String(format: "%04o", directoryMode) : "—" }
}

struct OperationResult: Equatable {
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
        self.lockedAfter = CarrierEngine.isModeLocked(status.directoryMode)
    }
}

enum CarrierEngine {
    static func isModeLocked(_ mode: UInt32) -> Bool {
        (mode & 0o222) == 0
    }

    // MARK: - Inspection

    static func inspect(directoryPath: String, linkName: String) -> WorkspaceStatus {
        let directory = canonicalVarPath(directoryPath)
        var status = baseStatus(directory: directory, linkName: linkName)
        guard isValidPath(directory) else {
            status.accessError = .invalidPath(directory)
            return status
        }
        guard isValidLinkName(linkName) else {
            status.accessError = .invalidLinkName(linkName)
            return status
        }

        guard let dirStat = statNoFollow(directory) else {
            let err = errno
            status.accessError = err == ENOENT ? .directoryMissing : .accessDenied(errorText(err))
            refreshAccessMeta(&status)
            return status
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            status.accessError = .directoryNotFolder
            return status
        }

        status.directoryExists = true
        status.directoryMode = UInt32(dirStat.st_mode & 0o7777)

        let listResult = listDirectory(directory)
        guard case .success(let names) = listResult else {
            if case .failure(let err) = listResult {
                status.accessError = .accessDenied(errorText(err.code))
            }
            refreshAccessMeta(&status)
            return status
        }

        status.accessReady = true
        status.directoryReadable = true

        let linkPath = joinPath(directory, linkName)
        if let linkStat = statNoFollow(linkPath) {
            status.linkKind = linkKind(from: linkStat.st_mode)
            if status.linkKind == .symbolicLink {
                if let target = readLink(linkPath), !target.isEmpty {
                    status.linkTarget = target
                    if let targetStat = statNoFollow(target) {
                        status.linkTargetExists = true
                        status.linkTargetIsDirectory = (targetStat.st_mode & S_IFMT) == S_IFDIR
                    }
                } else {
                    status.linkKind = .other
                }
            }
        } else if errno != ENOENT {
            status.linkKind = .other
        }

        let prefix = linkName + "."
        var backups: [BackupItem] = []
        for name in names where name.hasPrefix(prefix) && name != linkName {
            let candidate = joinPath(directory, name)
            guard let st = statNoFollow(candidate),
                  (st.st_mode & S_IFMT) == S_IFLNK,
                  let target = readLink(candidate), !target.isEmpty else { continue }
            backups.append(BackupItem(
                name: name,
                target: target,
                automatic: isAutomaticBackupName(name, linkName: linkName),
                savedAt: st.st_ctimespec.tv_sec
            ))
        }
        backups.sort { a, b in
            if a.savedAt != b.savedAt { return a.savedAt > b.savedAt }
            return b.name.compare(a.name, options: .numeric) == .orderedAscending
        }
        status.backups = backups
        refreshAccessMeta(&status)
        return status
    }

    // MARK: - Target Resolution & Switch

    static func targetPath(fromCandidates candidates: [String]) -> String? {
        resolveCandidates(candidates).path
    }

    static func switchLink(
        directoryPath: String,
        linkName: String,
        target: String,
        backupName: String,
        lockDirectory: Bool
    ) -> OperationResult {
        switchLinkInternal(
            directoryPath: directoryPath,
            linkName: linkName,
            target: target,
            backupName: backupName,
            lockDirectory: lockDirectory,
            allowUnverifiedTarget: false
        )
    }

    static func switchLink(
        directoryPath: String,
        linkName: String,
        targetCandidates: [String],
        backupName: String,
        lockDirectory: Bool
    ) -> OperationResult {
        let directory = canonicalVarPath(directoryPath)
        guard isValidLinkName(linkName) else {
            return OperationResult(ok: false, error: .invalidLinkName(linkName),
                                   status: inspect(directoryPath: directory, linkName: CarrierPaths.carrier1))
        }
        let before = inspect(directoryPath: directory, linkName: linkName)
        guard before.accessReady else {
            return OperationResult(ok: false, error: before.accessError ?? .accessDenied(""), status: before)
        }
        let resolved = resolveCandidates(targetCandidates)
        guard let target = resolved.path else {
            return OperationResult(ok: false, error: .targetMissing(targetCandidates.joined(separator: "\n")), status: before)
        }
        return switchLinkInternal(
            directoryPath: directory,
            linkName: linkName,
            target: target,
            backupName: backupName,
            lockDirectory: lockDirectory,
            allowUnverifiedTarget: resolved.unverified
        )
    }

    // MARK: - Lock Toggle

    static func setBundleLinksLocked(directoryPath: String, locked: Bool, linkName: String) -> OperationResult {
        let directory = canonicalVarPath(directoryPath)
        let validLink = isValidLinkName(linkName) ? linkName : CarrierPaths.carrier1
        let before = inspect(directoryPath: directory, linkName: validLink)
        guard before.directoryExists else {
            return OperationResult(ok: false, error: .directoryMissing, status: before)
        }
        guard before.accessReady else {
            return OperationResult(ok: false, error: before.accessError ?? .accessDenied(""), status: before)
        }

        let currentMode = before.directoryMode & 0o777
        if isModeLocked(currentMode) == locked {
            var noop = OperationResult(ok: true, status: before)
            noop.directoryModeBefore = currentMode
            return noop
        }

        let targetMode: UInt32 = locked ? 0o555 : (currentMode | UInt32(S_IWUSR))
        let err = chmodDirectory(directory, mode: targetMode)
        let after = inspect(directoryPath: directory, linkName: validLink)
        var result = OperationResult(ok: err == 0, error: err == 0 ? nil : .chmodFailed(errorText(err)), status: after)
        result.directoryModeBefore = currentMode
        return result
    }

    // MARK: - Restore & Delete Backups

    static func restoreBackup(
        directoryPath: String,
        linkName: String,
        backupName: String,
        restoreDirectoryMode: UInt32
    ) -> OperationResult {
        let directory = canonicalVarPath(directoryPath)
        guard isValidLinkName(linkName) else {
            return OperationResult(ok: false, error: .invalidLinkName(linkName),
                                   status: inspect(directoryPath: directory, linkName: CarrierPaths.carrier1))
        }
        let before = inspect(directoryPath: directory, linkName: linkName)
        guard before.accessReady else {
            return OperationResult(ok: false, error: before.accessError ?? .accessDenied(""), status: before)
        }
        guard isValidBackupName(backupName) else {
            return OperationResult(ok: false, error: .invalidBackupName(backupName), status: before)
        }
        guard let backupTarget = before.backups.first(where: { $0.name == backupName })?.target else {
            return OperationResult(ok: false, error: .backupNotFound(backupName), status: before)
        }
        guard before.linkKind == .symbolicLink || before.linkKind == .missing else {
            return OperationResult(ok: false, error: .linkNotSymlink(linkName), status: before)
        }

        let requestedMode = (restoreDirectoryMode & 0o777) == 0 ? 0o755 : (restoreDirectoryMode & 0o777)
        return runDirectoryMutation(directory: directory, linkName: linkName, before: before) { dirfd, result, finalMode in
            result.backupName = backupName
            result.previousTarget = before.linkTarget

            if before.linkKind == .symbolicLink && before.linkTarget == backupTarget {
                result.resultingTarget = before.linkTarget
                finalMode = requestedMode
                return true
            }

            guard let backupStat = statAtNoFollow(dirfd, name: backupName),
                  (backupStat.st_mode & S_IFMT) == S_IFLNK else {
                result.error = .backupNotFound(backupName)
                return false
            }

            var savedName: String?
            var currentStat: stat?
            if before.linkKind == .symbolicLink {
                guard let st = statAtNoFollow(dirfd, name: linkName),
                      (st.st_mode & S_IFMT) == S_IFLNK else {
                    result.error = .linkNotSymlink(linkName)
                    return false
                }
                currentStat = st
                let replacement = uniqueReplacementName(dirfd: dirfd, linkName: linkName)
                let renameErr = renameExclAt(dirfd, dirPath: directory, from: linkName, to: replacement, expected: st)
                if renameErr != 0 {
                    result.error = .backupRenameFailed(errorText(renameErr))
                    return false
                }
                savedName = replacement
            }

            let restoreErr = renameExclAt(dirfd, dirPath: directory, from: backupName, to: linkName, expected: backupStat)
            if restoreErr != 0 {
                if let savedName, let currentStat {
                    result.rollbackAttempted = true
                    let putBack = renameExclAt(dirfd, dirPath: directory, from: savedName, to: linkName, expected: currentStat) == 0
                    result.rollbackSucceeded = putBack
                    if !putBack { result.warnings.append(.rollbackFailed(savedName)) }
                }
                result.error = .restoreFailed(errorText(restoreErr))
                return false
            }

            let readBack = readLink(joinPath(directory, linkName))
            if readBack != backupTarget {
                result.rollbackAttempted = true
                let backupBack = renameExclAt(dirfd, dirPath: directory, from: linkName, to: backupName, expected: backupStat) == 0
                let currentBack: Bool
                if let savedName, let currentStat {
                    currentBack = renameExclAt(dirfd, dirPath: directory, from: savedName, to: linkName, expected: currentStat) == 0
                } else {
                    currentBack = true
                }
                result.rollbackSucceeded = backupBack && currentBack
                if !result.rollbackSucceeded { result.warnings.append(.rollbackFailed(linkName)) }
                result.error = .verifyMismatch(readBack ?? "")
                return false
            }

            if let savedName {
                pruneAutomaticBackups(dirfd: dirfd, directory: directory, linkName: linkName, keepName: savedName, warnings: &result.warnings)
            }
            result.resultingTarget = backupTarget
            result.savedCurrentAs = savedName
            finalMode = requestedMode
            return true
        }
    }

    static func deleteBackups(directoryPath: String, linkName: String, backupNames: [String]) -> OperationResult {
        let directory = canonicalVarPath(directoryPath)
        guard isValidLinkName(linkName) else {
            return OperationResult(ok: false, error: .invalidLinkName(linkName),
                                   status: inspect(directoryPath: directory, linkName: CarrierPaths.carrier1))
        }
        let before = inspect(directoryPath: directory, linkName: linkName)
        guard before.accessReady else {
            return OperationResult(ok: false, error: before.accessError ?? .accessDenied(""), status: before)
        }
        guard before.linkKind == .symbolicLink else {
            return OperationResult(ok: false, error: .linkNotSymlink(linkName), status: before)
        }

        // Preserve order while deduplicating.
        var seen = Set<String>()
        let uniqueNames = backupNames.filter { seen.insert($0).inserted }
        guard !uniqueNames.isEmpty else {
            return OperationResult(ok: false, error: .invalidBackupName(""), status: before)
        }
        let listed = Set(before.backups.map(\.name))
        for name in uniqueNames where !listed.contains(name) {
            return OperationResult(ok: false, error: .backupNotFound(name), status: before)
        }

        return runDirectoryMutation(directory: directory, linkName: linkName, before: before) { dirfd, result, _ in
            var deleted = 0
            for name in uniqueNames {
                guard let st = statAtNoFollow(dirfd, name: name) else {
                    result.warnings.append(.deleteItemFailed(name: name, reason: errorText(errno)))
                    continue
                }
                guard (st.st_mode & S_IFMT) == S_IFLNK else {
                    result.warnings.append(.deleteItemFailed(name: name, reason: "not a symlink"))
                    continue
                }
                let err = unlinkVerifiedAt(dirfd, dirPath: directory, name: name, expected: st)
                if err == 0 {
                    deleted += 1
                } else {
                    result.warnings.append(.deleteItemFailed(name: name, reason: errorText(err)))
                }
            }
            if deleted == uniqueNames.count { return true }
            result.error = .deleteFailed(deleted: deleted, total: uniqueNames.count)
            return false
        }
    }

    // MARK: - Internal Switch & Transaction

    private static func switchLinkInternal(
        directoryPath: String,
        linkName: String,
        target: String,
        backupName: String,
        lockDirectory: Bool,
        allowUnverifiedTarget: Bool
    ) -> OperationResult {
        let directory = canonicalVarPath(directoryPath)
        guard isValidLinkName(linkName) else {
            return OperationResult(ok: false, error: .invalidLinkName(linkName),
                                   status: inspect(directoryPath: directory, linkName: CarrierPaths.carrier1))
        }
        let before = inspect(directoryPath: directory, linkName: linkName)
        guard before.accessReady else {
            return OperationResult(ok: false, error: before.accessError ?? .accessDenied(""), status: before)
        }
        guard isValidPath(target) else {
            return OperationResult(ok: false, error: .invalidPath(target), status: before)
        }
        guard isValidBackupName(backupName), backupName.hasPrefix(linkName + ".") else {
            return OperationResult(ok: false, error: .invalidBackupName(backupName), status: before)
        }
        guard before.linkKind != .missing else {
            return OperationResult(ok: false, error: .linkMissing(linkName), status: before)
        }
        guard before.linkKind == .symbolicLink, let oldTarget = before.linkTarget, !oldTarget.isEmpty else {
            return OperationResult(ok: false, error: .linkNotSymlink(linkName), status: before)
        }
        if statNoFollow(joinPath(directory, backupName)) != nil {
            return OperationResult(ok: false, error: .backupExists(backupName), status: before)
        }

        let targetKnown = statNoFollow(target) != nil
        let targetErr = targetKnown ? 0 : errno
        if !targetKnown && targetErr == ENOENT && !allowUnverifiedTarget {
            return OperationResult(ok: false, error: .targetMissing(target), status: before)
        }

        return runDirectoryMutation(directory: directory, linkName: linkName, before: before) { dirfd, result, finalMode in
            result.backupName = backupName
            result.previousTarget = oldTarget
            if !targetKnown { result.warnings.append(.unverifiedTarget(errorText(targetErr))) }

            guard let oldStat = statAtNoFollow(dirfd, name: linkName),
                  (oldStat.st_mode & S_IFMT) == S_IFLNK else {
                result.error = .linkNotSymlink(linkName)
                return false
            }

            // Stage the new symlink first so a symlink creation failure leaves the live link untouched.
            let tempName = ".\(linkName).carrierswitch-\(UUID().uuidString)"
            let symErr = symlinkAt(dirfd, dirPath: directory, target: target, name: tempName)
            if symErr != 0 {
                result.error = .symlinkCreateFailed(errorText(symErr))
                return false
            }
            guard let madeStat = statAtNoFollow(dirfd, name: tempName) else {
                let err = errno
                _ = unlinkVerifiedAt(dirfd, dirPath: directory, name: tempName, expected: nil)
                result.error = .symlinkCreateFailed(errorText(err))
                return false
            }

            let backupErr = renameExclAt(dirfd, dirPath: directory, from: linkName, to: backupName, expected: oldStat)
            if backupErr != 0 {
                _ = unlinkVerifiedAt(dirfd, dirPath: directory, name: tempName, expected: madeStat)
                result.error = .backupRenameFailed(errorText(backupErr))
                return false
            }

            let activateErr = renameExclAt(dirfd, dirPath: directory, from: tempName, to: linkName, expected: madeStat)
            if activateErr != 0 {
                _ = unlinkVerifiedAt(dirfd, dirPath: directory, name: tempName, expected: madeStat)
                result.rollbackAttempted = true
                result.rollbackSucceeded = rollbackSwitch(
                    dirfd: dirfd, directory: directory, linkName: linkName,
                    backupName: backupName, backupStat: oldStat, madeStat: nil, warnings: &result.warnings
                )
                result.error = .linkActivateFailed(errorText(activateErr))
                return false
            }

            let readBack = readLink(joinPath(directory, linkName))
            if readBack != target {
                result.rollbackAttempted = true
                result.rollbackSucceeded = rollbackSwitch(
                    dirfd: dirfd, directory: directory, linkName: linkName,
                    backupName: backupName, backupStat: oldStat, madeStat: madeStat, warnings: &result.warnings
                )
                result.error = .verifyMismatch(readBack ?? "")
                return false
            }

            pruneAutomaticBackups(dirfd: dirfd, directory: directory, linkName: linkName, keepName: backupName, warnings: &result.warnings)
            result.resultingTarget = target
            if lockDirectory { finalMode = 0o555 }
            return true
        }
    }

    private static func runDirectoryMutation(
        directory: String,
        linkName: String,
        before: WorkspaceStatus,
        body: (_ dirfd: Int32, _ result: inout OperationResult, _ finalMode: inout UInt32) -> Bool
    ) -> OperationResult {
        let originalMode = before.directoryMode
        let wasLocked = isModeLocked(originalMode)
        if wasLocked {
            let err = chmodDirectory(directory, mode: (originalMode & 0o777) | UInt32(S_IWUSR))
            if err != 0 {
                var failed = OperationResult(ok: false, error: .unlockFailed(errorText(err)), status: before)
                failed.directoryModeBefore = originalMode
                return failed
            }
        }

        let openResult = openDirectoryFD(directory)
        guard case .success(let dirfd) = openResult else {
            if wasLocked { _ = chmodDirectory(directory, mode: originalMode & 0o777) }
            let code: Int32 = if case .failure(let err) = openResult { err.code } else { EACCES }
            var failed = OperationResult(ok: false, error: .accessDenied(errorText(code)),
                                         status: inspect(directoryPath: directory, linkName: linkName))
            failed.directoryModeBefore = originalMode
            return failed
        }

        var result = OperationResult(ok: false, status: before)
        result.directoryModeBefore = originalMode
        var finalMode = originalMode & 0o777
        let ok: Bool
        do {
            defer { close(dirfd) }
            ok = body(dirfd, &result, &finalMode)
        }

        if ok {
            let writableMode = wasLocked ? ((originalMode & 0o777) | UInt32(S_IWUSR)) : (originalMode & 0o777)
            if finalMode != writableMode {
                let err = chmodDirectory(directory, mode: finalMode)
                if err != 0 {
                    result.warnings.append(isModeLocked(finalMode) ? .lockFailed(errorText(err)) : .modeRestoreFailed(errorText(err)))
                }
            }
        } else if wasLocked {
            let err = chmodDirectory(directory, mode: originalMode & 0o777)
            if err != 0 { result.warnings.append(.modeRestoreFailed(errorText(err))) }
        }

        let after = inspect(directoryPath: directory, linkName: linkName)
        result.ok = ok
        result.status = after
        result.directoryModeAfter = after.directoryMode
        result.lockedAfter = isModeLocked(after.directoryMode)
        return result
    }

    private static func rollbackSwitch(
        dirfd: Int32,
        directory: String,
        linkName: String,
        backupName: String,
        backupStat: stat,
        madeStat: stat?,
        warnings: inout [EngineWarning]
    ) -> Bool {
        if let current = statAtNoFollow(dirfd, name: linkName) {
            let isOurs = (current.st_mode & S_IFMT) == S_IFLNK && madeStat.map { sameEntry(current, $0) } == true
            if !isOurs {
                warnings.append(.rollbackLinkChanged(linkName))
                return false
            }
            let unlinkErr = unlinkVerifiedAt(dirfd, dirPath: directory, name: linkName, expected: madeStat)
            if unlinkErr != 0 {
                warnings.append(.rollbackFailed(errorText(unlinkErr)))
                return false
            }
        } else if errno != ENOENT {
            warnings.append(.rollbackFailed(errorText(errno)))
            return false
        }

        let renameErr = renameExclAt(dirfd, dirPath: directory, from: backupName, to: linkName, expected: backupStat)
        if renameErr != 0 {
            warnings.append(.rollbackFailed(errorText(renameErr)))
            return false
        }
        return true
    }

    private static func pruneAutomaticBackups(
        dirfd: Int32,
        directory: String,
        linkName: String,
        keepName: String,
        warnings: inout [EngineWarning]
    ) {
        guard case .success(let names) = listDirectory(directory),
              let keepStat = statAtNoFollow(dirfd, name: keepName),
              (keepStat.st_mode & S_IFMT) == S_IFLNK else {
            warnings.append(.pruneSkipped(keepName))
            return
        }
        for name in names where name != keepName && isAutomaticBackupName(name, linkName: linkName) {
            guard let st = statAtNoFollow(dirfd, name: name),
                  (st.st_mode & S_IFMT) == S_IFLNK else { continue }
            let err = unlinkVerifiedAt(dirfd, dirPath: directory, name: name, expected: st)
            if err != 0 {
                warnings.append(.pruneItemFailed(name: name, reason: errorText(err)))
            }
        }
    }

    private static func resolveCandidates(_ candidates: [String]) -> (path: String?, unverified: Bool) {
        var valid: [String] = []
        for candidate in candidates where isValidPath(candidate) {
            valid.append(candidate)
            if statNoFollow(candidate) != nil { return (candidate, false) }
        }
        guard let first = valid.first else { return (nil, false) }

        let parent = (first as NSString).deletingLastPathComponent
        if case .success(let entries) = listDirectory(parent) {
            let entrySet = Set(entries)
            for candidate in valid where entrySet.contains((candidate as NSString).lastPathComponent) {
                return (candidate, true)
            }
            return (nil, false)
        }
        if statNoFollow(parent) == nil && errno == ENOENT { return (nil, false) }
        return (first, true)
    }

    private static func uniqueReplacementName(dirfd: Int32, linkName: String) -> String {
        let base = "\(linkName).carrierswitch.replaced-\(Int64(time(nil)))"
        for i in 1..<1000 {
            let name = i == 1 ? base : "\(base)-\(i)"
            if statAtNoFollow(dirfd, name: name) == nil && errno == ENOENT { return name }
        }
        return "\(linkName).carrierswitch.replaced-\(UUID().uuidString)"
    }

    // MARK: - Validation & POSIX Primitives

    private struct POSIXError: Error { let code: Int32 }

    private static func baseStatus(directory: String, linkName: String) -> WorkspaceStatus {
        WorkspaceStatus(
            directoryPath: directory,
            linkName: linkName,
            hotdogStatus: wq_hotdog_status(),
            hotdogCarrierState: Int(wq_hotdog_carrier_state().rawValue),
            worseQueryAvailable: wq_worse_query_available(),
            appGroupIdentifier: wq_app_group()
        )
    }

    private static func refreshAccessMeta(_ status: inout WorkspaceStatus) {
        status.hotdogStatus = wq_hotdog_status()
        status.hotdogCarrierState = Int(wq_hotdog_carrier_state().rawValue)
    }

    private static func canonicalVarPath(_ path: String) -> String {
        if path == "/var" || path.hasPrefix("/var/") { return "/private" + path }
        return path
    }

    private static func joinPath(_ dir: String, _ name: String) -> String {
        (dir as NSString).appendingPathComponent(name)
    }

    private static func isDenied(_ err: Int32) -> Bool {
        err == EACCES || err == EPERM
    }

    private static func errorText(_ err: Int32) -> String {
        guard err != 0, let cstr = strerror(err) else { return "unknown" }
        return String(cString: cstr)
    }

    private static func sameEntry(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && (a.st_mode & S_IFMT) == (b.st_mode & S_IFMT)
    }

    private static func isValidLinkName(_ name: String) -> Bool {
        name == CarrierPaths.carrier1 || name == CarrierPaths.carrier2
    }

    private static func isValidPath(_ path: String) -> Bool {
        guard !path.isEmpty, path.hasPrefix("/"), !path.contains("\0") else { return false }
        return !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    private static func isValidBackupName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\0") && name != "." && name != ".."
    }

    private static func isAutomaticBackupName(_ name: String, linkName: String) -> Bool {
        (name.hasPrefix("\(linkName).carrierswitch-") && name.hasSuffix(".bak")) ||
            name.hasPrefix("\(linkName).carrierswitch.replaced-")
    }

    private static func linkKind(from mode: mode_t) -> LinkKind {
        switch mode & S_IFMT {
        case S_IFLNK: return .symbolicLink
        case S_IFDIR: return .directory
        case S_IFREG: return .regularFile
        default: return .other
        }
    }

    private static func statNoFollow(_ path: String) -> stat? {
        var st = stat()
        if lstat(path, &st) == 0 { return st }
        var err = errno
        guard isDenied(err) else { errno = err; return nil }
        let parent = (path as NSString).deletingLastPathComponent
        if !parent.isEmpty && wq_grant(parent) {
            if lstat(path, &st) == 0 { return st }
            err = errno
            guard isDenied(err) else { errno = err; return nil }
        }
        if wq_grant(path), lstat(path, &st) == 0 { return st }
        errno = err
        return nil
    }

    private static func statAtNoFollow(_ dirfd: Int32, name: String) -> stat? {
        var st = stat()
        return fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? st : nil
    }

    private static func readLink(_ path: String) -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        var length = readlink(path, &buf, buf.count - 1)
        if length < 0 && isDenied(errno) {
            let parent = (path as NSString).deletingLastPathComponent
            if !parent.isEmpty && wq_grant(parent) {
                length = readlink(path, &buf, buf.count - 1)
            }
            if length < 0 && isDenied(errno) && wq_grant(path) {
                length = readlink(path, &buf, buf.count - 1)
            }
        }
        guard length > 0 && length < buf.count else { return nil }
        buf[length] = 0
        return String(cString: buf)
    }

    private static func listDirectory(_ directory: String) -> Result<[String], POSIXError> {
        var dir = opendir(directory)
        if dir == nil && isDenied(errno) && wq_grant(directory) {
            dir = opendir(directory)
        }
        guard let handle = dir else { return .failure(POSIXError(code: errno)) }
        defer { closedir(handle) }

        var names: [String] = []
        while let entry = readdir(handle) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if name != "." && name != ".." && !name.isEmpty { names.append(name) }
        }
        return .success(names)
    }

    private static func openDirectoryFD(_ directory: String) -> Result<Int32, POSIXError> {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(directory, flags)
        if fd < 0 && isDenied(errno) && wq_grant(directory) {
            fd = open(directory, flags)
        }
        return fd >= 0 ? .success(fd) : .failure(POSIXError(code: errno))
    }

    private static func chmodDirectory(_ directory: String, mode: UInt32) -> Int32 {
        switch openDirectoryFD(directory) {
        case .failure(let err):
            return err.code
        case .success(let fd):
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0 else { return errno }
            guard (st.st_mode & S_IFMT) == S_IFDIR else { return ENOTDIR }
            let wanted = mode_t((UInt32(st.st_mode) & 0o7000) | (mode & 0o777))
            var rc = fchmod(fd, wanted)
            if rc != 0 && isDenied(errno) {
                _ = wq_grant((directory as NSString).deletingLastPathComponent)
                _ = wq_grant(directory)
                rc = fchmod(fd, wanted)
            }
            return rc == 0 ? 0 : errno
        }
    }

    private static func symlinkAt(_ dirfd: Int32, dirPath: String, target: String, name: String) -> Int32 {
        if symlinkat(target, dirfd, name) == 0 { return 0 }
        let err = errno
        if isDenied(err) && wq_grant(dirPath) {
            return symlinkat(target, dirfd, name) == 0 ? 0 : errno
        }
        return err
    }

    private static func renameExclAt(
        _ dirfd: Int32,
        dirPath: String,
        from: String,
        to: String,
        expected: stat?
    ) -> Int32 {
        if let expected {
            guard let current = statAtNoFollow(dirfd, name: from) else { return errno }
            guard sameEntry(current, expected) else { return EAGAIN }
        }
        var rc = renameatx_np(dirfd, from, dirfd, to, UInt32(RENAME_EXCL))
        if rc != 0 && isDenied(errno) && wq_grant(dirPath) {
            rc = renameatx_np(dirfd, from, dirfd, to, UInt32(RENAME_EXCL))
        }
        return rc == 0 ? 0 : errno
    }

    private static func unlinkVerifiedAt(_ dirfd: Int32, dirPath: String, name: String, expected: stat?) -> Int32 {
        if let expected {
            guard let current = statAtNoFollow(dirfd, name: name) else {
                return errno == ENOENT ? 0 : errno
            }
            guard sameEntry(current, expected) else { return EAGAIN }
        }
        var rc = unlinkat(dirfd, name, 0)
        if rc != 0 && isDenied(errno) && wq_grant(dirPath) {
            rc = unlinkat(dirfd, name, 0)
        }
        return (rc == 0 || errno == ENOENT) ? 0 : errno
    }
}
