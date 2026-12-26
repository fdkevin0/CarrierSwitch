import Darwin
import Foundation
import Testing

@testable import CarrierSwitchCore

@Suite("CarrierSwitchModel")
@MainActor
struct CarrierSwitchModelTests {
    @Test("Auto-detects data slot, preserves manual override, and keeps footer message fresh after switching")
    func autoDetectsDataSlotAndUpdatesLiveFooterMessage() async throws {
        let w = try TestWorkspace("auto-slot")
        try w.createSymlink(target: w.cmhk, slot: .one)
        try w.createSymlink(target: w.ctm, slot: .two)

        let model = w.makeModel(detectedSlot: .two)
        await model.refresh()
        #expect(model.autoDetectedSlot == .two)
        #expect(model.selectedSlot == .two)
        #expect(model.currentTarget == .ctm)
        #expect(model.currentDescriptor == .known(.ctm))
        #expect(model.currentDescriptor.shortName == "CTM")
        #expect(model.autoDetectionMessage.contains("CTM"))

        // Switching slot 2 to CMCC must immediately refresh autoDetectionMessage without another refresh().
        await model.performSwitch(to: .cmcc)
        #expect(model.currentTarget == .cmcc)
        #expect(model.autoDetectionMessage.contains("China Mobile"))

        model.selectSlot(.one)
        #expect(model.selectedSlot == .one)
        #expect(model.currentTarget == .cmhk)

        await model.refresh()
        #expect(model.selectedSlot == .one)
    }

    @Test("Switch started during an in-flight refresh stays locked to the user's selected slot")
    func switchDuringRefreshDoesNotDriftToAutoDetectedSlot() async throws {
        let w = try TestWorkspace("slot-race")
        try w.createSymlink(target: w.cmhk, slot: .one)
        try w.createSymlink(target: w.ctm, slot: .two)

        let (enteredStream, enteredContinuation) = AsyncStream<Void>.makeStream()
        let allowRefreshFinish = DispatchSemaphore(value: 0)
        let model = w.makeModel(
            detectedSlot: .two,
            persistPreferences: false,
            detectDataSlot: {
                enteredContinuation.yield()
                enteredContinuation.finish()
                allowRefreshFinish.wait()
                return DataSlotDetection(slot: .two, source: "barrier", detail: "slot-2")
            }
        )

        var enteredIterator = enteredStream.makeAsyncIterator()
        let refreshTask = Task { await model.refresh() }
        _ = await enteredIterator.next()

        // User initiates a switch on slot 1 while refresh is still running and about to report slot 2.
        let switchTask = Task { await model.performSwitch(to: .cmcc) }
        await Task.yield()
        allowRefreshFinish.signal()

        await refreshTask.value
        await switchTask.value

        #expect(model.selectedSlot == .one)
        #expect(w.readSymlink(.one) == w.cmcc.rawValue)
        #expect(w.readSymlink(.two) == w.ctm.rawValue)
    }

    @Test("BackupRecord tracks directory modes, persists preferences across instances, and falls back to disk")
    func backupRecordTrackingAndFallback() async throws {
        let w = try TestWorkspace("switch-restore")
        try w.createSymlink(target: w.cmhk, slot: .one)
        try w.createSymlink(target: w.ctm, slot: .two)

        let model = w.makeModel(detectedSlot: .one)
        await model.refresh()
        model.lockAfterSwitch = false
        #expect(!w.makeModel(detectedSlot: .one).lockAfterSwitch)
        model.lockAfterSwitch = true
        #expect(w.makeModel(detectedSlot: .one).lockAfterSwitch)

        await model.performSwitch(to: .cmcc)
        #expect(model.alert == nil)
        #expect(model.operationSummary?.isRestore == false)
        #expect(model.operationSummary?.directoryModeAfter == .locked)
        #expect(model.currentTarget == .cmcc)
        #expect(model.isDirectoryLocked)
        #expect(!model.canSwitch(to: .cmcc))

        let backup = try #require(model.activeBackup)
        #expect(backup.target == w.cmhk.rawValue)
        #expect(model.restoreDirectoryMode(for: backup) == .writable)

        await model.restoreBackup(named: backup.name)
        #expect(model.alert == nil)
        #expect(model.operationSummary?.isRestore == true)
        #expect(model.operationSummary?.directoryModeAfter == .writable)
        #expect(model.currentTarget == .cmhk)
        #expect(!model.isDirectoryLocked)

        let replaced = try #require(model.activeBackup)
        #expect(model.restoreDirectoryMode(for: replaced) == .locked)

        // Fresh model with no persisted records falls back to disk backup.
        let fresh = w.makeModel(detectedSlot: .one, persistPreferences: false, initialBackupRecords: [:])
        await fresh.refresh()
        #expect(fresh.activeBackup?.name == replaced.name)
    }

    @Test("Old automatic backups exclude recorded newest and manual backups")
    func oldAutomaticBackupsFiltering() async throws {
        let w = try TestWorkspace("backups-filter")
        let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-162350-6D5431.bak"
        let older = "Carrier1Bundle.bundle.carrierswitch-20261210-092000-A1B2C3.bak"
        let manual = "Carrier1Bundle.bundle.bak"
        try w.createSymlink(target: w.cmcc, slot: .one)
        try w.createSymlink(target: w.cmhk, linkName: newest)
        try w.createSymlink(target: w.ctm, linkName: older)
        try w.createSymlink(target: w.nonPublic, linkName: manual)

        let model = w.makeModel(
            detectedSlot: .one,
            persistPreferences: false,
            initialBackupRecords: [
                .one: BackupRecord(
                    name: newest,
                    originalDirectoryMode: .writable,
                    createdAt: Date(),
                    slot: .one
                )
            ]
        )
        await model.refresh()
        #expect(model.oldAutomaticBackups.map(\.name) == [older])

        await model.deleteBackups(named: model.oldAutomaticBackups.map(\.name))
        #expect(model.alert == nil)
        #expect(model.oldAutomaticBackups.isEmpty)
        #expect(model.backups.contains { $0.name == manual && $0.kind == .manual })
    }

