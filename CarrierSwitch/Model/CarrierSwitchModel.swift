#if os(iOS)
import CoreTelephony
#endif
import Darwin
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum CarrierTarget: String, CaseIterable, Identifiable {
    case cmcc, cmhk, ctm, nonPublic

    struct Spec {
        let paths: [String]
        let title, fullName, shortName, code, subtitle: String
    }

    var id: String { rawValue }

    var spec: Spec {
        switch self {
        case .cmcc:
            return Spec(paths: [CarrierPaths.cmcc, CarrierPaths.cmccNamed],
                        title: String(localized: "China Mobile"),
                        fullName: String(localized: "China Mobile"),
                        shortName: "CMCC",
                        code: "46000",
                        subtitle: String(localized: "Mainland China"))
        case .cmhk:
            return Spec(paths: [CarrierPaths.cmhk, CarrierPaths.cmhkNamed],
                        title: "CMHK",
                        fullName: "CMHK",
                        shortName: "CMHK",
                        code: "45412",
                        subtitle: String(localized: "China Mobile Hong Kong"))
        case .ctm:
            return Spec(paths: [CarrierPaths.ctm, CarrierPaths.ctmNamed],
                        title: "CTM",
                        fullName: "CTM",
                        shortName: "CTM",
                        code: "45501",
                        subtitle: String(localized: "Macau"))
        case .nonPublic:
            return Spec(paths: [CarrierPaths.nonPublic],
                        title: "NonPublic",
                        fullName: "NonPublicNetwork",
                        shortName: "NonPublic",
                        code: String(localized: "Generic"),
                        subtitle: String(localized: "Recommended for Qualcomm modems"))
        }
    }

    static func from(path: String?) -> CarrierTarget? {
        guard var value = path, !value.isEmpty else { return nil }
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        switch (value as NSString).lastPathComponent {
        case "46000", "CMCC_cn.bundle": return .cmcc
        case "45412", "CMCC_hk.bundle": return .cmhk
        case "45501", "CTM_mo.bundle": return .ctm
        case "NonPublicNetwork.bundle": return .nonPublic
        default: return nil
        }
    }
}

enum CarrierSlot: Int, CaseIterable, Identifiable {
    case one = 1, two = 2
    var id: Int { rawValue }
    var title: String { String(localized: "SIM \(rawValue)") }
    var other: CarrierSlot { self == .one ? .two : .one }
    var linkName: String { self == .one ? CarrierPaths.carrier1 : CarrierPaths.carrier2 }
}

struct CarrierDescriptor: Equatable {
    let shortName, fullName, code: String
    let isKnown: Bool

    static var unknown: CarrierDescriptor {
        CarrierDescriptor(shortName: String(localized: "Unknown"),
                          fullName: String(localized: "Unknown"),
                          code: String(localized: "Not Detected"),
                          isKnown: false)
    }

    static func from(target: CarrierTarget) -> CarrierDescriptor {
        let s = target.spec
        return CarrierDescriptor(shortName: s.shortName, fullName: s.fullName, code: s.code, isKnown: true)
    }

    static func describe(_ path: String?) -> CarrierDescriptor {
        guard var value = path, !value.isEmpty else { return .unknown }
        if let target = CarrierTarget.from(path: value) { return from(target: target) }
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        let display = (value as NSString).lastPathComponent
        guard !display.isEmpty else { return .unknown }
        return CarrierDescriptor(shortName: display,
                                 fullName: display,
                                 code: String(localized: "Custom Path"),
                                 isKnown: true)
    }

    var summary: String {
        isKnown ? "\(fullName) (\(code))" : fullName
    }
}

struct BackupRecord: Codable, Equatable {
    let name, target: String
    let originalDirectoryMode: UInt32
    let createdAt: Date
    let slot: Int
}

struct ModelAlert: Identifiable, Equatable {
    let id = UUID()
    let title, message: String

    static func == (lhs: ModelAlert, rhs: ModelAlert) -> Bool {
        lhs.title == rhs.title && lhs.message == rhs.message
    }
}

struct OperationSummary: Identifiable {
    enum Kind { case switched, restored }
    let id = UUID()
    let kind: Kind
    let slot: CarrierSlot
    let result: OperationResult
    let warnings: [String]

