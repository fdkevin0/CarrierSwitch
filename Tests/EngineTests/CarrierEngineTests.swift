import Darwin
import Foundation
import Testing
@testable import CarrierSwitch

@Suite("CarrierEngine")
struct CarrierEngineTests {
    @Test("Switch backs up, locks, preserves lock while locked, and restore reverts link and mode")
    func switchRestoreAndLockLifecycle() throws {
        let w = try TestWorkspace("lifecycle")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)

        let bak1 = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let switched = w.switchLink(to: w.cmcc, backup: bak1, lock: true)
        #expect(switched.ok && switched.error == nil && switched.warnings.isEmpty)
        #expect(switched.lockedAfter && switched.directoryModeBefore == DirectoryMode.writable && switched.directoryModeAfter == DirectoryMode.locked)
        #expect(switched.previousTarget == w.cmhk && switched.resultingTarget == w.cmcc)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.cmcc && w.readSymlink(bak1) == w.cmhk)

        // Switching from a locked directory with lock=false preserves 0555.
        let bak2 = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        let whileLocked = w.switchLink(to: w.nonPublic, backup: bak2, lock: false)
        #expect(whileLocked.ok && whileLocked.lockedAfter && whileLocked.directoryModeAfter == DirectoryMode.locked)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.nonPublic && w.readSymlink(bak2) == w.cmcc)