    @Test("Delete and reset failures surface through unified model.alert channel")
    func unifiedAlertChannelForFailures() async throws {
        let w = try TestWorkspace("alert-channel")
        try w.createSymlink(target: w.cmhk, slot: .one)

        let model = w.makeModel(
            detectedSlot: .one,
            persistPreferences: false,
            resetAccessCache: { .failure(AccessCacheResetError(detail: "Simulated reset failure")) }
        )
        await model.refresh()

        await model.deleteBackups(named: ["Carrier1Bundle.bundle.missing.bak"])
        #expect(model.alert != nil)

        model.alert = nil
        await model.resetAccessCache()
        #expect(model.alert?.message == "Simulated reset failure")
    }

    @Test("Unreadable directory disables switching and clears auto-detected slot")
    func unreadableDirectoryReportsNeedsAccess() async throws {
        let w = try TestWorkspace("needs-access")
        chmod(w.links.rawValue, 0o000)

        let model = w.makeModel(detectedSlot: .one)
        await model.refresh()
        #expect(model.status?.accessReady == false)
        #expect(!model.canSwitch(to: .nonPublic))
        #expect(model.autoDetectedSlot == nil)
        #expect(model.statusAccessErrorText != nil)
    }

    @Test("CarrierTarget path matching, CarrierDescriptor classification, and legacy v2 BackupRecord decode")
    func targetMatchingAndBackupRecordCodable() throws {
        #expect(CarrierTarget.from(path: "/System/Library/Carrier Bundles/iPhone/46000") == .cmcc)
        #expect(CarrierTarget.from(path: "/System/Library/Carrier Bundles/iPhone/CMCC_cn.bundle") == .cmcc)
        #expect(CarrierTarget.from(path: "/System/Library/Carrier Bundles/iPhone/45412/") == .cmhk)
        #expect(CarrierTarget.from(path: "/System/Library/Carrier Bundles/iPhone/CMCC_hk.bundle") == .cmhk)
        #expect(CarrierTarget.from(path: "/System/Library/Carrier Bundles/iPhone/45501") == .ctm)
        #expect(CarrierTarget.from(path: "/System/Library/Carrier Bundles/iPhone/CTM_mo.bundle") == .ctm)
        #expect(
            CarrierTarget.from(path: "/System/Library/Carrier Bundles/iPhone/NonPublicNetwork.bundle") == .nonPublic)
        #expect(CarrierTarget.from(path: "/custom/Unknown.bundle") == nil)
        #expect(CarrierDescriptor.describe("/custom/Unknown.bundle") == .custom("Unknown.bundle"))
        #expect(CarrierDescriptor.describe(nil) == .unknown)

        // Legacy v2 records persisted a redundant `target` field; decoding must remain backwards-compatible.
        let json =
            #"{"name":"Carrier1Bundle.bundle.bak","target":"/System/Library/Carrier Bundles/iPhone/45412","originalDirectoryMode":493,"createdAt":1000,"slot":1}"#
        let record = try JSONDecoder().decode(BackupRecord.self, from: Data(json.utf8))
        #expect(record.slot == .one)
        #expect(record.originalDirectoryMode == .writable)
    }

    @Test("Diagnostics report captures snapshot off main thread, redacts UUIDs, and maps marker tones")
    func diagnosticsOutputAndRedaction() async throws {
        let w = try TestWorkspace("diagnostics")
        try w.createSymlink(target: w.cmhk, slot: .one)
        try w.createSymlink(target: w.ctm, slot: .two)

        let rawServiceID = "0000000100000002"
        let snapshot = AccessSnapshot(
            worseQueryAvailable: true,
            appGroup: "group.test.carrierswitch",
            hotdogStatus: "active",
            hotdogCarrierState: .ready,
            logTail: "container 12345678-ABCD-4EF0-9012-3456789ABCDE"
        )
        let model = w.makeModel(
            detectedSlot: .one,
            persistPreferences: false,
            dataServiceID: rawServiceID,
            accessSnapshot: snapshot
        )
        await model.refresh()

        #expect(model.diagnosticRows.contains { $0.tone == .positive })
        #expect(model.diagnosticRows.contains { $0.title == "App Group" && $0.value == "group.test.carrierswitch" })
        #expect(CarrierSwitchModel.markerTone(for: .ready, accessReady: true) == .positive)
        #expect(CarrierSwitchModel.markerTone(for: .missing, accessReady: true) == .muted)
        #expect(CarrierSwitchModel.markerTone(for: .missing, accessReady: false) == .warning)
        #expect(CarrierSwitchModel.markerTone(for: .unchecked, accessReady: false) == .neutral)

        let report = await model.loadDiagnosticsText()
        #expect(report.contains("CarrierSwitch Diagnostics"))
        #expect(report.contains("CMHK (45412)"))
        #expect(!report.contains(rawServiceID))
        #expect(report.contains("dataServiceIdentifier: ••••0002"))
        #expect(report.contains("<redacted-uuid>"))
        #expect(
            CarrierSwitchModel.redactDiagnostics(
                "/var/containers/AppGroup/12345678-ABCD-4EF0-9012-3456789ABCDE/Library")
                == "/var/containers/AppGroup/<redacted-uuid>/Library"
        )
    }
}
