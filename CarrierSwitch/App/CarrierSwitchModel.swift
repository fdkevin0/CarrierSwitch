import CoreTelephony
import Darwin
import Foundation
import SwiftUI
import UIKit

enum CarrierTarget: String, CaseIterable, Identifiable {
    case cmcc
    case cmhk
    case ctm
    case nonPublic

    var id: String { rawValue }

    var candidatePaths: [String] {
        switch self {
        case .cmcc: return [CarrierPaths.cmcc, CarrierPaths.cmccNamed]
        case .cmhk: return [CarrierPaths.cmhk, CarrierPaths.cmhkNamed]
        case .ctm: return [CarrierPaths.ctm, CarrierPaths.ctmNamed]
        case .nonPublic: return [CarrierPaths.nonPublic]
        }
    }

    /// Single source of truth for matching carrier bundle paths (numeric and named layouts).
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

    static func from(mcc: String?, mnc: String?, name: String?) -> CarrierTarget? {
        let mccDigits = (mcc ?? "").filter(\.isNumber)
        var mncDigits = (mnc ?? "").filter(\.isNumber)
        if mncDigits.count == 1 { mncDigits = "0" + mncDigits }

        if mccDigits == "460" && ["00", "02", "04", "07", "08"].contains(mncDigits) { return .cmcc }
        if mccDigits == "454" && ["12", "13"].contains(mncDigits) { return .cmhk }
        if mccDigits == "455" && ["01", "04"].contains(mncDigits) { return .ctm }

        let upper = (name ?? "").uppercased()
        if upper.contains("CMHK") || upper.contains("PEOPLES") || upper.contains("CHINA MOBILE HONG KONG") { return .cmhk }
        if upper.contains("CTM") || upper.contains("COMPANHIA DE TELECOMUNICA") { return .ctm }
        if upper.contains("CMCC") || upper.contains("CHINA MOBILE") || upper.contains("中国移动") { return .cmcc }
        return nil
    }

    var title: String {
        switch self {
        case .cmcc: return "中国移动"
        case .cmhk: return "CMHK"
        case .ctm: return "CTM"
        case .nonPublic: return "NonPublic"
        }
    }

    var fullName: String {
        self == .nonPublic ? "NonPublicNetwork" : title
    }

    var shortName: String {
        self == .cmcc ? "CMCC" : title
    }

    var code: String {
        switch self {
        case .cmcc: return "46000"
        case .cmhk: return "45412"
        case .ctm: return "45501"
        case .nonPublic: return "通用配置"
        }
    }

    var subtitle: String {
        switch self {
        case .cmcc: return "中国内地 · 标准配置"
        case .cmhk: return "中国移动香港"
        case .ctm: return "澳门电讯"
        case .nonPublic: return "高通基带优先 · 更通用"
        }
    }

    var iconName: String {
        switch self {
        case .cmcc: return "antenna.radiowaves.left.and.right"
        case .cmhk: return "building.2.fill"
        case .ctm: return "globe.asia.australia.fill"
        case .nonPublic: return "square.stack.3d.up.fill"
        }
    }

    var accent: Color {
        switch self {
        case .cmcc: return Color(red: 0.16, green: 0.45, blue: 0.98)
        case .cmhk: return Color(red: 0.86, green: 0.26, blue: 0.40)
        case .ctm: return Color(red: 0.00, green: 0.53, blue: 0.73)
        case .nonPublic: return Color(red: 0.38, green: 0.31, blue: 0.90)
        }
    }

    var secondaryAccent: Color {
        switch self {
        case .cmcc: return Color(red: 0.08, green: 0.68, blue: 0.76)
        case .cmhk: return Color(red: 0.96, green: 0.49, blue: 0.30)
        case .ctm: return Color(red: 0.12, green: 0.68, blue: 0.62)
        case .nonPublic: return Color(red: 0.14, green: 0.68, blue: 0.62)
        }
    }
}

enum CarrierSlot: Int, CaseIterable, Identifiable {
    case one = 1
    case two = 2

    var id: Int { rawValue }
    var title: String { "卡\(rawValue)" }
    var other: CarrierSlot { self == .one ? .two : .one }
    var linkName: String { self == .one ? CarrierPaths.carrier1 : CarrierPaths.carrier2 }
}

struct CarrierDescriptor {
    let shortName: String
    let fullName: String
    let code: String
    let iconName: String

    static let unknown = CarrierDescriptor(
        shortName: "未知配置",
        fullName: "尚未识别",
        code: "未检测",
        iconName: "questionmark.circle"
    )

