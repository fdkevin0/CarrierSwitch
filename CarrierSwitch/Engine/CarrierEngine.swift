import Darwin
import Foundation
import WQAccess

struct POSIXPath: Hashable, Codable, Sendable, CustomStringConvertible {
    let rawValue: String

    var description: String { rawValue }

    init?(_ raw: String) {
        guard !raw.isEmpty, raw.hasPrefix("/"), !raw.contains("\0") else {
            return nil
        }
        let components = raw.split(separator: "/")
        guard !components.contains(where: { $0 == "." || $0 == ".." }) else {
            return nil
        }
        var normalized = components.isEmpty ? "/" : "/" + components.joined(separator: "/")
        if normalized == "/var" || normalized.hasPrefix("/var/") {
            normalized = "/private" + normalized
        }
        rawValue = normalized
    }

    private init(validated rawValue: String) {
        self.rawValue = rawValue
    }

    static func constant(_ literal: StaticString) -> POSIXPath {
        let value = "\(literal)"
        guard let parsed = POSIXPath(value) else {
            preconditionFailure("Invalid constant POSIXPath: \(value)")
        }
        return parsed
    }

    var parent: POSIXPath {
        guard rawValue != "/", let slash = rawValue.lastIndex(of: "/") else {
            return POSIXPath(validated: "/")
        }
        if slash == rawValue.startIndex {
            return POSIXPath(validated: "/")
        }
        return POSIXPath(validated: String(rawValue[..<slash]))
    }

    var lastComponent: String {
        guard rawValue != "/", let slash = rawValue.lastIndex(of: "/") else {
            return "/"
        }
        return String(rawValue[rawValue.index(after: slash)...])
    }

