#if os(iOS)
import CoreTelephony
#endif
import Foundation
import Observation
import WQAccess
#if canImport(UIKit)
import UIKit
#endif

enum CarrierTarget: String, CaseIterable, Identifiable, Sendable {
    case cmcc, cmhk, ctm, nonPublic
    var id: String { rawValue }

    var meta: (paths: [String], title: String, code: String, subtitle: String) {
        switch self {
        case .cmcc: ([CarrierPaths.cmcc, CarrierPaths.cmccNamed], String(localized: .chinaMobile), "46000", String(localized: .mainlandChina))
        case .cmhk: ([CarrierPaths.cmhk, CarrierPaths.cmhkNamed], "CMHK", "45412", String(localized: .chinaMobileHongKong))
        case .ctm: ([CarrierPaths.ctm, CarrierPaths.ctmNamed], "CTM", "45501", String(localized: .macau))
        case .nonPublic: ([CarrierPaths.nonPublic], "NonPublic", String(localized: .generic), String(localized: .recommendedForQualcommModems))
        }
    }

    var fullName: String { self == .nonPublic ? "NonPublicNetwork" : meta.title }
    var shortName: String { self == .cmcc ? "CMCC" : meta.title }

    static func from(path: String?) -> CarrierTarget? {
        guard let component = lastComponent(of: path) else { return nil }
        return allCases.first { $0.meta.paths.contains { ($0 as NSString).lastPathComponent == component } }
    }

    static func lastComponent(of path: String?) -> String? {
        guard var value = path, !value.isEmpty else { return nil }
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        let component = (value as NSString).lastPathComponent
        return component.isEmpty ? nil : component
    }
}

struct CarrierDescriptor: Equatable, Sendable {
    let shortName: String, fullName: String, code: String, isKnown: Bool
    var summary: String { isKnown ? "\(fullName) (\(code))" : fullName }

    static func from(target: CarrierTarget) -> CarrierDescriptor {
        CarrierDescriptor(shortName: target.shortName, fullName: target.fullName, code: target.meta.code, isKnown: true)
    }

    static func describe(_ path: String?) -> CarrierDescriptor {
        if let target = CarrierTarget.from(path: path) { return from(target: target) }
        guard let name = CarrierTarget.lastComponent(of: path) else {
            return CarrierDescriptor(shortName: String(localized: .unknown), fullName: String(localized: .unknown), code: String(localized: .notDetected), isKnown: false)
        }
        return CarrierDescriptor(shortName: name, fullName: name, code: String(localized: .customPath), isKnown: true)
    }
}

struct BackupRecord: Codable, Equatable, Sendable {
    let name: String, target: String, originalDirectoryMode: UInt32, createdAt: Date, slot: CarrierSlot
}

struct ModelAlert: Identifiable, Equatable {
    let id = UUID()
    let title: String, message: String
    static func == (lhs: ModelAlert, rhs: ModelAlert) -> Bool { lhs.title == rhs.title && lhs.message == rhs.message }
}

struct OperationSummary: Identifiable {
    enum Kind { case switched, restored }
    let id = UUID()
    let kind: Kind, slot: CarrierSlot, result: OperationResult, warnings: [String]
    var before: String { CarrierDescriptor.describe(result.previousTarget).summary }
    var after: String { CarrierDescriptor.describe(result.resultingTarget).summary }
    var title: String { kind == .switched ? String(localized: .switched) : String(localized: .restored) }
    var directoryModeAfter: String { DirectoryMode.format(result.directoryModeAfter) }
    var message: String {
        let name = CarrierDescriptor.describe(result.resultingTarget).fullName
        return kind == .switched ? String(localized: .nowPointsTo(slot.title, name)) : String(localized: .hasBeenRestoredTo(slot.title, name))
    }
}