    static func from(target: CarrierTarget) -> CarrierDescriptor {
        CarrierDescriptor(
            shortName: target.shortName,
            fullName: target.fullName,
            code: target.code,
            iconName: target.iconName
        )
    }

    static func describe(_ path: String?) -> CarrierDescriptor {
        guard var value = path, !value.isEmpty else { return .unknown }
        if let target = CarrierTarget.from(path: value) { return from(target: target) }
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        let name = (value as NSString).lastPathComponent
        let display = name.isEmpty ? "未知配置" : name
        return CarrierDescriptor(shortName: display, fullName: display, code: "路径", iconName: "link")
    }
}

struct BackupRecord: Codable, Equatable {
    let name: String
    let target: String
    let originalDirectoryMode: UInt32
    let createdAt: Date
    let slot: Int
}

struct ModelAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct OperationSummary: Identifiable {
    enum Kind: Equatable { case switched, restored }

    let id = UUID()
    let kind: Kind
    let title: String
    let message: String
    let before: String
    let after: String
    let backupName: String?
    let savedCurrentAs: String?
    let warnings: [String]
    let directoryModeAfter: String
}

/// Serializes all filesystem and CoreTelephony work off the main thread.
private actor CarrierEngineActor {
    let directory: String
    let targetRoots: [CarrierTarget: [String]]?

    init(directory: String, targetRoots: [CarrierTarget: [String]]? = nil) {
        self.directory = directory
        self.targetRoots = targetRoots
    }

    func inspectAll() -> (statuses: [Int: WorkspaceStatus], detection: CSDataSlotDetection) {
        let first = CarrierEngine.inspect(directoryPath: directory, linkName: CarrierPaths.carrier1)
        let second = CarrierEngine.inspect(directoryPath: directory, linkName: CarrierPaths.carrier2)
        return ([1: first, 2: second], CSDetectActiveDataSlot())
    }

    func switchLink(slot: CarrierSlot, target: CarrierTarget, backupName: String, lock: Bool) -> (OperationResult, WorkspaceStatus) {
        let candidates = targetRoots?[target] ?? target.candidatePaths
        let result = CarrierEngine.switchLink(
            directoryPath: directory,
            linkName: slot.linkName,
            targetCandidates: candidates,
            backupName: backupName,
            lockDirectory: lock
        )
        let otherStatus = CarrierEngine.inspect(directoryPath: directory, linkName: slot.other.linkName)
        return (result, otherStatus)
    }

    func restoreBackup(slot: CarrierSlot, name: String, mode: UInt32) -> (OperationResult, WorkspaceStatus) {
        let result = CarrierEngine.restoreBackup(
            directoryPath: directory,
            linkName: slot.linkName,
            backupName: name,
            restoreDirectoryMode: mode
        )
        let otherStatus = CarrierEngine.inspect(directoryPath: directory, linkName: slot.other.linkName)
        return (result, otherStatus)
    }

    func deleteBackups(slot: CarrierSlot, names: [String]) -> (OperationResult, WorkspaceStatus) {
        let result = CarrierEngine.deleteBackups(directoryPath: directory, linkName: slot.linkName, backupNames: names)
        let otherStatus = CarrierEngine.inspect(directoryPath: directory, linkName: slot.other.linkName)
        return (result, otherStatus)
    }

    func setLocked(_ locked: Bool, slot: CarrierSlot) -> (OperationResult, WorkspaceStatus) {
        let result = CarrierEngine.setBundleLinksLocked(directoryPath: directory, locked: locked, linkName: slot.linkName)
        let otherStatus = CarrierEngine.inspect(directoryPath: directory, linkName: slot.other.linkName)
        return (result, otherStatus)
    }

    func statSummary(linkName: String) -> (owner: String, dirFlags: UInt32?, linkInfo: String?) {
        let owner: String
        if let attrs = try? FileManager.default.attributesOfItem(atPath: directory),
           let uid = attrs[.ownerAccountID] as? NSNumber {
            owner = "uid=\(uid) · appUid=\(getuid())"
        } else {
            owner = "无法读取 · appUid=\(getuid())"
        }
        var dirStat = stat()
        let dirFlags: UInt32? = lstat(directory, &dirStat) == 0 ? dirStat.st_flags : nil
        let linkPath = (directory as NSString).appendingPathComponent(linkName)
        var linkStat = stat()
        let linkInfo: String? = lstat(linkPath, &linkStat) == 0
            ? "uid=\(linkStat.st_uid) · flags: \(linkStat.st_flags)"
            : nil
        return (owner, dirFlags, linkInfo)
    }
}