    var before: String { CarrierDescriptor.describe(result.previousTarget).summary }
    var after: String { CarrierDescriptor.describe(result.resultingTarget).summary }
    var title: String {
        kind == .switched ? String(localized: "Switched") : String(localized: "Restored")
    }
    var message: String {
        let targetName = CarrierDescriptor.describe(result.resultingTarget).fullName
        if kind == .switched {
            return String(localized: "\(slot.title) (\(slot.linkName)) now points to \(targetName). Restart iPhone to apply.")
        }
        return String(localized: "\(slot.title) (\(slot.linkName)) has been restored to \(targetName). Restart iPhone to apply.")
    }
    var directoryModeAfter: String { String(format: "%04o", result.directoryModeAfter) }
}

struct DiagnosticRow: Identifiable {
    let id: String
    let title, value: String
    var tint: Color? = nil
    var monospaced = false

    init(_ title: String, value: String, tint: Color? = nil, monospaced: Bool = false) {
        self.id = title
        self.title = title
        self.value = value
        self.tint = tint
        self.monospaced = monospaced
    }
}

struct DataSlotDetection: Sendable {
    let slot: Int
    let source: String
    let detail: String

    static func system() -> DataSlotDetection {
        #if os(iOS)
        let raw = CSDetectActiveDataSlot()
        return DataSlotDetection(slot: raw.slot, source: raw.source, detail: raw.detail)
        #else
        return DataSlotDetection(slot: 0, source: "host", detail: "")
        #endif
    }
}

private actor CarrierEngineActor {
    let directory: String
    let targetRoots: [CarrierTarget: [String]]?
    let detectSlot: @Sendable () -> DataSlotDetection

    init(directory: String,
         targetRoots: [CarrierTarget: [String]]? = nil,
         detectSlot: @escaping @Sendable () -> DataSlotDetection) {
        self.directory = directory
        self.targetRoots = targetRoots
        self.detectSlot = detectSlot
    }

    func inspectAll() -> ([Int: WorkspaceStatus], DataSlotDetection) {
        ([1: CarrierEngine.inspect(directoryPath: directory, linkName: CarrierPaths.carrier1),
          2: CarrierEngine.inspect(directoryPath: directory, linkName: CarrierPaths.carrier2)],
         detectSlot())
    }

    func runMutation(slot: CarrierSlot, _ op: @Sendable (String, [CarrierTarget: [String]]?) -> OperationResult) -> (OperationResult, WorkspaceStatus) {
        let result = op(directory, targetRoots)
        let other = CarrierEngine.inspect(directoryPath: directory, linkName: slot.other.linkName)
        return (result, other)
    }

    func statLines(linkName: String) -> [String] {
        var lines: [String] = []
        if let attrs = try? FileManager.default.attributesOfItem(atPath: directory),
           let uid = attrs[.ownerAccountID] as? NSNumber {
            lines.append("directoryOwner: uid=\(uid), appUid=\(getuid())")
        } else {
            lines.append("directoryOwner: unreadable, appUid=\(getuid())")
        }
        var st = stat()
        if lstat(directory, &st) == 0 { lines.append("directoryFlags: \(st.st_flags)") }
        let linkPath = (directory as NSString).appendingPathComponent(linkName)
        if lstat(linkPath, &st) == 0 { lines.append("linkOwner: uid=\(st.st_uid), flags=\(st.st_flags)") }
        return lines
    }
}

enum CSDateFormatters {
    static let backupName: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"; return f
    }()
}

@MainActor
final class CarrierSwitchModel: ObservableObject {
    @Published private(set) var status: WorkspaceStatus?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isWorking = false
    @Published private(set) var backupRecords: [BackupRecord] = []
    @Published private(set) var selectedSlot: CarrierSlot = .one
    @Published private(set) var autoDetectedSlot: CarrierSlot?
    @Published private(set) var autoDetectionMessage = String(localized: "Detecting active data SIM…")
    @Published private(set) var autoDetectionDetail = ""
    @Published var selectedTarget: CarrierTarget = .nonPublic
    @Published var lockAfterSwitch = true
    @Published var alert: ModelAlert?
    @Published var operationSummary: OperationSummary?
    @Published var showFolderPicker = false