struct DiagnosticRow: Identifiable, Equatable {
    enum Tone: Equatable { case neutral, positive, warning, muted }
    var id: String { title }
    let title: String, value: String
    var tone: Tone = .neutral, monospaced = false
    init(_ title: String, _ value: String, tone: Tone = .neutral, mono: Bool = false) {
        self.title = title; self.value = value; self.tone = tone; self.monospaced = mono
    }
}

struct DataSlotDetection: Sendable {
    let slot: CarrierSlot?, source: String, detail: String
    static func system() -> DataSlotDetection {
        #if os(iOS)
        let raw = CSDetectActiveDataSlot()
        return DataSlotDetection(slot: CarrierSlot(rawValue: raw.slot), source: raw.source, detail: raw.detail)
        #else
        return DataSlotDetection(slot: nil, source: "host", detail: "")
        #endif
    }
}

enum FeedbackEvent: Equatable { case success(UUID), error(UUID), selection(UUID) }

private actor SerialEngineRunner {
    func run<T: Sendable>(_ work: @Sendable () -> T) -> T { work() }
}

@Observable
@MainActor
final class CarrierSwitchModel {
    private(set) var status: WorkspaceStatus?
    private(set) var isRefreshing = false
    private(set) var isWorking = false
    private(set) var switchingTarget: CarrierTarget?
    private(set) var backupRecords: [BackupRecord] = []
    private(set) var selectedSlot: CarrierSlot = .one
    private(set) var autoDetectedSlot: CarrierSlot?
    private(set) var autoDetectionMessage = String(localized: .detectingActiveDataSim)
    private(set) var autoDetectionDetail = ""
    private(set) var feedbackEvent: FeedbackEvent?
    var lockAfterSwitch = true
    var alert: ModelAlert?
    var operationSummary: OperationSummary?

    @ObservationIgnored private let runner = SerialEngineRunner()
    @ObservationIgnored private let directory: String
    @ObservationIgnored private let targetRoots: [CarrierTarget: [String]]?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let persistPreferences: Bool
    @ObservationIgnored private let detectSlot: @Sendable () -> DataSlotDetection
    @ObservationIgnored private let deviceDescription: () -> String
    @ObservationIgnored private let dataServiceID: () -> String?
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var slotWasManuallySelected = false
    @ObservationIgnored private var statusBySlot: [CarrierSlot: WorkspaceStatus] = [:]
    @ObservationIgnored private var activeRefreshTask: Task<Void, Never>?

    private enum Key {
        static let backups = "carrierswitch.backupRecords.v2", slot = "carrierswitch.selectedSlot.v1", lock = "carrierswitch.lockAfterSwitch.v1"
    }