private enum DefaultsKey {
    static let backupRecords = "carrierswitch.backupRecords.v2"
    static let selectedTarget = "carrierswitch.selectedTarget.v1"
    static let selectedSlot = "carrierswitch.selectedSlot.v1"
    static let lockAfterSwitch = "carrierswitch.lockAfterSwitch.v1"
}

enum CSDateFormatters {
    static let backupName: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    static let backupDisplay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_Hans_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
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
    @Published private(set) var autoDetectionMessage = "正在识别当前蜂窝数据卡…"
    @Published private(set) var autoDetectionDetail = ""
    @Published var selectedTarget: CarrierTarget = .nonPublic
    @Published var acceptsSlot = false
    @Published var acceptsDataLine = false
    @Published var acceptsRestart = false
    @Published var lockAfterSwitch = true
    @Published var alert: ModelAlert?
    @Published var operationSummary: OperationSummary?
    @Published var showDiagnostics = false
    @Published var showAllBackups = false
    @Published var showFolderPicker = false

    /// Deferred actions triggered cleanly on sheet dismissal (no asyncAfter hacks).
    var pendingRestoreBackupName: String?
    var pendingOpenFolderPicker = false

    private let engine: CarrierEngineActor
    private let defaults = UserDefaults.standard
    private let persistPreferences: Bool
    private let simulatedAutoSlot: CarrierSlot?
    private let telephonyInfo = CTTelephonyNetworkInfo()
    private var didStart = false
    private var statusBySlot: [Int: WorkspaceStatus] = [:]
    private var slotWasManuallySelected = false

    init() {
        #if DEBUG
        if let fixture = TestWorkspaceFixture.prepare(arguments: ProcessInfo.processInfo.arguments) {
            self.engine = CarrierEngineActor(directory: fixture.bundleLinksPath, targetRoots: fixture.targetRoots)
            self.persistPreferences = false
            self.simulatedAutoSlot = fixture.autoSlot
            self.selectedSlot = fixture.initialSlot
            self.slotWasManuallySelected = fixture.slotManuallySelected
            self.backupRecords = fixture.backupRecords
            self.acceptsSlot = fixture.preAcceptChecklist
            self.acceptsDataLine = fixture.preAcceptChecklist
            self.acceptsRestart = fixture.preAcceptChecklist
            return
        }
        #endif

        self.engine = CarrierEngineActor(directory: CarrierPaths.bundleLinks)
        self.persistPreferences = true
        self.simulatedAutoSlot = nil

        if let savedTarget = defaults.string(forKey: DefaultsKey.selectedTarget),
           let target = CarrierTarget(rawValue: savedTarget) {
            selectedTarget = target
        }
        if let savedSlot = CarrierSlot(rawValue: defaults.integer(forKey: DefaultsKey.selectedSlot)) {
            selectedSlot = savedSlot
        }
        if defaults.object(forKey: DefaultsKey.lockAfterSwitch) != nil {
            lockAfterSwitch = defaults.bool(forKey: DefaultsKey.lockAfterSwitch)
        }
        if let data = defaults.data(forKey: DefaultsKey.backupRecords),
           let records = try? JSONDecoder().decode([BackupRecord].self, from: data) {
            backupRecords = records
        }
    }

    // MARK: - Derived state

    var currentDescriptor: CarrierDescriptor {
        CarrierDescriptor.describe(status?.linkTarget)
    }

    var selectedDescriptor: CarrierDescriptor {
        CarrierDescriptor.from(target: selectedTarget)
    }

    func descriptor(for slot: CarrierSlot) -> CarrierDescriptor {
        CarrierDescriptor.describe(statusBySlot[slot.rawValue]?.linkTarget)
    }

    var isCurrentTargetSelected: Bool {
        CarrierTarget.from(path: status?.linkTarget) == selectedTarget
    }

    var prerequisitesMet: Bool {
        acceptsSlot && acceptsDataLine && acceptsRestart
    }

    var isDirectoryLocked: Bool {
        status?.directoryLocked ?? false
    }

    var canSwitch: Bool {
        guard let status else { return false }
        return status.accessReady && status.linkKind == .symbolicLink && prerequisitesMet &&
            !isCurrentTargetSelected && !isWorking && !isRefreshing && !status.directoryLocked
    }

    var backups: [BackupItem] { status?.backups ?? [] }

    var backupRecord: BackupRecord? {
        backupRecords.first(where: { $0.slot == selectedSlot.rawValue })
    }