    func appending(_ component: String) -> POSIXPath? {
        guard !component.isEmpty,
            !component.contains("/"),
            !component.contains("\0"),
            component != ".",
            component != ".."
        else {
            return nil
        }
        let joined = rawValue == "/" ? "/\(component)" : "\(rawValue)/\(component)"
        return POSIXPath(validated: joined)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = POSIXPath(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid POSIX path: \(raw)")
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum CarrierPaths {
    static let bundleLinks = POSIXPath.constant("/private/var/mobile/Library/Carrier Bundles/BundleLinks")
    static let carrier1 = "Carrier1Bundle.bundle"
    static let carrier2 = "Carrier2Bundle.bundle"

    static let cmcc = POSIXPath.constant("/System/Library/Carrier Bundles/iPhone/46000")
    static let cmccNamed = POSIXPath.constant("/System/Library/Carrier Bundles/iPhone/CMCC_cn.bundle")
    static let cmhk = POSIXPath.constant("/System/Library/Carrier Bundles/iPhone/45412")
    static let cmhkNamed = POSIXPath.constant("/System/Library/Carrier Bundles/iPhone/CMCC_hk.bundle")
    static let ctm = POSIXPath.constant("/System/Library/Carrier Bundles/iPhone/45501")
    static let ctmNamed = POSIXPath.constant("/System/Library/Carrier Bundles/iPhone/CTM_mo.bundle")
    static let nonPublic = POSIXPath.constant("/System/Library/Carrier Bundles/iPhone/NonPublicNetwork.bundle")
}

struct DirectoryMode: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    static let writable = DirectoryMode(rawValue: 0o755)
    static let locked = DirectoryMode(rawValue: 0o555)

    let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue & 0o7777
    }

    init(posixMode: mode_t) {
        self.rawValue = UInt32(posixMode) & 0o7777
    }

    var permissionBits: DirectoryMode {
        DirectoryMode(rawValue: rawValue & 0o777)
    }

    var isLocked: Bool {
        (rawValue & 0o222) == 0
    }

    var unlocked: DirectoryMode {
        DirectoryMode(rawValue: permissionBits.rawValue | UInt32(S_IWUSR))
    }

    var sanitizedRestoreTarget: DirectoryMode {
        let bits = permissionBits
        return bits.rawValue == 0 ? .writable : bits
    }

    var octalString: String {
        String(format: "%04o", rawValue)
    }

    var description: String { octalString }

    func appliedTo(existingMode: mode_t) -> mode_t {
        mode_t((UInt32(existingMode) & 0o7000) | (rawValue & 0o777))
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(UInt32.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum CarrierSlot: Int, CaseIterable, Identifiable, Codable, Sendable {
    case one = 1
    case two = 2

    var id: Int { rawValue }

    var other: CarrierSlot {
        self == .one ? .two : .one
    }

    var linkName: String {
        self == .one ? CarrierPaths.carrier1 : CarrierPaths.carrier2
    }
}

enum BackupNaming {
    static func makeSwitchBackupName(for slot: CarrierSlot, date: Date = Date()) -> String {
        let stamp = formatTimestamp(date)
        let suffix = UUID().uuidString.prefix(6)
        return "\(slot.linkName).carrierswitch-\(stamp)-\(suffix).bak"
    }

    static func makeReplacedBackupName(for slot: CarrierSlot, date: Date = Date()) -> String {
        let stamp = formatTimestamp(date)
        let suffix = UUID().uuidString.prefix(6)
        return "\(slot.linkName).carrierswitch.replaced-\(stamp)-\(suffix)"
    }

    static func kind(of name: String, for slot: CarrierSlot) -> BackupItem.Kind {
        let link = slot.linkName
        let isSwitchBackup = name.hasPrefix("\(link).carrierswitch-") && name.hasSuffix(".bak")
        let isReplacedBackup = name.hasPrefix("\(link).carrierswitch.replaced-")
        return (isSwitchBackup || isReplacedBackup) ? .automatic : .manual
    }

    static func isAutomatic(_ name: String, for slot: CarrierSlot) -> Bool {
        kind(of: name, for: slot) == .automatic
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0,
            parts.second ?? 0
        )
    }
}

enum TargetResolution: Equatable, Sendable {
    case directory
    case otherFile
    case unreadable
}

enum LinkState: Equatable, Sendable {
    case missing
    case symbolicLink(target: String, resolution: TargetResolution)
    case directory
    case regularFile
    case other

    var target: String? {
        if case .symbolicLink(let target, _) = self {
            return target
        }
        return nil
    }

    var isSymbolicLink: Bool {
        if case .symbolicLink = self {
            return true
        }
        return false
    }

    var targetExists: Bool {
        if case .symbolicLink(_, let resolution) = self {
            return resolution != .unreadable
        }
        return false
    }

    var targetIsDirectory: Bool {
        if case .symbolicLink(_, .directory) = self {
            return true
        }
        return false
    }
}

enum ResolvedTarget: Equatable, Sendable {
    case verified(POSIXPath)
    case unverified(POSIXPath, reason: String)
    case missing

    var path: POSIXPath? {
        switch self {
        case .verified(let path), .unverified(let path, _):
            return path
        case .missing:
            return nil
        }
    }
}

enum EngineError: Error, Equatable, Sendable {
    enum IOFailure: Equatable, Sendable {
        case updatePermissions
        case createSymlink
        case backupLink
        case activateLink
        case restoreBackup
    }

    case invalidBackupName(String)
    case directoryMissing
    case directoryNotADirectory
    case permissionDenied(errno: Int32)
    case linkMissing(CarrierSlot)
    case linkNotSymlink(CarrierSlot)
    case backupExists(String)
    case backupNotFound(String)
    case targetMissing([POSIXPath])
    case unlockFailed(errno: Int32)
    case ioFailed(IOFailure, errno: Int32)
    case verificationFailed
    case partialDelete(deleted: Int, failed: Int)
}

enum EngineWarning: Equatable, Sendable {
    case unverifiedTarget(reason: String)
    case lockDirectoryFailed(errno: Int32)
    case restorePermissionsFailed(errno: Int32)
    case rollbackIncomplete(backupName: String)
    case rollbackLinkChanged
    case backupConfirmationFailed
    case oldBackupRemovalFailed(name: String, errno: Int32)
    case backupDeleteFailed(name: String, reason: String)
}

enum RollbackState: Equatable, Sendable {
    case notAttempted
    case succeeded
    case failed
}

struct BackupItem: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case automatic
        case manual
    }

    var id: String { name }
    let name: String
    let target: String
    let kind: Kind
    let savedAt: Date

    var isAutomatic: Bool { kind == .automatic }
}

enum DirectoryAccess: Equatable, Sendable {
    case ready(mode: DirectoryMode)
    case unavailable(exists: Bool, mode: DirectoryMode?, error: EngineError)
}

struct WorkspaceStatus: Equatable, Sendable {
    let directory: POSIXPath
    let slot: CarrierSlot
    let access: DirectoryAccess
    let linkState: LinkState
    let backups: [BackupItem]