    private static let backupDateFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"; return f
    }()

    init(
        directory: String? = nil, targetRoots: [CarrierTarget: [String]]? = nil,
        defaults: UserDefaults = .standard, persistPreferences: Bool = true,
        initialSlot: CarrierSlot? = nil, initialBackupRecords: [BackupRecord]? = nil,
        detectDataSlot: (@Sendable () -> DataSlotDetection)? = nil,
        deviceDescription: (() -> String)? = nil, dataServiceIdentifier: (() -> String?)? = nil
    ) {
        self.directory = directory ?? CarrierPaths.bundleLinks
        self.targetRoots = targetRoots
        self.defaults = defaults
        self.persistPreferences = persistPreferences
        self.detectSlot = detectDataSlot ?? DataSlotDetection.system
        self.deviceDescription = deviceDescription ?? {
            #if canImport(UIKit)
            "iOS \(UIDevice.current.systemVersion) (\(UIDevice.current.model))"
            #else
            "macOS"
            #endif
        }
        self.dataServiceID = dataServiceIdentifier ?? {
            #if os(iOS)
            CTTelephonyNetworkInfo().dataServiceIdentifier
            #else
            nil
            #endif
        }
        if persistPreferences {
            if let s = CarrierSlot(rawValue: defaults.integer(forKey: Key.slot)) { selectedSlot = s }
            if defaults.object(forKey: Key.lock) != nil { lockAfterSwitch = defaults.bool(forKey: Key.lock) }
            if let data = defaults.data(forKey: Key.backups), let recs = try? JSONDecoder().decode([BackupRecord].self, from: data) { backupRecords = recs }
        }
        if let initialSlot { selectedSlot = initialSlot }
        if let initialBackupRecords { backupRecords = initialBackupRecords }
    }

    // MARK: - Derived State

    var currentTarget: CarrierTarget? { CarrierTarget.from(path: status?.linkTarget) }
    var currentDescriptor: CarrierDescriptor { CarrierDescriptor.describe(status?.linkTarget) }
    var isDirectoryLocked: Bool { status?.directoryLocked ?? false }
    var backups: [BackupItem] { status?.backups ?? [] }
    var backupRecord: BackupRecord? { backupRecords.first { $0.slot == selectedSlot } }
    var activeBackup: BackupItem? { backupRecord.flatMap { rec in backups.first { $0.name == rec.name } } ?? backups.first }
    var isLinkHealthy: Bool { status?.accessReady == true && status?.linkKind == .symbolicLink }
    var statusAccessErrorText: String? { status?.accessError?.localizedMessage(slot: selectedSlot) }

    func canSwitch(to target: CarrierTarget) -> Bool { isLinkHealthy && target != currentTarget && !isWorking && !isRefreshing }

    var oldAutomaticBackups: [BackupItem] {
        let auto = backups.filter(\.automatic)
        guard let newest = auto.first(where: { $0.name == backupRecord?.name }) ?? auto.first else { return [] }
        return auto.filter { $0.name != newest.name }
    }

    func switchConfirmationMessage(for target: CarrierTarget) -> String {
        let locked = DirectoryMode.format(DirectoryMode.locked)
        var lines = [
            String(localized: .changeFromTo(selectedSlot.title, currentDescriptor.summary, CarrierDescriptor.from(target: target).summary)),
            String(localized: .theCurrentSymlinkWillBeSavedAsABackup),
        ]
        if isDirectoryLocked { lines.append(String(localized: .bundleLinksWillBeUnlockedTemporarilyAndLockedAgainAfterSwitching(locked))) }
        else if lockAfterSwitch { lines.append(String(localized: .bundleLinksWillBeLockedAfterSwitching(locked))) }
        lines.append(String(localized: .restartIPhoneForChangesToTakeEffect))
        return lines.joined(separator: "\n\n")
    }

    func restoreDirectoryMode(for item: BackupItem) -> UInt32 {
        backupRecord?.name == item.name ? (backupRecord?.originalDirectoryMode ?? DirectoryMode.writable) : DirectoryMode.writable
    }

    func restoreConfirmationMessage(for item: BackupItem) -> String {
        String(localized: .restoreToAndSetDirectoryPermissionsToTheCurrentLinkWillBeSavedAsABackupRestartIPhoneToApply(
            selectedSlot.title, CarrierDescriptor.describe(item.target).summary, DirectoryMode.format(restoreDirectoryMode(for: item))
        ))
    }

    func backupCreatedDate(for item: BackupItem) -> Date {
        backupRecord?.name == item.name ? (backupRecord?.createdAt ?? item.savedAt) : item.savedAt
    }

    var diagnosticRows: [DiagnosticRow] {
        var rows: [DiagnosticRow] = []
        if let status {
            let perm = status.directoryLocked ? String(localized: .locked(status.directoryModeString)) : String(localized: .writable(status.directoryModeString))
            let readable = status.linkTargetExists ? (status.linkTargetIsDirectory ? String(localized: .readableDirectory) : String(localized: .readable)) : String(localized: .unverifiableInSandbox)
            let wq = wq_worse_query_available()
            let carrierState = wq_hotdog_carrier_state()
            let carrierText: String = switch carrierState {
            case .missing: String(localized: .notConfigured)
            case .unchecked: String(localized: .unverified)
            case .ready: String(localized: .ready)
            @unknown default: String(localized: .unknown)
            }
            let carrierTone = Self.markerTone(for: carrierState, accessReady: status.accessReady)
            rows += [
                DiagnosticRow(String(localized: .fileAccess), status.accessReady ? String(localized: .ready) : String(localized: .unavailable), tone: status.accessReady ? .positive : .warning),
                DiagnosticRow(String(localized: .selectedSlot), "\(selectedSlot.title) · \(selectedSlot.linkName)"),
                DiagnosticRow(String(localized: .dataSim), autoDetectionMessage),
            ]
            if !autoDetectionDetail.isEmpty { rows.append(DiagnosticRow(String(localized: .detectionSource), autoDetectionDetail, mono: true)) }
            rows += [
                DiagnosticRow(String(localized: .permissions), perm, tone: status.directoryLocked ? .warning : .neutral),
                DiagnosticRow(String(localized: .linkKind), status.linkKind.localizedTitle),
                DiagnosticRow(String(localized: .target), currentDescriptor.summary),
                DiagnosticRow(String(localized: .targetReadable), readable),
                DiagnosticRow(String(localized: .backups), "\(status.backups.count)"),
                DiagnosticRow("worse_query", wq ? String(localized: .available) : String(localized: .unavailable), tone: wq ? .positive : .muted),
                DiagnosticRow("App Group", wq_app_group() ?? String(localized: .none), mono: true),
                DiagnosticRow("hotd0g", wq_hotdog_status(), mono: true),
                DiagnosticRow(String(localized: .hotd0GMarker), carrierText, tone: carrierTone),
            ]
        }
        return rows + [
            DiagnosticRow("BundleLinks", status?.directoryPath ?? directory, mono: true),
            DiagnosticRow(String(localized: .system), deviceDescription()),
        ]
    }

    func accessLogTail(maxLines: Int = 80) -> String {
        let raw = wq_log_text()
        return raw.isEmpty ? "" : raw.split(separator: "\n", omittingEmptySubsequences: false).suffix(maxLines).joined(separator: "\n")
    }

    // MARK: - Lifecycle & Actions

    func start() { guard !didStart else { return }; didStart = true; Task { await refresh() } }

    func refresh() async {
        guard !isWorking else { return }
        if let existing = activeRefreshTask { await existing.value; return }
        let dir = directory, detect = detectSlot
        let task = Task {
            isRefreshing = true; defer { isRefreshing = false; activeRefreshTask = nil }
            let (statuses, detection) = await runner.run {
                (Dictionary(uniqueKeysWithValues: CarrierSlot.allCases.map { ($0, CarrierEngine.inspect(directoryPath: dir, linkName: $0.linkName)) }), detect())
            }
            adopt(statuses)
            autoDetectionDetail = detection.detail.isEmpty ? detection.source : "\(detection.source): \(detection.detail)"
            if status?.accessReady == true, let slot = detection.slot {
                autoDetectedSlot = slot
                autoDetectionMessage = String(localized: .activeDataSim(slot.title, CarrierDescriptor.describe(statusBySlot[slot]?.linkTarget).shortName))
                if !slotWasManuallySelected, !isWorking, slot != selectedSlot { setSelectedSlot(slot) }
            } else {
                autoDetectedSlot = nil
                autoDetectionMessage = String(localized: .couldNotDetectActiveDataSimSelectASlotManually)
            }
        }
        activeRefreshTask = task
        await task.value
    }

    private func adopt(_ statuses: [CarrierSlot: WorkspaceStatus]) {
        statusBySlot = statuses
        status = statuses[selectedSlot] ?? statuses[.one] ?? statuses[.two]
        let survivors = backupRecords.filter { rec in
            guard let s = statuses[rec.slot], s.accessReady else { return true }
            return s.backups.contains { $0.name == rec.name }
        }
        if survivors.count != backupRecords.count { backupRecords = survivors; saveBackupRecords() }
    }

    private func setSelectedSlot(_ slot: CarrierSlot) {
        selectedSlot = slot; status = statusBySlot[slot]
        if persistPreferences { defaults.set(slot.rawValue, forKey: Key.slot) }
    }

    func selectSlot(_ slot: CarrierSlot) {
        guard !isWorking else { return }
        slotWasManuallySelected = true
        if slot != selectedSlot { setSelectedSlot(slot); feedbackEvent = .selection(UUID()) }
    }

    func setLockAfterSwitch(_ value: Bool) {
        lockAfterSwitch = value
        if persistPreferences { defaults.set(value, forKey: Key.lock) }
    }

    private func runSlotWrite(
        precondition: () -> Bool = { true },
        op: @escaping @Sendable (String, CarrierSlot) -> OperationResult
    ) async -> (slot: CarrierSlot, result: OperationResult)? {
        await activeRefreshTask?.value
        guard !isWorking, precondition() else { return nil }
        let slot = selectedSlot, dir = directory
        let needOtherInspect = statusBySlot[slot.other] == nil
        isWorking = true
        let (result, fetchedOther) = await runner.run {
            (op(dir, slot), needOtherInspect ? CarrierEngine.inspect(directoryPath: dir, linkName: slot.other.linkName) : nil)
        }
        isWorking = false
        var next = statusBySlot
        next[slot] = result.status
        if let fetchedOther {
            next[slot.other] = fetchedOther
        } else if var other = next[slot.other] {
            // Directory permissions and accessibility are shared across both SIM slots.
            other.directoryExists = result.status.directoryExists
            other.accessReady = result.status.accessReady
            other.accessError = result.status.accessError
            other.directoryMode = result.status.directoryMode
            next[slot.other] = other
        }
        adopt(next)
        return (slot, result)
    }

    func setBundleLinksLocked(_ locked: Bool) async {
        guard let (slot, result) = await runSlotWrite(
            precondition: { status?.accessReady == true && isDirectoryLocked != locked },
            op: { CarrierEngine.setBundleLinksLocked(directoryPath: $0, locked: locked, linkName: $1.linkName) }
        ) else { return }
        if result.ok { feedbackEvent = .selection(UUID()) } else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(title: locked ? String(localized: .lockFailed) : String(localized: .unlockFailed), message: result.formattedFailure(slot: slot))
        }
    }

    func performSwitch(to target: CarrierTarget) async {
        let lock = lockAfterSwitch, targets = targetRoots?[target] ?? target.meta.paths
        let stamp = "\(Self.backupDateFormatter.string(from: Date()))-\(UUID().uuidString.prefix(6))"
        switchingTarget = target; defer { switchingTarget = nil }
        guard let (slot, result) = await runSlotWrite(precondition: { canSwitch(to: target) }, op: { dir, slot in
            CarrierEngine.switchLink(directoryPath: dir, linkName: slot.linkName, targets: targets,
                                     backupName: "\(slot.linkName).carrierswitch-\(stamp).bak", lockDirectory: lock)
        }) else { return }
        finishSwap(result, kind: .switched, slot: slot, failTitle: String(localized: .switchFailed))
    }

    func restoreBackup(named name: String) async {
        await activeRefreshTask?.value
        guard let item = backups.first(where: { $0.name == name }) else { return }
        let mode = restoreDirectoryMode(for: item)
        guard let (slot, result) = await runSlotWrite(precondition: { backups.contains { $0.name == name } }, op: {
            CarrierEngine.restoreBackup(directoryPath: $0, linkName: $1.linkName, backupName: name, restoreDirectoryMode: mode)
        }) else { return }
        finishSwap(result, kind: .restored, slot: slot, failTitle: String(localized: .restoreFailed))
    }

    private func finishSwap(_ result: OperationResult, kind: OperationSummary.Kind, slot: CarrierSlot, failTitle: String) {
        guard result.ok else {
            feedbackEvent = .error(UUID()); alert = ModelAlert(title: failTitle, message: result.formattedFailure(slot: slot)); return
        }
        let recName = kind == .switched ? result.backupName : result.savedCurrentAs
        if let name = recName, let prev = result.previousTarget {
            backupRecords.removeAll { $0.slot == slot }
            backupRecords.append(BackupRecord(name: name, target: prev, originalDirectoryMode: result.directoryModeBefore, createdAt: Date(), slot: slot))
            saveBackupRecords()
        }
        feedbackEvent = .success(UUID())
        operationSummary = OperationSummary(kind: kind, slot: slot, result: result, warnings: result.warnings.map(\.localizedMessage))
    }

    func deleteBackups(named names: [String]) async -> ModelAlert? {
        guard let (slot, result) = await runSlotWrite(precondition: { !names.isEmpty }, op: {
            CarrierEngine.deleteBackups(directoryPath: $0, linkName: $1.linkName, backupNames: names)
        }) else { return nil }
        guard result.ok else {
            feedbackEvent = .error(UUID())
            return ModelAlert(title: String(localized: .deleteFailed), message: result.formattedFailure(slot: slot))
        }
        feedbackEvent = .selection(UUID())
        let warnings = result.warnings.map(\.localizedMessage)
        return warnings.isEmpty ? nil : ModelAlert(title: String(localized: .deletedWithWarnings), message: warnings.joined(separator: "\n"))
    }

    func setTransferFolder(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        let accepted = wq_hotdog_set_carrier_url(url)
        if accessed { url.stopAccessingSecurityScopedResource() }
        if accepted { wq_clear_grants(); Task { await refresh() } } else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(title: String(localized: .invalidFolder), message: String(localized: .chooseARegularFolderUnderOnMyIPhoneRatherThanASystemDirectory))
        }
    }

    func resetAccessCache() async -> ModelAlert? {
        await activeRefreshTask?.value
        guard !isWorking else { return nil }
        wq_clear_grants()
        wq_hotdog_reset()
        var errorText: NSString?
        let ok = wq_app_group() == nil || wq_reset_access_cache(&errorText)
        await refresh()
        guard ok else {
            feedbackEvent = .error(UUID())
            return ModelAlert(title: String(localized: .resetFailed), message: (errorText as String?) ?? String(localized: .couldNotResetTheAccessCache))
        }
        feedbackEvent = .success(UUID())
        return nil
    }

    static func markerTone(for state: WQHotdogCarrierState, accessReady: Bool) -> DiagnosticRow.Tone {
        switch state {
        case .ready: .positive
        case .unchecked: .neutral
        case .missing: accessReady ? .muted : .warning
        @unknown default: .muted
        }
    }

    static func redactDiagnostics(_ text: String) -> String {
        text.replacingOccurrences(of: #"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#,
                                  with: "<redacted-uuid>", options: .regularExpression)
    }

    func loadDiagnosticsText() async -> String {
        var lines = ["CarrierSwitch Diagnostics"]
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String { lines.append("App \(v) (\(b))") }
        lines += [""] + diagnosticRows.map { "\($0.title): \($0.value)" }
        let maskedID: String = if let id = dataServiceID(), !id.isEmpty { id.count > 4 ? "••••" + id.suffix(4) : "••••" } else { "—" }
        lines += ["dataServiceIdentifier: \(maskedID)", "linkTarget: \(status?.linkTarget ?? "—")"]
        if let err = statusAccessErrorText { lines.append("accessError: \(err)") }
        let dir = directory, link = selectedSlot.linkName
        lines += await runner.run { CarrierEngine.diagnosticStatLines(directory: dir, linkName: link) }
        let log = accessLogTail(maxLines: 200)
        lines += ["", "— Access log (tail) —", log.isEmpty ? "(empty)" : log]
        return Self.redactDiagnostics(lines.joined(separator: "\n"))
    }

    private func saveBackupRecords() {
        guard persistPreferences, let data = try? JSONEncoder().encode(backupRecords) else { return }
        defaults.set(data, forKey: Key.backups)
    }
}
