import Foundation
import Observation
import WQAccess

#if canImport(UIKit)
    import UIKit
#endif

enum CarrierTarget: String, CaseIterable, Identifiable, Sendable {
    struct Metadata: Sendable {
        let paths: [POSIXPath]
        let title: String
        let fullName: String
        let shortName: String
        let code: String
        let subtitle: String
    }

    case cmcc
    case cmhk
    case ctm
    case nonPublic

    var id: String { rawValue }

    var metadata: Metadata {
        switch self {
        case .cmcc:
            let title = String(localized: .chinaMobile)
            return Metadata(
                paths: [CarrierPaths.cmcc, CarrierPaths.cmccNamed],
                title: title,
                fullName: title,
                shortName: "CMCC",
                code: "46000",
                subtitle: String(localized: .mainlandChina)
            )
        case .cmhk:
            return Metadata(
                paths: [CarrierPaths.cmhk, CarrierPaths.cmhkNamed],
                title: "CMHK",
                fullName: "CMHK",
                shortName: "CMHK",
                code: "45412",
                subtitle: String(localized: .chinaMobileHongKong)
            )
        case .ctm:
            return Metadata(
                paths: [CarrierPaths.ctm, CarrierPaths.ctmNamed],
                title: "CTM",
                fullName: "CTM",
                shortName: "CTM",
                code: "45501",
                subtitle: String(localized: .macau)
            )
        case .nonPublic:
            return Metadata(
                paths: [CarrierPaths.nonPublic],
                title: "NonPublic",
                fullName: "NonPublicNetwork",
                shortName: "NonPublic",
                code: String(localized: .generic),
                subtitle: String(localized: .recommendedForQualcommModems)
            )
        }
    }

    var primaryBundleFileName: String {
        metadata.paths.last?.lastComponent ?? ""
    }

    static func from(path: String?) -> CarrierTarget? {
        guard let component = lastComponent(of: path) else {
            return nil
        }
        return allCases.first { target in
            target.metadata.paths.contains { $0.lastComponent == component }
        }
    }

    static func lastComponent(of path: String?) -> String? {
        guard let path, !path.isEmpty else {
            return nil
        }
        if let parsed = POSIXPath(path) {
            return parsed.lastComponent == "/" ? nil : parsed.lastComponent
        }
        return path.split(separator: "/").last.map(String.init)
    }
}

struct CarrierDescriptor: Equatable, Sendable {
    let shortName: String
    let fullName: String
    let code: String
    let isKnown: Bool

    var summary: String {
        isKnown ? "\(fullName) (\(code))" : fullName
    }

    static func from(target: CarrierTarget) -> CarrierDescriptor {
        let meta = target.metadata
        return CarrierDescriptor(shortName: meta.shortName, fullName: meta.fullName, code: meta.code, isKnown: true)
    }

    static func describe(_ path: String?) -> CarrierDescriptor {
        if let target = CarrierTarget.from(path: path) {
            return from(target: target)
        }
        guard let name = CarrierTarget.lastComponent(of: path) else {
            return CarrierDescriptor(
                shortName: String(localized: .unknown),
                fullName: String(localized: .unknown),
                code: String(localized: .notDetected),
                isKnown: false
            )
        }
        return CarrierDescriptor(
            shortName: name,
            fullName: name,
            code: String(localized: .customPath),
            isKnown: true
        )
    }
}

struct BackupRecord: Codable, Equatable, Sendable {
    let name: String
    let target: String
    let originalDirectoryMode: DirectoryMode
    let createdAt: Date
    let slot: CarrierSlot
}

struct ModelAlert: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

struct OperationSummary: Identifiable, Equatable {
    enum Kind: Equatable {
        case switched
        case restored
    }

    let id = UUID()
    let kind: Kind
    let slot: CarrierSlot
    let previousTarget: String?
    let resultingTarget: String?
    let directoryModeAfter: DirectoryMode?
    let backupName: String?
    let savedCurrentAs: String?
    let warnings: [String]

    init(kind: Kind, slot: CarrierSlot, result: OperationResult) {
        self.kind = kind
        self.slot = slot
        self.previousTarget = result.swap?.previousTarget
        self.resultingTarget = result.swap?.resultingTarget
        self.directoryModeAfter = result.directoryModeAfter
        self.backupName = result.swap?.backupName
        self.savedCurrentAs = result.swap?.savedCurrentAs
        self.warnings = result.warnings.map(\.localizedMessage)
    }