    private let engine: CarrierEngineActor
    private let defaults: UserDefaults
    private let persistPreferences: Bool
    private let deviceDescriptionProvider: () -> String
    private let dataServiceIdentifierProvider: () -> String?
    private var didStart = false
    private var statusBySlot: [Int: WorkspaceStatus] = [:]
    private var slotWasManuallySelected = false

    private enum Key {
        static let backups = "carrierswitch.backupRecords.v2"
        static let target = "carrierswitch.selectedTarget.v1"
        static let slot = "carrierswitch.selectedSlot.v1"
        static let lock = "carrierswitch.lockAfterSwitch.v1"
    }

    init(directory: String? = nil,
         targetRoots: [CarrierTarget: [String]]? = nil,
         defaults: UserDefaults = .standard,
         persistPreferences: Bool = true,
         initialSlot: CarrierSlot? = nil,
         initialBackupRecords: [BackupRecord]? = nil,
         detectDataSlot: (@Sendable () -> DataSlotDetection)? = nil,
         deviceDescription: (() -> String)? = nil,
         dataServiceIdentifier: (() -> String?)? = nil) {
        self.defaults = defaults
        self.deviceDescriptionProvider = deviceDescription ?? Self.defaultDeviceDescription
        self.dataServiceIdentifierProvider = dataServiceIdentifier ?? Self.defaultDataServiceIdentifier

        #if DEBUG
        if directory == nil, let fixture = TestWorkspaceFixture.prepare(arguments: ProcessInfo.processInfo.arguments) {
            self.engine = CarrierEngineActor(directory: fixture.bundleLinksPath,
                                             targetRoots: fixture.targetRoots,
                                             detectSlot: fixture.detectSlot)
            self.persistPreferences = false
            self.selectedSlot = fixture.initialSlot
            self.backupRecords = fixture.backupRecords
            return
        }
        #endif

        self.engine = CarrierEngineActor(directory: directory ?? CarrierPaths.bundleLinks,
                                         targetRoots: targetRoots,
                                         detectSlot: detectDataSlot ?? { DataSlotDetection.system() })
        self.persistPreferences = persistPreferences

        if persistPreferences {
            if let raw = defaults.string(forKey: Key.target), let t = CarrierTarget(rawValue: raw) { selectedTarget = t }
            if let s = CarrierSlot(rawValue: defaults.integer(forKey: Key.slot)) { selectedSlot = s }
            if defaults.object(forKey: Key.lock) != nil { lockAfterSwitch = defaults.bool(forKey: Key.lock) }
            if let data = defaults.data(forKey: Key.backups), let recs = try? JSONDecoder().decode([BackupRecord].self, from: data) {
                backupRecords = recs
            }
        }
        if let initialSlot { selectedSlot = initialSlot }
        if let initialBackupRecords { backupRecords = initialBackupRecords }
    }

    private static func defaultDeviceDescription() -> String {
        #if canImport(UIKit)
        return "iOS \(UIDevice.current.systemVersion) (\(UIDevice.current.model))"
        #else
        return "macOS"
        #endif
    }

    private static func defaultDataServiceIdentifier() -> String? {
        #if os(iOS)
        return CTTelephonyNetworkInfo().dataServiceIdentifier
        #else
        return nil
        #endif
    }

    // MARK: - Derived State

    var currentDescriptor: CarrierDescriptor { CarrierDescriptor.describe(status?.linkTarget) }
    var selectedDescriptor: CarrierDescriptor { CarrierDescriptor.from(target: selectedTarget) }
    func descriptor(for slot: CarrierSlot) -> CarrierDescriptor { CarrierDescriptor.describe(statusBySlot[slot.rawValue]?.linkTarget) }
    var isCurrentTargetSelected: Bool { CarrierTarget.from(path: status?.linkTarget) == selectedTarget }
    var isDirectoryLocked: Bool { status?.directoryLocked ?? false }
    var backups: [BackupItem] { status?.backups ?? [] }
    var backupRecord: BackupRecord? { backupRecords.first { $0.slot == selectedSlot.rawValue } }
    var activeBackup: BackupItem? { backupRecord.flatMap { rec in backups.first { $0.name == rec.name } } }

