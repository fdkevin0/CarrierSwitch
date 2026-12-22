import Darwin
import Foundation
import XCTest

@MainActor
final class CarrierSwitchModelTests: XCTestCase {
    private struct TestFixture {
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
            let tmp = (NSTemporaryDirectory() as NSString).appendingPathComponent("CarrierSwitchModelTests-\(name)-\(UUID().uuidString)")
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
                chmod(dir, 0o755)
            }
            defaultsSuite = "com.aaron.carrierswitch.tests.\(UUID().uuidString)"
            defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
        }

        var targetRoots: [CarrierTarget: [String]] {
            [.cmcc: [cmcc], .cmhk: [cmhk], .ctm: [ctm], .nonPublic: [nonPublic]]
        }

        func linkPath(_ name: String) -> String { (links as NSString).appendingPathComponent(name) }

        @MainActor
        func makeModel(detectedSlot: Int = 1) -> CarrierSwitchModel {
            CarrierSwitchModel(directory: links,
                               targetRoots: targetRoots,
                               defaults: defaults,
                               persistPreferences: true,
                               detectDataSlot: { DataSlotDetection(slot: detectedSlot, source: "unit-test", detail: "slot-\(detectedSlot)") },
                               deviceDescription: { "macOS-Test" },
                               dataServiceIdentifier: { "test-slot" })
        }

        func cleanup() {
            chmod(links, 0o755)
            try? FileManager.default.removeItem(atPath: root)
            defaults.removePersistentDomain(forName: defaultsSuite)
        }
    }

    func testAutoDetectsDataSlotAndManualOverride() async throws {
        let f = try TestFixture("auto-slot"); defer { f.cleanup() }
        XCTAssertEqual(symlink(f.cmhk, f.linkPath(CarrierPaths.carrier1)), 0)
        XCTAssertEqual(symlink(f.ctm, f.linkPath(CarrierPaths.carrier2)), 0)

        let model = f.makeModel(detectedSlot: 2)
        await model.refreshNow()

        XCTAssertEqual(model.autoDetectedSlot, .two)
        XCTAssertEqual(model.selectedSlot, .two)
        XCTAssertEqual(model.currentDescriptor.shortName, "CTM")

        model.selectSlot(.one)
        XCTAssertEqual(model.selectedSlot, .one)
        XCTAssertEqual(model.currentDescriptor.shortName, "CMHK")

        // Subsequent refreshes respect manual slot override.
        await model.refreshNow()
        XCTAssertEqual(model.selectedSlot, .one)
    }

    func testLockToggleGatesSwitchAndUpdatesPermissions() async throws {
        let f = try TestFixture("lock-toggle"); defer { f.cleanup() }
        XCTAssertEqual(symlink(f.cmhk, f.linkPath(CarrierPaths.carrier1)), 0)
        XCTAssertEqual(symlink(f.ctm, f.linkPath(CarrierPaths.carrier2)), 0)

        let model = f.makeModel(detectedSlot: 1)
        await model.refreshNow()
        model.selectTarget(.cmcc)

        XCTAssertFalse(model.isDirectoryLocked)
        XCTAssertTrue(model.canSwitch)

        await model.setBundleLinksLockedNow(true)
        XCTAssertTrue(model.isDirectoryLocked)
        XCTAssertEqual(model.status?.directoryModeString, "0555")
        XCTAssertFalse(model.canSwitch)

        await model.setBundleLinksLockedNow(false)
        XCTAssertFalse(model.isDirectoryLocked)
        XCTAssertEqual(model.status?.directoryModeString, "0755")
        XCTAssertTrue(model.canSwitch)
    }

    func testSwitchSavesBackupLocksDirectoryAndRestoresOriginalMode() async throws {
        let f = try TestFixture("switch-restore"); defer { f.cleanup() }
        XCTAssertEqual(symlink(f.cmhk, f.linkPath(CarrierPaths.carrier1)), 0)
        XCTAssertEqual(symlink(f.ctm, f.linkPath(CarrierPaths.carrier2)), 0)

        let model = f.makeModel(detectedSlot: 1)
        await model.refreshNow()
        model.selectTarget(.cmcc)
        model.setLockAfterSwitch(true)

        await model.performSwitchNow()

        XCTAssertNil(model.alert)
        XCTAssertEqual(model.operationSummary?.kind, .switched)
        XCTAssertEqual(model.currentDescriptor.shortName, "CMCC")
        XCTAssertTrue(model.isCurrentTargetSelected)
        XCTAssertTrue(model.isDirectoryLocked)
        XCTAssertEqual(model.status?.directoryModeString, "0555")
        XCTAssertFalse(model.canSwitch)

        let backup = try XCTUnwrap(model.activeBackup)
        XCTAssertEqual(backup.target, f.cmhk)

        await model.restoreBackupNow(named: backup.name)

        XCTAssertNil(model.alert)
        XCTAssertEqual(model.operationSummary?.kind, .restored)
        XCTAssertEqual(model.currentDescriptor.shortName, "CMHK")
        XCTAssertFalse(model.isDirectoryLocked)
        XCTAssertEqual(model.status?.directoryModeString, "0755")
    }

    func testDeleteAndPruneOldAutomaticBackupsPreservesManualBackup() async throws {
        let f = try TestFixture("backups-prune"); defer { f.cleanup() }
        let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
        let older = "Carrier1Bundle.bundle.carrierswitch-20261210-092000-A1B2C3.bak"
        let manual = "Carrier1Bundle.bundle.bak"
        XCTAssertEqual(symlink(f.cmcc, f.linkPath(CarrierPaths.carrier1)), 0)
        XCTAssertEqual(symlink(f.cmhk, f.linkPath(newest)), 0)
        XCTAssertEqual(symlink(f.ctm, f.linkPath(older)), 0)
        XCTAssertEqual(symlink(f.nonPublic, f.linkPath(manual)), 0)

        let model = CarrierSwitchModel(
            directory: f.links,
            targetRoots: f.targetRoots,
            defaults: f.defaults,
            persistPreferences: false,
            initialSlot: .one,
            initialBackupRecords: [BackupRecord(name: newest, target: f.cmhk, originalDirectoryMode: 0o755, createdAt: Date(), slot: 1)],
            detectDataSlot: { DataSlotDetection(slot: 1, source: "unit-test", detail: "slot-1") }
        )
        await model.refreshNow()

        XCTAssertEqual(model.backups.count, 3)
        XCTAssertEqual(model.oldAutomaticBackups.map(\.name), [older])

        let pruneAlert = await model.deleteBackups(named: model.oldAutomaticBackups.map(\.name))
        XCTAssertNil(pruneAlert)
        XCTAssertEqual(model.backups.count, 2)
        XCTAssertTrue(model.oldAutomaticBackups.isEmpty)
        XCTAssertTrue(model.backups.contains { $0.name == manual && !$0.automatic })

        let deleteManualAlert = await model.deleteBackups(named: [manual])
        XCTAssertNil(deleteManualAlert)
        XCTAssertEqual(model.backups.map(\.name), [newest])
    }

    func testUnreadableDirectoryReportsNeedsAccess() async throws {
        let f = try TestFixture("needs-access"); defer { f.cleanup() }
        chmod(f.links, 0o000)

        let model = f.makeModel(detectedSlot: 0)
        await model.refreshNow()

        XCTAssertEqual(model.status?.accessReady, false)
        XCTAssertFalse(model.canSwitch)
        XCTAssertNil(model.autoDetectedSlot)
        XCTAssertNotNil(model.statusAccessErrorText)
    }
}