    var activeBackup: BackupItem? {
        guard let record = backupRecord else { return nil }
        return backups.first(where: { $0.name == record.name })
    }

    var oldAutomaticBackups: [BackupItem] {
        let automatic = backups.filter(\.automatic)
        guard let newest = automatic.first(where: { $0.name == backupRecord?.name }) ?? automatic.first else {
            return []
        }
        return automatic.filter { $0.name != newest.name }
    }

    var switchButtonTitle: String {
        if isWorking { return "正在处理…" }
        if let status, !status.accessReady { return "需要文件访问权限" }
        if isCurrentTargetSelected { return "当前已是此配置" }
        if isDirectoryLocked { return "请先打开上方总开关" }
        if !prerequisitesMet { return "请先完成上方确认" }
        return "备份并切换到 \(selectedTarget.shortName)"
    }

    var accessBannerTitle: String {
        guard let status else { return "正在读取文件状态" }
        return status.directoryExists ? "尚未取得文件访问权限" : "找不到 BundleLinks 目录"
    }

    var accessBannerMessage: String {
        guard let status else { return "正在确认 \(selectedSlot.title) 的 \(selectedSlot.linkName)。" }
        if !status.directoryExists {
            return "请确认设备已插入 SIM 卡且系统已生成 Carrier Bundles 目录。"
        }
        return "App 会自动尝试 worse_query 与 hotd0g。若 hotd0g 需要中转，请选择一个“我的 iPhone”里的文件夹；App 不会修改或上传它。"
    }

    var accessRouteSummary: String {
        guard let status else { return "访问通道检测中" }
        if status.worseQueryAvailable {
            return status.accessReady ? "双通道就绪：worse_query 优先 · hotd0g 回退"
                                      : "worse_query 已启用 · hotd0g 回退"
        }
        return "hotd0g 通道 · worse_query 当前不可用"
    }

    var statusAccessErrorText: String? {
        guard let error = status?.accessError else { return nil }
        return formatError(error, slot: selectedSlot)
    }

    // MARK: - Lifecycle & Refresh

    func start() {
        guard !didStart else { return }
        didStart = true
        refresh()
    }

    func refresh() {
        guard !isRefreshing, !isWorking else { return }
        isRefreshing = true
        Task {
            let (statuses, detection) = await engine.inspectAll()
            isRefreshing = false
            adopt(statuses)
            applyTelephonyDetection(detection)
        }
    }

    private func adopt(_ statuses: [Int: WorkspaceStatus]) {
        statusBySlot = statuses
        status = statuses[selectedSlot.rawValue] ?? statuses[1] ?? statuses[2]
        let survivors = backupRecords.filter { record in
            guard let slotStatus = statuses[record.slot], slotStatus.accessReady else { return true }
            return slotStatus.backups.contains(where: { $0.name == record.name })
        }
        if survivors.count != backupRecords.count {
            backupRecords = survivors
            saveBackupRecords()
        }
    }

    private func adoptAfterWrite(slot: CarrierSlot, result: OperationResult, otherStatus: WorkspaceStatus) {
        var next = statusBySlot
        next[slot.rawValue] = result.status
        next[slot.other.rawValue] = otherStatus
        adopt(next)
    }

    // MARK: - Telephony Detection

    private func applyTelephonyDetection(_ detection: CSDataSlotDetection) {
        if let simulated = simulatedAutoSlot {
            autoDetectionDetail = "test-fixture"
            if status?.accessReady == true {
                autoDetectedSlot = simulated
                autoDetectionMessage = "当前蜂窝数据卡：\(simulated.title) · \(descriptor(for: simulated).shortName)（自动识别）"
                applyAutoSelectedSlotIfNeeded()
            } else {
                autoDetectedSlot = nil
                autoDetectionMessage = "尚未读到 Carrier 链接，无法自动匹配当前数据卡；请手动选择卡槽。"
            }
            return
        }

        autoDetectionDetail = detection.detail.isEmpty ? detection.source : "\(detection.source): \(detection.detail)"
        if let slot = CarrierSlot(rawValue: detection.slot) {
            autoDetectedSlot = slot
            autoDetectionMessage = "当前蜂窝数据卡：\(slot.title) · \(descriptor(for: slot).shortName)（自动识别）"
            applyAutoSelectedSlotIfNeeded()
            return
        }

        if applyPublicCarrierFallback() { return }
        autoDetectedSlot = nil
        autoDetectionMessage = "未能自动识别当前蜂窝数据卡；请手动选择要修改的卡。"
    }

