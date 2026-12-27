import Darwin
import Foundation
import Testing
import WQAccess

@testable import CarrierSwitchCore

final class TestWorkspace {
    let root: POSIXPath
    let links: POSIXPath
    let cmcc: POSIXPath
    let cmhk: POSIXPath
    let ctm: POSIXPath
    let nonPublic: POSIXPath
    let engine: CarrierEngine
    let defaultsSuite: String
    let defaults: UserDefaults

    init(_ name: String) throws {
        let fm = FileManager.default
        let tempRoot = try #require(POSIXPath(NSTemporaryDirectory()))
        let tmp = try #require(tempRoot.appending("CarrierSwitchTests-\(name)-\(UUID().uuidString)"))
        try fm.createDirectory(atPath: tmp.rawValue, withIntermediateDirectories: true)

        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let resolvedRaw = realpath(tmp.rawValue, &buf).map { String(cString: $0) } ?? tmp.rawValue
        root = try #require(POSIXPath(resolvedRaw))
        links = try #require(root.appending("BundleLinks"))
        cmcc = try #require(root.appending(CarrierTarget.cmcc.primaryBundleFileName))
        cmhk = try #require(root.appending(CarrierTarget.cmhk.primaryBundleFileName))
        ctm = try #require(root.appending(CarrierTarget.ctm.primaryBundleFileName))
        nonPublic = try #require(root.appending(CarrierTarget.nonPublic.primaryBundleFileName))
        engine = CarrierEngine(directory: links, grant: CarrierEngine.noGrant)

        for dir in [links, cmcc, cmhk, ctm, nonPublic] {
            try fm.createDirectory(atPath: dir.rawValue, withIntermediateDirectories: true)
            chmod(dir.rawValue, mode_t(DirectoryMode.writable.rawValue))
        }

        defaultsSuite = "\(Bundle.main.bundleIdentifier ?? "carrierswitch").tests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: defaultsSuite))
    }

    deinit {
        chmod(links.rawValue, mode_t(DirectoryMode.writable.rawValue))
        try? FileManager.default.removeItem(atPath: root.rawValue)
        defaults.removePersistentDomain(forName: defaultsSuite)
    }

    var targetRoots: [CarrierTarget: [POSIXPath]] {
        [
            .cmcc: [cmcc],
            .cmhk: [cmhk],
            .ctm: [ctm],
            .nonPublic: [nonPublic],
        ]
    }

    func linkPath(_ name: String) throws -> POSIXPath {
        try #require(links.appending(name))
    }

    func createSymlink(target: POSIXPath, linkName: String) throws {
        let path = try linkPath(linkName)
        #expect(symlink(target.rawValue, path.rawValue) == 0)
    }

    func createSymlink(target: POSIXPath, slot: CarrierSlot) throws {
        try createSymlink(target: target, linkName: slot.linkName)
    }

    func readSymlink(_ name: String) -> String? {
        guard let path = links.appending(name) else {
            return nil
        }
        return try? FileManager.default.destinationOfSymbolicLink(atPath: path.rawValue)
    }

    func readSymlink(_ slot: CarrierSlot) -> String? {
        readSymlink(slot.linkName)
    }

    func backupNames(for slot: CarrierSlot = .one) -> [String] {
        engine.inspect(slot: slot).backups.map(\.name)
    }

    func switchLink(
        to target: POSIXPath,
        backup: String,
        slot: CarrierSlot = .one,
        lock: Bool = false
    ) -> EngineOutcome<SwitchSuccess> {
        engine.switchLink(slot: slot, targets: [target], backupName: backup, lockDirectory: lock)
    }

    func restore(
        _ backup: String,
        slot: CarrierSlot = .one,
        mode: DirectoryMode = .writable
    ) -> EngineOutcome<RestoreSuccess> {
        engine.restoreBackup(slot: slot, backupName: backup, restoreDirectoryMode: mode)
    }

    func deleteBackups(_ names: [String], slot: CarrierSlot = .one) -> EngineOutcome<DeleteSuccess> {
        engine.deleteBackups(slot: slot, backupNames: names)
    }

    @MainActor
    func makeModel(
        detectedSlot: CarrierSlot? = .one,
        persistPreferences: Bool = true,
        initialBackupRecords: [CarrierSlot: BackupRecord]? = nil,
        dataServiceID: String? = "test-slot",
        accessSnapshot: AccessSnapshot = AccessSnapshot(
            worseQueryAvailable: false,
            appGroup: nil,
            hotdogStatus: "unit-test",
            hotdogCarrierState: .missing,
            logTail: ""
        ),
        detectDataSlot: (@Sendable () -> DataSlotDetection)? = nil,
        resetAccessCache: @escaping @Sendable () -> Result<Void, AccessCacheResetError> = { .success(()) }
    ) -> CarrierSwitchModel {
        let roots = targetRoots
        let detector =
            detectDataSlot
            ?? {
                DataSlotDetection(
                    slot: detectedSlot,
                    source: "unit-test",
                    detail: detectedSlot.map { "slot-\($0.rawValue)" } ?? "none"
                )
            }
        let environment = CarrierSwitchModel.Environment(
            targetPaths: { roots[$0] ?? $0.defaultPaths },
            detectDataSlot: detector,
            deviceDescription: "Test-Device",
            dataServiceIdentifier: { dataServiceID },
            captureAccessSnapshot: { _ in accessSnapshot },
            setTransferFolder: { _ in false },
            resetAccessCache: resetAccessCache
        )
        return CarrierSwitchModel(
            engine: engine,
            defaults: persistPreferences ? defaults : nil,
            initialBackupRecords: initialBackupRecords,
            environment: environment
        )
    }
}

extension EngineOutcome {
    var value: Value? { try? result.get() }
    var error: EngineError? { failure?.error }
    var lockedAfter: Bool { status.directoryLocked }
}
