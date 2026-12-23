import Darwin
import Foundation
import Testing
@testable import CarrierSwitch

@Suite("CarrierEngine")
struct CarrierEngineTests {
    @Test("Inspects initial writable symlink and metadata")
    func inspectInitialSymlink() throws {
        let w = try TestWorkspace("inspect")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)

        let status = CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1)
        #expect(status.accessReady)
        #expect(!status.directoryLocked)
        #expect(status.directoryMode == DirectoryMode.writable)
        #expect(status.linkKind == .symbolicLink)
        #expect(status.linkTarget == w.cmhk)
        #expect(status.linkTargetExists)
        #expect(status.linkTargetIsDirectory)
        #expect(status.backups.isEmpty)
    }

    @Test("Switch writes target, backs up old symlink, and locks directory")
    func switchLocksDirectoryAndCreatesBackup() throws {
        let w = try TestWorkspace("switch-lock")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)

        let backup = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let switched = w.switchLink(to: w.cmcc, backup: backup, lock: true)

        #expect(switched.ok)
        #expect(switched.error == nil)
        #expect(switched.warnings.isEmpty)
        #expect(switched.lockedAfter)
        #expect(switched.status.directoryLocked)
        #expect(switched.previousTarget == w.cmhk)
        #expect(switched.resultingTarget == w.cmcc)
        #expect(switched.directoryModeBefore == DirectoryMode.writable)
        #expect(switched.directoryModeAfter == DirectoryMode.locked)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.cmcc)
        #expect(w.readSymlink(backup) == w.cmhk)
    }

    @Test("Switch from locked directory with lock=false preserves locked mode")
    func switchFromLockedDirectoryPreservesLock() throws {
        let w = try TestWorkspace("locked-preserve")
        w.createSymlink(target: w.cmcc, linkName: CarrierPaths.carrier1)
        chmod(w.links, mode_t(DirectoryMode.locked))

        let backup = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        let result = w.switchLink(to: w.nonPublic, backup: backup, lock: false)

        #expect(result.ok)
        #expect(result.lockedAfter)
        #expect(result.directoryModeAfter == DirectoryMode.locked)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.nonPublic)
        #expect(w.readSymlink(backup) == w.cmcc)
    }

    @Test("Restore reverts symlink, saves current link, and restores directory mode")
    func restoreRevertsLinkAndMode() throws {
        let w = try TestWorkspace("restore")
        w.createSymlink(target: w.nonPublic, linkName: CarrierPaths.carrier1)
        let backup = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        w.createSymlink(target: w.cmcc, linkName: backup)
        chmod(w.links, mode_t(DirectoryMode.locked))

        let restored = w.restore(backup, mode: DirectoryMode.writable)

        #expect(restored.ok)
        #expect(!restored.lockedAfter)
        #expect(restored.directoryModeAfter == DirectoryMode.writable)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.cmcc)
        let saved = try #require(restored.savedCurrentAs)
        #expect(w.readSymlink(saved) == w.nonPublic)
        #expect(!FileManager.default.fileExists(atPath: w.linkPath(backup)))
    }

    @Test("Switch rejects missing target without unlocking locked directory")
    func switchRejectsMissingTargetOnLockedDir() throws {
        let w = try TestWorkspace("missing-target")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        chmod(w.links, mode_t(DirectoryMode.locked))

        let missingPath = (w.root as NSString).appendingPathComponent("missing")
        let result = w.switchLink(to: missingPath, backup: "Carrier1Bundle.bundle.carrierswitch-x.bak", lock: true)

        #expect(!result.ok)
        #expect(result.error == .targetMissing(missingPath))
        #expect(result.status.directoryMode == DirectoryMode.locked)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.cmhk)
    }

    @Test("Switch refuses to overwrite existing backup collision")
    func switchRejectsBackupCollision() throws {
        let w = try TestWorkspace("collision")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        let collision = "Carrier1Bundle.bundle.carrierswitch-collision.bak"
        try "sentinel".write(toFile: w.linkPath(collision), atomically: false, encoding: .utf8)

        let result = w.switchLink(to: w.cmcc, backup: collision)

        #expect(!result.ok)
        #expect(result.error == .backupExists(collision))
        #expect(try String(contentsOfFile: w.linkPath(collision), encoding: .utf8) == "sentinel")
    }

    @Test("Switch rejects invalid link name, backup name, and relative target")
    func switchRejectsInvalidArguments() throws {
        let w = try TestWorkspace("invalid-args")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)

        #expect(
            w.switchLink(to: w.cmcc, backup: "Carrier1Bundle.bundle.cs.bak", link: "Operator9Bundle.bundle").error
                == .invalidLinkName("Operator9Bundle.bundle")
        )
        #expect(
            w.switchLink(to: w.cmcc, backup: "bad/name").error
                == .invalidBackupName("bad/name")
        )
        #expect(
            w.switchLink(to: "relative/target", backup: "Carrier1Bundle.bundle.cs.bak").error
                == .invalidPath("relative/target")
        )
        #expect(
            w.restore("Carrier1Bundle.bundle.nope.bak").error
                == .backupNotFound("Carrier1Bundle.bundle.nope.bak")
        )
    }

    @Test("Inspect reports missing directory")
    func inspectReportsMissingDirectory() throws {
        let w = try TestWorkspace("missing-dir")
        let absent = (w.root as NSString).appendingPathComponent("none")

        let status = CarrierEngine.inspect(directoryPath: absent, linkName: CarrierPaths.carrier1)

        #expect(!status.accessReady)
        #expect(!status.directoryExists)
        #expect(status.accessError == .directoryMissing)
    }

    @Test("Switch refuses to touch real directory in place of symlink")
    func switchRefusesNonSymlinkDirectory() throws {
        let w = try TestWorkspace("non-symlink")
        let link = w.linkPath(CarrierPaths.carrier1)
        try FileManager.default.createDirectory(atPath: link, withIntermediateDirectories: true)
        let sentinel = (link as NSString).appendingPathComponent("keep.txt")
        try "keep".write(toFile: sentinel, atomically: false, encoding: .utf8)

        #expect(CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1).linkKind == .directory)
        #expect(w.switchLink(to: w.cmcc, backup: "Carrier1Bundle.bundle.carrierswitch-n.bak").error == .linkNotSymlink(CarrierPaths.carrier1))
        #expect(FileManager.default.fileExists(atPath: sentinel))
    }

    @Test("Slot 2 switches and restores independently while sharing directory lock")
    func slotIsolationAndLockToggle() throws {
        let w = try TestWorkspace("slot-isolation")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.nonPublic, linkName: CarrierPaths.carrier2)

        let backup2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let switched2 = w.switchLink(to: w.cmcc, backup: backup2, link: CarrierPaths.carrier2, lock: true)

        #expect(switched2.ok)
        #expect(switched2.lockedAfter)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.cmhk)
        #expect(w.readSymlink(CarrierPaths.carrier2) == w.cmcc)
        #expect(w.backupNames(for: CarrierPaths.carrier1).isEmpty)
        #expect(w.backupNames(for: CarrierPaths.carrier2) == [backup2])

        let lockNoop = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
        #expect(lockNoop.ok && lockNoop.lockedAfter && lockNoop.directoryModeAfter == DirectoryMode.locked)

        let unlock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: false, linkName: CarrierPaths.carrier1)
        #expect(unlock.ok && !unlock.lockedAfter && unlock.directoryModeAfter == DirectoryMode.writable)

        let relock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
        #expect(relock.ok && relock.lockedAfter && relock.directoryModeAfter == DirectoryMode.locked)

        let restored2 = w.restore(backup2, link: CarrierPaths.carrier2)
        #expect(restored2.ok && !restored2.lockedAfter)
        #expect(w.readSymlink(CarrierPaths.carrier2) == w.nonPublic)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.cmhk)
    }

    @Test("Candidate resolution picks first existing target and falls back with warning when unreadable")
    func candidateResolutionAndUnverifiableTarget() throws {
        let w = try TestWorkspace("candidates")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        let missing = (w.root as NSString).appendingPathComponent("not-installed.bundle")

        #expect(CarrierEngine.targetPath(fromCandidates: [missing, w.nonPublic]) == w.nonPublic)
        #expect(CarrierEngine.targetPath(fromCandidates: [missing]) == nil)

        let res = CarrierEngine.switchLink(
            directoryPath: w.links,
            linkName: CarrierPaths.carrier1,
            targets: [missing, w.nonPublic],
            backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100000-111111.bak",
            lockDirectory: false
        )
        #expect(res.ok)
        #expect(res.resultingTarget == w.nonPublic)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.nonPublic)

        let protectedDir = (w.root as NSString).appendingPathComponent("protected")
        let hiddenTarget = (protectedDir as NSString).appendingPathComponent("46000")
        try FileManager.default.createDirectory(atPath: hiddenTarget, withIntermediateDirectories: true)
        chmod(protectedDir, 0)
        defer { chmod(protectedDir, mode_t(DirectoryMode.writable)) }

        let unverified = w.switchLink(to: hiddenTarget, backup: "Carrier1Bundle.bundle.carrierswitch-20261219-100002-333333.bak")
        #expect(unverified.ok)
        #expect(w.readSymlink(CarrierPaths.carrier1) == hiddenTarget)
        #expect(unverified.warnings.contains {
            if case .unverifiedTarget = $0 { return true }
            return false
        })
    }

    @Test("Automatic pruning keeps only latest automatic backup per slot and preserves manual backups")
    func automaticPruningPreservesManualAndOtherSlot() throws {
        let w = try TestWorkspace("prune")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier2)

        let first = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let second = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        let slot2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"
        let manual = "Carrier1Bundle.bundle.bak"
        let oldReplaced = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
        let regular = "Carrier1Bundle.bundle.carrierswitch-notalink.bak"

        w.createSymlink(target: w.nonPublic, linkName: manual)
        w.createSymlink(target: w.nonPublic, linkName: oldReplaced)
        try "keep".write(toFile: w.linkPath(regular), atomically: false, encoding: .utf8)

        #expect(w.switchLink(to: w.cmcc, backup: slot2, link: CarrierPaths.carrier2).ok)
        #expect(w.backupNames().contains(oldReplaced))

        #expect(w.switchLink(to: w.cmcc, backup: first, lock: true).ok)
        #expect(Set(w.backupNames()) == [first, manual])

        #expect(w.switchLink(to: w.nonPublic, backup: second, lock: true).ok)
        #expect(Set(w.backupNames()) == [second, manual])

        let fromAuto = w.restore(second)
        #expect(fromAuto.ok)
        let savedAuto = try #require(fromAuto.savedCurrentAs)
        #expect(Set(w.backupNames()) == [savedAuto, manual])

        let fromManual = w.restore(manual)
        #expect(fromManual.ok)
        let savedManual = try #require(fromManual.savedCurrentAs)
        #expect(w.backupNames() == [savedManual])
        #expect(FileManager.default.fileExists(atPath: w.linkPath(regular)))
        #expect(w.backupNames(for: CarrierPaths.carrier2) == [slot2])
    }

    @Test("Delete backups removes requested symlinks and preserves locked directory mode")
    func deleteBackupsAndPreserveLock() throws {
        let w = try TestWorkspace("delete")
        let oldSwitch = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let oldRestore = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
        let manual = "Carrier1Bundle.bundle.bak"
        let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-EEEEEE.bak"

        w.createSymlink(target: w.cmcc, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.cmhk, linkName: oldSwitch)
        w.createSymlink(target: w.nonPublic, linkName: oldRestore)
        w.createSymlink(target: w.cmhk, linkName: manual)
        w.createSymlink(target: w.nonPublic, linkName: newest)

        let deletedMany = w.deleteBackups([oldSwitch, oldRestore, oldSwitch])
        #expect(deletedMany.ok)
        #expect(deletedMany.warnings.isEmpty)
        #expect(Set(w.backupNames()) == [newest, manual])

        chmod(w.links, mode_t(DirectoryMode.locked))
        let deletedLocked = w.deleteBackups([manual])
        #expect(deletedLocked.ok)
        #expect(deletedLocked.lockedAfter)
        #expect(deletedLocked.directoryModeAfter == DirectoryMode.locked)
        #expect(w.backupNames() == [newest])
    }

    @Test(
        "Delete backups rejects out-of-scope or non-symlink targets",
        arguments: [
            [],
            ["Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak", "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"],
            ["Carrier1Bundle.bundle.carrierswitch-notalink.bak"],
            [CarrierPaths.carrier1],
            ["../CMCC_cn.bundle"],
        ]
    )
    func deleteBackupsRejectsInvalidNames(badNames: [String]) throws {
        let w = try TestWorkspace("delete-invalid")
        let validBackup = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let slot2Backup = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"
        let regular = "Carrier1Bundle.bundle.carrierswitch-notalink.bak"

        w.createSymlink(target: w.cmcc, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.cmcc, linkName: CarrierPaths.carrier2)
        w.createSymlink(target: w.cmhk, linkName: validBackup)
        w.createSymlink(target: w.cmhk, linkName: slot2Backup)
        try "keep".write(toFile: w.linkPath(regular), atomically: false, encoding: .utf8)

        #expect(!w.deleteBackups(badNames).ok)
        #expect(w.backupNames() == [validBackup])
    }

    @Test("Delete backups refuses when active slot link is missing")
    func deleteBackupsRefusesWhenLinkMissing() throws {
        let w = try TestWorkspace("delete-missing-link")
        let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-EEEEEE.bak"
        w.createSymlink(target: w.nonPublic, linkName: newest)

        #expect(w.deleteBackups([newest]).error == .linkNotSymlink(CarrierPaths.carrier1))
    }

    @Test("Inspect follows chained symlink target to detect underlying bundle directory")
    func inspectFollowsChainedSymlinkToDirectory() throws {
        let w = try TestWorkspace("chained-symlink")
        let numericAlias = (w.root as NSString).appendingPathComponent("46000")
        #expect(symlink(w.cmcc, numericAlias) == 0)
        w.createSymlink(target: numericAlias, linkName: CarrierPaths.carrier1)

        let status = CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1)
        #expect(status.linkTarget == numericAlias)
        #expect(status.linkTargetExists)
        #expect(status.linkTargetIsDirectory)
    }

    @Test(
        "CSSlotFromServiceID parses 16-hex service IDs for slot 1 and slot 2",
        arguments: [
            ("0000000100000001", 1),
            ("0000000100000002", 2),
            ("abcdef0000000001", 1),
            ("0000000100000003", 0),
            ("0000000100000000", 0),
            ("short", 0),
            ("000000010000000G", 0),
        ]
    )
    func slotFromServiceIDParsing(serviceID: String, expectedSlot: Int) {
        #expect(CSSlotFromServiceID(serviceID) == expectedSlot)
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

    @Test("Telephony detection returns valid slot range and non-empty source")
    func telephonyDetectionBounds() {
        let detection = CSDetectActiveDataSlot()
        #expect((0...2).contains(detection.slot))
        #expect(!detection.source.isEmpty)
    }
}