    private func applyPublicCarrierFallback() -> Bool {
        guard let serviceID = telephonyInfo.dataServiceIdentifier,
              let carrier = telephonyInfo.serviceSubscriberCellularProviders?[serviceID] else { return false }
        let mcc = carrier.mobileCountryCode ?? ""
        let mnc = carrier.mobileNetworkCode ?? ""
        let name = (carrier.carrierName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if mcc == "65535" || mnc == "65535" || name == "--" || name.isEmpty { return false }

        guard let target = CarrierTarget.from(mcc: mcc, mnc: mnc, name: name) else {
            autoDetectedSlot = nil
            autoDetectionMessage = "当前数据卡是 \(name)，不在支持的目标内；请手动选择卡槽。"
            return true
        }
        let matches = CarrierSlot.allCases.filter {
            CarrierTarget.from(path: statusBySlot[$0.rawValue]?.linkTarget) == target
        }
        if matches.count == 1 {
            let slot = matches[0]
            autoDetectedSlot = slot
            autoDetectionMessage = "当前蜂窝数据卡：\(slot.title) · \(target.shortName)（自动识别）"
            applyAutoSelectedSlotIfNeeded()
        } else {
            autoDetectedSlot = nil
            autoDetectionMessage = "当前蜂窝数据卡是 \(target.shortName)，但无法匹配到唯一的卡槽；请手动选择。"
        }
        return true
    }

    private func applyAutoSelectedSlotIfNeeded() {
        guard !slotWasManuallySelected, !isWorking, let detected = autoDetectedSlot, detected != selectedSlot else { return }
        setSelectedSlot(detected)
    }

    // MARK: - User actions

    private func setSelectedSlot(_ slot: CarrierSlot) {
        selectedSlot = slot
        status = statusBySlot[slot.rawValue]
        acceptsSlot = false
        acceptsDataLine = false
        acceptsRestart = false
        if persistPreferences { defaults.set(slot.rawValue, forKey: DefaultsKey.selectedSlot) }
    }

    func selectSlot(_ slot: CarrierSlot) {
        guard !isWorking else { return }
        slotWasManuallySelected = true
        guard slot != selectedSlot else { return }
        setSelectedSlot(slot)
    }

    func selectTarget(_ target: CarrierTarget) {
        selectedTarget = target
        if persistPreferences { defaults.set(target.rawValue, forKey: DefaultsKey.selectedTarget) }
    }

    func setLockAfterSwitch(_ value: Bool) {
        lockAfterSwitch = value
        if persistPreferences { defaults.set(value, forKey: DefaultsKey.lockAfterSwitch) }
    }

    func setBundleLinksLocked(_ locked: Bool) {
        guard !isWorking, !isRefreshing, status?.accessReady == true, isDirectoryLocked != locked else { return }
        let slot = selectedSlot
        isWorking = true
        Task {
            let (result, other) = await engine.setLocked(locked, slot: slot)
            isWorking = false
            adoptAfterWrite(slot: slot, result: result, otherStatus: other)
            if !result.ok {
                alert = ModelAlert(
                    title: locked ? "锁定失败" : "解锁失败",
                    message: formatFailure(result: result, slot: slot)
                )
            }
        }
    }

    func performSwitch() {
        guard canSwitch else { return }
        let slot = selectedSlot
        let target = selectedTarget
        let lock = lockAfterSwitch
        let backup = "\(slot.linkName).carrierswitch-\(CSDateFormatters.backupName.string(from: Date()))-\(UUID().uuidString.prefix(6)).bak"

        isWorking = true
        Task {
            let (result, other) = await engine.switchLink(slot: slot, target: target, backupName: backup, lock: lock)
            isWorking = false
            adoptAfterWrite(slot: slot, result: result, otherStatus: other)
            if result.ok {
                if let backupName = result.backupName, let previousTarget = result.previousTarget {
                    replaceBackupRecord(BackupRecord(
                        name: backupName,
                        target: previousTarget,
                        originalDirectoryMode: result.directoryModeBefore,
                        createdAt: Date(),
                        slot: slot.rawValue
                    ))
                }
                operationSummary = makeSummary(from: result, kind: .switched, slot: slot)
            } else {
                alert = ModelAlert(title: "切换失败", message: formatFailure(result: result, slot: slot))
            }
        }
    }

    func restoreBackup(named name: String) {
        guard !isWorking, !isRefreshing, backups.contains(where: { $0.name == name }) else { return }
        let slot = selectedSlot
        let mode: UInt32 = backupRecord?.name == name ? (backupRecord?.originalDirectoryMode ?? 0o755) : 0o755

        isWorking = true
        Task {
            let (result, other) = await engine.restoreBackup(slot: slot, name: name, mode: mode)
            isWorking = false
            adoptAfterWrite(slot: slot, result: result, otherStatus: other)
            if result.ok {
                if let savedName = result.savedCurrentAs, let previousTarget = result.previousTarget {
                    replaceBackupRecord(BackupRecord(
                        name: savedName,
                        target: previousTarget,
                        originalDirectoryMode: result.directoryModeAfter,
                        createdAt: Date(),
                        slot: slot.rawValue
                    ))
                }
                operationSummary = makeSummary(from: result, kind: .restored, slot: slot)
            } else {
                alert = ModelAlert(title: "恢复失败", message: formatFailure(result: result, slot: slot))
            }
        }
    }

    func runPendingRestoreIfAny() {
        guard let name = pendingRestoreBackupName else { return }
        pendingRestoreBackupName = nil
        restoreBackup(named: name)
    }

    func deleteBackups(named names: [String]) async -> ModelAlert? {
        guard !names.isEmpty, !isWorking, !isRefreshing else { return nil }
        let slot = selectedSlot
        isWorking = true
        let (result, other) = await engine.deleteBackups(slot: slot, names: names)
        isWorking = false
        adoptAfterWrite(slot: slot, result: result, otherStatus: other)
        if !result.ok {
            return ModelAlert(title: "删除失败", message: formatFailure(result: result, slot: slot))
        }
        let warningLines = result.warnings.map(formatWarning)
        if !warningLines.isEmpty {
            return ModelAlert(title: "已删除，但有注意事项", message: warningLines.joined(separator: "\n"))
        }
        return nil
    }

    func setCarrierFolder(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        let accepted = wq_hotdog_set_carrier_url(url)
        if accessed { url.stopAccessingSecurityScopedResource() }
        if accepted {
            wq_hotdog_reset()
            Task {
                // Wait for any in-flight refresh on the serial actor rather than dropping it.
                let (statuses, detection) = await engine.inspectAll()
                adopt(statuses)
                applyTelephonyDetection(detection)
            }
        } else {
            alert = ModelAlert(
                title: "无法使用这个文件夹",
                message: "请选择“我的 iPhone”里的普通文件夹（不要选系统目录）。建议新建一个名为 CarrierSwitch 的文件夹。"
            )
        }
    }

    func loadDiagnosticsText() async -> String {
        let slot = selectedSlot
        let stats = await engine.statSummary(linkName: slot.linkName)
        var lines: [String] = [
            "CarrierSwitch 诊断",
            "iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)",
        ]
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
            lines.append("App \(v) (\(b))")
        }
        lines.append("")
        lines.append("BundleLinks: \(status?.directoryPath ?? CarrierPaths.bundleLinks)")
        lines.append("slot: \(slot.title) · \(slot.linkName)")
        lines.append("autoDetection: \(autoDetectionMessage)")
        lines.append("autoDetectionDetail: \(autoDetectionDetail)")
        lines.append("dataServiceIdentifier: \(telephonyInfo.dataServiceIdentifier ?? "—")")
        if let status {
            lines.append("accessReady: \(status.accessReady)")
            lines.append("directoryMode: \(status.directoryModeString)")
            lines.append("directoryOwner: \(stats.owner)")
            if let flags = stats.dirFlags { lines.append("directoryFlags: \(flags)") }
            if let linkInfo = stats.linkInfo { lines.append("linkOwner: \(linkInfo)") }
            lines.append("linkKind: \(Self.linkKindText(status.linkKind))")
            lines.append("linkTarget: \(status.linkTarget ?? "—")")
            lines.append("targetConfirmed: \(status.linkTargetExists) · isDirectory: \(status.linkTargetIsDirectory)")
            lines.append("backups: \(status.backups.count)")
            lines.append("worseQueryAvailable: \(status.worseQueryAvailable)")
            lines.append("appGroup: \(status.appGroupIdentifier ?? "—")")
            lines.append("hotdogStatus: \(status.hotdogStatus)")
            lines.append("carrierState: \(Self.carrierStateText(status.hotdogCarrierState))")
            if let err = statusAccessErrorText { lines.append("accessError: \(err)") }
        } else {
            lines.append("status: 正在读取")
        }
        lines.append("")
        lines.append("— Access log (tail) —")
        let log = wq_log_text()
        lines.append(log.isEmpty ? "(empty)" : String(log.suffix(12000)))
        return lines.joined(separator: "\n")
    }