    var before: String {
        CarrierDescriptor.describe(previousTarget).summary
    }

    var after: String {
        CarrierDescriptor.describe(resultingTarget).summary
    }

    var title: String {
        kind == .switched ? String(localized: .switched) : String(localized: .restored)
    }

    var directoryModeString: String {
        directoryModeAfter?.octalString ?? "—"
    }

    var message: String {
        let name = CarrierDescriptor.describe(resultingTarget).fullName
        return kind == .switched
            ? String(localized: .nowPointsTo(slot.title, name))
            : String(localized: .hasBeenRestoredTo(slot.title, name))
    }
}

struct DiagnosticRow: Identifiable, Equatable {
    enum Tone: Equatable {
        case neutral
        case positive
        case warning
        case muted
    }

    var id: String { title }
    let title: String
    let value: String
    let tone: Tone
    let monospaced: Bool

    init(_ title: String, _ value: String, tone: Tone = .neutral, mono: Bool = false) {
        self.title = title
        self.value = value
        self.tone = tone
        self.monospaced = mono
    }
}

struct DataSlotDetection: Equatable, Sendable {
    let slot: CarrierSlot?
    let source: String
    let detail: String

    static func slot(fromServiceID serviceID: String) -> CarrierSlot? {
        guard serviceID.count == 16,
            serviceID.allSatisfy(\.isHexDigit),
            let value = Int(serviceID.dropFirst(8), radix: 16)
        else {
            return nil
        }
        return CarrierSlot(rawValue: value)
    }

    static func system() -> DataSlotDetection {
        #if os(iOS)
            let raw = CSDetectActiveDataSlot()
            if let slot = CarrierSlot(rawValue: raw.slot) {
                return DataSlotDetection(slot: slot, source: raw.source, detail: raw.detail)
            }
            if let serviceID = CSCurrentDataServiceIdentifier(), let slot = slot(fromServiceID: serviceID) {
                return DataSlotDetection(slot: slot, source: "service-identifier-instance", detail: "")
            }
            return DataSlotDetection(slot: nil, source: raw.source, detail: raw.detail)
        #else
            return DataSlotDetection(slot: nil, source: "host", detail: "")
        #endif
    }
}

struct AccessSnapshot: Equatable, Sendable {
    let worseQueryAvailable: Bool
    let appGroup: String?
    let hotdogStatus: String
    let hotdogCarrierState: WQHotdogCarrierState
    let logTail: String

    static func capture(maxLogLines: Int = 80) -> AccessSnapshot {
        let rawLog = wq_log_text()
        let tail =
            rawLog.isEmpty
            ? ""
            : rawLog.split(separator: "\n", omittingEmptySubsequences: false).suffix(maxLogLines).joined(
                separator: "\n")
        return AccessSnapshot(
            worseQueryAvailable: wq_worse_query_available(),
            appGroup: wq_app_group(),
            hotdogStatus: wq_hotdog_status(),
            hotdogCarrierState: wq_hotdog_carrier_state(),
            logTail: tail
        )
    }
}

enum FeedbackEvent: Equatable {
    case success(UUID)
    case error(UUID)
    case selection(UUID)
}

private actor SerialEngineRunner {
    func run<T: Sendable>(_ work: @Sendable () -> T) -> T {
        work()
    }
}

@Observable
@MainActor
final class CarrierSwitchModel {
    enum Activity: Equatable {
        case idle
        case refreshing
        case switching(CarrierTarget)
        case working

        var isRefreshing: Bool { self == .refreshing }
        var isWorking: Bool {
            switch self {
            case .switching, .working:
                return true
            case .idle, .refreshing:
                return false
            }
        }
        var switchingTarget: CarrierTarget? {
            if case .switching(let target) = self {
                return target
            }
            return nil
        }
    }

    struct Environment: Sendable {
        var detectDataSlot: @Sendable () -> DataSlotDetection
        var deviceDescription: String
        var dataServiceIdentifier: @Sendable () -> String?
        var captureAccessSnapshot: @Sendable (Int) -> AccessSnapshot
        var setTransferFolder: @Sendable (URL) -> Bool
        var resetAccessCache: @Sendable () -> String?

