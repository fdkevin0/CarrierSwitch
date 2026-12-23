#if os(iOS)
import CoreTelephony
#endif
import Darwin
import Foundation
import Observation
import WQAccess
#if canImport(UIKit)
import UIKit
#endif

extension CarrierSlot {
    var title: String { String(localized: .sim(rawValue)) }
}

enum CarrierTarget: String, CaseIterable, Identifiable, Sendable {
    case cmcc, cmhk, ctm, nonPublic

    struct Spec {
        let paths: [String]
        let title: String
        let fullName: String
        let shortName: String
        let code: String
        let subtitle: String
    }

    var id: String { rawValue }

    var spec: Spec {
        switch self {
        case .cmcc:
            return Spec(
                paths: [CarrierPaths.cmcc, CarrierPaths.cmccNamed],
                title: String(localized: .chinaMobile),
                fullName: String(localized: .chinaMobile),
                shortName: "CMCC",
                code: "46000",
                subtitle: String(localized: .mainlandChina)
            )
        case .cmhk:
            return Spec(
                paths: [CarrierPaths.cmhk, CarrierPaths.cmhkNamed],
                title: "CMHK",
                fullName: "CMHK",
                shortName: "CMHK",
                code: "45412",
                subtitle: String(localized: .chinaMobileHongKong)
            )
        case .ctm:
            return Spec(
                paths: [CarrierPaths.ctm, CarrierPaths.ctmNamed],
                title: "CTM",
                fullName: "CTM",
                shortName: "CTM",
                code: "45501",
                subtitle: String(localized: .macau)
            )
        case .nonPublic:
            return Spec(
                paths: [CarrierPaths.nonPublic],
                title: "NonPublic",
                fullName: "NonPublicNetwork",
                shortName: "NonPublic",
                code: String(localized: .generic),
                subtitle: String(localized: .recommendedForQualcommModems)
            )
        }
    }

    static func from(path: String?) -> CarrierTarget? {
        guard var value = path, !value.isEmpty else { return nil }
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        let component = (value as NSString).lastPathComponent
        return allCases.first { target in
            target.spec.paths.contains { ($0 as NSString).lastPathComponent == component }
        }
    }
}

struct CarrierDescriptor: Equatable, Sendable {
    let shortName: String
    let fullName: String
    let code: String
    let isKnown: Bool

    static var unknown: CarrierDescriptor {
        CarrierDescriptor(
            shortName: String(localized: .unknown),
            fullName: String(localized: .unknown),
            code: String(localized: .notDetected),
            isKnown: false
        )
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
        return CarrierDescriptor(
            shortName: display,
            fullName: display,
            code: String(localized: .customPath),
            isKnown: true
        )
    }

    var summary: String {
        isKnown ? "\(fullName) (\(code))" : fullName
    }
}

struct BackupRecord: Codable, Equatable, Sendable {
    let name: String
    let target: String
    let originalDirectoryMode: UInt32
    let createdAt: Date
    let slot: CarrierSlot
}

struct ModelAlert: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String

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
        kind == .switched ? String(localized: .switched) : String(localized: .restored)
    }

    var message: String {
        let targetName = CarrierDescriptor.describe(result.resultingTarget).fullName
        if kind == .switched {
            return String(localized: .nowPointsTo(slot.title, targetName))
        }
        return String(localized: .hasBeenRestoredTo(slot.title, targetName))
    }

    var directoryModeAfter: String { DirectoryMode.format(result.directoryModeAfter) }
}

struct DiagnosticRow: Identifiable, Equatable {
    enum Tone: Equatable {
        case neutral, positive, warning, muted
    }

    let id: String
    let title: String
    let value: String
    var tone: Tone = .neutral
    var monospaced = false

    init(_ title: String, value: String, tone: Tone = .neutral, monospaced: Bool = false) {
        self.id = title
        self.title = title
        self.value = value
        self.tone = tone
        self.monospaced = monospaced
    }
}

struct DataSlotDetection: Sendable {
    let slot: CarrierSlot?
    let source: String
    let detail: String