    // MARK: - Persistence & Formatting

    private func replaceBackupRecord(_ record: BackupRecord) {
        backupRecords.removeAll(where: { $0.slot == record.slot })
        backupRecords.append(record)
        saveBackupRecords()
    }

    private func saveBackupRecords() {
        guard persistPreferences, let data = try? JSONEncoder().encode(backupRecords) else { return }
        defaults.set(data, forKey: DefaultsKey.backupRecords)
    }

    private func makeSummary(from result: OperationResult, kind: OperationSummary.Kind, slot: CarrierSlot) -> OperationSummary {
        let before = CarrierDescriptor.describe(result.previousTarget)
        let after = CarrierDescriptor.describe(result.resultingTarget)
        let title = kind == .switched ? "切换完成" : "已恢复备份"
        let message = kind == .switched
            ? "\(slot.title) 的 \(slot.linkName) 已指向 \(after.fullName)。重启 iPhone 后才会使用新配置。"
            : "\(slot.title) 的 \(slot.linkName) 已恢复到之前的配置。重启 iPhone 后生效。"
        return OperationSummary(
            kind: kind,
            title: title,
            message: message,
            before: "\(before.fullName) · \(before.code)",
            after: "\(after.fullName) · \(after.code)",
            backupName: result.backupName,
            savedCurrentAs: result.savedCurrentAs,
            warnings: result.warnings.map(formatWarning),
            directoryModeAfter: String(format: "%04o", result.directoryModeAfter)
        )
    }