        let restored = w.restore(bak2, mode: DirectoryMode.writable)
        #expect(restored.ok && !restored.lockedAfter && restored.directoryModeAfter == DirectoryMode.writable)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.cmcc)
        let saved = try #require(restored.savedCurrentAs)
        #expect(w.readSymlink(saved) == w.nonPublic)
        #expect(!FileManager.default.fileExists(atPath: w.linkPath(bak2)))
    }

    @Test("Slot 2 switches and restores independently while sharing manual directory lock")
    func slotIsolationAndLockToggle() throws {
        let w = try TestWorkspace("slot-isolation")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.nonPublic, linkName: CarrierPaths.carrier2)

        let bak2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let switched2 = w.switchLink(to: w.cmcc, backup: bak2, link: CarrierPaths.carrier2, lock: true)
        #expect(switched2.ok && switched2.lockedAfter)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.cmhk && w.readSymlink(CarrierPaths.carrier2) == w.cmcc)
        #expect(w.backupNames(for: CarrierPaths.carrier1).isEmpty && w.backupNames(for: CarrierPaths.carrier2) == [bak2])

        let noop = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
        #expect(noop.ok && noop.lockedAfter && noop.directoryModeAfter == DirectoryMode.locked)
        let unlock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: false, linkName: CarrierPaths.carrier1)
        #expect(unlock.ok && !unlock.lockedAfter && unlock.directoryModeAfter == DirectoryMode.writable)
        let relock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
        #expect(relock.ok && relock.lockedAfter && relock.directoryModeAfter == DirectoryMode.locked)

        let restored2 = w.restore(bak2, link: CarrierPaths.carrier2)
        #expect(restored2.ok && !restored2.lockedAfter)
        #expect(w.readSymlink(CarrierPaths.carrier2) == w.nonPublic && w.readSymlink(CarrierPaths.carrier1) == w.cmhk)
    }

    @Test("Switch rejects missing target, backup collision, invalid arguments, and non-symlink directory")
    func switchSafetyRefusals() throws {
        let w = try TestWorkspace("refusals")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)

        // Missing target on locked dir must not unlock.
        chmod(w.links, mode_t(DirectoryMode.locked))
        let missingTarget = (w.root as NSString).appendingPathComponent("missing")
        let missingRes = w.switchLink(to: missingTarget, backup: "Carrier1Bundle.bundle.carrierswitch-x.bak", lock: true)
        #expect(!missingRes.ok && missingRes.error == .targetMissing(missingTarget) && missingRes.status.directoryMode == DirectoryMode.locked)
        #expect(w.readSymlink(CarrierPaths.carrier1) == w.cmhk)
        chmod(w.links, mode_t(DirectoryMode.writable))

        // Backup collision must not overwrite existing file.
        let collision = "Carrier1Bundle.bundle.carrierswitch-collision.bak"
        try "sentinel".write(toFile: w.linkPath(collision), atomically: false, encoding: .utf8)
        let colRes = w.switchLink(to: w.cmcc, backup: collision)
        #expect(!colRes.ok && colRes.error == .backupExists(collision))
        #expect(try String(contentsOfFile: w.linkPath(collision), encoding: .utf8) == "sentinel")

        // Invalid arguments & missing backup.
        #expect(w.switchLink(to: w.cmcc, backup: "Carrier1Bundle.bundle.cs.bak", link: "Operator9Bundle.bundle").error == .invalidLinkName("Operator9Bundle.bundle"))
        #expect(w.switchLink(to: w.cmcc, backup: "bad/name").error == .invalidBackupName("bad/name"))
        #expect(w.switchLink(to: "relative/target", backup: "Carrier1Bundle.bundle.cs.bak").error == .invalidPath("relative/target"))
        #expect(w.restore("Carrier1Bundle.bundle.nope.bak").error == .backupNotFound("Carrier1Bundle.bundle.nope.bak"))

        // Missing directory & real directory in place of symlink.
        let absent = CarrierEngine.inspect(directoryPath: (w.root as NSString).appendingPathComponent("none"), linkName: CarrierPaths.carrier1)
        #expect(!absent.accessReady && !absent.directoryExists && absent.accessError == .directoryMissing)

        let slot2Dir = w.linkPath(CarrierPaths.carrier2)
        try FileManager.default.createDirectory(atPath: slot2Dir, withIntermediateDirectories: true)
        let sentinel = (slot2Dir as NSString).appendingPathComponent("keep.txt")
        try "keep".write(toFile: sentinel, atomically: false, encoding: .utf8)
        #expect(CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier2).linkKind == .directory)
        #expect(w.switchLink(to: w.cmcc, backup: "Carrier2Bundle.bundle.carrierswitch-n.bak", link: CarrierPaths.carrier2).error == .linkNotSymlink(CarrierPaths.carrier2))
        #expect(FileManager.default.fileExists(atPath: sentinel))
    }

    @Test("Candidate resolution picks first existing target and falls back with warning when unreadable")
    func candidateResolutionAndUnverifiableTarget() throws {
        let w = try TestWorkspace("candidates")
        w.createSymlink(target: w.cmhk, linkName: CarrierPaths.carrier1)
        let missing = (w.root as NSString).appendingPathComponent("not-installed.bundle")

        #expect(CarrierEngine.targetPath(fromCandidates: [missing, w.nonPublic]) == w.nonPublic)
        #expect(CarrierEngine.targetPath(fromCandidates: [missing]) == nil)

        let res = CarrierEngine.switchLink(
            directoryPath: w.links, linkName: CarrierPaths.carrier1, targets: [missing, w.nonPublic],
            backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100000-111111.bak", lockDirectory: false
        )
        #expect(res.ok && res.resultingTarget == w.nonPublic && w.readSymlink(CarrierPaths.carrier1) == w.nonPublic)

        let protectedDir = (w.root as NSString).appendingPathComponent("protected")
        let hiddenTarget = (protectedDir as NSString).appendingPathComponent("46000")
        try FileManager.default.createDirectory(atPath: hiddenTarget, withIntermediateDirectories: true)
        chmod(protectedDir, 0)
        defer { chmod(protectedDir, mode_t(DirectoryMode.writable)) }

        let unverified = w.switchLink(to: hiddenTarget, backup: "Carrier1Bundle.bundle.carrierswitch-20261219-100002-333333.bak")
        #expect(unverified.ok && w.readSymlink(CarrierPaths.carrier1) == hiddenTarget)
        #expect(unverified.warnings.contains { if case .unverifiedTarget = $0 { return true }; return false })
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
        #expect(w.switchLink(to: w.cmcc, backup: first, lock: true).ok && Set(w.backupNames()) == [first, manual])
        #expect(w.switchLink(to: w.nonPublic, backup: second, lock: true).ok && Set(w.backupNames()) == [second, manual])

        let fromAuto = w.restore(second)
        let savedAuto = try #require(fromAuto.savedCurrentAs)
        #expect(fromAuto.ok && Set(w.backupNames()) == [savedAuto, manual])
        let fromManual = w.restore(manual)
        let savedManual = try #require(fromManual.savedCurrentAs)
        #expect(fromManual.ok && w.backupNames() == [savedManual])
        #expect(FileManager.default.fileExists(atPath: w.linkPath(regular)) && w.backupNames(for: CarrierPaths.carrier2) == [slot2])
    }

    @Test("Delete backups removes requested symlinks, preserves lock, and refuses missing active link")
    func deleteBackupsAndPreserveLock() throws {
        let w = try TestWorkspace("delete")
        let oldSwitch = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let oldRestore = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
        let manual = "Carrier1Bundle.bundle.bak"
        let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-EEEEEE.bak"
        let slot2Bak = "Carrier2Bundle.bundle.carrierswitch-20261219-120000-FFFFFF.bak"

        w.createSymlink(target: w.cmcc, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.cmhk, linkName: oldSwitch)
        w.createSymlink(target: w.nonPublic, linkName: oldRestore)
        w.createSymlink(target: w.cmhk, linkName: manual)
        w.createSymlink(target: w.nonPublic, linkName: newest)
        w.createSymlink(target: w.nonPublic, linkName: slot2Bak)

        let deletedMany = w.deleteBackups([oldSwitch, oldRestore, oldSwitch])
        #expect(deletedMany.ok && deletedMany.warnings.isEmpty && Set(w.backupNames()) == [newest, manual])

        chmod(w.links, mode_t(DirectoryMode.locked))
        let deletedLocked = w.deleteBackups([manual])
        #expect(deletedLocked.ok && deletedLocked.lockedAfter && deletedLocked.directoryModeAfter == DirectoryMode.locked)
        #expect(w.backupNames() == [newest])

        // Active link missing for slot 2 refuses deletion.
        #expect(w.deleteBackups([slot2Bak], link: CarrierPaths.carrier2).error == .linkNotSymlink(CarrierPaths.carrier2))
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
        w.createSymlink(target: w.cmcc, linkName: CarrierPaths.carrier1)
        w.createSymlink(target: w.cmcc, linkName: CarrierPaths.carrier2)
        w.createSymlink(target: w.cmhk, linkName: validBackup)
        w.createSymlink(target: w.cmhk, linkName: "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak")
        try "keep".write(toFile: w.linkPath("Carrier1Bundle.bundle.carrierswitch-notalink.bak"), atomically: false, encoding: .utf8)

        #expect(!w.deleteBackups(badNames).ok && w.backupNames() == [validBackup])
    }

    @Test("Inspect follows chained symlink target to detect underlying bundle directory")
    func inspectFollowsChainedSymlinkToDirectory() throws {
        let w = try TestWorkspace("chained-symlink")
        let numericAlias = (w.root as NSString).appendingPathComponent("46000")
        #expect(symlink(w.cmcc, numericAlias) == 0)
        w.createSymlink(target: numericAlias, linkName: CarrierPaths.carrier1)

        let status = CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1)
        #expect(status.accessReady && !status.directoryLocked && status.directoryMode == DirectoryMode.writable)
        #expect(status.linkKind == .symbolicLink && status.linkTarget == numericAlias && status.linkTargetExists && status.linkTargetIsDirectory)
    }

    @Test(
        "CSSlotFromServiceID parses 16-hex service IDs for slot 1 and slot 2",
        arguments: [
            ("0000000100000001", 1), ("0000000100000002", 2), ("abcdef0000000001", 1),
            ("0000000100000003", 0), ("0000000100000000", 0), ("short", 0), ("000000010000000G", 0),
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
                self.identifier = identifier; self.instance = NSNumber(value: instance); self.descriptors = descriptors
            }
        }
        let target = FakeDescriptor(identifier: "0000000100000002", instance: 2)
        let root = FakeDescriptor(identifier: "root", instance: 0, descriptors: [["nested": [target]]])
        #expect(CSFindDescriptorSlot(root, "0000000100000002", 0) == 2)
        #expect(CSFindDescriptorSlot(root, "0000000100000001", 0) == 0)
        #expect(CSFindDescriptorSlot(root, "0000000100000002", 7) == 0)
    }
}
