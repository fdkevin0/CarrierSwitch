import CoreTelephony
import Darwin
import Foundation
import SwiftUI
import UIKit

enum CarrierTarget: String, CaseIterable, Identifiable {
    case cmcc, cmhk, ctm, nonPublic

    struct Spec {
        let paths: [String]
        let title, fullName, shortName, code, subtitle, icon: String
        let accent, secondaryAccent: Color
    }

    var id: String { rawValue }

    var spec: Spec {
        switch self {
        case .cmcc:
            return Spec(paths: [CarrierPaths.cmcc, CarrierPaths.cmccNamed],
                        title: "中国移动", fullName: "中国移动", shortName: "CMCC", code: "46000",
                        subtitle: "中国内地 · 标准配置", icon: "antenna.radiowaves.left.and.right",
                        accent: Color(red: 0.16, green: 0.45, blue: 0.98),
                        secondaryAccent: Color(red: 0.08, green: 0.68, blue: 0.76))
        case .cmhk:
            return Spec(paths: [CarrierPaths.cmhk, CarrierPaths.cmhkNamed],
                        title: "CMHK", fullName: "CMHK", shortName: "CMHK", code: "45412",
                        subtitle: "中国移动香港", icon: "building.2.fill",
                        accent: Color(red: 0.86, green: 0.26, blue: 0.40),
                        secondaryAccent: Color(red: 0.96, green: 0.49, blue: 0.30))
        case .ctm:
            return Spec(paths: [CarrierPaths.ctm, CarrierPaths.ctmNamed],
                        title: "CTM", fullName: "CTM", shortName: "CTM", code: "45501",
                        subtitle: "澳门电讯", icon: "globe.asia.australia.fill",
                        accent: Color(red: 0.00, green: 0.53, blue: 0.73),
                        secondaryAccent: Color(red: 0.12, green: 0.68, blue: 0.62))
        case .nonPublic:
            return Spec(paths: [CarrierPaths.nonPublic],
                        title: "NonPublic", fullName: "NonPublicNetwork", shortName: "NonPublic", code: "通用配置",
                        subtitle: "高通基带优先 · 更通用", icon: "square.stack.3d.up.fill",
                        accent: Color(red: 0.38, green: 0.31, blue: 0.90),
                        secondaryAccent: Color(red: 0.14, green: 0.68, blue: 0.62))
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
    var title: String { "卡\(rawValue)" }
    var other: CarrierSlot { self == .one ? .two : .one }
    var linkName: String { self == .one ? CarrierPaths.carrier1 : CarrierPaths.carrier2 }
}

struct CarrierDescriptor {
    let shortName, fullName, code, iconName: String

    static let unknown = CarrierDescriptor(shortName: "未知配置", fullName: "尚未识别", code: "未检测", iconName: "questionmark.circle")

    static func from(target: CarrierTarget) -> CarrierDescriptor {
        let s = target.spec
        return CarrierDescriptor(shortName: s.shortName, fullName: s.fullName, code: s.code, iconName: s.icon)
    }

    static func describe(_ path: String?) -> CarrierDescriptor {
        guard var value = path, !value.isEmpty else { return .unknown }
        if let target = CarrierTarget.from(path: value) { return from(target: target) }
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        let display = (value as NSString).lastPathComponent
        return CarrierDescriptor(shortName: display.isEmpty ? "未知配置" : display,
                                 fullName: display.isEmpty ? "未知配置" : display,
                                 code: "路径", iconName: "link")
    }
}

struct BackupRecord: Codable, Equatable {
    let name, target: String
    let originalDirectoryMode: UInt32
    let createdAt: Date
    let slot: Int
}

struct ModelAlert: Identifiable {
    let id = UUID()
    let title, message: String
}

struct OperationSummary: Identifiable {
    enum Kind { case switched, restored }
    let id = UUID()
    let kind: Kind
    let slot: CarrierSlot
    let result: OperationResult
    let warnings: [String]

    var before: String {
        let d = CarrierDescriptor.describe(result.previousTarget)
        return "\(d.fullName) · \(d.code)"
    }
    var after: String {
        let d = CarrierDescriptor.describe(result.resultingTarget)
        return "\(d.fullName) · \(d.code)"
    }
    var title: String { kind == .switched ? "切换完成" : "已恢复备份" }
    var message: String {
        kind == .switched
            ? "\(slot.title) 的 \(slot.linkName) 已指向 \(CarrierDescriptor.describe(result.resultingTarget).fullName)。重启 iPhone 后才会使用新配置。"
            : "\(slot.title) 的 \(slot.linkName) 已恢复到之前的配置。重启 iPhone 后生效。"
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

private actor CarrierEngineActor {
    let directory: String
    let targetRoots: [CarrierTarget: [String]]?

    init(directory: String, targetRoots: [CarrierTarget: [String]]? = nil) {
        self.directory = directory
        self.targetRoots = targetRoots
    }

    func inspectAll() -> ([Int: WorkspaceStatus], CSDataSlotDetection) {
        ([1: CarrierEngine.inspect(directoryPath: directory, linkName: CarrierPaths.carrier1),
          2: CarrierEngine.inspect(directoryPath: directory, linkName: CarrierPaths.carrier2)],
         CSDetectActiveDataSlot())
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
            lines.append("directoryOwner: uid=\(uid) · appUid=\(getuid())")
        } else {
            lines.append("directoryOwner: 无法读取 · appUid=\(getuid())")
        }
        var st = stat()
        if lstat(directory, &st) == 0 { lines.append("directoryFlags: \(st.st_flags)") }
        let linkPath = (directory as NSString).appendingPathComponent(linkName)
        if lstat(linkPath, &st) == 0 { lines.append("linkOwner: uid=\(st.st_uid) · flags: \(st.st_flags)") }
        return lines
    }
}

enum CSDateFormatters {
    static let backupName: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"; return f
    }()
    static let backupDisplay: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_Hans_CN"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f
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

    private enum Key {
        static let backups = "carrierswitch.backupRecords.v2"
        static let target = "carrierswitch.selectedTarget.v1"
        static let slot = "carrierswitch.selectedSlot.v1"
        static let lock = "carrierswitch.lockAfterSwitch.v1"
    }

    init() {
        #if DEBUG
        if let fixture = TestWorkspaceFixture.prepare(arguments: ProcessInfo.processInfo.arguments) {
            self.engine = CarrierEngineActor(directory: fixture.bundleLinksPath, targetRoots: fixture.targetRoots)
            self.persistPreferences = false
            self.simulatedAutoSlot = fixture.autoSlot
            self.selectedSlot = fixture.initialSlot
            self.backupRecords = fixture.backupRecords
            self.acceptsSlot = true; self.acceptsDataLine = true; self.acceptsRestart = true
            return
        }
        #endif

        self.engine = CarrierEngineActor(directory: CarrierPaths.bundleLinks)
        self.persistPreferences = true
        self.simulatedAutoSlot = nil

        if let raw = defaults.string(forKey: Key.target), let t = CarrierTarget(rawValue: raw) { selectedTarget = t }
        if let s = CarrierSlot(rawValue: defaults.integer(forKey: Key.slot)) { selectedSlot = s }
        if defaults.object(forKey: Key.lock) != nil { lockAfterSwitch = defaults.bool(forKey: Key.lock) }
        if let data = defaults.data(forKey: Key.backups), let recs = try? JSONDecoder().decode([BackupRecord].self, from: data) {
            backupRecords = recs
        }
    }

    // MARK: - Derived State

    var currentDescriptor: CarrierDescriptor { CarrierDescriptor.describe(status?.linkTarget) }
    var selectedDescriptor: CarrierDescriptor { CarrierDescriptor.from(target: selectedTarget) }
    func descriptor(for slot: CarrierSlot) -> CarrierDescriptor { CarrierDescriptor.describe(statusBySlot[slot.rawValue]?.linkTarget) }
    var isCurrentTargetSelected: Bool { CarrierTarget.from(path: status?.linkTarget) == selectedTarget }
    var prerequisitesMet: Bool { acceptsSlot && acceptsDataLine && acceptsRestart }
    var isDirectoryLocked: Bool { status?.directoryLocked ?? false }
    var backups: [BackupItem] { status?.backups ?? [] }
    var backupRecord: BackupRecord? { backupRecords.first { $0.slot == selectedSlot.rawValue } }
    var activeBackup: BackupItem? { backupRecord.flatMap { rec in backups.first { $0.name == rec.name } } }

    var canSwitch: Bool {
        guard let status else { return false }
        return status.accessReady && status.linkKind == .symbolicLink && prerequisitesMet &&
            !isCurrentTargetSelected && !isWorking && !isRefreshing && !status.directoryLocked
    }

    var oldAutomaticBackups: [BackupItem] {
        let auto = backups.filter(\.automatic)
        guard let newest = auto.first(where: { $0.name == backupRecord?.name }) ?? auto.first else { return [] }
        return auto.filter { $0.name != newest.name }
    }

    var switchButtonTitle: String {
        if isWorking { return "正在处理…" }
        if let status, !status.accessReady { return "需要文件访问权限" }
        if isCurrentTargetSelected { return "当前已是此配置" }
        if isDirectoryLocked { return "请先打开上方总开关" }
        if !prerequisitesMet { return "请先完成上方确认" }
        return "备份并切换到 \(selectedTarget.spec.shortName)"
    }

    var accessBannerTitle: String {
        guard let status else { return "正在读取文件状态" }
        return status.directoryExists ? "尚未取得文件访问权限" : "找不到 BundleLinks 目录"
    }

    var accessBannerMessage: String {
        guard let status else { return "正在确认 \(selectedSlot.title) 的 \(selectedSlot.linkName)。" }
        return status.directoryExists
            ? "App 会自动尝试 worse_query 与 hotd0g。若 hotd0g 需要中转，请选择一个“我的 iPhone”里的文件夹；App 不会修改或上传它。"
            : "请确认设备已插入 SIM 卡且系统已生成 Carrier Bundles 目录。"
    }

    var accessRouteSummary: String {
        guard let status else { return "访问通道检测中" }
        if status.worseQueryAvailable {
            return status.accessReady ? "双通道就绪：worse_query 优先 · hotd0g 回退" : "worse_query 已启用 · hotd0g 回退"
        }
        return "hotd0g 通道 · worse_query 当前不可用"
    }

    var statusAccessErrorText: String? { status?.accessError.map { formatError($0, slot: selectedSlot) } }

    /// Single source of truth for both DiagnosticsView and copied diagnostic text.
    var diagnosticRows: [DiagnosticRow] {
        var rows: [DiagnosticRow] = []
        if let status {
            rows.append(DiagnosticRow("文件访问", value: status.accessReady ? "已就绪" : "未就绪", tint: status.accessReady ? .csGreen : .csOrange))
            rows.append(DiagnosticRow("所选卡槽", value: "\(selectedSlot.title) · \(selectedSlot.linkName)"))
            rows.append(DiagnosticRow("自动识别", value: autoDetectionMessage))
            if !autoDetectionDetail.isEmpty { rows.append(DiagnosticRow("识别依据", value: autoDetectionDetail, monospaced: true)) }
            rows.append(DiagnosticRow("目录权限", value: "\(status.directoryModeString) · \(status.directoryLocked ? "已锁定" : "可写")"))
            rows.append(DiagnosticRow("符号链接", value: Self.linkKindText(status.linkKind)))
            rows.append(DiagnosticRow("当前指向", value: currentDescriptor.code == "未检测" ? "未检测" : "\(currentDescriptor.fullName) · \(currentDescriptor.code)"))
            rows.append(DiagnosticRow("目标路径", value: status.linkTargetExists ? (status.linkTargetIsDirectory ? "可读取（文件夹）" : "可读取") : "App 内无法验证"))
            rows.append(DiagnosticRow("备份数量", value: "\(status.backups.count)"))
            rows.append(DiagnosticRow("worse_query", value: status.worseQueryAvailable ? "可用" : "不可用", tint: status.worseQueryAvailable ? .csGreen : .csMuted))
            rows.append(DiagnosticRow("App Group", value: status.appGroupIdentifier ?? "未提供", monospaced: true))
            rows.append(DiagnosticRow("hotd0g", value: status.hotdogStatus, monospaced: true))
            rows.append(DiagnosticRow("hotd0g 标记", value: Self.carrierStateText(status.hotdogCarrierState), tint: status.accessReady ? .csGreen : .csOrange))
        }
        rows.append(DiagnosticRow("BundleLinks", value: status?.directoryPath ?? CarrierPaths.bundleLinks, monospaced: true))
        rows.append(DiagnosticRow("系统", value: "iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)"))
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
        let survivors = backupRecords.filter { rec in
            guard let s = statuses[rec.slot], s.accessReady else { return true }
            return s.backups.contains { $0.name == rec.name }
        }
        if survivors.count != backupRecords.count {
            backupRecords = survivors
            saveBackupRecords()
        }
    }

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
        autoDetectedSlot = nil
        autoDetectionMessage = "未能自动识别当前蜂窝数据卡；请手动选择要修改的卡。"
    }

    private func applyAutoSelectedSlotIfNeeded() {
        guard !slotWasManuallySelected, !isWorking, let detected = autoDetectedSlot, detected != selectedSlot else { return }
        setSelectedSlot(detected)
    }

    // MARK: - User Actions

    private func setSelectedSlot(_ slot: CarrierSlot) {
        selectedSlot = slot
        status = statusBySlot[slot.rawValue]
        acceptsSlot = false; acceptsDataLine = false; acceptsRestart = false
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
        op: @escaping @Sendable (String, [CarrierTarget: [String]]?) -> OperationResult,
        onResult: @escaping (OperationResult) -> Void
    ) {
        isWorking = true
        Task {
            let (result, other) = await engine.runMutation(slot: slot, op)
            isWorking = false
            var next = statusBySlot
            next[slot.rawValue] = result.status
            next[slot.other.rawValue] = other
            adopt(next)
            onResult(result)
        }
    }

    func setBundleLinksLocked(_ locked: Bool) {
        guard !isWorking, !isRefreshing, status?.accessReady == true, isDirectoryLocked != locked else { return }
        let slot = selectedSlot
        performWrite(slot: slot, op: { dir, _ in
            CarrierEngine.setBundleLinksLocked(directoryPath: dir, locked: locked, linkName: slot.linkName)
        }) { [self] result in
            if !result.ok {
                alert = ModelAlert(title: locked ? "锁定失败" : "解锁失败", message: formatFailure(result, slot: slot))
            }
        }
    }

    func performSwitch() {
        guard canSwitch else { return }
        let slot = selectedSlot, target = selectedTarget, lock = lockAfterSwitch
        let backup = "\(slot.linkName).carrierswitch-\(CSDateFormatters.backupName.string(from: Date()))-\(UUID().uuidString.prefix(6)).bak"
        performWrite(slot: slot, op: { dir, roots in
            CarrierEngine.switchLink(directoryPath: dir, linkName: slot.linkName,
                                     targets: roots?[target] ?? target.spec.paths,
                                     backupName: backup, lockDirectory: lock)
        }) { [self] result in
            if result.ok {
                if let name = result.backupName, let prev = result.previousTarget {
                    replaceBackupRecord(BackupRecord(name: name, target: prev, originalDirectoryMode: result.directoryModeBefore,
                                                     createdAt: Date(), slot: slot.rawValue))
                }
                operationSummary = OperationSummary(kind: .switched, slot: slot, result: result, warnings: result.warnings.map(formatWarning))
            } else {
                alert = ModelAlert(title: "切换失败", message: formatFailure(result, slot: slot))
            }
        }
    }

    func restoreBackup(named name: String) {
        guard !isWorking, !isRefreshing, backups.contains(where: { $0.name == name }) else { return }
        let slot = selectedSlot
        let mode: UInt32 = backupRecord?.name == name ? (backupRecord?.originalDirectoryMode ?? 0o755) : 0o755
        performWrite(slot: slot, op: { dir, _ in
            CarrierEngine.restoreBackup(directoryPath: dir, linkName: slot.linkName, backupName: name, restoreDirectoryMode: mode)
        }) { [self] result in
            if result.ok {
                if let saved = result.savedCurrentAs, let prev = result.previousTarget {
                    replaceBackupRecord(BackupRecord(name: saved, target: prev, originalDirectoryMode: result.directoryModeAfter,
                                                     createdAt: Date(), slot: slot.rawValue))
                }
                operationSummary = OperationSummary(kind: .restored, slot: slot, result: result, warnings: result.warnings.map(formatWarning))
            } else {
                alert = ModelAlert(title: "恢复失败", message: formatFailure(result, slot: slot))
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
        let (result, other) = await engine.runMutation(slot: slot) { dir, _ in
            CarrierEngine.deleteBackups(directoryPath: dir, linkName: slot.linkName, backupNames: names)
        }
        isWorking = false
        var next = statusBySlot
        next[slot.rawValue] = result.status
        next[slot.other.rawValue] = other
        adopt(next)

        if !result.ok { return ModelAlert(title: "删除失败", message: formatFailure(result, slot: slot)) }
        let warnings = result.warnings.map(formatWarning)
        return warnings.isEmpty ? nil : ModelAlert(title: "已删除，但有注意事项", message: warnings.joined(separator: "\n"))
    }

    func setCarrierFolder(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        let accepted = wq_hotdog_set_carrier_url(url)
        if accessed { url.stopAccessingSecurityScopedResource() }
        if accepted {
            wq_hotdog_reset()
            Task {
                let (statuses, detection) = await engine.inspectAll()
                adopt(statuses)
                applyTelephonyDetection(detection)
            }
        } else {
            alert = ModelAlert(title: "无法使用这个文件夹",
                               message: "请选择“我的 iPhone”里的普通文件夹（不要选系统目录）。建议新建一个名为 CarrierSwitch 的文件夹。")
        }
    }

    func loadDiagnosticsText() async -> String {
        var lines = ["CarrierSwitch 诊断"]
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
            lines.append("App \(v) (\(b))")
        }
        lines.append("")
        lines += diagnosticRows.map { "\($0.title): \($0.value)" }
        lines.append("dataServiceIdentifier: \(telephonyInfo.dataServiceIdentifier ?? "—")")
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
        func p(_ s: String) -> String { s.isEmpty ? "" : "（\(s)）" }
        switch error {
        case .invalidPath(let d): return "目标或目录路径无效\(p(d))"
        case .invalidLinkName: return "不支持的卡槽链接名"
        case .invalidBackupName: return "备份文件名无效"
        case .directoryMissing: return "找不到 BundleLinks 目录"
        case .directoryNotFolder: return "BundleLinks 路径不是一个文件夹"
        case .accessDenied(let d): return "没有访问 BundleLinks 的权限\(p(d))"
        case .linkMissing: return "找不到 \(slot.linkName)，未做任何修改"
        case .linkNotSymlink: return "当前 \(slot.linkName) 不是符号链接；为保护现有数据，未做修改"
        case .backupExists(let d): return "备份文件名已存在\(p(d))"
        case .backupNotFound: return "找不到这个备份，或它已经不是有效的符号链接"
        case .targetMissing(let d): return "找不到可用的目标 Carrier Bundle\(p(d))"
        case .unlockFailed(let d): return "无法临时解锁 BundleLinks 目录\(p(d))"
        case .backupRenameFailed(let d): return "无法备份原符号链接\(p(d))"
        case .symlinkCreateFailed(let d): return "无法创建新的符号链接\(p(d))"
        case .linkActivateFailed(let d): return "无法启用新符号链接\(p(d))"
        case .verifyMismatch: return "写入后回读指向不符，已尝试回滚"
        case .restoreFailed(let d): return "无法恢复所选备份\(p(d))"
        case .deleteFailed(let del, let tot): return "已删除 \(del) 份备份，\(tot - del) 份未能删除"
        case .chmodFailed(let d): return "修改 BundleLinks 目录权限失败\(p(d))"
        }
    }

    private func formatWarning(_ warning: EngineWarning) -> String {
        switch warning {
        case .unverifiedTarget(let d): return "无法预先确认目标是否存在（\(d)），已按顺序写入符号链接。"
        case .pruneSkipped: return "无法确认最新备份，旧的自动备份未清理。"
        case .pruneItemFailed(let n, let r): return "旧的自动备份 \(n) 未能清理（\(r)）。"
        case .lockFailed(let d): return "操作成功，但锁定 BundleLinks 失败（\(d)）。"
        case .modeRestoreFailed(let d): return "恢复目录权限失败（\(d)）。"
        case .rollbackLinkChanged: return "回滚时发现链接被其他操作改动，未覆盖它；请检查备份。"
        case .rollbackFailed(let d): return "回滚未能完全完成（\(d)）。"
        case .deleteItemFailed(let n, let r): return "未能删除备份 \(n)（\(r)）。"
        }
    }

    private func formatFailure(_ result: OperationResult, slot: CarrierSlot) -> String {
        var parts = [result.error.map { formatError($0, slot: slot) } ?? "操作失败"]
        if result.rollbackAttempted {
            parts.append(result.rollbackSucceeded ? "已自动回滚，原链接已恢复。" : "自动回滚没有完全成功，请先在本页确认当前链接。")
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
        case .missing: return "不存在"; case .symbolicLink: return "符号链接"
        case .directory: return "文件夹（不是链接）"; case .regularFile: return "普通文件（不是链接）"
        case .other: return "其他"
        }
    }

    static func carrierStateText(_ state: Int) -> String {
        switch state { case 0: return "缺少中转标记"; case 1: return "尚未验证"; case 2: return "中转标记已就绪"; default: return "未知" }
    }
}

#if DEBUG
private struct TestWorkspaceFixture {
    let bundleLinksPath: String
    let targetRoots: [CarrierTarget: [String]]
    let initialSlot: CarrierSlot
    let autoSlot: CarrierSlot?
    let backupRecords: [BackupRecord]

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
            return TestWorkspaceFixture(bundleLinksPath: links, targetRoots: roots, initialSlot: .one, autoSlot: nil, backupRecords: [])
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
        return TestWorkspaceFixture(bundleLinksPath: links, targetRoots: roots, initialSlot: .one,
                                    autoSlot: arguments.contains("--test-auto-slot2") ? .two : .one, backupRecords: records)
    }
}
#endif
