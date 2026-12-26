import CarrierTelephony
import Foundation
import Observation
import WQAccess

#if canImport(UIKit)
    import UIKit
#endif

public enum CarrierTarget: String, CaseIterable, Identifiable, Sendable {
    case cmcc
    case cmhk
    case ctm
    case nonPublic

    public var id: String { rawValue }

    public var defaultPaths: [POSIXPath] {
        switch self {
        case .cmcc:
            return [
                .constant("/System/Library/Carrier Bundles/iPhone/46000"),
                .constant("/System/Library/Carrier Bundles/iPhone/CMCC_cn.bundle"),
            ]
        case .cmhk:
            return [
                .constant("/System/Library/Carrier Bundles/iPhone/45412"),
                .constant("/System/Library/Carrier Bundles/iPhone/CMCC_hk.bundle"),
            ]
        case .ctm:
            return [
                .constant("/System/Library/Carrier Bundles/iPhone/45501"),
                .constant("/System/Library/Carrier Bundles/iPhone/CTM_mo.bundle"),
            ]
        case .nonPublic:
            return [
                .constant("/System/Library/Carrier Bundles/iPhone/NonPublicNetwork.bundle")
            ]
        }
    }

    public var shortName: String {
        switch self {
        case .cmcc:
            return "CMCC"
        case .cmhk:
            return "CMHK"
        case .ctm:
            return "CTM"
        case .nonPublic:
            return "NonPublic"
        }
    }

    public var primaryBundleFileName: String {
        defaultPaths.last?.lastComponent ?? ""
    }

    public static func from(path: String?) -> CarrierTarget? {
        guard let component = lastComponent(of: path) else {
            return nil
        }
        return allCases.first { target in
            target.defaultPaths.contains { $0.lastComponent == component }
        }
    }

    public static func lastComponent(of path: String?) -> String? {
        guard let path, !path.isEmpty else {
            return nil
        }
        if let parsed = POSIXPath(path) {
            return parsed.lastComponent == "/" ? nil : parsed.lastComponent
        }
        return path.split(separator: "/").last.map(String.init)
    }
}

public enum CarrierDescriptor: Equatable, Sendable {
    case known(CarrierTarget)
    case custom(String)
    case unknown

    public static func describe(_ path: String?) -> CarrierDescriptor {
        if let target = CarrierTarget.from(path: path) {
            return .known(target)
        }
        guard let name = CarrierTarget.lastComponent(of: path) else {
            return .unknown
        }
        return .custom(name)
    }
}

public struct BackupRecord: Codable, Equatable, Sendable {
    public let name: String
    public let originalDirectoryMode: DirectoryMode
    public let createdAt: Date
    public let slot: CarrierSlot

    public init(name: String, originalDirectoryMode: DirectoryMode, createdAt: Date, slot: CarrierSlot) {
        self.name = name
        self.originalDirectoryMode = originalDirectoryMode
        self.createdAt = createdAt
        self.slot = slot
    }
}

public struct ModelAlert: Identifiable, Equatable {
    public let id = UUID()
    public let title: String
    public let message: String

    public init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

public struct OperationSummary: Identifiable, Equatable {
    public enum Kind: Equatable {
        case switched(savedBackup: String)
        case restored(restoredBackup: String, savedPreviousAs: String?)
    }

    public let id = UUID()
    public let kind: Kind
    public let slot: CarrierSlot
    public let previousTarget: String?
    public let resultingTarget: String
    public let directoryModeAfter: DirectoryMode?
    public let warnings: [String]

    public init(slot: CarrierSlot, outcome: EngineOutcome<SwitchSuccess>, success: SwitchSuccess) {
        self.kind = .switched(savedBackup: success.createdBackupName)
        self.slot = slot
        self.previousTarget = success.previousTarget
        self.resultingTarget = success.target.rawValue
        self.directoryModeAfter = outcome.directoryModeAfter
        self.warnings = outcome.warnings.map(\.localizedMessage)
    }

    public init(slot: CarrierSlot, outcome: EngineOutcome<RestoreSuccess>, success: RestoreSuccess) {
        self.kind = .restored(
            restoredBackup: success.restoredBackupName,
            savedPreviousAs: success.savedPreviousAs
        )
        self.slot = slot
        self.previousTarget = success.previousTarget
        self.resultingTarget = success.target
        self.directoryModeAfter = outcome.directoryModeAfter
        self.warnings = outcome.warnings.map(\.localizedMessage)
    }

