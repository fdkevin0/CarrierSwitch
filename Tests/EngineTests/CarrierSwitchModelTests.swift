import Darwin
import Foundation
import Testing
@testable import CarrierSwitch

@Suite("CarrierSwitchModel")
@MainActor
struct CarrierSwitchModelTests {
    @Test("Auto-detects data slot and preserves manual override across refreshes")
    func autoDetectsDataSlotAndManualOverride() async throws {
        let w = try TestWorkspace("auto-slot")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.ctm, linkName: CarrierPaths.carrier2)

        let model = w.makeModel(detectedSlot: .two)
        await model.refreshNow()

        #expect(model.autoDetectedSlot == .two)
        #expect(model.selectedSlot == .two)
        #expect(model.currentTarget == .ctm)
        #expect(model.currentDescriptor.shortName == "CTM")

        model.selectSlot(.one)
        #expect(model.selectedSlot == .one)
        #expect(model.currentTarget == .cmhk)

        await model.refreshNow()
        #expect(model.selectedSlot == .one)
    }

    @Test("Directory lock toggles permissions and switching while locked auto-unlocks and re-locks")
    func lockToggleAndAutoUnlockSwitch() async throws {
        let w = try TestWorkspace("lock-toggle")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.ctm, linkName: CarrierPaths.carrier2)

        let model = w.makeModel(detectedSlot: .one)
        await model.refreshNow()

        #expect(!model.isDirectoryLocked)
        #expect(model.canSwitch(to: .cmcc))
        #expect(!model.canSwitch(to: .cmhk))

        await model.setBundleLinksLockedNow(true)
        #expect(model.isDirectoryLocked)
        #expect(model.status?.directoryModeString == DirectoryMode.format(DirectoryMode.locked))
        #expect(model.canSwitch(to: .cmcc))

        model.setLockAfterSwitch(false)
        await model.performSwitchNow(to: .cmcc)
        #expect(model.alert == nil)
        #expect(model.currentTarget == .cmcc)
        #expect(model.isDirectoryLocked)
        #expect(model.status?.directoryModeString == DirectoryMode.format(DirectoryMode.locked))

        await model.setBundleLinksLockedNow(false)
        #expect(!model.isDirectoryLocked)
        #expect(model.status?.directoryModeString == DirectoryMode.format(DirectoryMode.writable))
    }

    @Test("Switch saves backup, locks directory, and restore reverts original mode")
    func switchSavesBackupAndRestoresOriginalMode() async throws {
        let w = try TestWorkspace("switch-restore")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.ctm, linkName: CarrierPaths.carrier2)

        let model = w.makeModel(detectedSlot: .one)
        await model.refreshNow()
        model.setLockAfterSwitch(true)

        await model.performSwitchNow(to: .cmcc)

        #expect(model.alert == nil)
        #expect(model.operationSummary?.kind == .switched)
        #expect(model.currentTarget == .cmcc)
        #expect(model.isDirectoryLocked)
        #expect(model.status?.directoryModeString == DirectoryMode.format(DirectoryMode.locked))
        #expect(!model.canSwitch(to: .cmcc))

        let backup = try #require(model.activeBackup)
        #expect(backup.target == w.cmhk)
        #expect(model.restoreDirectoryMode(for: backup) == DirectoryMode.writable)

        await model.restoreBackupNow(named: backup.name)

        #expect(model.alert == nil)
        #expect(model.operationSummary?.kind == .restored)
        #expect(model.currentTarget == .cmhk)
        #expect(!model.isDirectoryLocked)
        #expect(model.status?.directoryModeString == DirectoryMode.format(DirectoryMode.writable))
    }

    @Test("Delete and prune old automatic backups preserves manual backup")
    func deleteAndPruneOldAutomaticBackups() async throws {
        let w = try TestWorkspace("backups-prune")
        let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
        let older = "Carrier1Bundle.bundle.carrierswitch-20261210-092000-A1B2C3.bak"
        let manual = "Carrier1Bundle.bundle.bak"
        w.createSymlink(target: w.cmcc, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.cmhk, linkName: newest)
        w.createSymlink(target: w.ctm, linkName: older)
        w.createSymlink(target: w.nonPublic, linkName: manual)

        let model = w.makeModel(
            detectedSlot: .one,
            persistPreferences: false,
            initialSlot: .one,
            initialBackupRecords: [
                BackupRecord(
                    name: newest,
                    target: w.cmhk,
                    originalDirectoryMode: DirectoryMode.writable,
                    createdAt: Date(),
                    slot: .one
                ),
            ]
        )
        await model.refreshNow()

        #expect(model.backups.count == 3)
        #expect(model.oldAutomaticBackups.map(\.name) == [older])

        let pruneAlert = await model.deleteBackups(named: model.oldAutomaticBackups.map(\.name))
        #expect(pruneAlert == nil)
        #expect(model.backups.count == 2)
        #expect(model.oldAutomaticBackups.isEmpty)
        #expect(model.backups.contains { $0.name == manual && !$0.automatic })

        let deleteManualAlert = await model.deleteBackups(named: [manual])
        #expect(deleteManualAlert == nil)
        #expect(model.backups.map(\.name) == [newest])
    }

    @Test("Unreadable directory reports access unavailable")
    func unreadableDirectoryReportsNeedsAccess() async throws {
        let w = try TestWorkspace("needs-access")
        chmod(w.links, 0o000)

        let model = w.makeModel(detectedSlot: nil)
        await model.refreshNow()

        #expect(model.status?.accessReady == false)
        #expect(!model.canSwitch(to: .nonPublic))
        #expect(model.autoDetectedSlot == nil)
        #expect(model.statusAccessErrorText != nil)
    }

    @Test("CarrierTarget path matching derives from single source of truth")
    func carrierTargetFromPathCoversAllSpecs() {
        #expect(CarrierTarget.from(path: CarrierPaths.cmcc) == .cmcc)
        #expect(CarrierTarget.from(path: CarrierPaths.cmccNamed) == .cmcc)
        #expect(CarrierTarget.from(path: CarrierPaths.cmhk + "/") == .cmhk)
        #expect(CarrierTarget.from(path: CarrierPaths.cmhkNamed) == .cmhk)
        #expect(CarrierTarget.from(path: CarrierPaths.ctm) == .ctm)
        #expect(CarrierTarget.from(path: CarrierPaths.ctmNamed) == .ctm)
        #expect(CarrierTarget.from(path: CarrierPaths.nonPublic) == .nonPublic)
        #expect(CarrierTarget.from(path: "/custom/Unknown.bundle") == nil)
    }

    @Test("Persisted v2 BackupRecord integer slot JSON decodes into CarrierSlot")
    func backupRecordCodableBackwardCompatibility() throws {
        let json = """
        {"name":"Carrier1Bundle.bundle.bak","target":"/System/Library/Carrier Bundles/iPhone/45412","originalDirectoryMode":493,"createdAt":1000,"slot":1}
        """
        let record = try JSONDecoder().decode(BackupRecord.self, from: Data(json.utf8))
        #expect(record.slot == .one)
        #expect(record.originalDirectoryMode == DirectoryMode.writable)
    }

    @Test("Diagnostics report includes rows, redacts UUIDs, and masks service identifier")
    func diagnosticsOutputAndRedaction() async throws {
        let w = try TestWorkspace("diagnostics")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.ctm, linkName: CarrierPaths.carrier2)

        let rawServiceID = "0000000100000002"
        let model = CarrierSwitchModel(
            directory: w.links,
            targetRoots: w.targetRoots,
            defaults: w.defaults,
            persistPreferences: false,
            detectDataSlot: { DataSlotDetection(slot: .one, source: "unit-test", detail: "slot-1") },
            deviceDescription: { "Test-Device" },
            dataServiceIdentifier: { rawServiceID }
        )
        await model.refreshNow()

        #expect(model.diagnosticRows.contains { $0.tone == .positive })
        let report = await model.loadDiagnosticsText()
        #expect(report.contains("CarrierSwitch Diagnostics"))
        #expect(report.contains("CMHK (45412)"))
        #expect(!report.contains(rawServiceID))
        #expect(report.contains("dataServiceIdentifier: ••••0002"))
        #expect(CarrierSwitchModel.redactDiagnostics("/var/containers/AppGroup/12345678-ABCD-4EF0-9012-3456789ABCDE/Library")
            == "/var/containers/AppGroup/<redacted-uuid>/Library")
    }
}
