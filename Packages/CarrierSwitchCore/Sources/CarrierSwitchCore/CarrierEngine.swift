import Darwin
import Foundation
import WQAccess

private struct POSIXErrno: Error, Equatable, Sendable {
    let code: Int32

    static var current: POSIXErrno {
        POSIXErrno(code: errno)
    }
}

public struct CarrierEngine: Sendable {
    public typealias AccessGrant = @Sendable (POSIXPath) -> Bool

    public static let liveGrant: AccessGrant = { path in
        let raw = path.rawValue
        guard raw != "/System", !raw.hasPrefix("/System/") else {
            return false
        }
        return wq_grant(raw)
    }

    public static let noGrant: AccessGrant = { _ in false }

    public let directory: POSIXPath
    private let grant: AccessGrant

    public init(directory: POSIXPath = CarrierPaths.bundleLinks, grant: @escaping AccessGrant = CarrierEngine.liveGrant)
    {
        self.directory = directory
        self.grant = grant
    }

    public func inspect(slot: CarrierSlot) -> WorkspaceStatus {
        switch openDirFD(directory) {
        case .success(let dirfd):
            defer { close(dirfd) }
            var dirStat = stat()
            guard fstat(dirfd, &dirStat) == 0 else {
                return .unavailable(
                    directory: directory,
                    slot: slot,
                    exists: true,
                    error: .permissionDenied(errno: errno)
                )
            }
            let mode = DirectoryMode(posixMode: dirStat.st_mode)
            switch Self.listDir(dirfd: dirfd) {
            case .success(let names):
                let linkState = inspectLink(dirfd: dirfd, linkName: slot.linkName)
                let backups = Self.inspectBackups(dirfd: dirfd, names: names, slot: slot)
                return WorkspaceStatus(
                    directory: directory,
                    slot: slot,
                    access: .ready(mode: mode),
                    linkState: linkState,
                    backups: backups
                )
            case .failure(let err):
                return .unavailable(
                    directory: directory,
                    slot: slot,
                    exists: true,
                    mode: mode,
                    error: .permissionDenied(errno: err.code)
                )
            }

        case .failure(let openErr):
            if openErr.code == ENOENT {
                return .unavailable(directory: directory, slot: slot, error: .directoryMissing)
            }
            if openErr.code == ENOTDIR || openErr.code == ELOOP {
                return .unavailable(directory: directory, slot: slot, error: .directoryNotADirectory)
            }
            if case .success(let dirStat) = statPath(directory) {
                guard Self.isType(dirStat, S_IFDIR) else {
                    return .unavailable(directory: directory, slot: slot, error: .directoryNotADirectory)
                }
                return .unavailable(
                    directory: directory,
                    slot: slot,
                    exists: true,
                    mode: DirectoryMode(posixMode: dirStat.st_mode),
                    error: .permissionDenied(errno: openErr.code)
                )
            }
            return .unavailable(directory: directory, slot: slot, error: .permissionDenied(errno: openErr.code))
        }
    }

    public func resolveCandidates(_ candidates: [POSIXPath]) -> ResolvedTarget {
        var lastErr: Int32 = 0
        for candidate in candidates {
            switch statPath(candidate) {
            case .success:
                return .verified(candidate)
            case .failure(let err):
                lastErr = err.code
            }
        }
        guard let first = candidates.first else {
            return .missing
        }
        let parent = first.parent
        if case .success(let entries) = listDir(parent) {
            let entrySet = Set(entries)
            guard let match = candidates.first(where: { entrySet.contains($0.lastComponent) }) else {
                return .missing
            }
            return .unverified(match, errno: lastErr)
        }
        if case .failure(let err) = statPath(parent), err.code == ENOENT {
            return .missing
        }
        return .unverified(first, errno: lastErr)
    }