    var canSwitch: Bool {
        guard let status else { return false }
        return status.accessReady && status.linkKind == .symbolicLink &&
            !isCurrentTargetSelected && !isWorking && !isRefreshing && !status.directoryLocked
    }

    var oldAutomaticBackups: [BackupItem] {
        let auto = backups.filter(\.automatic)
        guard let newest = auto.first(where: { $0.name == backupRecord?.name }) ?? auto.first else { return [] }
        return auto.filter { $0.name != newest.name }
    }

    var switchButtonTitle: String {
        if isWorking { return String(localized: "Switching…") }
        if let status, !status.accessReady { return String(localized: "Access Required") }
        if isCurrentTargetSelected { return String(localized: "Already Active") }
        if isDirectoryLocked { return String(localized: "Unlock Directory First") }
        return String(localized: "Switch to \(selectedTarget.spec.shortName)")
    }

    var accessBannerTitle: String {
        guard let status else { return String(localized: "Checking…") }
        return status.directoryExists ? String(localized: "File Access Required") : String(localized: "BundleLinks Not Found")
    }

    var accessBannerMessage: String {
        guard let status else { return String(localized: "Checking…") }
        return status.directoryExists
            ? String(localized: "Choose any folder under On My iPhone as a temporary transfer folder for hotd0g. Existing files are not modified.")
            : String(localized: "Make sure a SIM card is inserted and Carrier Bundles have been initialized.")
    }

    var statusAccessErrorText: String? { status?.accessError.map { formatError($0, slot: selectedSlot) } }

    var switchConfirmationMessage: String {
        var lines = [
            String(localized: "Change \(selectedSlot.title) (\(selectedSlot.linkName)) from \(currentDescriptor.summary) to \(selectedDescriptor.summary)."),
            String(localized: "The current symlink will be saved as a backup."),
        ]
        if lockAfterSwitch {
            lines.append(String(localized: "BundleLinks will be locked to 0555 after switching."))
        }
        lines.append(String(localized: "Restart iPhone for changes to take effect."))
        return lines.joined(separator: "\n\n")
    }

    var diagnosticRows: [DiagnosticRow] {
        var rows: [DiagnosticRow] = []
        if let status {
            rows.append(DiagnosticRow(String(localized: "File Access"),
                                      value: status.accessReady ? String(localized: "Ready") : String(localized: "Unavailable"),
                                      tint: status.accessReady ? .green : .orange))
            rows.append(DiagnosticRow(String(localized: "Selected Slot"), value: "\(selectedSlot.title) · \(selectedSlot.linkName)"))
            rows.append(DiagnosticRow(String(localized: "Data SIM"), value: autoDetectionMessage))
            if !autoDetectionDetail.isEmpty {
                rows.append(DiagnosticRow(String(localized: "Detection Source"), value: autoDetectionDetail, monospaced: true))
            }
            let permText = status.directoryLocked
                ? String(localized: "Locked (\(status.directoryModeString))")
                : String(localized: "Writable (\(status.directoryModeString))")
            rows.append(DiagnosticRow(String(localized: "Permissions"), value: permText, tint: status.directoryLocked ? .orange : nil))
            rows.append(DiagnosticRow(String(localized: "Link Kind"), value: Self.linkKindText(status.linkKind)))
            rows.append(DiagnosticRow(String(localized: "Target"), value: currentDescriptor.summary))
            let targetReadable: String
            if status.linkTargetExists {
                targetReadable = status.linkTargetIsDirectory
                    ? String(localized: "Readable (Directory)")
                    : String(localized: "Readable")
            } else {
                targetReadable = String(localized: "Unverifiable in Sandbox")
            }
            rows.append(DiagnosticRow(String(localized: "Target Readable"), value: targetReadable))
            rows.append(DiagnosticRow(String(localized: "Backups"), value: "\(status.backups.count)"))
            rows.append(DiagnosticRow("worse_query",
                                      value: status.worseQueryAvailable ? String(localized: "Available") : String(localized: "Unavailable"),
                                      tint: status.worseQueryAvailable ? .green : .secondary))
            rows.append(DiagnosticRow("App Group", value: status.appGroupIdentifier ?? String(localized: "None"), monospaced: true))
            rows.append(DiagnosticRow("hotd0g", value: status.hotdogStatus, monospaced: true))
            rows.append(DiagnosticRow(String(localized: "hotd0g Marker"),
                                      value: Self.carrierStateText(status.hotdogCarrierState),
                                      tint: status.accessReady ? .green : .orange))
        }
        rows.append(DiagnosticRow("BundleLinks", value: status?.directoryPath ?? CarrierPaths.bundleLinks, monospaced: true))
        rows.append(DiagnosticRow(String(localized: "System"), value: deviceDescriptionProvider()))
        return rows
    }

