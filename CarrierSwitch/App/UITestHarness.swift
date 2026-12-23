#if DEBUG
import Darwin
import Foundation
import WQAccess

enum UITestHarness {
    private static let tempPrefix = "CarrierSwitchUITest-"

    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            && ProcessInfo.processInfo.environment[UITestLaunch.scenarioKey] == nil
    }

    @MainActor
    static func makeModelIfConfigured(environment: [String: String] = ProcessInfo.processInfo.environment) -> CarrierSwitchModel? {
        guard let raw = environment[UITestLaunch.scenarioKey], let scenario = UITestLaunch.Scenario(rawValue: raw) else { return nil }
        let fm = FileManager.default, tempDir = NSTemporaryDirectory()
        for item in (try? fm.contentsOfDirectory(atPath: tempDir)) ?? [] where item.hasPrefix(tempPrefix) {
            let dir = (tempDir as NSString).appendingPathComponent(item)
            chmod((dir as NSString).appendingPathComponent("BundleLinks"), mode_t(DirectoryMode.writable))
            try? fm.removeItem(atPath: dir)
        }
        wq_hotdog_reset()

        let root = environment[UITestLaunch.rootPathKey] ?? (tempDir as NSString).appendingPathComponent("\(tempPrefix)\(UUID().uuidString)")
        let bundles = (root as NSString).appendingPathComponent("Bundles")
        let links = (root as NSString).appendingPathComponent("BundleLinks")
        let paths: [CarrierTarget: String] = [
            .cmcc: "CMCC_cn.bundle", .cmhk: "CMCC_hk.bundle", .ctm: "CTM_mo.bundle", .nonPublic: "NonPublicNetwork.bundle",
        ].mapValues { (bundles as NSString).appendingPathComponent($0) }
        for dir in [links] + paths.values { try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }

        let roots = paths.mapValues { [$0] }
        let defaults = UserDefaults(suiteName: "\(Bundle.main.bundleIdentifier ?? "carrierswitch").uitest.\(UUID().uuidString)") ?? .standard

        if scenario == .needsAccess {
            chmod(links, 0o000)
            return CarrierSwitchModel(directory: links, targetRoots: roots, defaults: defaults, persistPreferences: false,
                                      initialSlot: .one, initialBackupRecords: [],
                                      detectDataSlot: { DataSlotDetection(slot: nil, source: "ui-test", detail: "no-access") })
        }

        let linkPath: (String) -> String = { (links as NSString).appendingPathComponent($0) }
        let withBackups = environment[UITestLaunch.backupsKey] == "1"
        symlink(paths[withBackups ? .cmcc : .cmhk]!, linkPath(CarrierPaths.carrier1))
        symlink(paths[.ctm]!, linkPath(CarrierPaths.carrier2))

        var records: [BackupRecord] = []
        if withBackups {
            let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
            symlink(paths[.cmhk]!, linkPath(newest))
            symlink(paths[.ctm]!, linkPath("Carrier1Bundle.bundle.carrierswitch-20261210-092000-A1B2C3.bak"))
            symlink(paths[.nonPublic]!, linkPath("Carrier1Bundle.bundle.bak"))
            records.append(BackupRecord(name: newest, target: paths[.cmhk]!, originalDirectoryMode: DirectoryMode.writable, createdAt: Date(), slot: .one))
        }

        chmod(links, mode_t(environment[UITestLaunch.lockedKey] == "1" ? DirectoryMode.locked : DirectoryMode.writable))
        let detected = environment[UITestLaunch.dataSlotKey].flatMap(Int.init).flatMap(CarrierSlot.init(rawValue:)) ?? .one
        return CarrierSwitchModel(directory: links, targetRoots: roots, defaults: defaults, persistPreferences: false,
                                  initialSlot: .one, initialBackupRecords: records,
                                  detectDataSlot: { DataSlotDetection(slot: detected, source: "ui-test", detail: "slot-\(detected.rawValue)") })
    }
}
#endif