    public func switchLink(
        slot: CarrierSlot,
        targets: [POSIXPath],
        backupName: String,
        lockDirectory: Bool
    ) -> EngineOutcome<SwitchSuccess> {
        struct ValidatedSwitch {
            let previousTarget: String
            let resolvedTarget: POSIXPath
            let unverifiedErrno: Int32?
        }

        return mutate(slot: slot) { before -> Result<ValidatedSwitch, EngineError> in
            guard BackupNaming.isValidName(backupName), backupName.hasPrefix(slot.linkName + ".") else {
                return .failure(.invalidBackupName(backupName))
            }
            guard before.linkState != .missing else {
                return .failure(.linkMissing(slot))
            }
            guard case .symbolicLink(let previousTarget, _) = before.linkState else {
                return .failure(.linkNotSymlink(slot))
            }
            if let backupPath = directory.appending(backupName), case .success = statPath(backupPath) {
                return .failure(.backupExists(backupName))
            }
            switch resolveCandidates(targets) {
            case .verified(let target):
                return .success(
                    ValidatedSwitch(previousTarget: previousTarget, resolvedTarget: target, unverifiedErrno: nil)
                )
            case .unverified(let target, let err):
                return .success(
                    ValidatedSwitch(previousTarget: previousTarget, resolvedTarget: target, unverifiedErrno: err)
                )
            case .missing:
                return .failure(.targetMissing(targets))
            }
        } body: { dirfd, _, validated in
            var warnings: [EngineWarning] = []
            if let err = validated.unverifiedErrno {
                warnings.append(.unverifiedTarget(errno: err))
            }

            // Stage the new symlink first so creation failure leaves the live link untouched.
            let tempName = ".\(slot.linkName).carrierswitch-\(UUID().uuidString)"
            let symlinkErr = retryErr([directory]) {
                symlinkat(validated.resolvedTarget.rawValue, dirfd, tempName)
            }
            guard symlinkErr == 0 else {
                return MutationPlan(
                    result: .failure(EngineFailure(.ioFailed(.createSymlink, errno: symlinkErr))),
                    warnings: warnings
                )
            }

            let tempStat: stat
            switch Self.statAt(dirfd, tempName) {
            case .success(let st):
                tempStat = st
            case .failure(let err):
                _ = unlinkAt(dirfd, tempName, expected: nil)
                return MutationPlan(
                    result: .failure(EngineFailure(.ioFailed(.createSymlink, errno: err.code))),
                    warnings: warnings
                )
            }

            let swapResult = swapLink(
                dirfd: dirfd,
                slot: slot,
                incoming: .stagedTemp(name: tempName, stat: tempStat, target: validated.resolvedTarget.rawValue),
                saveCurrentAs: backupName,
                warnings: &warnings
            )
            switch swapResult {
            case .success:
                return MutationPlan(
                    result: .success(
                        SwitchSuccess(
                            previousTarget: validated.previousTarget,
                            target: validated.resolvedTarget,
                            createdBackupName: backupName
                        )
                    ),
                    targetMode: lockDirectory ? .locked : nil,
                    warnings: warnings
                )
            case .failure(let failure):
                return MutationPlan(result: .failure(failure), warnings: warnings)
            }
        }
    }

    public func restoreBackup(
        slot: CarrierSlot,
        backupName: String,
        restoreDirectoryMode: DirectoryMode
    ) -> EngineOutcome<RestoreSuccess> {
        let requestedMode = restoreDirectoryMode.sanitizedRestoreTarget

        return mutate(slot: slot) { before -> Result<BackupItem, EngineError> in
            guard BackupNaming.isValidName(backupName) else {
                return .failure(.invalidBackupName(backupName))
            }
            guard let backup = before.backups.first(where: { $0.name == backupName }) else {
                return .failure(.backupNotFound(backupName))
            }
            guard before.linkState.isSymbolicLink || before.linkState == .missing else {
                return .failure(.linkNotSymlink(slot))
            }
            return .success(backup)
        } body: { dirfd, before, backup in
            var warnings: [EngineWarning] = []

            if case .symbolicLink(let currentTarget, _) = before.linkState, currentTarget == backup.target {
                return MutationPlan(
                    result: .success(
                        RestoreSuccess(
                            restoredBackupName: backupName,
                            previousTarget: currentTarget,
                            target: currentTarget,
                            savedPreviousAs: nil
                        )
                    ),
                    targetMode: requestedMode,
                    warnings: warnings
                )
            }

            guard case .success(let backupStat) = Self.statAt(dirfd, backupName), Self.isType(backupStat, S_IFLNK)
            else {
                return MutationPlan(
                    result: .failure(EngineFailure(.backupNotFound(backupName))),
                    warnings: warnings
                )
            }

            let savedPreviousAs =
                before.linkState.isSymbolicLink
                ? BackupNaming.makeReplacedBackupName(for: slot)
                : nil

            let swapResult = swapLink(
                dirfd: dirfd,
                slot: slot,
                incoming: .existingBackup(name: backupName, stat: backupStat, target: backup.target),
                saveCurrentAs: savedPreviousAs,
                warnings: &warnings
            )
            switch swapResult {
            case .success:
                return MutationPlan(
                    result: .success(
                        RestoreSuccess(
                            restoredBackupName: backupName,
                            previousTarget: before.linkTarget,
                            target: backup.target,
                            savedPreviousAs: savedPreviousAs
                        )
                    ),
                    targetMode: requestedMode,
                    warnings: warnings
                )
            case .failure(let failure):
                return MutationPlan(result: .failure(failure), warnings: warnings)
            }
        }
    }

