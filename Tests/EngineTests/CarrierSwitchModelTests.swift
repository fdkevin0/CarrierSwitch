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
        await model.refresh()
        #expect(model.autoDetectedSlot == .two && model.selectedSlot == .two && model.currentTarget == .ctm && model.currentDescriptor.shortName == "CTM")

        model.selectSlot(.one)
        #expect(model.selectedSlot == .one && model.currentTarget == .cmhk)
        await model.refresh()
        #expect(model.selectedSlot == .one)
    }

    @Test("BackupRecord tracks directory modes across switch and restore, and falls back to filesystem")
    func backupRecordTrackingAndFallback() async throws {
        let w = try TestWorkspace("switch-restore")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.ctm, linkName: CarrierPaths.carrier2)

        let model = w.makeModel(detectedSlot: .one)
        await model.refresh()
        model.setLockAfterSwitch(true)
        await model.performSwitch(to: .cmcc)

        #expect(model.alert == nil && model.operationSummary?.kind == .switched && model.currentTarget == .cmcc && model.isDirectoryLocked && !model.canSwitch(to: .cmcc))
        let backup = try #require(model.activeBackup)
        #expect(backup.target == w.cmhk && model.restoreDirectoryMode(for: backup) == DirectoryMode.writable)

        await model.restoreBackup(named: backup.name)
        #expect(model.alert == nil && model.operationSummary?.kind == .restored && model.currentTarget == .cmhk && !model.isDirectoryLocked)
        let replaced = try #require(model.activeBackup)
        #expect(model.restoreDirectoryMode(for: replaced) == DirectoryMode.locked)

        // Fresh model with no persisted records falls back to disk backup.
        let fresh = w.makeModel(detectedSlot: .one, persistPreferences: false, initialBackupRecords: [])
        await fresh.refresh()
        #expect(fresh.activeBackup?.name == replaced.name)
    }

    @Test("Old automatic backups exclude recorded newest and manual backups")
    func oldAutomaticBackupsFiltering() async throws {
        let w = try TestWorkspace("backups-filter")
        let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
        let older = "Carrier1Bundle.bundle.carrierswitch-20261210-092000-A1B2C3.bak"
        let manual = "Carrier1Bundle.bundle.bak"
        w.createSymlink(target: w.cmcc, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.cmhk, linkName: newest)
        w.createSymlink(target: w.ctm, linkName: older)
        w.createSymlink(target: w.nonPublic, linkName: manual)

        let model = w.makeModel(
            detectedSlot: .one, persistPreferences: false, initialSlot: .one,
            initialBackupRecords: [BackupRecord(name: newest, target: w.cmhk, originalDirectoryMode: DirectoryMode.writable, createdAt: Date(), slot: .one)]
        )
        await model.refresh()
        #expect(model.oldAutomaticBackups.map(\.name) == [older])
        #expect(await model.deleteBackups(named: model.oldAutomaticBackups.map(\.name)) == nil)
        #expect(model.oldAutomaticBackups.isEmpty && model.backups.contains { $0.name == manual && !$0.automatic })
    }

    @Test("Unreadable directory disables switching and clears auto-detected slot")
    func unreadableDirectoryReportsNeedsAccess() async throws {
        let w = try TestWorkspace("needs-access")
        chmod(w.links, 0o000)

        let model = w.makeModel(detectedSlot: .one)
        await model.refresh()
        #expect(model.status?.accessReady == false && !model.canSwitch(to: .nonPublic) && model.autoDetectedSlot == nil && model.statusAccessErrorText != nil)
    }

    @Test("CarrierTarget path matching derives from single source of truth and v2 BackupRecord decodes")
    func targetMatchingAndBackupRecordCodable() throws {
        #expect(CarrierTarget.from(path: CarrierPaths.cmcc) == .cmcc && CarrierTarget.from(path: CarrierPaths.cmccNamed) == .cmcc)
        #expect(CarrierTarget.from(path: CarrierPaths.cmhk + "/") == .cmhk && CarrierTarget.from(path: CarrierPaths.cmhkNamed) == .cmhk)
        #expect(CarrierTarget.from(path: CarrierPaths.ctm) == .ctm && CarrierTarget.from(path: CarrierPaths.ctmNamed) == .ctm)
        #expect(CarrierTarget.from(path: CarrierPaths.nonPublic) == .nonPublic && CarrierTarget.from(path: "/custom/Unknown.bundle") == nil)

        let json = #"{"name":"Carrier1Bundle.bundle.bak","target":"/System/Library/Carrier Bundles/iPhone/45412","originalDirectoryMode":493,"createdAt":1000,"slot":1}"#
        let record = try JSONDecoder().decode(BackupRecord.self, from: Data(json.utf8))
        #expect(record.slot == .one && record.originalDirectoryMode == DirectoryMode.writable)
    }

    @Test("Diagnostics report redacts UUIDs, masks service identifier, and maps marker tones")
    func diagnosticsOutputAndRedaction() async throws {
        let w = try TestWorkspace("diagnostics")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.ctm, linkName: CarrierPaths.carrier2)

        let rawServiceID = "0000000100000002"
        let model = CarrierSwitchModel(
            directory: w.links, targetRoots: w.targetRoots, defaults: w.defaults, persistPreferences: false,
            detectDataSlot: { DataSlotDetection(slot: .one, source: "unit-test", detail: "slot-1") },
            deviceDescription: { "Test-Device" }, dataServiceIdentifier: { rawServiceID }
        )
        await model.refresh()

        #expect(model.diagnosticRows.contains { $0.tone == .positive })
        #expect(CarrierSwitchModel.markerTone(for: .ready, accessReady: true) == .positive)
        #expect(CarrierSwitchModel.markerTone(for: .missing, accessReady: true) == .muted)
        #expect(CarrierSwitchModel.markerTone(for: .missing, accessReady: false) == .warning)
        #expect(CarrierSwitchModel.markerTone(for: .unchecked, accessReady: false) == .neutral)

        let report = await model.loadDiagnosticsText()
        #expect(report.contains("CarrierSwitch Diagnostics") && report.contains("CMHK (45412)"))
        #expect(!report.contains(rawServiceID) && report.contains("dataServiceIdentifier: ••••0002"))
        #expect(CarrierSwitchModel.redactDiagnostics("/var/containers/AppGroup/12345678-ABCD-4EF0-9012-3456789ABCDE/Library")
            == "/var/containers/AppGroup/<redacted-uuid>/Library")
    }
}