    private func formatError(_ error: EngineError, slot: CarrierSlot) -> String {
        func paren(_ s: String) -> String { s.isEmpty ? "" : "（\(s)）" }
        switch error {
        case .invalidPath(let d): return "目标或目录路径无效\(paren(d))"
        case .invalidLinkName: return "不支持的卡槽链接名"
        case .invalidBackupName: return "备份文件名无效"
        case .directoryMissing: return "找不到 BundleLinks 目录"
        case .directoryNotFolder: return "BundleLinks 路径不是一个文件夹"
        case .accessDenied(let d): return "没有访问 BundleLinks 的权限\(paren(d))"
        case .linkMissing: return "找不到 \(slot.linkName)，未做任何修改"
        case .linkNotSymlink: return "当前 \(slot.linkName) 不是符号链接；为保护现有数据，未做修改"
        case .backupExists(let d): return "备份文件名已存在\(paren(d))"
        case .backupNotFound: return "找不到这个备份，或它已经不是有效的符号链接"
        case .targetMissing(let d): return "找不到可用的目标 Carrier Bundle\(paren(d))"
        case .unlockFailed(let d): return "无法临时解锁 BundleLinks 目录\(paren(d))"
        case .backupRenameFailed(let d): return "无法备份原符号链接\(paren(d))"
        case .symlinkCreateFailed(let d): return "无法创建新的符号链接\(paren(d))"
        case .linkActivateFailed(let d): return "无法启用新符号链接\(paren(d))"
        case .verifyMismatch: return "写入后回读指向不符，已尝试回滚"
        case .restoreFailed(let d): return "无法恢复所选备份\(paren(d))"
        case .deleteFailed(let deleted, let total): return "已删除 \(deleted) 份备份，\(total - deleted) 份未能删除"
        case .chmodFailed(let d): return "修改 BundleLinks 目录权限失败\(paren(d))"
        }
    }

    private func formatWarning(_ warning: EngineWarning) -> String {
        switch warning {
        case .unverifiedTarget(let d): return "无法预先确认目标是否存在（\(d)），已按顺序写入符号链接。"
        case .pruneSkipped: return "无法确认最新备份，旧的自动备份未清理。"
        case .pruneItemFailed(let name, let reason): return "旧的自动备份 \(name) 未能清理（\(reason)）。"
        case .lockFailed(let d): return "操作成功，但锁定 BundleLinks 失败（\(d)）。"
        case .modeRestoreFailed(let d): return "恢复目录权限失败（\(d)）。"
        case .rollbackLinkChanged: return "回滚时发现链接被其他操作改动，未覆盖它；请检查备份。"
        case .rollbackFailed(let d): return "回滚未能完全完成（\(d)）。"
        case .deleteItemFailed(let name, let reason): return "未能删除备份 \(name)（\(reason)）。"
        }
    }