    public var isRestore: Bool {
        if case .restored = kind {
            return true
        }
        return false
    }

    public var before: String {
        CarrierDescriptor.describe(previousTarget).summary
    }

    public var after: String {
        CarrierDescriptor.describe(resultingTarget).summary
    }

    public var directoryModeString: String {
        directoryModeAfter?.octalString ?? "—"
    }
}

public struct DiagnosticRow: Identifiable, Equatable {
    public enum Tone: Equatable {
        case neutral
        case positive
        case warning
        case muted
    }

    public static var fileAccessTitle: String {
        String(localized: .diagRowFileAccess)
    }

    public var id: String { title }
    public let title: String
    public let value: String
    public let tone: Tone
    public let monospaced: Bool

    public init(_ title: String, _ value: String, tone: Tone = .neutral, mono: Bool = false) {
        self.title = title
        self.value = value
        self.tone = tone
        self.monospaced = mono
    }
}

public struct DataSlotDetection: Equatable, Sendable {
    public let slot: CarrierSlot?
    public let source: String
    public let detail: String

    public init(slot: CarrierSlot?, source: String, detail: String) {
        self.slot = slot
        self.source = source
        self.detail = detail
    }

    public static func slot(fromServiceID serviceID: String) -> CarrierSlot? {
        guard serviceID.count == 16,
            serviceID.allSatisfy(\.isHexDigit),
            let value = Int(serviceID.dropFirst(8), radix: 16)
        else {
            return nil
        }
        return CarrierSlot(rawValue: value)
    }