    init(slot: CarrierSlot?, source: String, detail: String) {
        self.slot = slot
        self.source = source
        self.detail = detail
    }

    static func system() -> DataSlotDetection {
        #if os(iOS)
        let raw = CSDetectActiveDataSlot()
        return DataSlotDetection(slot: CarrierSlot(rawValue: raw.slot), source: raw.source, detail: raw.detail)
        #else
        return DataSlotDetection(slot: nil, source: "host", detail: "")
        #endif
    }
}

enum FeedbackEvent: Equatable {
    case success(UUID)
    case error(UUID)
    case selection(UUID)
}

enum DiagnosticsLimits {
    static let previewLineCount = 80
    static let exportLineCount = 200
}

private actor CarrierEngineActor {
    let directory: String
    let targetRoots: [CarrierTarget: [String]]?
    let detectSlot: @Sendable () -> DataSlotDetection

    init(
        directory: String,
        targetRoots: [CarrierTarget: [String]]? = nil,
        detectSlot: @escaping @Sendable () -> DataSlotDetection
    ) {
        self.directory = directory
        self.targetRoots = targetRoots
        self.detectSlot = detectSlot
    }

    func inspectAll() -> ([CarrierSlot: WorkspaceStatus], DataSlotDetection) {
        var statuses: [CarrierSlot: WorkspaceStatus] = [:]
        for slot in CarrierSlot.allCases {
            statuses[slot] = CarrierEngine.inspect(directoryPath: directory, linkName: slot.linkName)
        }
        return (statuses, detectSlot())
    }

    func runMutation(
        slot: CarrierSlot,
        _ op: @Sendable (String, [CarrierTarget: [String]]?) -> OperationResult
    ) -> (OperationResult, WorkspaceStatus) {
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
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()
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

    @ObservationIgnored private let engine: CarrierEngineActor
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let persistPreferences: Bool
    @ObservationIgnored private let deviceDescriptionProvider: () -> String
    @ObservationIgnored private let dataServiceIdentifierProvider: () -> String?
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var statusBySlot: [CarrierSlot: WorkspaceStatus] = [:]
    @ObservationIgnored private var slotWasManuallySelected = false
    @ObservationIgnored private var activeRefreshTask: Task<Void, Never>?

    private enum Key {
        static let backups = "carrierswitch.backupRecords.v2"
        static let slot = "carrierswitch.selectedSlot.v1"
        static let lock = "carrierswitch.lockAfterSwitch.v1"
    }

    init(
        directory: String? = nil,
        targetRoots: [CarrierTarget: [String]]? = nil,
        defaults: UserDefaults = .standard,
        persistPreferences: Bool = true,
        initialSlot: CarrierSlot? = nil,
        initialBackupRecords: [BackupRecord]? = nil,
        detectDataSlot: (@Sendable () -> DataSlotDetection)? = nil,
        deviceDescription: (() -> String)? = nil,
        dataServiceIdentifier: (() -> String?)? = nil
    ) {
        self.defaults = defaults
        self.deviceDescriptionProvider = deviceDescription ?? Self.defaultDeviceDescription
        self.dataServiceIdentifierProvider = dataServiceIdentifier ?? Self.defaultDataServiceIdentifier
        self.engine = CarrierEngineActor(
            directory: directory ?? CarrierPaths.bundleLinks,
            targetRoots: targetRoots,
            detectSlot: detectDataSlot ?? { DataSlotDetection.system() }
        )
        self.persistPreferences = persistPreferences

        if persistPreferences {
            if let s = CarrierSlot(rawValue: defaults.integer(forKey: Key.slot)) { selectedSlot = s }
            if defaults.object(forKey: Key.lock) != nil { lockAfterSwitch = defaults.bool(forKey: Key.lock) }
            if let data = defaults.data(forKey: Key.backups),
               let recs = try? JSONDecoder().decode([BackupRecord].self, from: data) {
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

    var currentTarget: CarrierTarget? { CarrierTarget.from(path: status?.linkTarget) }
    var currentDescriptor: CarrierDescriptor { CarrierDescriptor.describe(status?.linkTarget) }
    func descriptor(for slot: CarrierSlot) -> CarrierDescriptor {
        CarrierDescriptor.describe(statusBySlot[slot]?.linkTarget)
    }

    var isDirectoryLocked: Bool { status?.directoryLocked ?? false }
    var backups: [BackupItem] { status?.backups ?? [] }
    var backupRecord: BackupRecord? { backupRecords.first { $0.slot == selectedSlot } }
    var activeBackup: BackupItem? { backupRecord.flatMap { rec in backups.first { $0.name == rec.name } } }

    var isLinkHealthy: Bool {
        guard let status else { return false }
        return status.accessReady && status.linkKind == .symbolicLink
    }

    func canSwitch(to target: CarrierTarget) -> Bool {
        guard let status else { return false }
        return status.accessReady
            && status.linkKind == .symbolicLink
            && target != currentTarget
            && !isWorking
            && !isRefreshing
    }

    var oldAutomaticBackups: [BackupItem] {
        let auto = backups.filter(\.automatic)
        guard let newest = auto.first(where: { $0.name == backupRecord?.name }) ?? auto.first else { return [] }
        return auto.filter { $0.name != newest.name }
    }

    var accessBannerTitle: String {
        guard let status else { return String(localized: .checking) }
        return status.directoryExists
            ? String(localized: .fileAccessRequired)
            : String(localized: .bundleLinksNotFound)
    }

    var accessBannerMessage: String {
        guard let status else { return String(localized: .checking) }
        return status.directoryExists
            ? String(localized: .chooseAnyFolderUnderOnMyIPhoneAsATemporaryTransferFolderForHotd0GExistingFilesAreNotModified)
            : String(localized: .makeSureASimCardIsInsertedAndCarrierBundlesHaveBeenInitialized)
    }

    var statusAccessErrorText: String? {
        status?.accessError.map { formatError($0, slot: selectedSlot) }
    }

    func switchConfirmationMessage(for target: CarrierTarget) -> String {
        let destination = CarrierDescriptor.from(target: target).summary
        let lockedMode = DirectoryMode.format(DirectoryMode.locked)
        var lines = [
            String(localized: .changeFromTo(selectedSlot.title, currentDescriptor.summary, destination)),
            String(localized: .theCurrentSymlinkWillBeSavedAsABackup),
        ]
        if isDirectoryLocked {
            lines.append(String(localized: .bundleLinksWillBeUnlockedTemporarilyAndLockedAgainAfterSwitching(lockedMode)))
        } else if lockAfterSwitch {
            lines.append(String(localized: .bundleLinksWillBeLockedAfterSwitching(lockedMode)))
        }
        lines.append(String(localized: .restartIPhoneForChangesToTakeEffect))
        return lines.joined(separator: "\n\n")
    }

    func restoreDirectoryMode(for item: BackupItem) -> UInt32 {
        backupRecord?.name == item.name
            ? (backupRecord?.originalDirectoryMode ?? DirectoryMode.writable)
            : DirectoryMode.writable
    }

    func restoreConfirmationMessage(for item: BackupItem) -> String {
        let summary = CarrierDescriptor.describe(item.target).summary
        let modeText = DirectoryMode.format(restoreDirectoryMode(for: item))
        return String(localized: .restoreToAndSetDirectoryPermissionsToTheCurrentLinkWillBeSavedAsABackupRestartIPhoneToApply(
            selectedSlot.title,
            summary,
            modeText
        ))
    }

    func backupCreatedDate(for item: BackupItem) -> Date {
        if let record = backupRecord, record.name == item.name {
            return record.createdAt
        }
        return item.savedAt
    }

    var diagnosticRows: [DiagnosticRow] {
        var rows: [DiagnosticRow] = []
        if let status {
            rows.append(DiagnosticRow(
                String(localized: .fileAccess),
                value: status.accessReady ? String(localized: .ready) : String(localized: .unavailable),
                tone: status.accessReady ? .positive : .warning
            ))
            rows.append(DiagnosticRow(
                String(localized: .selectedSlot),
                value: "\(selectedSlot.title) · \(selectedSlot.linkName)"
            ))
            rows.append(DiagnosticRow(String(localized: .dataSim), value: autoDetectionMessage))
            if !autoDetectionDetail.isEmpty {
                rows.append(DiagnosticRow(
                    String(localized: .detectionSource),
                    value: autoDetectionDetail,
                    monospaced: true
                ))
            }
            let permText = status.directoryLocked
                ? String(localized: .locked(status.directoryModeString))
                : String(localized: .writable(status.directoryModeString))
            rows.append(DiagnosticRow(
                String(localized: .permissions),
                value: permText,
                tone: status.directoryLocked ? .warning : .neutral
            ))
            rows.append(DiagnosticRow(String(localized: .linkKind), value: Self.linkKindText(status.linkKind)))
            rows.append(DiagnosticRow(String(localized: .target), value: currentDescriptor.summary))
            let targetReadable: String = if status.linkTargetExists {
                status.linkTargetIsDirectory
                    ? String(localized: .readableDirectory)
                    : String(localized: .readable)
            } else {
                String(localized: .unverifiableInSandbox)
            }
            rows.append(DiagnosticRow(String(localized: .targetReadable), value: targetReadable))
            rows.append(DiagnosticRow(String(localized: .backups), value: "\(status.backups.count)"))
            rows.append(DiagnosticRow(
                "worse_query",
                value: status.worseQueryAvailable ? String(localized: .available) : String(localized: .unavailable),
                tone: status.worseQueryAvailable ? .positive : .muted
            ))
            rows.append(DiagnosticRow(
                "App Group",
                value: status.appGroupIdentifier ?? String(localized: .none),
                monospaced: true
            ))
            rows.append(DiagnosticRow("hotd0g", value: status.hotdogStatus, monospaced: true))
            rows.append(DiagnosticRow(
                String(localized: .hotd0GMarker),
                value: Self.carrierStateText(status.hotdogCarrierState),
                tone: status.accessReady ? .positive : .warning
            ))
        }
        rows.append(DiagnosticRow("BundleLinks", value: status?.directoryPath ?? CarrierPaths.bundleLinks, monospaced: true))
        rows.append(DiagnosticRow(String(localized: .system), value: deviceDescriptionProvider()))
        return rows
    }

    func accessLogTail(maxLines: Int = DiagnosticsLimits.previewLineCount) -> String {
        let raw = wq_log_text()
        guard !raw.isEmpty else { return "" }
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    // MARK: - Lifecycle, Refresh & Telephony

    func start() {
        guard !didStart else { return }
        didStart = true
        refresh()
    }

    func refresh() {
        guard !isWorking else { return }
        if activeRefreshTask != nil { return }
        activeRefreshTask = Task { await runRefresh() }
    }

    func refreshNow() async {
        guard !isWorking else { return }
        if let existing = activeRefreshTask {
            await existing.value
            return
        }
        let task = Task { await runRefresh() }
        activeRefreshTask = task
        await task.value
    }

    private func runRefresh() async {
        isRefreshing = true
        defer {
            isRefreshing = false
            activeRefreshTask = nil
        }
        let (statuses, detection) = await engine.inspectAll()
        adopt(statuses)
        applyTelephonyDetection(detection)
    }

    private func waitForPendingRefresh() async {
        if let task = activeRefreshTask {
            await task.value
        }
    }

    private func adopt(_ statuses: [CarrierSlot: WorkspaceStatus]) {
        statusBySlot = statuses
        status = statuses[selectedSlot] ?? statuses[.one] ?? statuses[.two]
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
        if status?.accessReady == true, let slot = detection.slot {
            autoDetectedSlot = slot
            autoDetectionMessage = String(localized: .activeDataSim(slot.title, descriptor(for: slot).shortName))
            applyAutoSelectedSlotIfNeeded()
            return
        }
        autoDetectedSlot = nil
        autoDetectionMessage = String(localized: .couldNotDetectActiveDataSimSelectASlotManually)
    }

    private func applyAutoSelectedSlotIfNeeded() {
        guard !slotWasManuallySelected, !isWorking, let detected = autoDetectedSlot, detected != selectedSlot else { return }
        setSelectedSlot(detected)
    }

    // MARK: - User Actions

    private func setSelectedSlot(_ slot: CarrierSlot) {
        selectedSlot = slot
        status = statusBySlot[slot]
        if persistPreferences { defaults.set(slot.rawValue, forKey: Key.slot) }
    }

    func selectSlot(_ slot: CarrierSlot) {
        guard !isWorking else { return }
        slotWasManuallySelected = true
        if slot != selectedSlot {
            setSelectedSlot(slot)
            feedbackEvent = .selection(UUID())
        }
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
        next[slot] = result.status
        next[slot.other] = other
        adopt(next)
        return result
    }

    func setBundleLinksLocked(_ locked: Bool) {
        Task { await setBundleLinksLockedNow(locked) }
    }

    func setBundleLinksLockedNow(_ locked: Bool) async {
        await waitForPendingRefresh()
        guard !isWorking, status?.accessReady == true, isDirectoryLocked != locked else { return }
        let slot = selectedSlot
        let result = await performWrite(slot: slot) { dir, _ in
            CarrierEngine.setBundleLinksLocked(directoryPath: dir, locked: locked, linkName: slot.linkName)
        }
        if result.ok {
            feedbackEvent = .selection(UUID())
        } else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(
                title: locked ? String(localized: .lockFailed) : String(localized: .unlockFailed),
                message: formatFailure(result, slot: slot)
            )
        }
    }

    func performSwitch(to target: CarrierTarget) {
        Task { await performSwitchNow(to: target) }
    }

    func performSwitchNow(to target: CarrierTarget) async {
        await waitForPendingRefresh()
        guard canSwitch(to: target) else { return }
        let slot = selectedSlot
        let lock = lockAfterSwitch
        let backup = "\(slot.linkName).carrierswitch-\(CSDateFormatters.backupName.string(from: Date()))-\(UUID().uuidString.prefix(6)).bak"
        switchingTarget = target
        defer { switchingTarget = nil }

        let result = await performWrite(slot: slot) { dir, roots in
            CarrierEngine.switchLink(
                directoryPath: dir,
                linkName: slot.linkName,
                targets: roots?[target] ?? target.spec.paths,
                backupName: backup,
                lockDirectory: lock
            )
        }
        if result.ok {
            if let name = result.backupName, let prev = result.previousTarget {
                replaceBackupRecord(BackupRecord(
                    name: name,
                    target: prev,
                    originalDirectoryMode: result.directoryModeBefore,
                    createdAt: Date(),
                    slot: slot
                ))
            }
            feedbackEvent = .success(UUID())
            operationSummary = OperationSummary(
                kind: .switched,
                slot: slot,
                result: result,
                warnings: result.warnings.map(formatWarning)
            )
        } else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(title: String(localized: .switchFailed), message: formatFailure(result, slot: slot))
        }
    }

    func restoreBackup(named name: String) {
        Task { await restoreBackupNow(named: name) }
    }

    func restoreBackupNow(named name: String) async {
        await waitForPendingRefresh()
        guard !isWorking, let item = backups.first(where: { $0.name == name }) else { return }
        let slot = selectedSlot
        let mode = restoreDirectoryMode(for: item)
        let result = await performWrite(slot: slot) { dir, _ in
            CarrierEngine.restoreBackup(
                directoryPath: dir,
                linkName: slot.linkName,
                backupName: name,
                restoreDirectoryMode: mode
            )
        }
        if result.ok {
            if let saved = result.savedCurrentAs, let prev = result.previousTarget {
                replaceBackupRecord(BackupRecord(
                    name: saved,
                    target: prev,
                    originalDirectoryMode: result.directoryModeAfter,
                    createdAt: Date(),
                    slot: slot
                ))
            }
            feedbackEvent = .success(UUID())
            operationSummary = OperationSummary(
                kind: .restored,
                slot: slot,
                result: result,
                warnings: result.warnings.map(formatWarning)
            )
        } else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(title: String(localized: .restoreFailed), message: formatFailure(result, slot: slot))
        }
    }

    func deleteBackups(named names: [String]) async -> ModelAlert? {
        await waitForPendingRefresh()
        guard !names.isEmpty, !isWorking else { return nil }
        let slot = selectedSlot
        let result = await performWrite(slot: slot) { dir, _ in
            CarrierEngine.deleteBackups(directoryPath: dir, linkName: slot.linkName, backupNames: names)
        }
        if !result.ok {
            feedbackEvent = .error(UUID())
            return ModelAlert(title: String(localized: .deleteFailed), message: formatFailure(result, slot: slot))
        }
        feedbackEvent = .selection(UUID())
        let warnings = result.warnings.map(formatWarning)
        return warnings.isEmpty
            ? nil
            : ModelAlert(title: String(localized: .deletedWithWarnings), message: warnings.joined(separator: "\n"))
    }

    func setCarrierFolder(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        let accepted = wq_hotdog_set_carrier_url(url)
        if accessed { url.stopAccessingSecurityScopedResource() }
        if accepted {
            wq_hotdog_reset()
            refresh()
        } else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(
                title: String(localized: .invalidFolder),
                message: String(localized: .chooseARegularFolderUnderOnMyIPhoneRatherThanASystemDirectory)
            )
        }
    }

    func resetAccessCache() async -> ModelAlert? {
        await waitForPendingRefresh()
        guard !isWorking else { return nil }
        wq_hotdog_reset()

        var errorText: NSString?
        let hasAppGroup = status?.appGroupIdentifier != nil
        let cacheResetOK = !hasAppGroup || wq_reset_access_cache(&errorText)
        await refreshNow()

        if !cacheResetOK {
            feedbackEvent = .error(UUID())
            return ModelAlert(
                title: String(localized: .resetFailed),
                message: (errorText as String?) ?? String(localized: .couldNotResetTheAccessCache)
            )
        }
        feedbackEvent = .success(UUID())
        return nil
    }

    static func redactDiagnostics(_ text: String) -> String {
        let pattern = #"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#
        return text.replacingOccurrences(of: pattern, with: "<redacted-uuid>", options: .regularExpression)
    }

    static func maskIdentifier(_ identifier: String?) -> String {
        guard let identifier, !identifier.isEmpty else { return "—" }
        guard identifier.count > 4 else { return "••••" }
        return "••••" + identifier.suffix(4)
    }

    func loadDiagnosticsText() async -> String {
        var lines = ["CarrierSwitch Diagnostics"]
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
            lines.append("App \(v) (\(b))")
        }
        lines.append("")
        lines += diagnosticRows.map { "\($0.title): \($0.value)" }
        lines.append("dataServiceIdentifier: \(Self.maskIdentifier(dataServiceIdentifierProvider()))")
        lines.append("linkTarget: \(status?.linkTarget ?? "—")")
        if let err = statusAccessErrorText { lines.append("accessError: \(err)") }
        lines += await engine.statLines(linkName: selectedSlot.linkName)
        lines += ["", "— Access log (tail) —"]
        let log = accessLogTail(maxLines: DiagnosticsLimits.exportLineCount)
        lines.append(log.isEmpty ? "(empty)" : log)
        return Self.redactDiagnostics(lines.joined(separator: "\n"))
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
        case .invalidPath(let d): return String(localized: .invalidTargetOrDirectoryPath) + detail(d)
        case .invalidLinkName: return String(localized: .unsupportedSlotLinkName)
        case .invalidBackupName: return String(localized: .invalidBackupFilename)
        case .directoryMissing: return String(localized: .bundleLinksDirectoryNotFound)
        case .directoryNotFolder: return String(localized: .bundleLinksPathIsNotADirectory)
        case .accessDenied(let d): return String(localized: .permissionDeniedForBundleLinks) + detail(d)
        case .linkMissing: return String(localized: .notFoundNoChangesWereMade(slot.linkName))
        case .linkNotSymlink: return String(localized: .isNotASymbolicLinkNoChangesWereMade(slot.linkName))
        case .backupExists(let d): return String(localized: .backupFileAlreadyExists) + detail(d)
        case .backupNotFound: return String(localized: .backupNotFoundOrIsNoLongerAValidSymbolicLink)
        case .targetMissing(let d): return String(localized: .targetCarrierBundleNotFound) + detail(d)
        case .unlockFailed(let d): return String(localized: .couldNotTemporarilyUnlockBundleLinks) + detail(d)
        case .backupRenameFailed(let d): return String(localized: .couldNotBackUpTheCurrentSymbolicLink) + detail(d)
        case .symlinkCreateFailed(let d): return String(localized: .couldNotCreateTheNewSymbolicLink) + detail(d)
        case .linkActivateFailed(let d): return String(localized: .couldNotActivateTheNewSymbolicLink) + detail(d)
        case .verifyMismatch: return String(localized: .verificationFailedAfterWritingRollbackWasAttempted)
        case .restoreFailed(let d): return String(localized: .couldNotRestoreTheSelectedBackup) + detail(d)
        case .deleteFailed(let del, let tot): return String(localized: .deletedBackupSFailed(del, tot - del))
        case .chmodFailed(let d): return String(localized: .couldNotUpdateBundleLinksPermissions) + detail(d)
        }
    }

    private func formatWarning(_ warning: EngineWarning) -> String {
        switch warning {
        case .unverifiedTarget(let d): return String(localized: .targetCouldNotBePreVerifiedSymlinkWasWrittenInOrder(d))
        case .pruneSkipped: return String(localized: .couldNotConfirmTheNewestBackupOlderAutomaticBackupsWereKept)
        case .pruneItemFailed(let n, let r): return String(localized: .couldNotRemoveOldBackup(n, r))
        case .lockFailed(let d): return String(localized: .operationSucceededButLockingBundleLinksFailed(d))
        case .modeRestoreFailed(let d): return String(localized: .couldNotRestoreDirectoryPermissions(d))
        case .rollbackLinkChanged: return String(localized: .theSymlinkChangedDuringRollbackAndWasLeftUntouchedCheckBackups)
        case .rollbackFailed(let d): return String(localized: .rollbackDidNotComplete(d))
        case .deleteItemFailed(let n, let r): return String(localized: .couldNotDeleteBackup(n, r))
        }
    }

    private func formatFailure(_ result: OperationResult, slot: CarrierSlot) -> String {
        var parts = [result.error.map { formatError($0, slot: slot) } ?? String(localized: .operationFailed)]
        if result.rollbackAttempted {
            parts.append(
                result.rollbackSucceeded
                    ? String(localized: .changesWereRolledBackAutomatically)
                    : String(localized: .automaticRollbackDidNotCompleteVerifyTheCurrentSymlink)
            )
        }
        let warnings = result.warnings.map(formatWarning)
        if !warnings.isEmpty { parts.append(warnings.joined(separator: "\n")) }
        if case .unlockFailed = result.error {
            let writableMode = DirectoryMode.format(DirectoryMode.writable)
            parts.append(String(localized: .bundleLinksIsCurrentlyReadOnlyRestorePermissionsToInAFileManagerAndDisableLockAfterSwitchBeforeRetrying(writableMode)))
        }
        return parts.joined(separator: "\n\n")
    }

    static func linkKindText(_ kind: LinkKind) -> String {
        switch kind {
        case .missing: return String(localized: .missing)
        case .symbolicLink: return String(localized: .symbolicLink)
        case .directory: return String(localized: .directory)
        case .regularFile: return String(localized: .regularFile)
        case .other: return String(localized: .other)
        }
    }

    static func carrierStateText(_ state: WQHotdogCarrierState) -> String {
        switch state {
        case .missing: return String(localized: .notConfigured)
        case .unchecked: return String(localized: .unverified)
        case .ready: return String(localized: .ready)
        @unknown default: return String(localized: .unknown)
        }
    }
}