    private func formatFailure(result: OperationResult, slot: CarrierSlot) -> String {
        var parts = [result.error.map { formatError($0, slot: slot) } ?? "操作失败"]
        if result.rollbackAttempted {
            parts.append(result.rollbackSucceeded
                ? "已自动回滚，原链接已恢复。"
                : "自动回滚没有完全成功，请先在本页确认当前链接。")
        }
        let warnings = result.warnings.map(formatWarning)
        if !warnings.isEmpty { parts.append(warnings.joined(separator: "\n")) }
        if case .unlockFailed = result.error {
            parts.append("当前 BundleLinks 为只读权限。请先在文件管理器把目录权限改回 0755，关闭「切换后锁定 BundleLinks」后再试。")
        }
        return parts.joined(separator: "\n\n")
    }

    static func linkKindText(_ kind: LinkKind) -> String {
        switch kind {
        case .missing: return "不存在"
        case .symbolicLink: return "符号链接"
        case .directory: return "文件夹（不是链接）"
        case .regularFile: return "普通文件（不是链接）"
        case .other: return "其他"
        }
    }

    static func carrierStateText(_ state: Int) -> String {
        switch state {
        case 0: return "缺少中转标记"
        case 1: return "尚未验证"
        case 2: return "中转标记已就绪"
        default: return "未知"
        }
    }
}

// MARK: - DEBUG real-filesystem test fixture (used by XCUITest to run the real CarrierEngine)

#if DEBUG
private struct TestWorkspaceFixture {
    let bundleLinksPath: String
    let targetRoots: [CarrierTarget: [String]]
    let initialSlot: CarrierSlot
    let autoSlot: CarrierSlot?
    let slotManuallySelected: Bool
    let backupRecords: [BackupRecord]
    let preAcceptChecklist: Bool

    static func prepare(arguments: [String]) -> TestWorkspaceFixture? {
        let needsAccess = arguments.contains("--test-needs-access")
        let ready = arguments.contains("--test-ready")
        guard ready || needsAccess else { return nil }

        let fm = FileManager.default
        let root = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("CarrierSwitchUITest-\(UUID().uuidString)")
        let bundles = (root as NSString).appendingPathComponent("Bundles")
        let links = (root as NSString).appendingPathComponent("BundleLinks")

        let cmcc = (bundles as NSString).appendingPathComponent("CMCC_cn.bundle")
        let cmhk = (bundles as NSString).appendingPathComponent("CMCC_hk.bundle")
        let ctm = (bundles as NSString).appendingPathComponent("CTM_mo.bundle")
        let nonPublic = (bundles as NSString).appendingPathComponent("NonPublicNetwork.bundle")
        for dir in [bundles, links, cmcc, cmhk, ctm, nonPublic] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }

        let targetRoots: [CarrierTarget: [String]] = [
            .cmcc: [cmcc], .cmhk: [cmhk], .ctm: [ctm], .nonPublic: [nonPublic],
        ]

        if needsAccess {
            // Make BundleLinks unreadable so CSInspectWorkspace genuinely reports accessDenied.
            chmod(links, 0o000)
            return TestWorkspaceFixture(
                bundleLinksPath: links,
                targetRoots: targetRoots,
                initialSlot: .one,
                autoSlot: nil,
                slotManuallySelected: false,
                backupRecords: [],
                preAcceptChecklist: true
            )
        }

        let link1 = (links as NSString).appendingPathComponent(CarrierPaths.carrier1)
        let link2 = (links as NSString).appendingPathComponent(CarrierPaths.carrier2)
        var records: [BackupRecord] = []

        if arguments.contains("--test-with-backup") {
            let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
            symlink(cmcc, link1)
            symlink(ctm, link2)
            symlink(cmhk, (links as NSString).appendingPathComponent(newest))
            records.append(BackupRecord(name: newest, target: cmhk, originalDirectoryMode: 0o755, createdAt: Date(), slot: 1))
            if arguments.contains("--test-old-backups") {
                symlink(ctm, (links as NSString).appendingPathComponent("Carrier1Bundle.bundle.carrierswitch-20261210-092000-A1B2C3.bak"))
                symlink(cmhk, (links as NSString).appendingPathComponent("Carrier1Bundle.bundle.bak"))
            }
            chmod(links, 0o555)
        } else {
            symlink(cmhk, link1)
            symlink(ctm, link2)
            chmod(links, 0o755)
        }

        let autoSlot: CarrierSlot = arguments.contains("--test-auto-slot2") ? .two : .one
        return TestWorkspaceFixture(
            bundleLinksPath: links,
            targetRoots: targetRoots,
            initialSlot: .one,
            autoSlot: autoSlot,
            slotManuallySelected: false,
            backupRecords: records,
            preAcceptChecklist: true
        )
    }
}
#endif