    public static func system() -> DataSlotDetection {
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

public struct AccessSnapshot: Equatable, Sendable {
    public let worseQueryAvailable: Bool
    public let appGroup: String?
    public let hotdogStatus: String
    public let hotdogCarrierState: WQHotdogCarrierState
    public let logTail: String

    public init(
        worseQueryAvailable: Bool,
        appGroup: String?,
        hotdogStatus: String,
        hotdogCarrierState: WQHotdogCarrierState,
        logTail: String
    ) {
        self.worseQueryAvailable = worseQueryAvailable
        self.appGroup = appGroup
        self.hotdogStatus = hotdogStatus
        self.hotdogCarrierState = hotdogCarrierState
        self.logTail = logTail
    }

    public static func capture(maxLogLines: Int = 80) -> AccessSnapshot {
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

public struct AccessCacheResetError: Error, Equatable, Sendable {
    public let detail: String?

    public init(detail: String?) {
        self.detail = detail
    }
}

public struct FeedbackEvent: Equatable {
    public enum Kind: Equatable {
        case success
        case error
        case selection
    }

    public let id = UUID()
    public let kind: Kind

    public init(_ kind: Kind) {
        self.kind = kind
    }
}

private actor SerialEngineRunner {
    func run<T: Sendable>(_ work: @Sendable () -> T) -> T {
        work()
    }
}

@Observable
@MainActor
public final class CarrierSwitchModel {
    public enum Activity: Equatable {
        case idle
        case refreshing
        case switching(CarrierTarget)
        case working

        public var isRefreshing: Bool { self == .refreshing }
        public var isWorking: Bool {
            switch self {
            case .switching, .working:
                return true
            case .idle, .refreshing:
                return false
            }
        }
        public var switchingTarget: CarrierTarget? {
            if case .switching(let target) = self {
                return target
            }
            return nil
        }
    }

    public struct Environment: Sendable {
        public var targetPaths: @Sendable (CarrierTarget) -> [POSIXPath]
        public var detectDataSlot: @Sendable () -> DataSlotDetection
        public var deviceDescription: String
        public var dataServiceIdentifier: @Sendable () -> String?
        public var captureAccessSnapshot: @Sendable (Int) -> AccessSnapshot
        public var setTransferFolder: @Sendable (URL) -> Bool
        public var resetAccessCache: @Sendable () -> Result<Void, AccessCacheResetError>

        public init(
            targetPaths: @escaping @Sendable (CarrierTarget) -> [POSIXPath],
            detectDataSlot: @escaping @Sendable () -> DataSlotDetection,
            deviceDescription: String,
            dataServiceIdentifier: @escaping @Sendable () -> String?,
            captureAccessSnapshot: @escaping @Sendable (Int) -> AccessSnapshot,
            setTransferFolder: @escaping @Sendable (URL) -> Bool,
            resetAccessCache: @escaping @Sendable () -> Result<Void, AccessCacheResetError>
        ) {
            self.targetPaths = targetPaths
            self.detectDataSlot = detectDataSlot
            self.deviceDescription = deviceDescription
            self.dataServiceIdentifier = dataServiceIdentifier
            self.captureAccessSnapshot = captureAccessSnapshot
            self.setTransferFolder = setTransferFolder
            self.resetAccessCache = resetAccessCache
        }

        @MainActor
        public static func live() -> Environment {
            let device: String
            #if canImport(UIKit)
                device = "iOS \(UIDevice.current.systemVersion) (\(UIDevice.current.model))"
            #else
                device = "macOS"
            #endif
            return Environment(
                targetPaths: { $0.defaultPaths },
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
                    if ok {
                        return .success(())
                    }
                    let detail = (errorText as String?).flatMap { $0.isEmpty ? nil : $0 }
                    return .failure(AccessCacheResetError(detail: detail))
                }
            )
        }
    }

    public private(set) var statusBySlot: [CarrierSlot: WorkspaceStatus] = [:]
    public private(set) var accessSnapshot: AccessSnapshot?
    public private(set) var activity: Activity = .idle
    public private(set) var backupRecords: [CarrierSlot: BackupRecord] = [:]
    public private(set) var selectedSlot: CarrierSlot = .one
    public private(set) var slotDetection: DataSlotDetection?
    public private(set) var feedbackEvent: FeedbackEvent?

    public var lockAfterSwitch = true {
        didSet {
            if lockAfterSwitch != oldValue {
                defaults?.set(lockAfterSwitch, forKey: Key.lock)
            }
        }
    }

    public var alert: ModelAlert?
    public var operationSummary: OperationSummary?

    @ObservationIgnored private let runner = SerialEngineRunner()
    @ObservationIgnored private let engine: CarrierEngine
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

    public init(
        engine: CarrierEngine = CarrierEngine(),
        defaults: UserDefaults? = .standard,
        initialBackupRecords: [CarrierSlot: BackupRecord]? = nil,
        environment: Environment? = nil
    ) {
        self.engine = engine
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
                backupRecords = Dictionary(decoded.map { ($0.slot, $0) }, uniquingKeysWith: { _, latest in latest })
            }
        }

        if let initialBackupRecords {
            backupRecords = initialBackupRecords
        }
    }

    // MARK: - Derived State

    public var directory: POSIXPath { engine.directory }
    public var deviceDescription: String { environment.deviceDescription }
    public var isRefreshing: Bool { activity.isRefreshing }
    public var isWorking: Bool { activity.isWorking }
    public var switchingTarget: CarrierTarget? { activity.switchingTarget }
    public var status: WorkspaceStatus? { statusBySlot[selectedSlot] }
    public var currentTarget: CarrierTarget? { CarrierTarget.from(path: status?.linkTarget) }
    public var currentDescriptor: CarrierDescriptor { CarrierDescriptor.describe(status?.linkTarget) }
    public var isDirectoryLocked: Bool { status?.directoryLocked ?? false }
    public var backups: [BackupItem] { status?.backups ?? [] }
    public var backupRecord: BackupRecord? { backupRecords[selectedSlot] }
    public var activeBackup: BackupItem? {
        backupRecord.flatMap { rec in backups.first { $0.name == rec.name } } ?? backups.first
    }
    public var isLinkHealthy: Bool { status?.isLinkHealthy ?? false }
    public var statusAccessErrorText: String? { status?.accessError?.localizedMessage }
    public var accessLogTail: String { accessSnapshot?.logTail ?? "" }

    public var autoDetectedSlot: CarrierSlot? {
        status?.accessReady == true ? slotDetection?.slot : nil
    }

    public func canSwitch(to target: CarrierTarget) -> Bool {
        isLinkHealthy && target != currentTarget && activity == .idle
    }

    public var oldAutomaticBackups: [BackupItem] {
        let automatic = backups.filter(\.isAutomatic)
        guard let newest = automatic.first(where: { $0.name == backupRecord?.name }) ?? automatic.first else {
            return []
        }
        return automatic.filter { $0.name != newest.name }
    }

    public func restoreDirectoryMode(for item: BackupItem, in slot: CarrierSlot? = nil) -> DirectoryMode {
        let targetSlot = slot ?? selectedSlot
        if let record = backupRecords[targetSlot], record.name == item.name {
            return record.originalDirectoryMode
        }
        return .writable
    }

    public func backupCreatedDate(for item: BackupItem) -> Date {
        if let record = backupRecord, record.name == item.name {
            return record.createdAt
        }
        return item.savedAt
    }

    // MARK: - Lifecycle & Actions

    public func start() {
        guard !didStart else {
            return
        }
        didStart = true
        Task { await refresh() }
    }

    public func refresh() async {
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
                slot != selectedSlot
            {
                setSelectedSlot(slot)
            }
        }
        activeRefreshTask = task
        await task.value
    }

