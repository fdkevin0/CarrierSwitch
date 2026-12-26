import CarrierTelephony
import Darwin
import Foundation
import Testing

@testable import CarrierSwitchCore

@Suite("CarrierEngine")
struct CarrierEngineTests {
    @Test("POSIXPath normalizes /var, slashes, and rejects relative or traversal paths")
    func posixPathNormalizationAndValidation() throws {
        let varMobile = try #require(POSIXPath("/var/mobile//Library/"))
        #expect(varMobile.rawValue == "/private/var/mobile/Library")
        #expect(varMobile.lastComponent == "Library")
        #expect(varMobile.parent.rawValue == "/private/var/mobile")

        #expect(POSIXPath("/var")?.rawValue == "/private/var")
        #expect(POSIXPath("/")?.rawValue == "/")
        #expect(POSIXPath("/")?.parent.rawValue == "/")
        #expect(POSIXPath("relative/target") == nil)
        #expect(POSIXPath("/a/../b") == nil)
        #expect(POSIXPath("/a/./b") == nil)
        #expect(POSIXPath("") == nil)
        #expect(POSIXPath("/bad\0path") == nil)
        #expect(varMobile.appending("sub/dir") == nil)
        #expect(varMobile.appending("..") == nil)
        #expect(varMobile.appending("Carrier")?.rawValue == "/private/var/mobile/Library/Carrier")
    }

    @Test("DirectoryMode encapsulates lock state, bit masks, formatting, and Codable round-trip")
    func directoryModeBehavior() throws {
        #expect(!DirectoryMode.writable.isLocked)
        #expect(DirectoryMode.locked.isLocked)
        #expect(DirectoryMode.locked.unlocked == .writable)
        #expect(DirectoryMode.writable.octalString == "0755")
        #expect(DirectoryMode.locked.octalString == "0555")
        #expect(DirectoryMode(rawValue: 0).sanitizedRestoreTarget == .writable)
        #expect(DirectoryMode(rawValue: 0o555).sanitizedRestoreTarget == .locked)

        let encoded = try JSONEncoder().encode(DirectoryMode.writable)
        #expect(String(decoding: encoded, as: UTF8.self) == "493")
        #expect(try JSONDecoder().decode(DirectoryMode.self, from: encoded) == .writable)
    }

    @Test("Switch backs up, locks, preserves lock while locked, and restore reverts link and mode")
    func switchRestoreAndLockLifecycle() throws {
        let w = try TestWorkspace("lifecycle")
        try w.createSymlink(target: w.cmhk, slot: .one)

        let bak1 = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let switched = w.switchLink(to: w.cmcc, backup: bak1, lock: true)
        #expect(switched.isSuccess)
        #expect(switched.error == nil)
        #expect(switched.warnings.isEmpty)
        #expect(switched.lockedAfter)
        #expect(switched.directoryModeBefore == .writable)
        #expect(switched.directoryModeAfter == .locked)
        #expect(
            switched.value
                == SwitchSuccess(previousTarget: w.cmhk.rawValue, target: w.cmcc, createdBackupName: bak1)
        )
        #expect(w.readSymlink(.one) == w.cmcc.rawValue)
        #expect(w.readSymlink(bak1) == w.cmhk.rawValue)

        // Switching from a locked directory with lock=false preserves 0555.
        let bak2 = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        let whileLocked = w.switchLink(to: w.nonPublic, backup: bak2, lock: false)
        #expect(whileLocked.isSuccess)
        #expect(whileLocked.lockedAfter)
        #expect(whileLocked.directoryModeAfter == .locked)
        #expect(w.readSymlink(.one) == w.nonPublic.rawValue)
        #expect(w.readSymlink(bak2) == w.cmcc.rawValue)

        let restored = w.restore(bak2, mode: .writable)
        #expect(restored.isSuccess)
        #expect(!restored.lockedAfter)
        #expect(restored.directoryModeAfter == .writable)
        #expect(restored.value?.restoredBackupName == bak2)
        #expect(restored.value?.target == w.cmcc.rawValue)
        #expect(w.readSymlink(.one) == w.cmcc.rawValue)

