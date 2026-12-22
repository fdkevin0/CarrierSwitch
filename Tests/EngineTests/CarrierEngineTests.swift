import Darwin
import Foundation
import XCTest

final class CarrierEngineTests: XCTestCase {
    private struct Workspace {
        let root, links, original, cmcc, nonPublic: String

        init(_ name: String) throws {
            let fm = FileManager.default
            let tmp = (NSTemporaryDirectory() as NSString).appendingPathComponent("CarrierSwitchTests-\(name)-\(UUID().uuidString)")
            try fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
            root = realpath(tmp, &buf).map { String(cString: $0) } ?? tmp
            links = (root as NSString).appendingPathComponent("BundleLinks")
            original = (root as NSString).appendingPathComponent("45412")
            cmcc = (root as NSString).appendingPathComponent("46000")
            nonPublic = (root as NSString).appendingPathComponent("NonPublicNetwork.bundle")
            for dir in [links, original, cmcc, nonPublic] {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                chmod(dir, 0o755)
            }
        }

        func path(_ name: String) -> String { (links as NSString).appendingPathComponent(name) }
        func backups(_ link: String = CarrierPaths.carrier1) -> [String] { CarrierEngine.inspect(directoryPath: links, linkName: link).backups.map(\.name) }
        func sw(_ target: String, backup: String, link: String = CarrierPaths.carrier1, lock: Bool = false) -> OperationResult {
            CarrierEngine.switchLink(directoryPath: links, linkName: link, targets: [target], backupName: backup, lockDirectory: lock)
        }
        func restore(_ backup: String, link: String = CarrierPaths.carrier1, mode: UInt32 = 0o755) -> OperationResult {
            CarrierEngine.restoreBackup(directoryPath: links, linkName: link, backupName: backup, restoreDirectoryMode: mode)
        }
        func del(_ names: [String], link: String = CarrierPaths.carrier1) -> OperationResult {
            CarrierEngine.deleteBackups(directoryPath: links, linkName: link, backupNames: names)
        }
        func cleanup() { chmod(links, 0o755); try? FileManager.default.removeItem(atPath: root) }
    }

    private func isSymlink(_ path: String, to expected: String) -> Bool {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = readlink(path, &buf, buf.count - 1)
        guard n > 0 else { return false }
        buf[n] = 0
        return String(cString: buf) == expected
    }

    func testInspectSwitchAndRestore() throws {
        let w = try Workspace("locked"); defer { w.cleanup() }
        let link = w.path(CarrierPaths.carrier1)
        XCTAssertEqual(symlink(w.original, link), 0)

        let initial = CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1)
        XCTAssertTrue(initial.accessReady && !initial.directoryLocked && initial.linkTargetExists && initial.linkTargetIsDirectory && initial.backups.isEmpty)
        XCTAssertEqual(initial.directoryMode, 0o755)
        XCTAssertEqual(initial.linkKind, .symbolicLink)
        XCTAssertEqual(initial.linkTarget, w.original)

        let backup = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let switched = w.sw(w.cmcc, backup: backup, lock: true)
        XCTAssertTrue(switched.ok && switched.error == nil && switched.warnings.isEmpty && switched.lockedAfter && switched.status.directoryLocked)
        XCTAssertEqual(switched.previousTarget, w.original)
        XCTAssertEqual(switched.resultingTarget, w.cmcc)
        XCTAssertEqual(switched.directoryModeBefore, 0o755)
        XCTAssertEqual(switched.directoryModeAfter, 0o555)
        XCTAssertTrue(isSymlink(link, to: w.cmcc) && isSymlink(w.path(backup), to: w.original))

        // Switching with lockDirectory=false from a locked dir restores 0555 and reports lockedAfter=true.
        let backup2 = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        let noLock = w.sw(w.nonPublic, backup: backup2, lock: false)
        XCTAssertTrue(noLock.ok && noLock.lockedAfter && noLock.directoryModeAfter == 0o555)