    var directoryExists: Bool {
        switch access {
        case .ready:
            return true
        case .unavailable(let exists, _, _):
            return exists
        }
    }

    var accessReady: Bool {
        if case .ready = access {
            return true
        }
        return false
    }

    var accessError: EngineError? {
        if case .unavailable(_, _, let error) = access {
            return error
        }
        return nil
    }

    var directoryMode: DirectoryMode? {
        switch access {
        case .ready(let mode):
            return mode
        case .unavailable(_, let mode, _):
            return mode
        }
    }

    var directoryLocked: Bool {
        accessReady && (directoryMode?.isLocked ?? false)
    }

    var directoryModeString: String {
        directoryMode?.octalString ?? "—"
    }

    var linkTarget: String? {
        linkState.target
    }

    var isLinkHealthy: Bool {
        accessReady && linkState.isSymbolicLink
    }

    static func unavailable(
        directory: POSIXPath,
        slot: CarrierSlot,
        exists: Bool = false,
        mode: DirectoryMode? = nil,
        error: EngineError
    ) -> WorkspaceStatus {
        WorkspaceStatus(
            directory: directory,
            slot: slot,
            access: .unavailable(exists: exists, mode: mode, error: error),
            linkState: .missing,
            backups: []
        )
    }

    func updatingDirectoryAccess(from other: WorkspaceStatus) -> WorkspaceStatus {
        WorkspaceStatus(
            directory: directory,
            slot: slot,
            access: other.access,
            linkState: linkState,
            backups: backups
        )
    }
}

struct SwapDetails: Equatable, Sendable {
    let backupName: String
    let previousTarget: String?
    let resultingTarget: String?
    let savedCurrentAs: String?
    let rollback: RollbackState

    init(
        backupName: String,
        previousTarget: String?,
        resultingTarget: String? = nil,
        savedCurrentAs: String? = nil,
        rollback: RollbackState = .notAttempted
    ) {
        self.backupName = backupName
        self.previousTarget = previousTarget
        self.resultingTarget = resultingTarget
        self.savedCurrentAs = savedCurrentAs
        self.rollback = rollback
    }
}

struct OperationResult: Equatable, Sendable {
    let error: EngineError?
    let status: WorkspaceStatus
    let swap: SwapDetails?
    let directoryModeBefore: DirectoryMode?
    let warnings: [EngineWarning]

    var ok: Bool { error == nil }
    var directoryModeAfter: DirectoryMode? { status.directoryMode }
    var lockedAfter: Bool { status.directoryLocked }

    init(
        error: EngineError? = nil,
        status: WorkspaceStatus,
        swap: SwapDetails? = nil,
        modeBefore: DirectoryMode? = nil,
        warnings: [EngineWarning] = []
    ) {
        self.error = error
        self.status = status
        self.swap = swap
        self.directoryModeBefore = modeBefore
        self.warnings = warnings
    }
}

struct CarrierEngine: Sendable {
    let directory: POSIXPath

    init(directory: POSIXPath = CarrierPaths.bundleLinks) {
        self.directory = directory
    }

    func inspect(slot: CarrierSlot) -> WorkspaceStatus {
        guard let dirStat = Self.statPath(directory) else {
            let error: EngineError = errno == ENOENT ? .directoryMissing : .permissionDenied(errno: errno)
            return .unavailable(directory: directory, slot: slot, error: error)
        }

        guard Self.isType(dirStat, S_IFDIR) else {
            return .unavailable(directory: directory, slot: slot, error: .directoryNotADirectory)
        }

        let mode = DirectoryMode(posixMode: dirStat.st_mode)
        guard let names = Self.listDir(directory) else {
            return .unavailable(
                directory: directory,
                slot: slot,
                exists: true,
                mode: mode,
                error: .permissionDenied(errno: errno)
            )
        }

        let dirfd = Self.openDirFD(directory)
        guard dirfd >= 0 else {
            return .unavailable(
                directory: directory,
                slot: slot,
                exists: true,
                mode: mode,
                error: .permissionDenied(errno: errno)
            )
        }
        defer { close(dirfd) }

        let linkState = Self.inspectLink(dirfd: dirfd, linkName: slot.linkName)
        let backups = Self.inspectBackups(dirfd: dirfd, names: names, slot: slot)

        return WorkspaceStatus(
            directory: directory,
            slot: slot,
            access: .ready(mode: mode),
            linkState: linkState,
            backups: backups
        )
    }