    // MARK: - Lifecycle, Refresh & Telephony

    func start() {
        guard !didStart else { return }
        didStart = true
        refresh()
    }

    func refresh() {
        guard !isRefreshing, !isWorking else { return }
        Task { await refreshNow() }
    }

    func refreshNow() async {
        guard !isRefreshing, !isWorking else { return }
        isRefreshing = true
        let (statuses, detection) = await engine.inspectAll()
        isRefreshing = false
        adopt(statuses)
        applyTelephonyDetection(detection)
    }

    private func adopt(_ statuses: [Int: WorkspaceStatus]) {
        statusBySlot = statuses
        status = statuses[selectedSlot.rawValue] ?? statuses[1] ?? statuses[2]
        let survivors = backupRecords.filter { rec in
            guard let s = statuses[rec.slot], s.accessReady else { return true }
            return s.backups.contains { $0.name == rec.name }
        }
        if survivors.count != backupRecords.count {
            backupRecords = survivors
            saveBackupRecords()
        }
    }

    private func applyTelephonyDetection(_ detection: DataSlotDetection) {
        autoDetectionDetail = detection.detail.isEmpty ? detection.source : "\(detection.source): \(detection.detail)"
        if status?.accessReady == true, let slot = CarrierSlot(rawValue: detection.slot) {
            autoDetectedSlot = slot
            autoDetectionMessage = String(localized: "Active data SIM: \(slot.title) (\(descriptor(for: slot).shortName))")
            applyAutoSelectedSlotIfNeeded()
            return
        }
        autoDetectedSlot = nil
        autoDetectionMessage = String(localized: "Could not detect active data SIM. Select a slot manually.")
    }

    private func applyAutoSelectedSlotIfNeeded() {
        guard !slotWasManuallySelected, !isWorking, let detected = autoDetectedSlot, detected != selectedSlot else { return }
        setSelectedSlot(detected)
    }

    // MARK: - User Actions

    private func setSelectedSlot(_ slot: CarrierSlot) {
        selectedSlot = slot
        status = statusBySlot[slot.rawValue]
        if persistPreferences { defaults.set(slot.rawValue, forKey: Key.slot) }
    }

    func selectSlot(_ slot: CarrierSlot) {
        guard !isWorking else { return }
        slotWasManuallySelected = true
        if slot != selectedSlot { setSelectedSlot(slot) }
    }

    func selectTarget(_ target: CarrierTarget) {
        selectedTarget = target
        if persistPreferences { defaults.set(target.rawValue, forKey: Key.target) }
    }

    func setLockAfterSwitch(_ value: Bool) {
        lockAfterSwitch = value
        if persistPreferences { defaults.set(value, forKey: Key.lock) }
    }

    private func performWrite(
        slot: CarrierSlot,
        op: @escaping @Sendable (String, [CarrierTarget: [String]]?) -> OperationResult
    ) async -> OperationResult {
        isWorking = true
        let (result, other) = await engine.runMutation(slot: slot, op)
        isWorking = false
        var next = statusBySlot
        next[slot.rawValue] = result.status
        next[slot.other.rawValue] = other
        adopt(next)
        return result
    }

    func setBundleLinksLocked(_ locked: Bool) {
        Task { await setBundleLinksLockedNow(locked) }
    }

