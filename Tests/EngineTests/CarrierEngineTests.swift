import Darwin
import Foundation
import XCTest

final class CarrierEngineTests: XCTestCase {
    private struct Workspace {
        let root: String
        let links: String
        let original: String
        let cmcc: String
        let nonPublic: String

        init(_ name: String) throws {
            let fm = FileManager.default
            let tmp = (NSTemporaryDirectory() as NSString)
                .appendingPathComponent("CarrierSwitchTests-\(name)-\(UUID().uuidString)")
            try fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
            self.root = realpath(tmp, &resolved).map { String(cString: $0) } ?? tmp
            self.links = (root as NSString).appendingPathComponent("BundleLinks")
            self.original = (root as NSString).appendingPathComponent("45412")
            self.cmcc = (root as NSString).appendingPathComponent("46000")
            self.nonPublic = (root as NSString).appendingPathComponent("NonPublicNetwork.bundle")
            for dir in [links, original, cmcc, nonPublic] {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                chmod(dir, 0o755)
            }
        }

        func path(_ name: String) -> String { (links as NSString).appendingPathComponent(name) }

        func backupNames(_ linkName: String) -> [String] {
            CarrierEngine.inspect(directoryPath: links, linkName: linkName).backups.map(\.name)
        }

        func cleanup() {
            chmod(links, 0o755)
            try? FileManager.default.removeItem(atPath: root)
        }
    }

    private func isSymlink(_ path: String, to expected: String) -> Bool {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = readlink(path, &buf, buf.count - 1)
        guard n > 0 else { return false }
        buf[n] = 0
        return String(cString: buf) == expected
    }

    func testInspectSwitchAndRestore() throws {
        let w = try Workspace("locked")
        defer { w.cleanup() }
        let link = w.path(CarrierPaths.carrier1)
        XCTAssertEqual(symlink(w.original, link), 0)

        let initial = CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1)
        XCTAssertTrue(initial.accessReady)
        XCTAssertEqual(initial.directoryMode, 0o755)
        XCTAssertFalse(initial.directoryLocked)
        XCTAssertEqual(initial.linkKind, .symbolicLink)
        XCTAssertEqual(initial.linkTarget, w.original)
        XCTAssertTrue(initial.linkTargetExists && initial.linkTargetIsDirectory)
        XCTAssertTrue(initial.backups.isEmpty)