    static func resolveCandidates(_ candidates: [POSIXPath]) -> ResolvedTarget {
        var lastErr: Int32 = 0
        for candidate in candidates {
            if statPath(candidate) != nil {
                return .verified(candidate)
            }
            lastErr = errno
        }
        guard let first = candidates.first else {
            return .missing
        }
        let parent = first.parent
        if let entries = listDir(parent).map(Set.init) {
            guard let match = candidates.first(where: { entries.contains($0.lastComponent) }) else {
                return .missing
            }
            return .unverified(match, reason: posixErrorDescription(lastErr))
        }
        if statPath(parent) == nil, errno == ENOENT {
            return .missing
        }
        return .unverified(first, reason: posixErrorDescription(lastErr))
    }

    func switchLink(
        slot: CarrierSlot,
        targets: [POSIXPath],
        backupName: String,
        lockDirectory: Bool
    ) -> OperationResult {
        struct ValidatedSwitch {
            let previousTarget: String
            let resolvedTarget: POSIXPath
            let unverifiedReason: String?
        }

        return mutate(slot: slot) { before -> Result<ValidatedSwitch, EngineError> in
            guard Self.isValidBackupName(backupName), backupName.hasPrefix(slot.linkName + ".") else {
                return .failure(.invalidBackupName(backupName))
            }
            guard before.linkState != .missing else {
                return .failure(.linkMissing(slot))
            }
            guard case .symbolicLink(let previousTarget, _) = before.linkState else {
                return .failure(.linkNotSymlink(slot))
            }
            if let backupPath = directory.appending(backupName), Self.statPath(backupPath) != nil {
                return .failure(.backupExists(backupName))
            }
            switch Self.resolveCandidates(targets) {
            case .verified(let target):
                return .success(
                    ValidatedSwitch(previousTarget: previousTarget, resolvedTarget: target, unverifiedReason: nil)
                )
            case .unverified(let target, let reason):
                return .success(
                    ValidatedSwitch(previousTarget: previousTarget, resolvedTarget: target, unverifiedReason: reason)
                )
            case .missing:
                return .failure(.targetMissing(targets))
            }
        } body: { dirfd, _, validated, finalMode in
            var warnings: [EngineWarning] = []
            if let reason = validated.unverifiedReason {
                warnings.append(.unverifiedTarget(reason: reason))
            }

            // Stage the new symlink first so creation failure leaves the live link untouched.
            let tempName = ".\(slot.linkName).carrierswitch-\(UUID().uuidString)"
            let symlinkError = Self.retryErr([directory]) {
                symlinkat(validated.resolvedTarget.rawValue, dirfd, tempName)
            }
            guard symlinkError == 0 else {
                return MutationOutcome(
                    error: .ioFailed(.createSymlink, errno: symlinkError),
                    swap: SwapDetails(backupName: backupName, previousTarget: validated.previousTarget),
                    warnings: warnings
                )
            }

            guard let tempStat = Self.statAt(dirfd, tempName) else {
                let err = errno
                _ = Self.unlinkAt(dirfd, directory, tempName, expected: nil)
                return MutationOutcome(
                    error: .ioFailed(.createSymlink, errno: err),
                    swap: SwapDetails(backupName: backupName, previousTarget: validated.previousTarget),
                    warnings: warnings
                )
            }

            let swapOutcome = activateSwap(
                dirfd: dirfd,
                slot: slot,
                incoming: .stagedTemp(name: tempName, stat: tempStat, target: validated.resolvedTarget.rawValue),
                saveAs: backupName,
                backupName: backupName,
                previousTarget: validated.previousTarget,
                savedCurrentAs: nil,
                warnings: &warnings
            )

            if swapOutcome.error == nil, lockDirectory {
                finalMode = .locked
            }
            return swapOutcome
        }
    }

