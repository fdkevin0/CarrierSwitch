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
        guard let rawScenario = environment[UITestLaunch.scenarioKey],
              let scenario = UITestLaunch.Scenario(rawValue: rawScenario) else {
            return nil
        }

        cleanupPreviousWorkspaces()
        wq_hotdog_reset()

        let fm = FileManager.default
        let root = environment[UITestLaunch.rootPathKey]
            ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("\(tempPrefix)\(UUID().uuidString)")
        let bundles = (root as NSString).appendingPathComponent("Bundles")
        let links = (root as NSString).appendingPathComponent("BundleLinks")
        let bundlePath: (String) -> String = { (bundles as NSString).appendingPathComponent($0) }
        let cmcc = bundlePath("CMCC_cn.bundle")
        let cmhk = bundlePath("CMCC_hk.bundle")
        let ctm = bundlePath("CTM_mo.bundle")
        let nonPublic = bundlePath("NonPublicNetwork.bundle")

        for dir in [links, cmcc, cmhk, ctm, nonPublic] {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }

        let roots: [CarrierTarget: [String]] = [
            .cmcc: [cmcc],
            .cmhk: [cmhk],
            .ctm: [ctm],
            .nonPublic: [nonPublic],
        ]

        let prefix = Bundle.main.bundleIdentifier ?? "carrierswitch"
        let suiteName = "\(prefix).uitest.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName) ?? .standard

        if scenario == .needsAccess {
            chmod(links, 0o000)
            return CarrierSwitchModel(
                directory: links,
                targetRoots: roots,
                defaults: isolatedDefaults,
                persistPreferences: false,
                initialSlot: .one,
                initialBackupRecords: [],
                detectDataSlot: { DataSlotDetection(slot: nil, source: "ui-test", detail: "no-access") }
            )
        }

        let linkPath: (String) -> String = { (links as NSString).appendingPathComponent($0) }
        let backupPreset = environment[UITestLaunch.backupsKey].flatMap(UITestLaunch.BackupsPreset.init(rawValue:)) ?? .none
        var records: [BackupRecord] = []

        switch backupPreset {
        case .none:
            symlink(cmhk, linkPath(CarrierPaths.carrier1))
            symlink(ctm, linkPath(CarrierPaths.carrier2))
        case .single:
            let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
            symlink(cmcc, linkPath(CarrierPaths.carrier1))
            symlink(ctm, linkPath(CarrierPaths.carrier2))
            symlink(cmhk, linkPath(newest))
            records.append(BackupRecord(
                name: newest,
                target: cmhk,
                originalDirectoryMode: DirectoryMode.writable,
                createdAt: Date(),
                slot: .one
            ))
        case .withOldAndManual:
            let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
            let older = "Carrier1Bundle.bundle.carrierswitch-20261210-092000-A1B2C3.bak"
            let manual = "Carrier1Bundle.bundle.bak"
            symlink(cmcc, linkPath(CarrierPaths.carrier1))
            symlink(ctm, linkPath(CarrierPaths.carrier2))
            symlink(cmhk, linkPath(newest))
            symlink(ctm, linkPath(older))
            symlink(nonPublic, linkPath(manual))
            records.append(BackupRecord(
                name: newest,
                target: cmhk,
                originalDirectoryMode: DirectoryMode.writable,
                createdAt: Date(),
                slot: .one
            ))
        }

        let startLocked = environment[UITestLaunch.lockedKey] == "1"
        chmod(links, mode_t(startLocked ? DirectoryMode.locked : DirectoryMode.writable))

        let detectedSlot = environment[UITestLaunch.dataSlotKey]
            .flatMap(Int.init)
            .flatMap(CarrierSlot.init(rawValue:)) ?? .one

        return CarrierSwitchModel(
            directory: links,
            targetRoots: roots,
            defaults: isolatedDefaults,
            persistPreferences: false,
            initialSlot: .one,
            initialBackupRecords: records,
            detectDataSlot: {
                DataSlotDetection(slot: detectedSlot, source: "ui-test", detail: "slot-\(detectedSlot.rawValue)")
            }
        )
    }

    private static func cleanupPreviousWorkspaces() {
        let fm = FileManager.default
        let tempDir = NSTemporaryDirectory()
        guard let items = try? fm.contentsOfDirectory(atPath: tempDir) else { return }
        for item in items where item.hasPrefix(tempPrefix) {
            let root = (tempDir as NSString).appendingPathComponent(item)
            let links = (root as NSString).appendingPathComponent("BundleLinks")
            chmod(links, mode_t(DirectoryMode.writable))
            try? fm.removeItem(atPath: root)
        }
    }
}
#endif