    public func setBundleLinksLocked(_ locked: Bool, slot: CarrierSlot) -> EngineOutcome<DirectoryMode> {
        let before = inspect(slot: slot)
        guard before.directoryExists else {
            return EngineOutcome(result: .failure(EngineFailure(.directoryMissing)), status: before)
        }
        guard case .ready(let currentMode) = before.access else {
            return EngineOutcome(
                result: .failure(EngineFailure(before.accessError ?? .permissionDenied(errno: EACCES))),
                status: before
            )
        }

        let currentPerms = currentMode.permissionBits
        if currentPerms.isLocked == locked {
            return EngineOutcome(result: .success(currentMode), status: before, modeBefore: currentMode)
        }

        let targetMode: DirectoryMode = locked ? .locked : currentPerms.unlocked
        let err: Int32
        switch openDirFD(directory) {
        case .success(let dirfd):
            defer { close(dirfd) }
            err = chmodDir(dirfd: dirfd, mode: targetMode)
        case .failure(let openErr):
            err = openErr.code
        }

        let after = inspect(slot: slot)
        if err != 0 {
            return EngineOutcome(
                result: .failure(EngineFailure(.ioFailed(.updatePermissions, errno: err))),
                status: after,
                modeBefore: currentMode
            )
        }
        return EngineOutcome(
            result: .success(after.directoryMode ?? targetMode),
            status: after,
            modeBefore: currentMode
        )
    }

    public func deleteBackups(slot: CarrierSlot, backupNames: [String]) -> EngineOutcome<DeleteSuccess> {
        var seen = Set<String>()
        let unique = backupNames.filter { seen.insert($0).inserted }

        return mutate(slot: slot) { before -> Result<[String], EngineError> in
            guard before.linkState.isSymbolicLink else {
                return .failure(.linkNotSymlink(slot))
            }
            guard !unique.isEmpty else {
                return .failure(.invalidBackupName(""))
            }
            let listed = Set(before.backups.map(\.name))
            if let missing = unique.first(where: { !listed.contains($0) }) {
                return .failure(.backupNotFound(missing))
            }
            return .success(unique)
        } body: { dirfd, _, names in
            var deleted = 0
            var failures: [BackupDeleteFailure] = []
            for name in names {
                let st: stat
                switch Self.statAt(dirfd, name) {
                case .success(let entry):
                    st = entry
                case .failure(let err):
                    failures.append(BackupDeleteFailure(name: name, reason: .posix(err.code)))
                    continue
                }
                guard Self.isType(st, S_IFLNK) else {
                    failures.append(BackupDeleteFailure(name: name, reason: .notSymlink))
                    continue
                }
                let err = unlinkAt(dirfd, name, expected: st)
                if err == 0 {
                    deleted += 1
                } else {
                    failures.append(BackupDeleteFailure(name: name, reason: .posix(err)))
                }
            }
            if failures.isEmpty {
                return MutationPlan(result: .success(DeleteSuccess(deletedCount: deleted)))
            }
            return MutationPlan(
                result: .failure(EngineFailure(.partialDelete(deleted: deleted, failures: failures)))
            )
        }
    }