        let restored = w.restore(backup2)
        XCTAssertTrue(restored.ok && !restored.lockedAfter && restored.directoryModeAfter == 0o755 && isSymlink(link, to: w.cmcc))
        let saved = try XCTUnwrap(restored.savedCurrentAs)
        XCTAssertTrue(isSymlink(w.path(saved), to: w.nonPublic))
        XCTAssertFalse(FileManager.default.fileExists(atPath: w.path(backup2)))
    }

    func testValidationAndSafetyGuards() throws {
        let w = try Workspace("guards"); defer { w.cleanup() }
        let link = w.path(CarrierPaths.carrier1)
        XCTAssertEqual(symlink(w.original, link), 0)

        chmod(w.links, 0o555)
        let missingPath = (w.root as NSString).appendingPathComponent("missing")
        let missing = w.sw(missingPath, backup: "Carrier1Bundle.bundle.carrierswitch-x.bak", lock: true)
        XCTAssertEqual(missing.error, .targetMissing(missingPath))
        XCTAssertTrue(isSymlink(link, to: w.original) && missing.status.directoryMode == 0o555)
        chmod(w.links, 0o755)

        let collision = "Carrier1Bundle.bundle.carrierswitch-collision.bak"
        try "sentinel".write(toFile: w.path(collision), atomically: false, encoding: .utf8)
        XCTAssertEqual(w.sw(w.cmcc, backup: collision).error, .backupExists(collision))
        XCTAssertEqual(try String(contentsOfFile: w.path(collision), encoding: .utf8), "sentinel")

        XCTAssertEqual(w.sw(w.cmcc, backup: collision, link: "Operator9Bundle.bundle").error, .invalidLinkName("Operator9Bundle.bundle"))
        XCTAssertEqual(w.sw(w.cmcc, backup: "bad/name").error, .invalidBackupName("bad/name"))
        XCTAssertEqual(w.sw("relative/target", backup: "Carrier1Bundle.bundle.cs.bak").error, .invalidPath("relative/target"))
        XCTAssertEqual(w.restore("Carrier1Bundle.bundle.nope.bak").error, .backupNotFound("Carrier1Bundle.bundle.nope.bak"))

        let missingDir = CarrierEngine.inspect(directoryPath: (w.root as NSString).appendingPathComponent("none"), linkName: CarrierPaths.carrier1)
        XCTAssertTrue(!missingDir.accessReady && !missingDir.directoryExists && missingDir.accessError == .directoryMissing)

        unlink(link)
        try FileManager.default.createDirectory(atPath: link, withIntermediateDirectories: true)
        let sentinel = (link as NSString).appendingPathComponent("keep.txt")
        try "keep".write(toFile: sentinel, atomically: false, encoding: .utf8)
        XCTAssertEqual(CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1).linkKind, .directory)
        XCTAssertEqual(w.sw(w.cmcc, backup: "Carrier1Bundle.bundle.carrierswitch-n.bak").error, .linkNotSymlink(CarrierPaths.carrier1))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel))
    }

    func testSlotIsolationAndLockToggle() throws {
        let w = try Workspace("slot2"); defer { w.cleanup() }
        let link1 = w.path(CarrierPaths.carrier1), link2 = w.path(CarrierPaths.carrier2)
        XCTAssertEqual(symlink(w.original, link1), 0)
        XCTAssertEqual(symlink(w.nonPublic, link2), 0)

        let b2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let sw2 = w.sw(w.cmcc, backup: b2, link: CarrierPaths.carrier2, lock: true)
        XCTAssertTrue(sw2.ok && sw2.lockedAfter && isSymlink(link1, to: w.original) && isSymlink(link2, to: w.cmcc))
        XCTAssertTrue(w.backups().isEmpty && w.backups(CarrierPaths.carrier2) == [b2])

        let lockNoop = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
        XCTAssertTrue(lockNoop.ok && lockNoop.lockedAfter && lockNoop.directoryModeAfter == 0o555)
        let unlock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: false, linkName: CarrierPaths.carrier1)
        XCTAssertTrue(unlock.ok && !unlock.lockedAfter && unlock.directoryModeAfter == 0o755)
        let relock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
        XCTAssertTrue(relock.ok && relock.lockedAfter && relock.directoryModeAfter == 0o555 && isSymlink(link2, to: w.cmcc))

        let rest2 = w.restore(b2, link: CarrierPaths.carrier2)
        XCTAssertTrue(rest2.ok && !rest2.lockedAfter && isSymlink(link2, to: w.nonPublic) && isSymlink(link1, to: w.original))
    }

    func testCandidateResolutionAndUnverifiableTarget() throws {
        let w = try Workspace("candidates"); defer { w.cleanup() }
        let link1 = w.path(CarrierPaths.carrier1)
        XCTAssertEqual(symlink(w.original, link1), 0)
        let missing = (w.root as NSString).appendingPathComponent("not-installed.bundle")

        XCTAssertEqual(CarrierEngine.targetPath(fromCandidates: [missing, w.nonPublic]), w.nonPublic)
        XCTAssertNil(CarrierEngine.targetPath(fromCandidates: [missing]))

        let res = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1, targets: [missing, w.nonPublic],
                                           backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100000-111111.bak", lockDirectory: false)
        XCTAssertTrue(res.ok && res.resultingTarget == w.nonPublic && isSymlink(link1, to: w.nonPublic))
        XCTAssertEqual(w.sw(missing, backup: "Carrier1Bundle.bundle.carrierswitch-20261219-100001-222222.bak").error, .targetMissing(missing))

        let protectedDir = (w.root as NSString).appendingPathComponent("protected")
        let hiddenTarget = (protectedDir as NSString).appendingPathComponent("46000")
        try FileManager.default.createDirectory(atPath: hiddenTarget, withIntermediateDirectories: true)
        chmod(protectedDir, 0)
        let unverified = w.sw(hiddenTarget, backup: "Carrier1Bundle.bundle.carrierswitch-20261219-100002-333333.bak")
        chmod(protectedDir, 0o755)
        XCTAssertTrue(unverified.ok && isSymlink(link1, to: hiddenTarget))
        if case .unverifiedTarget = unverified.warnings.first {} else { XCTFail("Expected unverifiedTarget warning") }
    }

    func testAutomaticPruningAndManualBackup() throws {
        let w = try Workspace("prune"); defer { w.cleanup() }
        let link1 = w.path(CarrierPaths.carrier1)
        XCTAssertEqual(symlink(w.original, link1), 0)
        XCTAssertEqual(symlink(w.original, w.path(CarrierPaths.carrier2)), 0)

        let first = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let second = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        let third = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-CCCCCC.bak"
        let slot2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"
        let manual = "Carrier1Bundle.bundle.bak", oldReplaced = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
        let regular = "Carrier1Bundle.bundle.carrierswitch-notalink.bak"
        XCTAssertEqual(symlink(w.nonPublic, w.path(manual)), 0)
        XCTAssertEqual(symlink(w.nonPublic, w.path(oldReplaced)), 0)
        try "keep".write(toFile: w.path(regular), atomically: false, encoding: .utf8)

        XCTAssertTrue(w.sw(w.cmcc, backup: slot2, link: CarrierPaths.carrier2).ok)
        XCTAssertTrue(w.backups().contains(oldReplaced))

        XCTAssertTrue(w.sw(w.cmcc, backup: first, lock: true).ok)
        XCTAssertEqual(Set(w.backups()), [first, manual])

        XCTAssertTrue(w.sw(w.nonPublic, backup: second, lock: true).ok)
        XCTAssertEqual(Set(w.backups()), [second, manual])

        XCTAssertFalse(w.sw((w.root as NSString).appendingPathComponent("missing"), backup: third, lock: true).ok)
        XCTAssertEqual(Set(w.backups()), [second, manual])

        let fromAuto = w.restore(second)
        XCTAssertTrue(fromAuto.ok && isSymlink(link1, to: w.cmcc))
        XCTAssertEqual(Set(w.backups()), [try XCTUnwrap(fromAuto.savedCurrentAs), manual])

        let fromManual = w.restore(manual)
        XCTAssertTrue(fromManual.ok)
        let savedManual = try XCTUnwrap(fromManual.savedCurrentAs)
        XCTAssertEqual(w.backups(), [savedManual])

        unlink(link1)
        XCTAssertEqual(symlink(w.cmcc, w.path(third)), 0)
        let fromMissing = w.restore(third)
        XCTAssertTrue(fromMissing.ok && fromMissing.savedCurrentAs == nil)
        XCTAssertEqual(w.backups(), [savedManual])
        XCTAssertTrue(FileManager.default.fileExists(atPath: w.path(regular)) && w.backups(CarrierPaths.carrier2) == [slot2])
    }

    func testDeleteBackups() throws {
        let w = try Workspace("delete"); defer { w.cleanup() }
        let link1 = w.path(CarrierPaths.carrier1)
        let oldSwitch = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let oldRestore = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
        let manual = "Carrier1Bundle.bundle.bak", newest = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-EEEEEE.bak"
        let slot2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"
        let regular = "Carrier1Bundle.bundle.carrierswitch-notalink.bak"
        for (t, p) in [(w.cmcc, link1), (w.cmcc, w.path(CarrierPaths.carrier2)), (w.original, w.path(oldSwitch)),
                       (w.nonPublic, w.path(oldRestore)), (w.original, w.path(manual)), (w.nonPublic, w.path(newest)), (w.original, w.path(slot2))] {
            XCTAssertEqual(symlink(t, p), 0)
        }
        try "keep".write(toFile: w.path(regular), atomically: false, encoding: .utf8)

        let items = CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1).backups
        XCTAssertTrue(items.count == 4 && items.filter(\.automatic).count == 3)

        let all: Set<String> = [oldSwitch, oldRestore, manual, newest]
        for bad in [[], [oldSwitch, slot2], [oldSwitch, regular], [CarrierPaths.carrier1], ["../46000"]] {
            XCTAssertFalse(w.del(bad).ok)
        }
        XCTAssertEqual(Set(w.backups()), all)

        let many = w.del([oldSwitch, oldRestore, oldSwitch])
        XCTAssertTrue(many.ok && many.warnings.isEmpty && !many.lockedAfter && Set(w.backups()) == [newest, manual])

        chmod(w.links, 0o555)
        let lockedDel = w.del([manual])
        XCTAssertTrue(lockedDel.ok && lockedDel.lockedAfter && lockedDel.directoryModeAfter == 0o555)

        chmod(w.links, 0o755)
        unlink(link1)
        XCTAssertEqual(w.del([newest]).error, .linkNotSymlink(CarrierPaths.carrier1))
        try FileManager.default.createDirectory(atPath: link1, withIntermediateDirectories: true)
        XCTAssertEqual(w.del([newest]).error, .linkNotSymlink(CarrierPaths.carrier1))
        rmdir(link1)
        XCTAssertEqual(symlink(w.cmcc, link1), 0)
        XCTAssertTrue(w.del([newest]).ok && w.backups().isEmpty && isSymlink(link1, to: w.cmcc) && FileManager.default.fileExists(atPath: w.original))
    }

    func testTelephonySmoke() {
        let detection = CSDetectActiveDataSlot()
        XCTAssertTrue((0...2).contains(detection.slot) && !detection.source.isEmpty)
    }
}