        @MainActor
        static func live() -> Environment {
            let device: String
            #if canImport(UIKit)
                device = "iOS \(UIDevice.current.systemVersion) (\(UIDevice.current.model))"
            #else
                device = "macOS"
            #endif
            return Environment(
                detectDataSlot: DataSlotDetection.system,
                deviceDescription: device,
                dataServiceIdentifier: {
                    #if os(iOS)
                        CSCurrentDataServiceIdentifier()
                    #else
                        nil
                    #endif
                },
                captureAccessSnapshot: { AccessSnapshot.capture(maxLogLines: $0) },
                setTransferFolder: { url in
                    let accessed = url.startAccessingSecurityScopedResource()
                    let accepted = wq_hotdog_set_carrier_url(url)
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                    if accepted {
                        wq_clear_grants()
                    }
                    return accepted
                },
                resetAccessCache: {
                    wq_clear_grants()
                    wq_hotdog_reset()
                    var errorText: NSString?
                    let ok = wq_app_group() == nil || wq_reset_access_cache(&errorText)
                    return ok ? nil : ((errorText as String?) ?? "")
                }
            )
        }
    }

    private(set) var statusBySlot: [CarrierSlot: WorkspaceStatus] = [:]
    private(set) var accessSnapshot: AccessSnapshot?
    private(set) var activity: Activity = .idle
    private(set) var backupRecords: [BackupRecord] = []
    private(set) var selectedSlot: CarrierSlot = .one
    private(set) var slotDetection: DataSlotDetection?
    private(set) var feedbackEvent: FeedbackEvent?

    var lockAfterSwitch = true {
        didSet {
            if lockAfterSwitch != oldValue {
                defaults?.set(lockAfterSwitch, forKey: Key.lock)
            }
        }
    }

    var alert: ModelAlert?
    var operationSummary: OperationSummary?

    @ObservationIgnored private let runner = SerialEngineRunner()
    @ObservationIgnored private let engine: CarrierEngine
    @ObservationIgnored private let targetRoots: [CarrierTarget: [POSIXPath]]?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var slotWasManuallySelected = false
    @ObservationIgnored private var activeRefreshTask: Task<Void, Never>?

    private enum Key {
        static let backups = "carrierswitch.backupRecords.v2"
        static let slot = "carrierswitch.selectedSlot.v1"
        static let lock = "carrierswitch.lockAfterSwitch.v1"
    }

    init(
        directory: POSIXPath = CarrierPaths.bundleLinks,
        targetRoots: [CarrierTarget: [POSIXPath]]? = nil,
        defaults: UserDefaults? = .standard,
        initialBackupRecords: [BackupRecord]? = nil,
        environment: Environment? = nil
    ) {
        self.engine = CarrierEngine(directory: directory)
        self.targetRoots = targetRoots
        self.defaults = defaults
        self.environment = environment ?? Environment.live()

        if let defaults {
            if let savedSlot = CarrierSlot(rawValue: defaults.integer(forKey: Key.slot)) {
                selectedSlot = savedSlot
            }
            if defaults.object(forKey: Key.lock) != nil {
                lockAfterSwitch = defaults.bool(forKey: Key.lock)
            }
            if let data = defaults.data(forKey: Key.backups),
                let decoded = try? JSONDecoder().decode([BackupRecord].self, from: data)
            {
                backupRecords = decoded
            }
        }

        if let initialBackupRecords {
            backupRecords = initialBackupRecords
        }
    }

    // MARK: - Derived State

    var directory: POSIXPath { engine.directory }
    var deviceDescription: String { environment.deviceDescription }
    var isRefreshing: Bool { activity.isRefreshing }
    var isWorking: Bool { activity.isWorking }
    var switchingTarget: CarrierTarget? { activity.switchingTarget }
    var status: WorkspaceStatus? { statusBySlot[selectedSlot] }
    var currentTarget: CarrierTarget? { CarrierTarget.from(path: status?.linkTarget) }
    var currentDescriptor: CarrierDescriptor { CarrierDescriptor.describe(status?.linkTarget) }
    var isDirectoryLocked: Bool { status?.directoryLocked ?? false }
    var backups: [BackupItem] { status?.backups ?? [] }
    var backupRecord: BackupRecord? { backupRecords.first { $0.slot == selectedSlot } }
    var activeBackup: BackupItem? {
        backupRecord.flatMap { rec in backups.first { $0.name == rec.name } } ?? backups.first
    }
    var isLinkHealthy: Bool { status?.isLinkHealthy ?? false }
    var statusAccessErrorText: String? { status?.accessError?.localizedMessage }
    var accessLogTail: String { accessSnapshot?.logTail ?? "" }