    func setBundleLinksLockedNow(_ locked: Bool) async {
        guard !isWorking, !isRefreshing, status?.accessReady == true, isDirectoryLocked != locked else { return }
        let slot = selectedSlot
        let result = await performWrite(slot: slot) { dir, _ in
            CarrierEngine.setBundleLinksLocked(directoryPath: dir, locked: locked, linkName: slot.linkName)
        }
        if !result.ok {
            alert = ModelAlert(title: locked ? String(localized: "Lock Failed") : String(localized: "Unlock Failed"),
                               message: formatFailure(result, slot: slot))
        }
    }

    func performSwitch() {
        Task { await performSwitchNow() }
    }

    func performSwitchNow() async {
        guard canSwitch else { return }
        let slot = selectedSlot, target = selectedTarget, lock = lockAfterSwitch
        let backup = "\(slot.linkName).carrierswitch-\(CSDateFormatters.backupName.string(from: Date()))-\(UUID().uuidString.prefix(6)).bak"
        let result = await performWrite(slot: slot) { dir, roots in
            CarrierEngine.switchLink(directoryPath: dir, linkName: slot.linkName,
                                     targets: roots?[target] ?? target.spec.paths,
                                     backupName: backup, lockDirectory: lock)
        }
        if result.ok {
            if let name = result.backupName, let prev = result.previousTarget {
                replaceBackupRecord(BackupRecord(name: name, target: prev, originalDirectoryMode: result.directoryModeBefore,
                                                 createdAt: Date(), slot: slot.rawValue))
            }
            operationSummary = OperationSummary(kind: .switched, slot: slot, result: result, warnings: result.warnings.map(formatWarning))
        } else {
            alert = ModelAlert(title: String(localized: "Switch Failed"), message: formatFailure(result, slot: slot))
        }
    }

    func restoreBackup(named name: String) {
        Task { await restoreBackupNow(named: name) }
    }

    func restoreBackupNow(named name: String) async {
        guard !isWorking, !isRefreshing, backups.contains(where: { $0.name == name }) else { return }
        let slot = selectedSlot
        let mode: UInt32 = backupRecord?.name == name ? (backupRecord?.originalDirectoryMode ?? 0o755) : 0o755
        let result = await performWrite(slot: slot) { dir, _ in
            CarrierEngine.restoreBackup(directoryPath: dir, linkName: slot.linkName, backupName: name, restoreDirectoryMode: mode)
        }
        if result.ok {
            if let saved = result.savedCurrentAs, let prev = result.previousTarget {
                replaceBackupRecord(BackupRecord(name: saved, target: prev, originalDirectoryMode: result.directoryModeAfter,
                                                 createdAt: Date(), slot: slot.rawValue))
            }
            operationSummary = OperationSummary(kind: .restored, slot: slot, result: result, warnings: result.warnings.map(formatWarning))
        } else {
            alert = ModelAlert(title: String(localized: "Restore Failed"), message: formatFailure(result, slot: slot))
        }
    }

    func deleteBackups(named names: [String]) async -> ModelAlert? {
        guard !names.isEmpty, !isWorking, !isRefreshing else { return nil }
        let slot = selectedSlot
        let result = await performWrite(slot: slot) { dir, _ in
            CarrierEngine.deleteBackups(directoryPath: dir, linkName: slot.linkName, backupNames: names)
        }
        if !result.ok { return ModelAlert(title: String(localized: "Delete Failed"), message: formatFailure(result, slot: slot)) }
        let warnings = result.warnings.map(formatWarning)
        return warnings.isEmpty ? nil : ModelAlert(title: String(localized: "Deleted With Warnings"), message: warnings.joined(separator: "\n"))
    }

    func setCarrierFolder(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        let accepted = wq_hotdog_set_carrier_url(url)
        if accessed { url.stopAccessingSecurityScopedResource() }
        if accepted {
            wq_hotdog_reset()
            refresh()
        } else {
            alert = ModelAlert(title: String(localized: "Invalid Folder"),
                               message: String(localized: "Choose a regular folder under On My iPhone rather than a system directory."))
        }
    }