    public func inspectDiagnostics(slot: CarrierSlot) -> DirectoryDiagnostics {
        let dirStat = try? statPath(directory).get()
        let linkStat = directory.appending(slot.linkName).flatMap { try? statPath($0).get() }
        return DirectoryDiagnostics(
            directoryOwnerUID: dirStat?.st_uid,
            directoryFlags: dirStat?.st_flags,
            appUID: getuid(),
            linkOwnerUID: linkStat?.st_uid,
            linkFlags: linkStat?.st_flags
        )
    }

    public static func posixErrorDescription(_ err: Int32) -> String {
        guard err != 0, let cString = strerror(err) else {
            return "unknown"
        }
        return String(cString: cString)
    }

    // MARK: - Inspection Helpers

    private func inspectLink(dirfd: Int32, linkName: String) -> LinkState {
        let st: stat
        switch Self.statAt(dirfd, linkName) {
        case .success(let value):
            st = value
        case .failure(let err):
            return err.code == ENOENT ? .missing : .other
        }

        switch st.st_mode & S_IFMT {
        case S_IFLNK:
            guard let target = Self.readLinkAt(dirfd, linkName), !target.isEmpty else {
                return .other
            }
            let resolution: TargetResolution
            if let targetPath = POSIXPath(target) {
                if case .success(let resolved) = statPath(targetPath, follow: true) {
                    resolution = Self.isType(resolved, S_IFDIR) ? .directory : .otherFile
                } else if case .success = statPath(targetPath) {
                    resolution = .otherFile
                } else {
                    resolution = .unreadable
                }
            } else if case .success(let resolved) = Self.statAt(dirfd, linkName, follow: true) {
                resolution = Self.isType(resolved, S_IFDIR) ? .directory : .otherFile
            } else {
                resolution = .unreadable
            }
            return .symbolicLink(target: target, resolution: resolution)
        case S_IFDIR:
            return .directory
        case S_IFREG:
            return .regularFile
        default:
            return .other
        }
    }