    var autoDetectedSlot: CarrierSlot? {
        status?.accessReady == true ? slotDetection?.slot : nil
    }

    func canSwitch(to target: CarrierTarget) -> Bool {
        isLinkHealthy && target != currentTarget && activity == .idle
    }

    var oldAutomaticBackups: [BackupItem] {
        let automatic = backups.filter(\.isAutomatic)
        guard let newest = automatic.first(where: { $0.name == backupRecord?.name }) ?? automatic.first else {
            return []
        }
        return automatic.filter { $0.name != newest.name }
    }

    func restoreDirectoryMode(for item: BackupItem, in slot: CarrierSlot? = nil) -> DirectoryMode {
        let targetSlot = slot ?? selectedSlot
        let record = backupRecords.first { $0.slot == targetSlot }
        if record?.name == item.name {
            return record?.originalDirectoryMode ?? .writable
        }
        return .writable
    }

    func backupCreatedDate(for item: BackupItem) -> Date {
        if backupRecord?.name == item.name {
            return backupRecord?.createdAt ?? item.savedAt
        }
        return item.savedAt
    }

    // MARK: - Lifecycle & Actions

    func start() {
        guard !didStart else {
            return
        }
        didStart = true
        Task { await refresh() }
    }

    func refresh() async {
        guard !isWorking else {
            return
        }
        if let existing = activeRefreshTask {
            await existing.value
            return
        }

        let engine = self.engine
        let detect = environment.detectDataSlot
        let captureSnapshot = environment.captureAccessSnapshot

        let task = Task {
            activity = .refreshing
            defer {
                if activity == .refreshing {
                    activity = .idle
                }
                activeRefreshTask = nil
            }
            let (statuses, detection, snapshot) = await runner.run {
                let inspected = Dictionary(
                    uniqueKeysWithValues: CarrierSlot.allCases.map { slot in
                        (slot, engine.inspect(slot: slot))
                    }
                )
                return (inspected, detect(), captureSnapshot(80))
            }
            adopt(statuses)
            accessSnapshot = snapshot
            slotDetection = detection

            if status?.accessReady == true,
                let slot = detection.slot,
                !slotWasManuallySelected,
                !isWorking,
                slot != selectedSlot
            {
                setSelectedSlot(slot)
            }
        }
        activeRefreshTask = task
        await task.value
    }

    func selectSlot(_ slot: CarrierSlot) {
        guard !isWorking else {
            return
        }
        slotWasManuallySelected = true
        if slot != selectedSlot {
            setSelectedSlot(slot)
            feedbackEvent = .selection(UUID())
        }
    }

