import Darwin
import Foundation
import SwiftUI

@main
struct CarrierSwitchApp: App {
    @StateObject private var model: CarrierSwitchModel

    init() {
        #if DEBUG
        if let fixture = UITestFixture.prepare(arguments: ProcessInfo.processInfo.arguments) {
            _model = StateObject(wrappedValue: CarrierSwitchModel(
                directory: fixture.bundleLinksPath,
                targetRoots: fixture.targetRoots,
                persistPreferences: false,
                initialSlot: fixture.initialSlot,
                initialBackupRecords: fixture.backupRecords,
                detectDataSlot: fixture.detectSlot
            ))
            return
        }
        #endif
        _model = StateObject(wrappedValue: CarrierSwitchModel())
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}

#if DEBUG
private struct UITestFixture {
    let bundleLinksPath: String
    let targetRoots: [CarrierTarget: [String]]
    let initialSlot: CarrierSlot
    let backupRecords: [BackupRecord]
    let detectSlot: @Sendable () -> DataSlotDetection

    static func prepare(arguments: [String]) -> UITestFixture? {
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
            return UITestFixture(bundleLinksPath: links, targetRoots: roots, initialSlot: .one, backupRecords: []) {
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
        return UITestFixture(bundleLinksPath: links, targetRoots: roots, initialSlot: .one, backupRecords: records) {
            DataSlotDetection(slot: autoSlot, source: "test-fixture", detail: "slot-\(autoSlot)")
        }
    }
}
#endif