        let backup = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let switched = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                                target: w.cmcc, backupName: backup, lockDirectory: true)
        XCTAssertTrue(switched.ok)
        XCTAssertNil(switched.error)
        XCTAssertTrue(switched.warnings.isEmpty)
        XCTAssertEqual(switched.previousTarget, w.original)
        XCTAssertEqual(switched.resultingTarget, w.cmcc)
        XCTAssertTrue(switched.lockedAfter)
        XCTAssertEqual(switched.directoryModeBefore, 0o755)
        XCTAssertEqual(switched.directoryModeAfter, 0o555)
        XCTAssertTrue(switched.status.directoryLocked)
        XCTAssertTrue(isSymlink(link, to: w.cmcc))
        XCTAssertTrue(isSymlink(w.path(backup), to: w.original))

        // Switching with lockDirectory=false from a locked dir restores 0555 and reports lockedAfter=true.
        let backup2 = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        let noLock = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                              target: w.nonPublic, backupName: backup2, lockDirectory: false)
        XCTAssertTrue(noLock.ok)
        XCTAssertEqual(noLock.directoryModeAfter, 0o555)
        XCTAssertTrue(noLock.lockedAfter)

        let restored = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                                   backupName: backup2, restoreDirectoryMode: 0o755)
        XCTAssertTrue(restored.ok)
        XCTAssertFalse(restored.lockedAfter)
        XCTAssertEqual(restored.directoryModeAfter, 0o755)
        XCTAssertTrue(isSymlink(link, to: w.cmcc))
        let saved = try XCTUnwrap(restored.savedCurrentAs)
        XCTAssertTrue(isSymlink(w.path(saved), to: w.nonPublic))
        XCTAssertFalse(FileManager.default.fileExists(atPath: w.path(backup2)))
    }

    func testValidationAndSafetyGuards() throws {
        let w = try Workspace("guards")
        defer { w.cleanup() }
        let link = w.path(CarrierPaths.carrier1)
        XCTAssertEqual(symlink(w.original, link), 0)

        chmod(w.links, 0o555)
        let missingPath = (w.root as NSString).appendingPathComponent("missing")
        let missing = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                               target: missingPath,
                                               backupName: "Carrier1Bundle.bundle.carrierswitch-x.bak", lockDirectory: true)
        XCTAssertFalse(missing.ok)
        XCTAssertEqual(missing.error, .targetMissing(missingPath))
        XCTAssertTrue(isSymlink(link, to: w.original))
        XCTAssertEqual(missing.status.directoryMode, 0o555)
        chmod(w.links, 0o755)

        let collision = "Carrier1Bundle.bundle.carrierswitch-collision.bak"
        try "sentinel".write(toFile: w.path(collision), atomically: false, encoding: .utf8)
        let collRes = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                               target: w.cmcc, backupName: collision, lockDirectory: false)
        XCTAssertFalse(collRes.ok)
        XCTAssertEqual(collRes.error, .backupExists(collision))
        XCTAssertEqual(try String(contentsOfFile: w.path(collision), encoding: .utf8), "sentinel")

        XCTAssertEqual(
            CarrierEngine.switchLink(directoryPath: w.links, linkName: "Operator9Bundle.bundle",
                                     target: w.cmcc, backupName: collision, lockDirectory: false).error,
            .invalidLinkName("Operator9Bundle.bundle")
        )
        XCTAssertEqual(
            CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                     target: w.cmcc, backupName: "bad/name", lockDirectory: false).error,
            .invalidBackupName("bad/name")
        )
        XCTAssertEqual(
            CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                     target: "relative/target", backupName: "Carrier1Bundle.bundle.cs.bak", lockDirectory: false).error,
            .invalidPath("relative/target")
        )
        XCTAssertEqual(
            CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                        backupName: "Carrier1Bundle.bundle.nope.bak", restoreDirectoryMode: 0o755).error,
            .backupNotFound("Carrier1Bundle.bundle.nope.bak")
        )

        let missingDir = CarrierEngine.inspect(directoryPath: (w.root as NSString).appendingPathComponent("none"),
                                               linkName: CarrierPaths.carrier1)
        XCTAssertFalse(missingDir.accessReady)
        XCTAssertFalse(missingDir.directoryExists)
        XCTAssertEqual(missingDir.accessError, .directoryMissing)

        unlink(link)
        try FileManager.default.createDirectory(atPath: link, withIntermediateDirectories: true)
        let sentinel = (link as NSString).appendingPathComponent("keep.txt")
        try "keep".write(toFile: sentinel, atomically: false, encoding: .utf8)
        XCTAssertEqual(CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1).linkKind, .directory)
        let nonLink = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                               target: w.cmcc, backupName: "Carrier1Bundle.bundle.carrierswitch-n.bak", lockDirectory: false)
        XCTAssertFalse(nonLink.ok)
        XCTAssertEqual(nonLink.error, .linkNotSymlink(CarrierPaths.carrier1))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel))
    }

    func testSlotIsolationAndLockToggle() throws {
        let w = try Workspace("slot2")
        defer { w.cleanup() }
        let link1 = w.path(CarrierPaths.carrier1)
        let link2 = w.path(CarrierPaths.carrier2)
        XCTAssertEqual(symlink(w.original, link1), 0)
        XCTAssertEqual(symlink(w.nonPublic, link2), 0)

        let b2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let sw2 = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier2,
                                           target: w.cmcc, backupName: b2, lockDirectory: true)
        XCTAssertTrue(sw2.ok && sw2.lockedAfter)
        XCTAssertTrue(isSymlink(link1, to: w.original))
        XCTAssertTrue(isSymlink(link2, to: w.cmcc))
        XCTAssertTrue(w.backupNames(CarrierPaths.carrier1).isEmpty)
        XCTAssertEqual(w.backupNames(CarrierPaths.carrier2), [b2])

        let lockNoop = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
        XCTAssertTrue(lockNoop.ok && lockNoop.lockedAfter)
        XCTAssertEqual(lockNoop.directoryModeAfter, 0o555)

        let unlock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: false, linkName: CarrierPaths.carrier1)
        XCTAssertTrue(unlock.ok && !unlock.lockedAfter)
        XCTAssertEqual(unlock.directoryModeAfter, 0o755)

        let relock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
        XCTAssertTrue(relock.ok && relock.lockedAfter)
        XCTAssertEqual(relock.directoryModeAfter, 0o555)
        XCTAssertTrue(isSymlink(link2, to: w.cmcc))

        let rest2 = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier2,
                                                backupName: b2, restoreDirectoryMode: 0o755)
        XCTAssertTrue(rest2.ok && !rest2.lockedAfter)
        XCTAssertTrue(isSymlink(link2, to: w.nonPublic))
        XCTAssertTrue(isSymlink(link1, to: w.original))
    }

    func testCandidateResolutionAndUnverifiableTarget() throws {
        let w = try Workspace("candidates")
        defer { w.cleanup() }
        let link1 = w.path(CarrierPaths.carrier1)
        XCTAssertEqual(symlink(w.original, link1), 0)
        let missing = (w.root as NSString).appendingPathComponent("not-installed.bundle")

        XCTAssertEqual(CarrierEngine.targetPath(fromCandidates: [missing, w.nonPublic]), w.nonPublic)
        XCTAssertNil(CarrierEngine.targetPath(fromCandidates: [missing]))

        let res = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                           targetCandidates: [missing, w.nonPublic],
                                           backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100000-111111.bak",
                                           lockDirectory: false)
        XCTAssertTrue(res.ok)
        XCTAssertEqual(res.resultingTarget, w.nonPublic)
        XCTAssertTrue(isSymlink(link1, to: w.nonPublic))

        let none = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                            targetCandidates: [missing],
                                            backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100001-222222.bak",
                                            lockDirectory: false)
        XCTAssertEqual(none.error, .targetMissing(missing))

        let protectedDir = (w.root as NSString).appendingPathComponent("protected")
        let hiddenTarget = (protectedDir as NSString).appendingPathComponent("46000")
        try FileManager.default.createDirectory(atPath: hiddenTarget, withIntermediateDirectories: true)
        chmod(protectedDir, 0)
        let unverified = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                                  targetCandidates: [hiddenTarget],
                                                  backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100002-333333.bak",
                                                  lockDirectory: false)
        chmod(protectedDir, 0o755)
        XCTAssertTrue(unverified.ok)
        XCTAssertTrue(isSymlink(link1, to: hiddenTarget))
        if case .unverifiedTarget = unverified.warnings.first {} else {
            XCTFail("Expected unverifiedTarget warning, got \(unverified.warnings)")
        }
    }

    func testAutomaticPruningAndManualBackup() throws {
        let w = try Workspace("prune")
        defer { w.cleanup() }
        let link1 = w.path(CarrierPaths.carrier1)
        XCTAssertEqual(symlink(w.original, link1), 0)
        XCTAssertEqual(symlink(w.original, w.path(CarrierPaths.carrier2)), 0)

        let first = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let second = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
        let third = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-CCCCCC.bak"
        let slot2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"
        let manual = "Carrier1Bundle.bundle.bak"
        let oldReplaced = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
        let regular = "Carrier1Bundle.bundle.carrierswitch-notalink.bak"
        XCTAssertEqual(symlink(w.nonPublic, w.path(manual)), 0)
        XCTAssertEqual(symlink(w.nonPublic, w.path(oldReplaced)), 0)
        try "keep".write(toFile: w.path(regular), atomically: false, encoding: .utf8)

        XCTAssertTrue(CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier2,
                                               target: w.cmcc, backupName: slot2, lockDirectory: false).ok)
        XCTAssertTrue(w.backupNames(CarrierPaths.carrier1).contains(oldReplaced))

        XCTAssertTrue(CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                               target: w.cmcc, backupName: first, lockDirectory: true).ok)
        XCTAssertEqual(Set(w.backupNames(CarrierPaths.carrier1)), [first, manual])

        XCTAssertTrue(CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                               target: w.nonPublic, backupName: second, lockDirectory: true).ok)
        XCTAssertEqual(Set(w.backupNames(CarrierPaths.carrier1)), [second, manual])

        XCTAssertFalse(CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                                target: (w.root as NSString).appendingPathComponent("missing"),
                                                backupName: third, lockDirectory: true).ok)
        XCTAssertEqual(Set(w.backupNames(CarrierPaths.carrier1)), [second, manual])

        let fromAuto = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                                   backupName: second, restoreDirectoryMode: 0o755)
        XCTAssertTrue(fromAuto.ok)
        XCTAssertTrue(isSymlink(link1, to: w.cmcc))
        let savedAuto = try XCTUnwrap(fromAuto.savedCurrentAs)
        XCTAssertEqual(Set(w.backupNames(CarrierPaths.carrier1)), [savedAuto, manual])

        let fromManual = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                                     backupName: manual, restoreDirectoryMode: 0o755)
        XCTAssertTrue(fromManual.ok)
        let savedManual = try XCTUnwrap(fromManual.savedCurrentAs)
        XCTAssertEqual(w.backupNames(CarrierPaths.carrier1), [savedManual])

        unlink(link1)
        XCTAssertEqual(symlink(w.cmcc, w.path(third)), 0)
        let fromMissing = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                                      backupName: third, restoreDirectoryMode: 0o755)
        XCTAssertTrue(fromMissing.ok)
        XCTAssertNil(fromMissing.savedCurrentAs)
        XCTAssertEqual(w.backupNames(CarrierPaths.carrier1), [savedManual])
        XCTAssertTrue(FileManager.default.fileExists(atPath: w.path(regular)))
        XCTAssertEqual(w.backupNames(CarrierPaths.carrier2), [slot2])
    }

    func testDeleteBackups() throws {
        let w = try Workspace("delete")
        defer { w.cleanup() }
        let link1 = w.path(CarrierPaths.carrier1)
        let oldSwitch = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
        let oldRestore = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
        let manual = "Carrier1Bundle.bundle.bak"
        let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-EEEEEE.bak"
        let slot2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"
        let regular = "Carrier1Bundle.bundle.carrierswitch-notalink.bak"
        XCTAssertEqual(symlink(w.cmcc, link1), 0)
        XCTAssertEqual(symlink(w.cmcc, w.path(CarrierPaths.carrier2)), 0)
        XCTAssertEqual(symlink(w.original, w.path(oldSwitch)), 0)
        XCTAssertEqual(symlink(w.nonPublic, w.path(oldRestore)), 0)
        XCTAssertEqual(symlink(w.original, w.path(manual)), 0)
        XCTAssertEqual(symlink(w.nonPublic, w.path(newest)), 0)
        XCTAssertEqual(symlink(w.original, w.path(slot2)), 0)
        try "keep".write(toFile: w.path(regular), atomically: false, encoding: .utf8)

        let items = CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1).backups
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items.filter(\.automatic).count, 3)

        let all: Set<String> = [oldSwitch, oldRestore, manual, newest]
        XCTAssertFalse(CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: []).ok)
        XCTAssertFalse(CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [oldSwitch, slot2]).ok)
        XCTAssertFalse(CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [oldSwitch, regular]).ok)
        XCTAssertFalse(CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [CarrierPaths.carrier1]).ok)
        XCTAssertFalse(CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: ["../46000"]).ok)
        XCTAssertEqual(Set(w.backupNames(CarrierPaths.carrier1)), all)

        let many = CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                               backupNames: [oldSwitch, oldRestore, oldSwitch])
        XCTAssertTrue(many.ok && many.warnings.isEmpty && !many.lockedAfter)
        XCTAssertEqual(Set(w.backupNames(CarrierPaths.carrier1)), [newest, manual])

        chmod(w.links, 0o555)
        let lockedDel = CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [manual])
        XCTAssertTrue(lockedDel.ok && lockedDel.lockedAfter)
        XCTAssertEqual(lockedDel.directoryModeAfter, 0o555)

        chmod(w.links, 0o755)
        unlink(link1)
        XCTAssertEqual(
            CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [newest]).error,
            .linkNotSymlink(CarrierPaths.carrier1)
        )
        try FileManager.default.createDirectory(atPath: link1, withIntermediateDirectories: true)
        XCTAssertEqual(
            CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [newest]).error,
            .linkNotSymlink(CarrierPaths.carrier1)
        )
        rmdir(link1)
        XCTAssertEqual(symlink(w.cmcc, link1), 0)
        XCTAssertTrue(CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [newest]).ok)
        XCTAssertTrue(w.backupNames(CarrierPaths.carrier1).isEmpty)
        XCTAssertTrue(isSymlink(link1, to: w.cmcc))
        XCTAssertTrue(FileManager.default.fileExists(atPath: w.original))
    }

    func testTelephonySmoke() {
        let detection = CSDetectActiveDataSlot()
        XCTAssertTrue((0...2).contains(detection.slot))
        XCTAssertFalse(detection.source.isEmpty)
    }
}