    func setBundleLinksLocked(_ locked: Bool) async {
        let slot = selectedSlot
        guard
            let result = await runSlotWrite(
                slot: slot,
                activity: .working,
                precondition: { slotStatus in
                    slotStatus?.accessReady == true && slotStatus?.directoryLocked != locked
                },
                operation: { engine, targetSlot in
                    engine.setBundleLinksLocked(locked, slot: targetSlot)
                }
            )
        else {
            return
        }

        if result.ok {
            feedbackEvent = .selection(UUID())
        } else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(
                title: locked ? String(localized: .lockFailed) : String(localized: .unlockFailed),
                message: result.formattedFailure
            )
        }
    }

    func performSwitch(to target: CarrierTarget) async {
        let slot = selectedSlot
        slotWasManuallySelected = true
        let lock = lockAfterSwitch
        let targets = targetRoots?[target] ?? target.metadata.paths
        let backupName = BackupNaming.makeSwitchBackupName(for: slot)

        guard
            let result = await runSlotWrite(
                slot: slot,
                activity: .switching(target),
                precondition: { slotStatus in
                    slotStatus?.isLinkHealthy == true
                        && CarrierTarget.from(path: slotStatus?.linkTarget) != target
                },
                operation: { engine, targetSlot in
                    engine.switchLink(
                        slot: targetSlot,
                        targets: targets,
                        backupName: backupName,
                        lockDirectory: lock
                    )
                }
            )
        else {
            return
        }

        finishSwap(result, kind: .switched, slot: slot, failTitle: String(localized: .switchFailed))
    }

    func restoreBackup(named name: String) async {
        let slot = selectedSlot
        slotWasManuallySelected = true

        guard
            let result = await runSlotWrite(
                slot: slot,
                activity: .working,
                prepare: { slotStatus in
                    guard let item = slotStatus?.backups.first(where: { $0.name == name }) else {
                        return nil
                    }
                    return restoreDirectoryMode(for: item, in: slot)
                },
                operation: { engine, targetSlot, mode in
                    engine.restoreBackup(slot: targetSlot, backupName: name, restoreDirectoryMode: mode)
                }
            )
        else {
            return
        }

        finishSwap(result, kind: .restored, slot: slot, failTitle: String(localized: .restoreFailed))
    }

    func deleteBackups(named names: [String]) async {
        let slot = selectedSlot
        guard !names.isEmpty else {
            return
        }
        slotWasManuallySelected = true

        guard
            let result = await runSlotWrite(
                slot: slot,
                activity: .working,
                precondition: { _ in true },
                operation: { engine, targetSlot in
                    engine.deleteBackups(slot: targetSlot, backupNames: names)
                }
            )
        else {
            return
        }

        guard result.ok else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(title: String(localized: .deleteFailed), message: result.formattedFailure)
            return
        }

        feedbackEvent = .selection(UUID())
        let warnings = result.warnings.map(\.localizedMessage)
        if !warnings.isEmpty {
            alert = ModelAlert(
                title: String(localized: .deletedWithWarnings),
                message: warnings.joined(separator: "\n")
            )
        }
    }

    func setTransferFolder(_ url: URL) async {
        await activeRefreshTask?.value
        guard !isWorking else {
            return
        }

        let apply = environment.setTransferFolder
        activity = .working
        let accepted = await runner.run { apply(url) }
        activity = .idle

        if accepted {
            await refresh()
        } else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(
                title: String(localized: .invalidFolder),
                message: String(localized: .chooseARegularFolderUnderOnMyIPhoneRatherThanASystemDirectory)
            )
        }
    }

    func resetAccessCache() async {
        await activeRefreshTask?.value
        guard !isWorking else {
            return
        }

        let reset = environment.resetAccessCache
        activity = .working
        let errorMessage = await runner.run { reset() }
        activity = .idle

        await refresh()
        if let errorMessage {
            feedbackEvent = .error(UUID())
            let message =
                errorMessage.isEmpty
                ? String(localized: .couldNotResetTheAccessCache)
                : errorMessage
            alert = ModelAlert(title: String(localized: .resetFailed), message: message)
        } else {
            feedbackEvent = .success(UUID())
        }
    }

    static func markerTone(for state: WQHotdogCarrierState, accessReady: Bool) -> DiagnosticRow.Tone {
        switch state {
        case .ready:
            return .positive
        case .unchecked:
            return .neutral
        case .missing:
            return accessReady ? .muted : .warning
        @unknown default:
            return .muted
        }
    }

    static func redactDiagnostics(_ text: String) -> String {
        text.replacing(
            /[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/,
            with: "<redacted-uuid>"
        )
    }

    func loadDiagnosticsText() async -> String {
        let engine = self.engine
        let slot = selectedSlot
        let captureSnapshot = environment.captureAccessSnapshot
        let serviceIDProvider = environment.dataServiceIdentifier

        let (snapshot, statLines, serviceID) = await runner.run {
            (
                captureSnapshot(200),
                engine.diagnosticStatLines(slot: slot),
                serviceIDProvider()
            )
        }
        accessSnapshot = snapshot

        var lines = ["CarrierSwitch Diagnostics"]
        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        {
            lines.append("App \(version) (\(build))")
        }
        lines += [""] + diagnosticRows.map { "\($0.title): \($0.value)" }

        let maskedID: String
        if let serviceID, !serviceID.isEmpty {
            maskedID = serviceID.count > 4 ? "••••" + serviceID.suffix(4) : "••••"
        } else {
            maskedID = "—"
        }
        lines += [
            "dataServiceIdentifier: \(maskedID)",
            "linkTarget: \(status?.linkTarget ?? "—")",
        ]
        if let error = statusAccessErrorText {
            lines.append("accessError: \(error)")
        }
        lines += statLines
        lines += ["", "— Access log (tail) —", snapshot.logTail.isEmpty ? "(empty)" : snapshot.logTail]
        return Self.redactDiagnostics(lines.joined(separator: "\n"))
    }

    // MARK: - Internal Helpers

    private func adopt(_ statuses: [CarrierSlot: WorkspaceStatus]) {
        statusBySlot = statuses
        let survivors = backupRecords.filter { rec in
            guard let slotStatus = statuses[rec.slot], slotStatus.accessReady else {
                return true
            }
            return slotStatus.backups.contains { $0.name == rec.name }
        }
        if survivors.count != backupRecords.count {
            backupRecords = survivors
            saveBackupRecords()
        }
    }

    private func setSelectedSlot(_ slot: CarrierSlot) {
        selectedSlot = slot
        defaults?.set(slot.rawValue, forKey: Key.slot)
    }

    private func runSlotWrite(
        slot: CarrierSlot,
        activity nextActivity: Activity,
        precondition: (WorkspaceStatus?) -> Bool,
        operation: @escaping @Sendable (CarrierEngine, CarrierSlot) -> OperationResult
    ) async -> OperationResult? {
        await runSlotWrite(
            slot: slot,
            activity: nextActivity,
            prepare: { precondition($0) ? () : nil },
            operation: { engine, targetSlot, _ in operation(engine, targetSlot) }
        )
    }

    private func runSlotWrite<Prepared: Sendable>(
        slot: CarrierSlot,
        activity nextActivity: Activity,
        prepare: (WorkspaceStatus?) -> Prepared?,
        operation: @escaping @Sendable (CarrierEngine, CarrierSlot, Prepared) -> OperationResult
    ) async -> OperationResult? {
        await activeRefreshTask?.value
        let slotStatus = statusBySlot[slot]
        guard !isWorking, let prepared = prepare(slotStatus) else {
            return nil
        }

        let engine = self.engine
        let needOtherInspect = statusBySlot[slot.other] == nil
        let captureSnapshot = environment.captureAccessSnapshot

        activity = nextActivity
        let (result, fetchedOther, snapshot) = await runner.run {
            let result = operation(engine, slot, prepared)
            let other = needOtherInspect ? engine.inspect(slot: slot.other) : nil
            return (result, other, captureSnapshot(80))
        }
        activity = .idle

        var next = statusBySlot
        next[slot] = result.status
        if let fetchedOther {
            next[slot.other] = fetchedOther
        } else if let existingOther = next[slot.other] {
            next[slot.other] = existingOther.updatingDirectoryAccess(from: result.status)
        }
        adopt(next)
        accessSnapshot = snapshot
        return result
    }

    private func finishSwap(
        _ result: OperationResult,
        kind: OperationSummary.Kind,
        slot: CarrierSlot,
        failTitle: String
    ) {
        guard result.ok else {
            feedbackEvent = .error(UUID())
            alert = ModelAlert(title: failTitle, message: result.formattedFailure)
            return
        }

        let recordedName = kind == .switched ? result.swap?.backupName : result.swap?.savedCurrentAs
        if let name = recordedName, let previous = result.swap?.previousTarget {
            backupRecords.removeAll { $0.slot == slot }
            backupRecords.append(
                BackupRecord(
                    name: name,
                    target: previous,
                    originalDirectoryMode: result.directoryModeBefore ?? .writable,
                    createdAt: Date(),
                    slot: slot
                )
            )
            saveBackupRecords()
        }
        feedbackEvent = .success(UUID())
        operationSummary = OperationSummary(kind: kind, slot: slot, result: result)
    }

    private func saveBackupRecords() {
        guard let defaults, let data = try? JSONEncoder().encode(backupRecords) else {
            return
        }
        defaults.set(data, forKey: Key.backups)
    }
}