        let saved = try #require(restored.value?.savedPreviousAs)
        #expect(w.readSymlink(saved) == w.nonPublic.rawValue)
        #expect(!FileManager.default.fileExists(atPath: try w.linkPath(bak2).rawValue))
    }

    @Test("Slot 2 switches and restores independently while sharing manual directory lock")
    func slotIsolationAndLockToggle() throws {
        let w = try TestWorkspace("slot-isolation")
        try w.createSymlink(target: w.cmhk, slot: .one)
        try w.createSymlink(target: w.nonPublic, slot: .two)

        let bak2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let switched2 = w.switchLink(to: w.cmcc, backup: bak2, slot: .two, lock: true)
        #expect(switched2.isSuccess)
        #expect(switched2.lockedAfter)
        #expect(w.readSymlink(.one) == w.cmhk.rawValue)
        #expect(w.readSymlink(.two) == w.cmcc.rawValue)
        #expect(w.backupNames(for: .one).isEmpty)
        #expect(w.backupNames(for: .two) == [bak2])

        let noop = w.engine.setBundleLinksLocked(true, slot: .one)
        #expect(noop.isSuccess)
        #expect(noop.lockedAfter)
        #expect(noop.directoryModeAfter == .locked)

        let unlock = w.engine.setBundleLinksLocked(false, slot: .one)
        #expect(unlock.isSuccess)
        #expect(!unlock.lockedAfter)
        #expect(unlock.directoryModeAfter == .writable)

        let relock = w.engine.setBundleLinksLocked(true, slot: .one)
        #expect(relock.isSuccess)
        #expect(relock.lockedAfter)
        #expect(relock.directoryModeAfter == .locked)

        let restored2 = w.restore(bak2, slot: .two)
        #expect(restored2.isSuccess)
        #expect(!restored2.lockedAfter)
        #expect(w.readSymlink(.two) == w.nonPublic.rawValue)
        #expect(w.readSymlink(.one) == w.cmhk.rawValue)
    }

    @Test("Switch rejects missing target, backup collision, invalid arguments, and non-symlink directory")
    func switchSafetyRefusals() throws {
        let w = try TestWorkspace("refusals")
        try w.createSymlink(target: w.cmhk, slot: .one)

        // Missing target on locked dir must not unlock.
        chmod(w.links.rawValue, mode_t(DirectoryMode.locked.rawValue))
        let missingTarget = try #require(w.root.appending("missing"))
        let missingRes = w.switchLink(
            to: missingTarget,
            backup: "Carrier1Bundle.bundle.carrierswitch-x.bak",
            lock: true
        )
        #expect(!missingRes.isSuccess)
        #expect(missingRes.error == .targetMissing([missingTarget]))
        #expect(missingRes.status.directoryMode == .locked)
        #expect(w.readSymlink(.one) == w.cmhk.rawValue)
        chmod(w.links.rawValue, mode_t(DirectoryMode.writable.rawValue))

        // Backup collision must not overwrite existing file.
        let collision = "Carrier1Bundle.bundle.carrierswitch-collision.bak"
        let collisionPath = try w.linkPath(collision)
        try "sentinel".write(toFile: collisionPath.rawValue, atomically: false, encoding: .utf8)
        let colRes = w.switchLink(to: w.cmcc, backup: collision)
        #expect(!colRes.isSuccess)
        #expect(colRes.error == .backupExists(collision))
        #expect(try String(contentsOfFile: collisionPath.rawValue, encoding: .utf8) == "sentinel")

        // Invalid backup name & missing backup.
        #expect(w.switchLink(to: w.cmcc, backup: "bad/name").error == .invalidBackupName("bad/name"))
        #expect(w.restore("Carrier1Bundle.bundle.nope.bak").error == .backupNotFound("Carrier1Bundle.bundle.nope.bak"))

        // Missing active link for slot 2.
        #expect(
            w.switchLink(to: w.cmcc, backup: "Carrier2Bundle.bundle.carrierswitch-m.bak", slot: .two).error
                == .linkMissing(.two)
        )

        // Missing directory & non-directory path.
        let absentPath = try #require(w.root.appending("none"))
        let absent = CarrierEngine(directory: absentPath, grant: CarrierEngine.noGrant).inspect(slot: .one)
        #expect(!absent.accessReady)
        #expect(!absent.directoryExists)
        #expect(absent.accessError == .directoryMissing)

        let regularFilePath = try #require(w.root.appending("not-a-dir"))
        try "file".write(toFile: regularFilePath.rawValue, atomically: false, encoding: .utf8)
        let notDir = CarrierEngine(directory: regularFilePath, grant: CarrierEngine.noGrant).inspect(slot: .one)
        #expect(!notDir.accessReady)
        #expect(notDir.accessError == .directoryNotADirectory)

        // Real directory in place of symlink.
        let slot2Dir = try w.linkPath(CarrierPaths.carrier2)
        try FileManager.default.createDirectory(atPath: slot2Dir.rawValue, withIntermediateDirectories: true)
        let sentinel = try #require(slot2Dir.appending("keep.txt"))
        try "keep".write(toFile: sentinel.rawValue, atomically: false, encoding: .utf8)
        #expect(w.engine.inspect(slot: .two).linkState == .directory)
        #expect(
            w.switchLink(to: w.cmcc, backup: "Carrier2Bundle.bundle.carrierswitch-n.bak", slot: .two).error
                == .linkNotSymlink(.two)
        )
        #expect(FileManager.default.fileExists(atPath: sentinel.rawValue))
    }

    @Test("Restore works when active symlink is missing and updates mode when target already matches")
    func restoreMissingAndNoOpTarget() throws {
        let w = try TestWorkspace("restore-edge")
        let backup = "Carrier1Bundle.bundle.bak"
        try w.createSymlink(target: w.cmhk, linkName: backup)

        // Active symlink is missing: restore activates backup directly without creating a replaced backup.
        let fromMissing = w.restore(backup, mode: .writable)
        #expect(fromMissing.isSuccess)
        #expect(fromMissing.value?.previousTarget == nil)
        #expect(fromMissing.value?.target == w.cmhk.rawValue)
        #expect(fromMissing.value?.savedPreviousAs == nil)
        #expect(w.readSymlink(.one) == w.cmhk.rawValue)

        // Active symlink already points to backup target: no swap needed, still unlocks directory mode.
        let sameBackup = "Carrier1Bundle.bundle.same.bak"
        try w.createSymlink(target: w.cmhk, linkName: sameBackup)
        chmod(w.links.rawValue, mode_t(DirectoryMode.locked.rawValue))

        let noOpSwap = w.restore(sameBackup, mode: .writable)
        #expect(noOpSwap.isSuccess)
        #expect(!noOpSwap.lockedAfter)
        #expect(noOpSwap.directoryModeAfter == .writable)
        #expect(noOpSwap.value?.target == w.cmhk.rawValue)
        #expect(noOpSwap.value?.savedPreviousAs == nil)
        #expect(w.readSymlink(sameBackup) == w.cmhk.rawValue)
    }

    @Test("Candidate resolution picks first existing target and falls back with warning when unreadable")
    func candidateResolutionAndUnverifiableTarget() throws {
        let w = try TestWorkspace("candidates")
        try w.createSymlink(target: w.cmhk, slot: .one)
        let missing = try #require(w.root.appending("not-installed.bundle"))

        #expect(w.engine.resolveCandidates([missing, w.nonPublic]) == .verified(w.nonPublic))
        #expect(w.engine.resolveCandidates([missing]) == .missing)

        let res = w.engine.switchLink(
            slot: .one,
            targets: [missing, w.nonPublic],
            backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100000-111111.bak",
            lockDirectory: false
        )
        #expect(res.isSuccess)
        #expect(res.value?.target == w.nonPublic)
        #expect(w.readSymlink(.one) == w.nonPublic.rawValue)

        let protectedDir = try #require(w.root.appending("protected"))
        let hiddenTarget = try #require(protectedDir.appending("46000"))
        try FileManager.default.createDirectory(atPath: hiddenTarget.rawValue, withIntermediateDirectories: true)
        chmod(protectedDir.rawValue, 0)
        defer { chmod(protectedDir.rawValue, mode_t(DirectoryMode.writable.rawValue)) }

        let unverified = w.switchLink(
            to: hiddenTarget,
            backup: "Carrier1Bundle.bundle.carrierswitch-20261219-100002-333333.bak"
        )
        #expect(unverified.isSuccess)
        #expect(w.readSymlink(.one) == hiddenTarget.rawValue)
        #expect(
            unverified.warnings.contains { warning in
                if case .unverifiedTarget = warning {
                    return true
                }
                return false
            }
        )
    }

    @Test("Injectable grant seam retries denied directory opens without touching global state")
    func injectableGrantSeamRetriesOnPermissionDenied() throws {
        let w = try TestWorkspace("grant-seam")
        try w.createSymlink(target: w.cmhk, slot: .one)
        chmod(w.links.rawValue, 0o000)

        let linksPath = w.links
        let engine = CarrierEngine(directory: linksPath) { requestedPath in
            requestedPath == linksPath && chmod(linksPath.rawValue, mode_t(DirectoryMode.writable.rawValue)) == 0
        }

        let status = engine.inspect(slot: .one)
        #expect(status.accessReady)
        #expect(status.linkTarget == w.cmhk.rawValue)
    }

    @Test("Automatic pruning keeps only latest automatic backup per slot and preserves manual backups")
    func automaticPruningPreservesManualAndOtherSlot() throws {
        let w = try TestWorkspace("prune")
        try w.createSymlink(target: w.cmhk, slot: .one)
        try w.createSymlink(target: w.cmhk, slot: .two)

        let first = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let second = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        let slot2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"
        let manual = "Carrier1Bundle.bundle.bak"
        let oldReplaced = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
        let regular = "Carrier1Bundle.bundle.carrierswitch-notalink.bak"

        try w.createSymlink(target: w.nonPublic, linkName: manual)
        try w.createSymlink(target: w.nonPublic, linkName: oldReplaced)
        try "keep".write(toFile: try w.linkPath(regular).rawValue, atomically: false, encoding: .utf8)

        #expect(w.switchLink(to: w.cmcc, backup: slot2, slot: .two).isSuccess)
        #expect(w.backupNames().contains(oldReplaced))

        let firstSwitch = w.switchLink(to: w.cmcc, backup: first, lock: true)
        #expect(firstSwitch.isSuccess)
        #expect(Set(w.backupNames()) == [first, manual])

        let secondSwitch = w.switchLink(to: w.nonPublic, backup: second, lock: true)
        #expect(secondSwitch.isSuccess)
        #expect(Set(w.backupNames()) == [second, manual])

        let fromAuto = w.restore(second)
        let savedAuto = try #require(fromAuto.value?.savedPreviousAs)
        #expect(fromAuto.isSuccess)
        #expect(Set(w.backupNames()) == [savedAuto, manual])

        let fromManual = w.restore(manual)
        let savedManual = try #require(fromManual.value?.savedPreviousAs)
        #expect(fromManual.isSuccess)
        #expect(w.backupNames() == [savedManual])
        #expect(FileManager.default.fileExists(atPath: try w.linkPath(regular).rawValue))
        #expect(w.backupNames(for: .two) == [slot2])
    }

    @Test("Delete backups removes requested symlinks, preserves lock, and refuses missing active link")
    func deleteBackupsAndPreserveLock() throws {
        let w = try TestWorkspace("delete")
        let oldSwitch = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let oldRestore = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
        let manual = "Carrier1Bundle.bundle.bak"
        let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-EEEEEE.bak"
        let slot2Bak = "Carrier2Bundle.bundle.carrierswitch-20261219-120000-FFFFFF.bak"

        try w.createSymlink(target: w.cmcc, slot: .one)
        try w.createSymlink(target: w.cmhk, linkName: oldSwitch)
        try w.createSymlink(target: w.nonPublic, linkName: oldRestore)
        try w.createSymlink(target: w.cmhk, linkName: manual)
        try w.createSymlink(target: w.nonPublic, linkName: newest)
        try w.createSymlink(target: w.nonPublic, linkName: slot2Bak)

        let deletedMany = w.deleteBackups([oldSwitch, oldRestore, oldSwitch])
        #expect(deletedMany.isSuccess)
        #expect(deletedMany.value == DeleteSuccess(deletedCount: 2))
        #expect(deletedMany.warnings.isEmpty)
        #expect(Set(w.backupNames()) == [newest, manual])

        chmod(w.links.rawValue, mode_t(DirectoryMode.locked.rawValue))
        let deletedLocked = w.deleteBackups([manual])
        #expect(deletedLocked.isSuccess)
        #expect(deletedLocked.value == DeleteSuccess(deletedCount: 1))
        #expect(deletedLocked.lockedAfter)
        #expect(deletedLocked.directoryModeAfter == .locked)
        #expect(w.backupNames() == [newest])

        // Active link missing for slot 2 refuses deletion.
        #expect(w.deleteBackups([slot2Bak], slot: .two).error == .linkNotSymlink(.two))
    }

    @Test(
        "Delete backups rejects out-of-scope or non-symlink targets",
        arguments: [
            [],
            [
                "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak",
                "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak",
            ],
            ["Carrier1Bundle.bundle.carrierswitch-notalink.bak"],
            [CarrierPaths.carrier1],
            ["../CMCC_cn.bundle"],
        ]
    )
    func deleteBackupsRejectsInvalidNames(badNames: [String]) throws {
        let w = try TestWorkspace("delete-invalid")
        let validBackup = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        try w.createSymlink(target: w.cmcc, slot: .one)
        try w.createSymlink(target: w.cmcc, slot: .two)
        try w.createSymlink(target: w.cmhk, linkName: validBackup)
        try w.createSymlink(target: w.cmhk, linkName: "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak")
        try "keep".write(
            toFile: try w.linkPath("Carrier1Bundle.bundle.carrierswitch-notalink.bak").rawValue,
            atomically: false,
            encoding: .utf8
        )

        #expect(!w.deleteBackups(badNames).isSuccess)
        #expect(w.backupNames() == [validBackup])
    }

    @Test("Inspect resolves chained and relative symlinks and reports typed stat diagnostics")
    func inspectFollowsChainedAndRelativeSymlinks() throws {
        let w = try TestWorkspace("chained-symlink")
        let numericAlias = try #require(w.root.appending("46000"))
        #expect(symlink(w.cmcc.rawValue, numericAlias.rawValue) == 0)
        try w.createSymlink(target: numericAlias, slot: .one)

        let relLink = try w.linkPath(CarrierPaths.carrier2)
        #expect(symlink("../\(w.cmhk.lastComponent)", relLink.rawValue) == 0)

        let status1 = w.engine.inspect(slot: .one)
        #expect(status1.accessReady)
        #expect(!status1.directoryLocked)
        #expect(status1.directoryMode == .writable)
        #expect(status1.linkState == .symbolicLink(target: numericAlias.rawValue, resolution: .directory))
        #expect(status1.linkTarget == numericAlias.rawValue)
        #expect(status1.linkState.targetExists)
        #expect(status1.linkState.targetIsDirectory)

        let status2 = w.engine.inspect(slot: .two)
        #expect(status2.linkState == .symbolicLink(target: "../\(w.cmhk.lastComponent)", resolution: .directory))

        let diagnostics = w.engine.inspectDiagnostics(slot: .one)
        #expect(diagnostics.directoryOwnerUID == getuid())
        #expect(diagnostics.linkOwnerUID == getuid())
        let diagLines = diagnostics.formattedLines
        #expect(diagLines.contains { $0.hasPrefix("directoryOwner: uid=") })
        #expect(diagLines.contains { $0.hasPrefix("directoryFlags: ") })
        #expect(diagLines.contains { $0.hasPrefix("linkOwner: uid=") })
    }

    @Test("BackupNaming generates and recognizes automatic switch and replaced names")
    func backupNamingRoundTrip() {
        let switchName = BackupNaming.makeSwitchBackupName(for: .one)
        let replacedName = BackupNaming.makeReplacedBackupName(for: .two)

        #expect(BackupNaming.kind(of: switchName, for: .one) == .automatic)
        #expect(BackupNaming.kind(of: switchName, for: .two) == .manual)
        #expect(BackupNaming.kind(of: replacedName, for: .two) == .automatic)
        #expect(BackupNaming.isAutomatic("Carrier1Bundle.bundle.carrierswitch.replaced-1700000000", for: .one))
        #expect(BackupNaming.kind(of: "Carrier1Bundle.bundle.bak", for: .one) == .manual)
    }

    @Test(
        "DataSlotDetection parses 16-hex service IDs for slot 1 and slot 2",
        arguments: [
            ("0000000100000001", CarrierSlot.one),
            ("0000000100000002", CarrierSlot.two),
            ("abcdef0000000001", CarrierSlot.one),
            ("0000000100000003", nil),
            ("0000000100000000", nil),
            ("short", nil),
            ("000000010000000G", nil),
        ]
    )
    func slotFromServiceIDParsing(serviceID: String, expectedSlot: CarrierSlot?) {
        #expect(DataSlotDetection.slot(fromServiceID: serviceID) == expectedSlot)
    }

    @Test("CSFindDescriptorSlot traverses nested descriptor graphs and enforces depth bounds")
    func findDescriptorSlotTraversesNestedStructures() {
        final class FakeDescriptor: NSObject {
            @objc let identifier: String
            @objc let instance: NSNumber
            @objc let descriptors: [Any]

            init(identifier: String, instance: Int, descriptors: [Any] = []) {
                self.identifier = identifier
                self.instance = NSNumber(value: instance)
                self.descriptors = descriptors
            }
        }

        let target = FakeDescriptor(identifier: "0000000100000002", instance: 2)
        let root = FakeDescriptor(identifier: "root", instance: 0, descriptors: [["nested": [target]]])
        #expect(CSFindDescriptorSlot(root, "0000000100000002", 0) == 2)
        #expect(CSFindDescriptorSlot(root, "0000000100000001", 0) == 0)
        #expect(CSFindDescriptorSlot(root, "0000000100000002", 7) == 0)
    }
}
