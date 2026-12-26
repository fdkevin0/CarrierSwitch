import Darwin
import Foundation

public struct POSIXPath: Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public var description: String { rawValue }

    public init?(_ raw: String) {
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

    public static func constant(_ literal: StaticString) -> POSIXPath {
        let value = "\(literal)"
        guard let parsed = POSIXPath(value) else {
            preconditionFailure("Invalid constant POSIXPath: \(value)")
        }
        return parsed
    }

    public static func isValidComponent(_ component: String) -> Bool {
        !component.isEmpty
            && !component.contains("/")
            && !component.contains("\0")
            && component != "."
            && component != ".."
    }

    public var parent: POSIXPath {
        guard rawValue != "/", let slash = rawValue.lastIndex(of: "/") else {
            return POSIXPath(validated: "/")
        }
        if slash == rawValue.startIndex {
            return POSIXPath(validated: "/")
        }
        return POSIXPath(validated: String(rawValue[..<slash]))
    }

    public var lastComponent: String {
        guard rawValue != "/", let slash = rawValue.lastIndex(of: "/") else {
            return "/"
        }
        return String(rawValue[rawValue.index(after: slash)...])
    }

    public func appending(_ component: String) -> POSIXPath? {
        guard Self.isValidComponent(component) else {
            return nil
        }
        let joined = rawValue == "/" ? "/\(component)" : "\(rawValue)/\(component)"
        return POSIXPath(validated: joined)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = POSIXPath(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid POSIX path: \(raw)")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum CarrierPaths {
    public static let bundleLinks = POSIXPath.constant("/private/var/mobile/Library/Carrier Bundles/BundleLinks")
    public static let carrier1 = "Carrier1Bundle.bundle"
    public static let carrier2 = "Carrier2Bundle.bundle"
}

public struct DirectoryMode: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public static let writable = DirectoryMode(rawValue: 0o755)
    public static let locked = DirectoryMode(rawValue: 0o555)

    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue & 0o7777
    }

    public init(posixMode: mode_t) {
        self.rawValue = UInt32(posixMode) & 0o7777
    }

    public var permissionBits: DirectoryMode {
        DirectoryMode(rawValue: rawValue & 0o777)
    }

    public var isLocked: Bool {
        (rawValue & 0o222) == 0
    }

    public var unlocked: DirectoryMode {
        DirectoryMode(rawValue: permissionBits.rawValue | UInt32(S_IWUSR))
    }

    public var sanitizedRestoreTarget: DirectoryMode {
        let bits = permissionBits
        return bits.rawValue == 0 ? .writable : bits
    }

    public var octalString: String {
        String(format: "%04o", rawValue)
    }

    public var description: String { octalString }

    public func appliedTo(existingMode: mode_t) -> mode_t {
        mode_t((UInt32(existingMode) & 0o7000) | (rawValue & 0o777))
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(UInt32.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum CarrierSlot: Int, CaseIterable, Identifiable, Codable, Sendable {
    case one = 1
    case two = 2

    public var id: Int { rawValue }

    public var other: CarrierSlot {
        self == .one ? .two : .one
    }

    public var linkName: String {
        self == .one ? CarrierPaths.carrier1 : CarrierPaths.carrier2
    }
}

public enum BackupNaming {
    public static func isValidName(_ name: String) -> Bool {
        POSIXPath.isValidComponent(name)
    }

    public static func makeSwitchBackupName(for slot: CarrierSlot, date: Date = Date()) -> String {
        let stamp = formatTimestamp(date)
        let suffix = UUID().uuidString.prefix(6)
        return "\(slot.linkName).carrierswitch-\(stamp)-\(suffix).bak"
    }

    public static func makeReplacedBackupName(for slot: CarrierSlot, date: Date = Date()) -> String {
        let stamp = formatTimestamp(date)
        let suffix = UUID().uuidString.prefix(6)
        return "\(slot.linkName).carrierswitch.replaced-\(stamp)-\(suffix)"
    }

    public static func kind(of name: String, for slot: CarrierSlot) -> BackupItem.Kind {
        let link = slot.linkName
        let isSwitchBackup = name.hasPrefix("\(link).carrierswitch-") && name.hasSuffix(".bak")
        let isReplacedBackup = name.hasPrefix("\(link).carrierswitch.replaced-")
        return (isSwitchBackup || isReplacedBackup) ? .automatic : .manual
    }

    public static func isAutomatic(_ name: String, for slot: CarrierSlot) -> Bool {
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

public enum TargetResolution: Equatable, Sendable {
    case directory
    case otherFile
    case unreadable
}

public enum LinkState: Equatable, Sendable {
    case missing
    case symbolicLink(target: String, resolution: TargetResolution)
    case directory
    case regularFile
    case other

    public var target: String? {
        if case .symbolicLink(let target, _) = self {
            return target
        }
        return nil
    }

    public var isSymbolicLink: Bool {
        if case .symbolicLink = self {
            return true
        }
        return false
    }

    public var targetExists: Bool {
        if case .symbolicLink(_, let resolution) = self {
            return resolution != .unreadable
        }
        return false
    }

    public var targetIsDirectory: Bool {
        if case .symbolicLink(_, .directory) = self {
            return true
        }
        return false
    }
}

public enum ResolvedTarget: Equatable, Sendable {
    case verified(POSIXPath)
    case unverified(POSIXPath, errno: Int32)
    case missing

    public var path: POSIXPath? {
        switch self {
        case .verified(let path), .unverified(let path, _):
            return path
        case .missing:
            return nil
        }
    }
}

public struct BackupDeleteFailure: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        case posix(Int32)
        case notSymlink
    }

    public let name: String
    public let reason: Reason
}

public enum EngineError: Error, Equatable, Sendable {
    public enum IOFailure: Equatable, Sendable {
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

public enum EngineWarning: Equatable, Sendable {
    case unverifiedTarget(errno: Int32)
    case lockDirectoryFailed(errno: Int32)
    case restorePermissionsFailed(errno: Int32)
    case rollbackIncomplete(backupName: String)
    case rollbackLinkChanged
    case backupConfirmationFailed
    case oldBackupRemovalFailed(name: String, errno: Int32)
}

public enum RollbackState: Equatable, Sendable {
    case notAttempted
    case succeeded
    case failed
}

public struct BackupItem: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case automatic
        case manual
    }

    public var id: String { name }
    public let name: String
    public let target: String
    public let kind: Kind
    public let savedAt: Date

    public var isAutomatic: Bool { kind == .automatic }
}

public enum DirectoryAccess: Equatable, Sendable {
    case ready(mode: DirectoryMode)
    case unavailable(exists: Bool, mode: DirectoryMode?, error: EngineError)
}

public struct WorkspaceStatus: Equatable, Sendable {
    public let directory: POSIXPath
    public let slot: CarrierSlot
    public let access: DirectoryAccess
    public let linkState: LinkState
    public let backups: [BackupItem]

    public var directoryExists: Bool {
        switch access {
        case .ready:
            return true
        case .unavailable(let exists, _, _):
            return exists
        }
    }

    public var accessReady: Bool {
        if case .ready = access {
            return true
        }
        return false
    }

    public var accessError: EngineError? {
        if case .unavailable(_, _, let error) = access {
            return error
        }
        return nil
    }

    public var directoryMode: DirectoryMode? {
        switch access {
        case .ready(let mode):
            return mode
        case .unavailable(_, let mode, _):
            return mode
        }
    }

    public var directoryLocked: Bool {
        accessReady && (directoryMode?.isLocked ?? false)
    }

    public var directoryModeString: String {
        directoryMode?.octalString ?? "—"
    }

    public var linkTarget: String? {
        linkState.target
    }

    public var isLinkHealthy: Bool {
        accessReady && linkState.isSymbolicLink
    }

    public static func unavailable(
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

public struct DirectoryDiagnostics: Equatable, Sendable {
    public let directoryOwnerUID: uid_t?
    public let directoryFlags: UInt32?
    public let appUID: uid_t
    public let linkOwnerUID: uid_t?
    public let linkFlags: UInt32?
}

public struct EngineFailure: Error, Equatable, Sendable {
    public let error: EngineError
    public let rollback: RollbackState

    public init(_ error: EngineError, rollback: RollbackState = .notAttempted) {
        self.error = error
        self.rollback = rollback
    }
}

public struct SwitchSuccess: Equatable, Sendable {
    public let previousTarget: String
    public let target: POSIXPath
    public let createdBackupName: String
}

public struct RestoreSuccess: Equatable, Sendable {
    public let restoredBackupName: String
    public let previousTarget: String?
    public let target: String
    public let savedPreviousAs: String?
}

public struct DeleteSuccess: Equatable, Sendable {
    public let deletedCount: Int
}

public struct EngineOutcome<Value: Equatable & Sendable>: Equatable, Sendable {
    public let result: Result<Value, EngineFailure>
    public let status: WorkspaceStatus
    public let directoryModeBefore: DirectoryMode?
    public let warnings: [EngineWarning]

    public var value: Value? {
        if case .success(let value) = result {
            return value
        }
        return nil
    }

    public var failure: EngineFailure? {
        if case .failure(let failure) = result {
            return failure
        }
        return nil
    }

    public var error: EngineError? { failure?.error }
    public var isSuccess: Bool { failure == nil }
    public var directoryModeAfter: DirectoryMode? { status.directoryMode }
    public var lockedAfter: Bool { status.directoryLocked }

    public init(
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