    func restoreBackup(
        slot: CarrierSlot,
        backupName: String,
        restoreDirectoryMode: DirectoryMode
    ) -> OperationResult {
        let requestedMode = restoreDirectoryMode.sanitizedRestoreTarget

        return mutate(slot: slot) { before -> Result<BackupItem, EngineError> in
            guard Self.isValidBackupName(backupName) else {
                return .failure(.invalidBackupName(backupName))
            }
            guard let backup = before.backups.first(where: { $0.name == backupName }) else {
                return .failure(.backupNotFound(backupName))
            }
            guard before.linkState.isSymbolicLink || before.linkState == .missing else {
                return .failure(.linkNotSymlink(slot))
            }
            return .success(backup)
        } body: { dirfd, before, backup, finalMode in
            var warnings: [EngineWarning] = []

            if case .symbolicLink(let currentTarget, _) = before.linkState, currentTarget == backup.target {
                finalMode = requestedMode
                return MutationOutcome(
                    error: nil,
                    swap: SwapDetails(
                        backupName: backupName,
                        previousTarget: currentTarget,
                        resultingTarget: currentTarget
                    ),
                    warnings: warnings
                )
            }

            guard let backupStat = Self.statAt(dirfd, backupName), Self.isType(backupStat, S_IFLNK) else {
                return MutationOutcome(
                    error: .backupNotFound(backupName),
                    swap: SwapDetails(backupName: backupName, previousTarget: before.linkTarget),
                    warnings: warnings
                )
            }

            let savedCurrentAs =
                before.linkState.isSymbolicLink
                ? BackupNaming.makeReplacedBackupName(for: slot)
                : nil

            let swapOutcome = activateSwap(
                dirfd: dirfd,
                slot: slot,
                incoming: .existingBackup(name: backupName, stat: backupStat, target: backup.target),
                saveAs: savedCurrentAs,
                backupName: backupName,
                previousTarget: before.linkTarget,
                savedCurrentAs: savedCurrentAs,
                warnings: &warnings
            )

            if swapOutcome.error == nil {
                finalMode = requestedMode
            }
            return swapOutcome
        }
    }

    func setBundleLinksLocked(_ locked: Bool, slot: CarrierSlot) -> OperationResult {
        let before = inspect(slot: slot)
        guard before.directoryExists else {
            return OperationResult(error: .directoryMissing, status: before)
        }
        guard case .ready(let currentMode) = before.access else {
            return OperationResult(error: before.accessError ?? .permissionDenied(errno: EACCES), status: before)
        }

        let currentPerms = currentMode.permissionBits
        if currentPerms.isLocked == locked {
            return OperationResult(status: before, modeBefore: currentPerms)
        }

        // Probe chmod before removing write bits so a sandbox cannot strand the user in 0555.
        let probeErr = locked ? Self.chmodDir(directory, mode: currentPerms) : 0
        let targetMode: DirectoryMode = locked ? .locked : currentPerms.unlocked
        let err = probeErr != 0 ? probeErr : Self.chmodDir(directory, mode: targetMode)
        return OperationResult(
            error: err == 0 ? nil : .ioFailed(.updatePermissions, errno: err),
            status: inspect(slot: slot),
            modeBefore: currentPerms
        )
    }

    func deleteBackups(slot: CarrierSlot, backupNames: [String]) -> OperationResult {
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
        } body: { dirfd, _, names, _ in
            var deleted = 0
            var warnings: [EngineWarning] = []
            for name in names {
                guard let st = Self.statAt(dirfd, name) else {
                    warnings.append(.backupDeleteFailed(name: name, reason: Self.posixErrorDescription(errno)))
                    continue
                }
                guard Self.isType(st, S_IFLNK) else {
                    warnings.append(.backupDeleteFailed(name: name, reason: "not a symlink"))
                    continue
                }
                let err = Self.unlinkAt(dirfd, directory, name, expected: st)
                if err == 0 {
                    deleted += 1
                } else {
                    warnings.append(.backupDeleteFailed(name: name, reason: Self.posixErrorDescription(err)))
                }
            }
            let failed = names.count - deleted
            let error: EngineError? = failed == 0 ? nil : .partialDelete(deleted: deleted, failed: failed)
            return MutationOutcome(error: error, swap: nil, warnings: warnings)
        }
    }