    private static func inspectBackups(dirfd: Int32, names: [String], slot: CarrierSlot) -> [BackupItem] {
        let prefix = slot.linkName + "."
        return
            names
            .filter { $0.hasPrefix(prefix) && $0 != slot.linkName }
            .compactMap { name -> BackupItem? in
                guard case .success(let st) = statAt(dirfd, name), isType(st, S_IFLNK) else {
                    return nil
                }
                guard let target = readLinkAt(dirfd, name), !target.isEmpty else {
                    return nil
                }
                return BackupItem(
                    name: name,
                    target: target,
                    kind: BackupNaming.kind(of: name, for: slot),
                    savedAt: Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec))
                )
            }
            .sorted { lhs, rhs in
                if lhs.savedAt != rhs.savedAt {
                    return lhs.savedAt > rhs.savedAt
                }
                return rhs.name.compare(lhs.name, options: .numeric) == .orderedAscending
            }
    }

    // MARK: - Unified Atomic Swap & Mutation Template

    private enum IncomingLink {
        case stagedTemp(name: String, stat: stat, target: String)
        case existingBackup(name: String, stat: stat, target: String)

        var name: String {
            switch self {
            case .stagedTemp(let name, _, _), .existingBackup(let name, _, _):
                return name
            }
        }

        var entryStat: stat {
            switch self {
            case .stagedTemp(_, let stat, _), .existingBackup(_, let stat, _):
                return stat
            }
        }

        var target: String {
            switch self {
            case .stagedTemp(_, _, let target), .existingBackup(_, _, let target):
                return target
            }
        }

        var activationFailure: EngineError.IOFailure {
            switch self {
            case .stagedTemp:
                return .activateLink
            case .existingBackup:
                return .restoreBackup
            }
        }
    }

    private struct MutationPlan<Value: Equatable & Sendable> {
        let result: Result<Value, EngineFailure>
        let targetMode: DirectoryMode?
        var warnings: [EngineWarning]

        init(
            result: Result<Value, EngineFailure>,
            targetMode: DirectoryMode? = nil,
            warnings: [EngineWarning] = []
        ) {
            self.result = result
            self.targetMode = targetMode
            self.warnings = warnings
        }
    }

    private func cleanupStaged(_ incoming: IncomingLink, dirfd: Int32) {
        if case .stagedTemp(let name, let stat, _) = incoming {
            _ = unlinkAt(dirfd, name, expected: stat)
        }
    }

    private func undoActivation(
        _ incoming: IncomingLink,
        dirfd: Int32,
        linkName: String,
        warnings: inout [EngineWarning]
    ) -> Bool {
        switch incoming {
        case .stagedTemp(_, let expectedStat, _):
            switch Self.statAt(dirfd, linkName) {
            case .failure(let err):
                return err.code == ENOENT
            case .success(let current):
                guard Self.isType(current, S_IFLNK), Self.sameEntry(current, expectedStat) else {
                    warnings.append(.rollbackLinkChanged)
                    return false
                }
                return unlinkAt(dirfd, linkName, expected: expectedStat) == 0
            }
        case .existingBackup(let name, let expectedStat, _):
            return renameExclAt(dirfd, from: linkName, to: name, expected: expectedStat) == 0
        }
    }

    private func restoreSavedEntry(
        _ savedEntry: (name: String, stat: stat)?,
        dirfd: Int32,
        linkName: String
    ) -> Bool {
        guard let savedEntry else {
            return true
        }
        return renameExclAt(dirfd, from: savedEntry.name, to: linkName, expected: savedEntry.stat) == 0
    }

    private func swapLink(
        dirfd: Int32,
        slot: CarrierSlot,
        incoming: IncomingLink,
        saveCurrentAs: String?,
        warnings: inout [EngineWarning]
    ) -> Result<Void, EngineFailure> {
        let linkName = slot.linkName
        var savedEntry: (name: String, stat: stat)?

        if let saveCurrentAs {
            guard case .success(let oldStat) = Self.statAt(dirfd, linkName), Self.isType(oldStat, S_IFLNK) else {
                cleanupStaged(incoming, dirfd: dirfd)
                return .failure(EngineFailure(.linkNotSymlink(slot)))
            }
            let backupErr = renameExclAt(dirfd, from: linkName, to: saveCurrentAs, expected: oldStat)
            if backupErr != 0 {
                cleanupStaged(incoming, dirfd: dirfd)
                return .failure(EngineFailure(.ioFailed(.backupLink, errno: backupErr)))
            }
            savedEntry = (saveCurrentAs, oldStat)
        }

        let activateErr = renameExclAt(
            dirfd,
            from: incoming.name,
            to: linkName,
            expected: incoming.entryStat
        )
        if activateErr != 0 {
            cleanupStaged(incoming, dirfd: dirfd)
            var rollback: RollbackState = .notAttempted
            if let savedEntry {
                let restored = restoreSavedEntry(savedEntry, dirfd: dirfd, linkName: linkName)
                rollback = restored ? .succeeded : .failed
                if !restored {
                    warnings.append(.rollbackIncomplete(backupName: savedEntry.name))
                }
            }
            return .failure(
                EngineFailure(.ioFailed(incoming.activationFailure, errno: activateErr), rollback: rollback))
        }

        if Self.readLinkAt(dirfd, linkName) != incoming.target {
            let cleared = undoActivation(incoming, dirfd: dirfd, linkName: linkName, warnings: &warnings)
            let restored = restoreSavedEntry(savedEntry, dirfd: dirfd, linkName: linkName)
            let rollbackSucceeded = cleared && restored
            if !rollbackSucceeded {
                warnings.append(.rollbackIncomplete(backupName: savedEntry?.name ?? linkName))
            }
            return .failure(
                EngineFailure(.verificationFailed, rollback: rollbackSucceeded ? .succeeded : .failed)
            )
        }

        if let saveCurrentAs {
            pruneAutoBackups(dirfd, slot: slot, keep: saveCurrentAs, warnings: &warnings)
        }

        return .success(())
    }

    private func mutate<Validated, Value: Equatable & Sendable>(
        slot: CarrierSlot,
        validate: (WorkspaceStatus) -> Result<Validated, EngineError>,
        body: (Int32, WorkspaceStatus, Validated) -> MutationPlan<Value>
    ) -> EngineOutcome<Value> {
        let before = inspect(slot: slot)
        guard case .ready(let origMode) = before.access else {
            return EngineOutcome(
                result: .failure(EngineFailure(before.accessError ?? .permissionDenied(errno: EACCES))),
                status: before
            )
        }

        let validated: Validated
        switch validate(before) {
        case .success(let value):
            validated = value
        case .failure(let error):
            return EngineOutcome(result: .failure(EngineFailure(error)), status: before)
        }

        let dirfd: Int32
        switch openDirFD(directory) {
        case .success(let fd):
            dirfd = fd
        case .failure(let err):
            return EngineOutcome(
                result: .failure(EngineFailure(.permissionDenied(errno: err.code))),
                status: inspect(slot: slot),
                modeBefore: origMode
            )
        }

        let origPerms = origMode.permissionBits
        let wasLocked = origMode.isLocked
        var plan: MutationPlan<Value>
        do {
            defer { close(dirfd) }

            if wasLocked {
                let err = chmodDir(dirfd: dirfd, mode: origPerms.unlocked)
                if err != 0 {
                    return EngineOutcome(
                        result: .failure(EngineFailure(.unlockFailed(errno: err))),
                        status: before,
                        modeBefore: origMode
                    )
                }
            }

            plan = body(dirfd, before, validated)

            if case .success = plan.result {
                let desiredMode = plan.targetMode ?? origPerms
                let currentWritable = wasLocked ? origPerms.unlocked : origPerms
                if desiredMode != currentWritable {
                    let err = chmodDir(dirfd: dirfd, mode: desiredMode)
                    if err != 0 {
                        plan.warnings.append(
                            desiredMode.isLocked
                                ? .lockDirectoryFailed(errno: err)
                                : .restorePermissionsFailed(errno: err)
                        )
                    }
                }
            } else if wasLocked {
                let err = chmodDir(dirfd: dirfd, mode: origPerms)
                if err != 0 {
                    plan.warnings.append(.restorePermissionsFailed(errno: err))
                }
            }
        }

        return EngineOutcome(
            result: plan.result,
            status: inspect(slot: slot),
            modeBefore: origMode,
            warnings: plan.warnings
        )
    }

    private func pruneAutoBackups(
        _ dirfd: Int32,
        slot: CarrierSlot,
        keep: String,
        warnings: inout [EngineWarning]
    ) {
        guard case .success(let names) = Self.listDir(dirfd: dirfd),
            case .success(let keepStat) = Self.statAt(dirfd, keep),
            Self.isType(keepStat, S_IFLNK)
        else {
            warnings.append(.backupConfirmationFailed)
            return
        }

        for name in names where name != keep && BackupNaming.isAutomatic(name, for: slot) {
            guard case .success(let st) = Self.statAt(dirfd, name), Self.isType(st, S_IFLNK) else {
                continue
            }
            let err = unlinkAt(dirfd, name, expected: st)
            if err != 0 {
                warnings.append(.oldBackupRemovalFailed(name: name, errno: err))
            }
        }
    }

    // MARK: - POSIX Primitives

    private func retryWithGrant<T>(_ paths: [POSIXPath], _ call: () -> Result<T, POSIXErrno>) -> Result<T, POSIXErrno> {
        var result = call()
        guard case .failure(let initialErr) = result, initialErr.code == EACCES || initialErr.code == EPERM else {
            return result
        }
        for path in paths {
            guard grant(path) else {
                continue
            }
            result = call()
            switch result {
            case .success:
                return result
            case .failure(let err) where err.code != EACCES && err.code != EPERM:
                return result
            case .failure:
                continue
            }
        }
        return result
    }

    private func retryErr(_ paths: [POSIXPath], _ call: () -> Int32) -> Int32 {
        let outcome = retryWithGrant(paths) {
            call() == 0 ? .success(()) : .failure(.current)
        }
        if case .failure(let err) = outcome {
            return err.code
        }
        return 0
    }

    private func statPath(_ path: POSIXPath, follow: Bool = false) -> Result<stat, POSIXErrno> {
        retryWithGrant([path.parent, path]) {
            var st = stat()
            let rc = follow ? stat(path.rawValue, &st) : lstat(path.rawValue, &st)
            return rc == 0 ? .success(st) : .failure(.current)
        }
    }

    private static func statAt(_ dirfd: Int32, _ name: String, follow: Bool = false) -> Result<stat, POSIXErrno> {
        var st = stat()
        let flags: Int32 = follow ? 0 : AT_SYMLINK_NOFOLLOW
        return fstatat(dirfd, name, &st, flags) == 0 ? .success(st) : .failure(.current)
    }

    private static func readLinkAt(_ dirfd: Int32, _ name: String) -> String? {
        var buf = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let len = buf.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else {
                return -1
            }
            return readlinkat(dirfd, name, base.assumingMemoryBound(to: CChar.self), raw.count - 1)
        }
        guard len > 0, len < buf.count - 1 else {
            return nil
        }
        return String(bytes: buf.prefix(len), encoding: .utf8)
    }

    private static func listDir(dirfd: Int32) -> Result<[String], POSIXErrno> {
        let dupFD = fcntl(dirfd, F_DUPFD_CLOEXEC, 0)
        guard dupFD >= 0 else {
            return .failure(.current)
        }
        guard let handle = fdopendir(dupFD) else {
            let err = POSIXErrno.current
            close(dupFD)
            return .failure(err)
        }
        defer { closedir(handle) }
        rewinddir(handle)
        var names: [String] = []
        while let entry = readdir(handle) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                    String(cString: $0)
                }
            }
            if name != ".", name != "..", !name.isEmpty {
                names.append(name)
            }
        }
        return .success(names)
    }

    private func listDir(_ dir: POSIXPath) -> Result<[String], POSIXErrno> {
        openDirFD(dir).flatMap { dirfd in
            defer { close(dirfd) }
            return Self.listDir(dirfd: dirfd)
        }
    }

    private func openDirFD(_ dir: POSIXPath) -> Result<Int32, POSIXErrno> {
        retryWithGrant([dir]) {
            let fd = open(dir.rawValue, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            return fd >= 0 ? .success(fd) : .failure(.current)
        }
    }

    private func chmodDir(dirfd: Int32, mode: DirectoryMode) -> Int32 {
        var st = stat()
        guard fstat(dirfd, &st) == 0 else {
            return errno
        }
        guard Self.isType(st, S_IFDIR) else {
            return ENOTDIR
        }
        let nextMode = mode.appliedTo(existingMode: st.st_mode)
        return retryErr([directory.parent, directory]) { fchmod(dirfd, nextMode) }
    }

    private func renameExclAt(_ dirfd: Int32, from: String, to: String, expected: stat) -> Int32 {
        switch Self.statAt(dirfd, from) {
        case .failure(let err):
            return err.code
        case .success(let current):
            guard Self.sameEntry(current, expected) else {
                return EAGAIN
            }
            return retryErr([directory]) { renameatx_np(dirfd, from, dirfd, to, UInt32(RENAME_EXCL)) }
        }
    }

    private func unlinkAt(_ dirfd: Int32, _ name: String, expected: stat?) -> Int32 {
        if let expected {
            switch Self.statAt(dirfd, name) {
            case .failure(let err):
                return err.code == ENOENT ? 0 : err.code
            case .success(let current):
                guard Self.sameEntry(current, expected) else {
                    return EAGAIN
                }
            }
        }
        let err = retryErr([directory]) { unlinkat(dirfd, name, 0) }
        return err == ENOENT ? 0 : err
    }

    private static func isType(_ st: stat, _ type: mode_t) -> Bool {
        (st.st_mode & S_IFMT) == type
    }

    private static func sameEntry(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev
            && lhs.st_ino == rhs.st_ino
            && (lhs.st_mode & S_IFMT) == (rhs.st_mode & S_IFMT)
    }
}
