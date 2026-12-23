import Darwin
import Foundation
import Testing
@testable import CarrierSwitch

final class TestWorkspace {
    let root: String
    let links: String
    let cmcc: String
    let cmhk: String
    let ctm: String
    let nonPublic: String
    let defaultsSuite: String
    let defaults: UserDefaults

    init(_ name: String) throws {
        let fm = FileManager.default
        let tmp = (NSTemporaryDirectory() as NSString).appendingPathComponent("CarrierSwitchTests-\(name)-\(UUID().uuidString)")
        try fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        root = realpath(tmp, &buf).map { String(cString: $0) } ?? tmp
        links = (root as NSString).appendingPathComponent("BundleLinks")
        cmcc = (root as NSString).appendingPathComponent("CMCC_cn.bundle")
        cmhk = (root as NSString).appendingPathComponent("CMCC_hk.bundle")
        ctm = (root as NSString).appendingPathComponent("CTM_mo.bundle")
        nonPublic = (root as NSString).appendingPathComponent("NonPublicNetwork.bundle")

        for dir in [links, cmcc, cmhk, ctm, nonPublic] {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            chmod(dir, mode_t(DirectoryMode.writable))
        }
        defaultsSuite = "\(Bundle.main.bundleIdentifier ?? "carrierswitch").tests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: defaultsSuite))
    }

    deinit {
        chmod(links, mode_t(DirectoryMode.writable))
        try? FileManager.default.removeItem(atPath: root)
        defaults.removePersistentDomain(forName: defaultsSuite)
    }

    var targetRoots: [CarrierTarget: [String]] { [.cmcc: [cmcc], .cmhk: [cmhk], .ctm: [ctm], .nonPublic: [nonPublic]] }
    func linkPath(_ name: String) -> String { (links as NSString).appendingPathComponent(name) }
    func createSymlink(target: String, linkName: String) { #expect(symlink(target, linkPath(linkName)) == 0) }
    func readSymlink(_ linkName: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath(linkName)) }
    func backupNames(for link: String = CarrierPaths.carrier1) -> [String] { CarrierEngine.inspect(directoryPath: links, linkName: link).backups.map(\.name) }

    func switchLink(to target: String, backup: String, link: String = CarrierPaths.carrier1, lock: Bool = false) -> OperationResult {
        CarrierEngine.switchLink(directoryPath: links, linkName: link, targets: [target], backupName: backup, lockDirectory: lock)
    }

    func restore(_ backup: String, link: String = CarrierPaths.carrier1, mode: UInt32 = DirectoryMode.writable) -> OperationResult {
        CarrierEngine.restoreBackup(directoryPath: links, linkName: link, backupName: backup, restoreDirectoryMode: mode)
    }

    func deleteBackups(_ names: [String], link: String = CarrierPaths.carrier1) -> OperationResult {
        CarrierEngine.deleteBackups(directoryPath: links, linkName: link, backupNames: names)
    }

    @MainActor
    func makeModel(
        detectedSlot: CarrierSlot? = .one, persistPreferences: Bool = true,
        initialSlot: CarrierSlot? = nil, initialBackupRecords: [BackupRecord]? = nil
    ) -> CarrierSwitchModel {
        CarrierSwitchModel(
            directory: links, targetRoots: targetRoots, defaults: defaults, persistPreferences: persistPreferences,
            initialSlot: initialSlot, initialBackupRecords: initialBackupRecords,
            detectDataSlot: { DataSlotDetection(slot: detectedSlot, source: "unit-test", detail: detectedSlot.map { "slot-\($0.rawValue)" } ?? "none") },
            deviceDescription: { "Test-Device" }, dataServiceIdentifier: { "test-slot" }
        )
    }
}