    func loadDiagnosticsText() async -> String {
        var lines = ["CarrierSwitch Diagnostics"]
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
            lines.append("App \(v) (\(b))")
        }
        lines.append("")
        lines += diagnosticRows.map { "\($0.title): \($0.value)" }
        lines.append("dataServiceIdentifier: \(dataServiceIdentifierProvider() ?? "—")")
        lines.append("linkTarget: \(status?.linkTarget ?? "—")")
        if let err = statusAccessErrorText { lines.append("accessError: \(err)") }
        lines += await engine.statLines(linkName: selectedSlot.linkName)
        lines += ["", "— Access log (tail) —"]
        let log = wq_log_text()
        lines.append(log.isEmpty ? "(empty)" : String(log.suffix(12000)))
        return lines.joined(separator: "\n")
    }

    // MARK: - Persistence & Formatting

    private func replaceBackupRecord(_ record: BackupRecord) {
        backupRecords.removeAll { $0.slot == record.slot }
        backupRecords.append(record)
        saveBackupRecords()
    }

    private func saveBackupRecords() {
        guard persistPreferences, let data = try? JSONEncoder().encode(backupRecords) else { return }
        defaults.set(data, forKey: Key.backups)
    }

    private func formatError(_ error: EngineError, slot: CarrierSlot) -> String {
        func detail(_ s: String) -> String { s.isEmpty ? "" : " (\(s))" }
        switch error {
        case .invalidPath(let d): return String(localized: "Invalid target or directory path") + detail(d)
        case .invalidLinkName: return String(localized: "Unsupported slot link name")
        case .invalidBackupName: return String(localized: "Invalid backup filename")
        case .directoryMissing: return String(localized: "BundleLinks directory not found")
        case .directoryNotFolder: return String(localized: "BundleLinks path is not a directory")
        case .accessDenied(let d): return String(localized: "Permission denied for BundleLinks") + detail(d)
        case .linkMissing: return String(localized: "\(slot.linkName) not found. No changes were made.")
        case .linkNotSymlink: return String(localized: "\(slot.linkName) is not a symbolic link. No changes were made.")
        case .backupExists(let d): return String(localized: "Backup file already exists") + detail(d)
        case .backupNotFound: return String(localized: "Backup not found or is no longer a valid symbolic link")
        case .targetMissing(let d): return String(localized: "Target carrier bundle not found") + detail(d)
        case .unlockFailed(let d): return String(localized: "Could not temporarily unlock BundleLinks") + detail(d)
        case .backupRenameFailed(let d): return String(localized: "Could not back up the current symbolic link") + detail(d)
        case .symlinkCreateFailed(let d): return String(localized: "Could not create the new symbolic link") + detail(d)
        case .linkActivateFailed(let d): return String(localized: "Could not activate the new symbolic link") + detail(d)
        case .verifyMismatch: return String(localized: "Verification failed after writing; rollback was attempted")
        case .restoreFailed(let d): return String(localized: "Could not restore the selected backup") + detail(d)
        case .deleteFailed(let del, let tot): return String(localized: "Deleted \(del) backup(s); \(tot - del) failed")
        case .chmodFailed(let d): return String(localized: "Could not update BundleLinks permissions") + detail(d)
        }
    }

    private func formatWarning(_ warning: EngineWarning) -> String {
        switch warning {
        case .unverifiedTarget(let d): return String(localized: "Target could not be pre-verified (\(d)); symlink was written in order.")
        case .pruneSkipped: return String(localized: "Could not confirm the newest backup; older automatic backups were kept.")
        case .pruneItemFailed(let n, let r): return String(localized: "Could not remove old backup \(n) (\(r)).")
        case .lockFailed(let d): return String(localized: "Operation succeeded, but locking BundleLinks failed (\(d)).")
        case .modeRestoreFailed(let d): return String(localized: "Could not restore directory permissions (\(d)).")
        case .rollbackLinkChanged: return String(localized: "The symlink changed during rollback and was left untouched. Check backups.")
        case .rollbackFailed(let d): return String(localized: "Rollback did not complete (\(d)).")
        case .deleteItemFailed(let n, let r): return String(localized: "Could not delete backup \(n) (\(r)).")
        }
    }

    private func formatFailure(_ result: OperationResult, slot: CarrierSlot) -> String {
        var parts = [result.error.map { formatError($0, slot: slot) } ?? String(localized: "Operation failed")]
        if result.rollbackAttempted {
            parts.append(result.rollbackSucceeded
                ? String(localized: "Changes were rolled back automatically.")
                : String(localized: "Automatic rollback did not complete. Verify the current symlink."))
        }
        let warnings = result.warnings.map(formatWarning)
        if !warnings.isEmpty { parts.append(warnings.joined(separator: "\n")) }
        if case .unlockFailed = result.error {
            parts.append(String(localized: "BundleLinks is currently read-only. Restore permissions to 0755 in a file manager and disable Lock After Switch before retrying."))
        }
        return parts.joined(separator: "\n\n")
    }

    static func linkKindText(_ kind: LinkKind) -> String {
        switch kind {
        case .missing: return String(localized: "Missing")
        case .symbolicLink: return String(localized: "Symbolic Link")
        case .directory: return String(localized: "Directory")
        case .regularFile: return String(localized: "Regular File")
        case .other: return String(localized: "Other")
        }
    }

    static func carrierStateText(_ state: Int) -> String {
        switch state {
        case 0: return String(localized: "Not Configured")
        case 1: return String(localized: "Unverified")
        case 2: return String(localized: "Ready")
        default: return String(localized: "Unknown")
        }
    }
}