    public func selectSlot(_ slot: CarrierSlot) {
        guard !isWorking else {
            return
        }
        slotWasManuallySelected = true
        if slot != selectedSlot {
            setSelectedSlot(slot)
            feedbackEvent = FeedbackEvent(.selection)
        }
    }

    public func setBundleLinksLocked(_ locked: Bool) async {
        let slot = selectedSlot
        guard
            let outcome = await runSlotWrite(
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

        if outcome.isSuccess {
            feedbackEvent = FeedbackEvent(.selection)
        } else {
            feedbackEvent = FeedbackEvent(.error)
            alert = ModelAlert(
                title: locked ? String(localized: .alertLockFailed) : String(localized: .alertUnlockFailed),
                message: outcome.formattedFailure
            )
        }
    }

    public func performSwitch(to target: CarrierTarget) async {
        let slot = selectedSlot
        let lock = lockAfterSwitch
        let targets = environment.targetPaths(target)
        let backupName = BackupNaming.makeSwitchBackupName(for: slot)

        guard
            let outcome = await runSlotWrite(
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

        switch outcome.result {
        case .success(let success):
            recordBackup(
                name: success.createdBackupName,
                slot: slot,
                originalMode: outcome.directoryModeBefore ?? .writable
            )
            feedbackEvent = FeedbackEvent(.success)
            operationSummary = OperationSummary(slot: slot, outcome: outcome, success: success)
        case .failure:
            feedbackEvent = FeedbackEvent(.error)
            alert = ModelAlert(title: String(localized: .alertSwitchFailed), message: outcome.formattedFailure)
        }
    }

    @discardableResult
    public func restoreBackup(named name: String) async -> Bool {
        let slot = selectedSlot

        guard
            let outcome = await runSlotWrite(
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
            return false
        }

        switch outcome.result {
        case .success(let success):
            if let savedPreviousAs = success.savedPreviousAs {
                recordBackup(
                    name: savedPreviousAs,
                    slot: slot,
                    originalMode: outcome.directoryModeBefore ?? .writable
                )
            }
            feedbackEvent = FeedbackEvent(.success)
            operationSummary = OperationSummary(slot: slot, outcome: outcome, success: success)
            return true
        case .failure:
            feedbackEvent = FeedbackEvent(.error)
            alert = ModelAlert(title: String(localized: .alertRestoreFailed), message: outcome.formattedFailure)
            return false
        }
    }

    public func deleteBackups(named names: [String]) async {
        let slot = selectedSlot
        guard !names.isEmpty else {
            return
        }

        guard
            let outcome = await runSlotWrite(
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

        guard outcome.isSuccess else {
            feedbackEvent = FeedbackEvent(.error)
            alert = ModelAlert(title: String(localized: .alertDeleteFailed), message: outcome.formattedFailure)
            return
        }

        feedbackEvent = FeedbackEvent(.selection)
        let warnings = outcome.warnings.map(\.localizedMessage)
        if !warnings.isEmpty {
            alert = ModelAlert(
                title: String(localized: .alertDeletedWithWarnings),
                message: warnings.joined(separator: "\n")
            )
        }
    }

    public func setTransferFolder(_ url: URL) async {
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
            feedbackEvent = FeedbackEvent(.error)
            alert = ModelAlert(
                title: String(localized: .alertInvalidFolder),
                message: String(localized: .alertInvalidFolderMessage)
            )
        }
    }

    public func resetAccessCache() async {
        await activeRefreshTask?.value
        guard !isWorking else {
            return
        }

        let reset = environment.resetAccessCache
        activity = .working
        let result = await runner.run { reset() }
        activity = .idle

        await refresh()
        switch result {
        case .success:
            feedbackEvent = FeedbackEvent(.success)
        case .failure(let error):
            feedbackEvent = FeedbackEvent(.error)
            alert = ModelAlert(
                title: String(localized: .alertResetFailed),
                message: error.detail ?? String(localized: .alertResetFailedDefault)
            )
        }
    }

    public static func markerTone(for state: WQHotdogCarrierState, accessReady: Bool) -> DiagnosticRow.Tone {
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

    public static func redactDiagnostics(_ text: String) -> String {
        text.replacing(
            /[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/,
            with: "<redacted-uuid>"
        )
    }

    public func loadDiagnosticsText() async -> String {
        let engine = self.engine
        let slot = selectedSlot
        let captureSnapshot = environment.captureAccessSnapshot
        let serviceIDProvider = environment.dataServiceIdentifier

        let (snapshot, diagnostics, serviceID) = await runner.run {
            (
                captureSnapshot(200),
                engine.inspectDiagnostics(slot: slot),
                serviceIDProvider()
            )
        }
        if !isWorking {
            accessSnapshot = snapshot
        }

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
        lines += diagnostics.formattedLines
        lines += ["", "— Access log (tail) —", snapshot.logTail.isEmpty ? "(empty)" : snapshot.logTail]
        return Self.redactDiagnostics(lines.joined(separator: "\n"))
    }

    // MARK: - Internal Helpers

    private func adopt(_ statuses: [CarrierSlot: WorkspaceStatus]) {
        statusBySlot = statuses
        let survivors = backupRecords.filter { slot, record in
            guard let slotStatus = statuses[slot], slotStatus.accessReady else {
                return true
            }
            return slotStatus.backups.contains { $0.name == record.name }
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

    private func recordBackup(name: String, slot: CarrierSlot, originalMode: DirectoryMode) {
        backupRecords[slot] = BackupRecord(
            name: name,
            originalDirectoryMode: originalMode,
            createdAt: Date(),
            slot: slot
        )
        saveBackupRecords()
    }

    private func runSlotWrite<Value: Equatable & Sendable>(
        slot: CarrierSlot,
        activity nextActivity: Activity,
        precondition: (WorkspaceStatus?) -> Bool,
        operation: @escaping @Sendable (CarrierEngine, CarrierSlot) -> EngineOutcome<Value>
    ) async -> EngineOutcome<Value>? {
        await runSlotWrite(
            slot: slot,
            activity: nextActivity,
            prepare: { precondition($0) ? () : nil },
            operation: { engine, targetSlot, _ in operation(engine, targetSlot) }
        )
    }

    private func runSlotWrite<Prepared: Sendable, Value: Equatable & Sendable>(
        slot: CarrierSlot,
        activity nextActivity: Activity,
        prepare: (WorkspaceStatus?) -> Prepared?,
        operation: @escaping @Sendable (CarrierEngine, CarrierSlot, Prepared) -> EngineOutcome<Value>
    ) async -> EngineOutcome<Value>? {
        guard !isWorking else {
            return nil
        }
        if let activeRefreshTask {
            slotWasManuallySelected = true
            await activeRefreshTask.value
        }
        let slotStatus = statusBySlot[slot]
        guard !isWorking, let prepared = prepare(slotStatus) else {
            return nil
        }

        slotWasManuallySelected = true
        let engine = self.engine
        let captureSnapshot = environment.captureAccessSnapshot

        activity = nextActivity
        let (outcome, otherStatus, snapshot) = await runner.run {
            let outcome = operation(engine, slot, prepared)
            let other = engine.inspect(slot: slot.other)
            return (outcome, other, captureSnapshot(80))
        }
        activity = .idle

        var next = statusBySlot
        next[slot] = outcome.status
        next[slot.other] = otherStatus
        adopt(next)
        accessSnapshot = snapshot
        return outcome
    }

    private func saveBackupRecords() {
        let records = Array(backupRecords.values)
        guard let defaults, let data = try? JSONEncoder().encode(records) else {
            return
        }
        defaults.set(data, forKey: Key.backups)
    }
}