    func diagnosticStatLines(slot: CarrierSlot) -> [String] {
        var lines: [String] = []
        var dirStat = stat()
        if lstat(directory.rawValue, &dirStat) == 0 {
            lines.append("directoryOwner: uid=\(dirStat.st_uid), appUid=\(getuid())")
            lines.append("directoryFlags: \(dirStat.st_flags)")
        } else {
            lines.append("directoryOwner: unreadable, appUid=\(getuid())")
        }

        if let linkPath = directory.appending(slot.linkName) {
            var linkStat = stat()
            if lstat(linkPath.rawValue, &linkStat) == 0 {
                lines.append("linkOwner: uid=\(linkStat.st_uid), flags=\(linkStat.st_flags)")
            }
        }
        return lines
    }

    static func posixErrorDescription(_ err: Int32) -> String {
        guard err != 0, let cString = strerror(err) else {
            return "unknown"
        }
        return String(cString: cString)
    }

    // MARK: - Inspection Helpers

    private static func inspectLink(dirfd: Int32, linkName: String) -> LinkState {
        guard let st = statAt(dirfd, linkName) else {
            return errno == ENOENT ? .missing : .other
        }

        switch st.st_mode & S_IFMT {
        case S_IFLNK:
            guard let target = readLinkAt(dirfd, linkName), !target.isEmpty else {
                return .other
            }
            let resolution: TargetResolution
            if let targetPath = POSIXPath(target) {
                if let resolved = statPath(targetPath, follow: true) {
                    resolution = isType(resolved, S_IFDIR) ? .directory : .otherFile
                } else if statPath(targetPath) != nil {
                    resolution = .otherFile
                } else {
                    resolution = .unreadable
                }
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
                guard let st = statAt(dirfd, name), isType(st, S_IFLNK) else {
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

        func cleanupStaged(dirfd: Int32, dir: POSIXPath) {
            if case .stagedTemp(let name, let stat, _) = self {
                _ = CarrierEngine.unlinkAt(dirfd, dir, name, expected: stat)
            }
        }

        func undoActivation(dirfd: Int32, dir: POSIXPath, linkName: String, warnings: inout [EngineWarning]) -> Bool {
            switch self {
            case .stagedTemp(_, let expectedStat, _):
                guard let current = CarrierEngine.statAt(dirfd, linkName) else {
                    return errno == ENOENT
                }
                guard CarrierEngine.isType(current, S_IFLNK), CarrierEngine.sameEntry(current, expectedStat) else {
                    warnings.append(.rollbackLinkChanged)
                    return false
                }
                return CarrierEngine.unlinkAt(dirfd, dir, linkName, expected: expectedStat) == 0
            case .existingBackup(let name, let expectedStat, _):
                return CarrierEngine.renameExclAt(dirfd, dir, from: linkName, to: name, expected: expectedStat) == 0
            }
        }
    }

    private struct MutationOutcome {
        let error: EngineError?
        let swap: SwapDetails?
        var warnings: [EngineWarning]
    }

    private func activateSwap(
        dirfd: Int32,
        slot: CarrierSlot,
        incoming: IncomingLink,
        saveAs: String?,
        backupName: String,
        previousTarget: String?,
        savedCurrentAs: String?,
        warnings: inout [EngineWarning]
    ) -> MutationOutcome {
        let linkName = slot.linkName
        var savedEntry: (name: String, stat: stat)?

        if let saveAs {
            guard let oldStat = Self.statAt(dirfd, linkName), Self.isType(oldStat, S_IFLNK) else {
                incoming.cleanupStaged(dirfd: dirfd, dir: directory)
                return MutationOutcome(
                    error: .linkNotSymlink(slot),
                    swap: SwapDetails(backupName: backupName, previousTarget: previousTarget),
                    warnings: warnings
                )
            }
            let backupErr = Self.renameExclAt(dirfd, directory, from: linkName, to: saveAs, expected: oldStat)
            if backupErr != 0 {
                incoming.cleanupStaged(dirfd: dirfd, dir: directory)
                return MutationOutcome(
                    error: .ioFailed(.backupLink, errno: backupErr),
                    swap: SwapDetails(backupName: backupName, previousTarget: previousTarget),
                    warnings: warnings
                )
            }
            savedEntry = (saveAs, oldStat)
        }

        let activateErr = Self.renameExclAt(
            dirfd,
            directory,
            from: incoming.name,
            to: linkName,
            expected: incoming.entryStat
        )
        if activateErr != 0 {
            incoming.cleanupStaged(dirfd: dirfd, dir: directory)
            var rollback: RollbackState = .notAttempted
            if let savedEntry {
                let restored =
                    Self.renameExclAt(
                        dirfd,
                        directory,
                        from: savedEntry.name,
                        to: linkName,
                        expected: savedEntry.stat
                    ) == 0
                rollback = restored ? .succeeded : .failed
                if !restored {
                    warnings.append(.rollbackIncomplete(backupName: savedEntry.name))
                }
            }
            return MutationOutcome(
                error: .ioFailed(incoming.activationFailure, errno: activateErr),
                swap: SwapDetails(backupName: backupName, previousTarget: previousTarget, rollback: rollback),
                warnings: warnings
            )
        }

        if Self.readLinkAt(dirfd, linkName) != incoming.target {
            let cleared = incoming.undoActivation(
                dirfd: dirfd,
                dir: directory,
                linkName: linkName,
                warnings: &warnings
            )
            let restored: Bool
            if let savedEntry {
                restored =
                    Self.renameExclAt(
                        dirfd,
                        directory,
                        from: savedEntry.name,
                        to: linkName,
                        expected: savedEntry.stat
                    ) == 0
            } else {
                restored = true
            }
            let rollbackSucceeded = cleared && restored
            if !rollbackSucceeded {
                warnings.append(.rollbackIncomplete(backupName: savedEntry?.name ?? linkName))
            }
            return MutationOutcome(
                error: .verificationFailed,
                swap: SwapDetails(
                    backupName: backupName,
                    previousTarget: previousTarget,
                    rollback: rollbackSucceeded ? .succeeded : .failed
                ),
                warnings: warnings
            )
        }

        if let saveAs {
            pruneAutoBackups(dirfd, slot: slot, keep: saveAs, warnings: &warnings)
        }

        return MutationOutcome(
            error: nil,
            swap: SwapDetails(
                backupName: backupName,
                previousTarget: previousTarget,
                resultingTarget: incoming.target,
                savedCurrentAs: savedCurrentAs,
                rollback: .notAttempted
            ),
            warnings: warnings
        )
    }

    private func mutate<Validated>(
        slot: CarrierSlot,
        validate: (WorkspaceStatus) -> Result<Validated, EngineError>,
        body: (Int32, WorkspaceStatus, Validated, inout DirectoryMode) -> MutationOutcome
    ) -> OperationResult {
        let before = inspect(slot: slot)
        guard case .ready(let origMode) = before.access else {
            return OperationResult(error: before.accessError ?? .permissionDenied(errno: EACCES), status: before)
        }

        let validated: Validated
        switch validate(before) {
        case .success(let value):
            validated = value
        case .failure(let error):
            return OperationResult(error: error, status: before)
        }

        let origPerms = origMode.permissionBits
        let wasLocked = origMode.isLocked
        if wasLocked {
            let err = Self.chmodDir(directory, mode: origPerms.unlocked)
            if err != 0 {
                return OperationResult(error: .unlockFailed(errno: err), status: before, modeBefore: origMode)
            }
        }

        let dirfd = Self.openDirFD(directory)
        guard dirfd >= 0 else {
            let openErr = errno
            if wasLocked {
                _ = Self.chmodDir(directory, mode: origPerms)
            }
            return OperationResult(
                error: .permissionDenied(errno: openErr),
                status: inspect(slot: slot),
                modeBefore: origMode
            )
        }

        var finalMode = origPerms
        var outcome: MutationOutcome
        do {
            defer { close(dirfd) }
            outcome = body(dirfd, before, validated, &finalMode)
        }

        if outcome.error == nil {
            let writable = wasLocked ? origPerms.unlocked : origPerms
            if finalMode != writable {
                // Probe chmod before removing write bits so a sandbox cannot strand the user in 0555.
                let probeErr = (finalMode.isLocked && !wasLocked) ? Self.chmodDir(directory, mode: writable) : 0
                let err = probeErr != 0 ? probeErr : Self.chmodDir(directory, mode: finalMode)
                if err != 0 {
                    outcome.warnings.append(
                        finalMode.isLocked
                            ? .lockDirectoryFailed(errno: err)
                            : .restorePermissionsFailed(errno: err)
                    )
                }
            }
        } else if wasLocked {
            let err = Self.chmodDir(directory, mode: origPerms)
            if err != 0 {
                outcome.warnings.append(.restorePermissionsFailed(errno: err))
            }
        }

        return OperationResult(
            error: outcome.error,
            status: inspect(slot: slot),
            swap: outcome.swap,
            modeBefore: origMode,
            warnings: outcome.warnings
        )
    }

    private func pruneAutoBackups(
        _ dirfd: Int32,
        slot: CarrierSlot,
        keep: String,
        warnings: inout [EngineWarning]
    ) {
        guard let names = Self.listDir(directory),
            let keepStat = Self.statAt(dirfd, keep),
            Self.isType(keepStat, S_IFLNK)
        else {
            warnings.append(.backupConfirmationFailed)
            return
        }

        for name in names where name != keep && BackupNaming.isAutomatic(name, for: slot) {
            guard let st = Self.statAt(dirfd, name), Self.isType(st, S_IFLNK) else {
                continue
            }
            let err = Self.unlinkAt(dirfd, directory, name, expected: st)
            if err != 0 {
                warnings.append(.oldBackupRemovalFailed(name: name, errno: err))
            }
        }
    }

    // MARK: - POSIX Primitives

    private static func retryWithGrant<T>(_ paths: [POSIXPath], ok: (T) -> Bool, _ call: () -> T) -> T {
        var value = call()
        var err = errno
        guard !ok(value), err == EACCES || err == EPERM else {
            return value
        }
        for path in paths {
            let raw = path.rawValue
            guard raw != "/System", !raw.hasPrefix("/System/"), wq_grant(raw) else {
                continue
            }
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

    private static func retryErr(_ paths: [POSIXPath], _ call: () -> Int32) -> Int32 {
        retryWithGrant(paths, ok: { $0 == 0 }, call) == 0 ? 0 : errno
    }

    private static func statPath(_ path: POSIXPath, follow: Bool = false) -> stat? {
        var st = stat()
        let rc = retryWithGrant(
            [path.parent, path],
            ok: { $0 == 0 },
            { follow ? stat(path.rawValue, &st) : lstat(path.rawValue, &st) }
        )
        return rc == 0 ? st : nil
    }

    private static func statAt(_ dirfd: Int32, _ name: String) -> stat? {
        var st = stat()
        return fstatat(dirfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? st : nil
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

    private static func listDir(_ dir: POSIXPath) -> [String]? {
        guard let handle = retryWithGrant([dir], ok: { $0 != nil }, { opendir(dir.rawValue) }) else {
            return nil
        }
        defer { closedir(handle) }
        var names: [String] = []
        while let entry = readdir(handle) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                    String(cString: $0)
                }
            }
            if name != ".", name != "..", !name.isEmpty {
                names.append(name)
            }
        }
        return names
    }

    private static func openDirFD(_ dir: POSIXPath) -> Int32 {
        retryWithGrant(
            [dir],
            ok: { $0 >= 0 },
            { open(dir.rawValue, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        )
    }

    private static func chmodDir(_ dir: POSIXPath, mode: DirectoryMode) -> Int32 {
        let fd = openDirFD(dir)
        guard fd >= 0 else {
            return errno
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            return errno
        }
        guard isType(st, S_IFDIR) else {
            return ENOTDIR
        }
        let nextMode = mode.appliedTo(existingMode: st.st_mode)
        return retryErr([dir.parent, dir]) { fchmod(fd, nextMode) }
    }

    private static func renameExclAt(
        _ dirfd: Int32,
        _ dir: POSIXPath,
        from: String,
        to: String,
        expected: stat
    ) -> Int32 {
        guard let current = statAt(dirfd, from) else {
            return errno
        }
        guard sameEntry(current, expected) else {
            return EAGAIN
        }
        return retryErr([dir]) { renameatx_np(dirfd, from, dirfd, to, UInt32(RENAME_EXCL)) }
    }

    private static func unlinkAt(_ dirfd: Int32, _ dir: POSIXPath, _ name: String, expected: stat?) -> Int32 {
        if let expected {
            guard let current = statAt(dirfd, name) else {
                return errno == ENOENT ? 0 : errno
            }
            guard sameEntry(current, expected) else {
                return EAGAIN
            }
        }
        let err = retryErr([dir]) { unlinkat(dirfd, name, 0) }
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

    private static func isValidBackupName(_ name: String) -> Bool {
        !name.isEmpty
            && !name.contains("/")
            && !name.contains("\0")
            && name != "."
            && name != ".."
    }
}