#if DEBUG
private struct TestWorkspaceFixture {
    let bundleLinksPath: String
    let targetRoots: [CarrierTarget: [String]]
    let initialSlot: CarrierSlot
    let backupRecords: [BackupRecord]
    let detectSlot: @Sendable () -> DataSlotDetection

    static func prepare(arguments: [String]) -> TestWorkspaceFixture? {
        let needsAccess = arguments.contains("--test-needs-access")
        guard needsAccess || arguments.contains("--test-ready") else { return nil }

        let fm = FileManager.default
        let root = (NSTemporaryDirectory() as NSString).appendingPathComponent("CarrierSwitchUITest-\(UUID().uuidString)")
        let bundles = (root as NSString).appendingPathComponent("Bundles")
        let links = (root as NSString).appendingPathComponent("BundleLinks")
        let dir: (String) -> String = { (bundles as NSString).appendingPathComponent($0) }
        let cmcc = dir("CMCC_cn.bundle"), cmhk = dir("CMCC_hk.bundle"), ctm = dir("CTM_mo.bundle"), nonPublic = dir("NonPublicNetwork.bundle")
        for d in [links, cmcc, cmhk, ctm, nonPublic] { try? fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
        let roots: [CarrierTarget: [String]] = [.cmcc: [cmcc], .cmhk: [cmhk], .ctm: [ctm], .nonPublic: [nonPublic]]

        if needsAccess {
            chmod(links, 0o000)
            return TestWorkspaceFixture(bundleLinksPath: links, targetRoots: roots, initialSlot: .one, backupRecords: []) {
                DataSlotDetection(slot: 0, source: "test-fixture", detail: "no-access")
            }
        }

        let path: (String) -> String = { (links as NSString).appendingPathComponent($0) }
        var records: [BackupRecord] = []
        if arguments.contains("--test-with-backup") {
            let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
            symlink(cmcc, path(CarrierPaths.carrier1))
            symlink(ctm, path(CarrierPaths.carrier2))
            symlink(cmhk, path(newest))
            records.append(BackupRecord(name: newest, target: cmhk, originalDirectoryMode: 0o755, createdAt: Date(), slot: 1))
            if arguments.contains("--test-old-backups") {
                symlink(ctm, path("Carrier1Bundle.bundle.carrierswitch-20261210-092000-A1B2C3.bak"))
                symlink(cmhk, path("Carrier1Bundle.bundle.bak"))
            }
            chmod(links, 0o555)
        } else {
            symlink(cmhk, path(CarrierPaths.carrier1))
            symlink(ctm, path(CarrierPaths.carrier2))
            chmod(links, 0o755)
        }
        let autoSlot = arguments.contains("--test-auto-slot2") ? 2 : 1
        return TestWorkspaceFixture(bundleLinksPath: links, targetRoots: roots, initialSlot: .one, backupRecords: records) {
            DataSlotDetection(slot: autoSlot, source: "test-fixture", detail: "slot-\(autoSlot)")
        }
    }
}
#endif
