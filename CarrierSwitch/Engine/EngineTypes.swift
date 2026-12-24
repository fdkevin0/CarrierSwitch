import Darwin
import Foundation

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

    static func isValidComponent(_ component: String) -> Bool {
        !component.isEmpty
            && !component.contains("/")
            && !component.contains("\0")
            && component != "."
            && component != ".."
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
        guard Self.isValidComponent(component) else {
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
    static func isValidName(_ name: String) -> Bool {
        POSIXPath.isValidComponent(name)
    }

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
    case unverified(POSIXPath, errno: Int32)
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

struct BackupDeleteFailure: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case posix(Int32)
        case notSymlink
    }

    let name: String
    let reason: Reason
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
    case partialDelete(deleted: Int, failures: [BackupDeleteFailure])
}

enum EngineWarning: Equatable, Sendable {
    case unverifiedTarget(errno: Int32)
    case lockDirectoryFailed(errno: Int32)
    case restorePermissionsFailed(errno: Int32)
    case rollbackIncomplete(backupName: String)
    case rollbackLinkChanged
    case backupConfirmationFailed
    case oldBackupRemovalFailed(name: String, errno: Int32)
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
}

struct DirectoryDiagnostics: Equatable, Sendable {
    let directoryOwnerUID: uid_t?
    let directoryFlags: UInt32?
    let appUID: uid_t
    let linkOwnerUID: uid_t?
    let linkFlags: UInt32?
}

struct EngineFailure: Error, Equatable, Sendable {
    let error: EngineError
    let rollback: RollbackState

    init(_ error: EngineError, rollback: RollbackState = .notAttempted) {
        self.error = error
        self.rollback = rollback
    }
}

struct SwitchSuccess: Equatable, Sendable {
    let previousTarget: String
    let target: POSIXPath
    let createdBackupName: String
}

struct RestoreSuccess: Equatable, Sendable {
    let restoredBackupName: String
    let previousTarget: String?
    let target: String
    let savedPreviousAs: String?
}

struct DeleteSuccess: Equatable, Sendable {
    let deletedCount: Int
}

struct EngineOutcome<Value: Equatable & Sendable>: Equatable, Sendable {
    let result: Result<Value, EngineFailure>
    let status: WorkspaceStatus
    let directoryModeBefore: DirectoryMode?
    let warnings: [EngineWarning]

    var value: Value? {
        if case .success(let value) = result {
            return value
        }
        return nil
    }

    var failure: EngineFailure? {
        if case .failure(let failure) = result {
            return failure
        }
        return nil
    }

    var error: EngineError? { failure?.error }
    var isSuccess: Bool { failure == nil }
    var directoryModeAfter: DirectoryMode? { status.directoryMode }
    var lockedAfter: Bool { status.directoryLocked }

    init(
        result: Result<Value, EngineFailure>,
        status: WorkspaceStatus,
        modeBefore: DirectoryMode? = nil,
        warnings: [EngineWarning] = []
    ) {
        self.result = result
        self.status = status
        self.directoryModeBefore = modeBefore
        self.warnings = warnings
    }
}
