import Darwin
import Foundation

private var failures = 0
private var checks = 0

private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
    checks += 1
    if !condition() {
        failures += 1
        fputs("FAIL \(#fileID):\(line) — \(message)\n", stderr)
    }
}

private struct TestWorkspace {
    let root: String
    let links: String
    let original: String
    let cmcc: String
    let nonPublic: String

    init(_ name: String) {
        let fm = FileManager.default
        let tmp = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("CarrierSwitchTests-\(name)-\(UUID().uuidString)")
        try! fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        self.root = realpath(tmp, &resolved).map { String(cString: $0) } ?? tmp
        self.links = (root as NSString).appendingPathComponent("BundleLinks")
        self.original = (root as NSString).appendingPathComponent("45412")
        self.cmcc = (root as NSString).appendingPathComponent("46000")
        self.nonPublic = (root as NSString).appendingPathComponent("NonPublicNetwork.bundle")
        for dir in [links, original, cmcc, nonPublic] {
            try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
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

private func testInspectSwitchAndRestore() {
    let w = TestWorkspace("locked")
    defer { w.cleanup() }
    let link = w.path(CarrierPaths.carrier1)
    check(symlink(w.original, link) == 0, "initial symlink created")

    let initial = CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1)
    check(initial.accessReady && initial.directoryMode == 0o755 && !initial.directoryLocked, "inspect: open 0755")
    check(initial.linkKind == .symbolicLink && initial.linkTarget == w.original, "inspect: target")
    check(initial.linkTargetExists && initial.linkTargetIsDirectory && initial.backups.isEmpty, "inspect: target dir & no backups")

    let backup = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
    let switched = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                            target: w.cmcc, backupName: backup, lockDirectory: true)
    check(switched.ok && switched.error == nil && switched.warnings.isEmpty, "switch: clean success")
    check(switched.previousTarget == w.original && switched.resultingTarget == w.cmcc, "switch: targets")
    check(switched.lockedAfter && switched.directoryModeBefore == 0o755 && switched.directoryModeAfter == 0o555, "switch: locked 0555")
    check(switched.status.directoryLocked && isSymlink(link, to: w.cmcc), "switch: live link updated")
    check(isSymlink(w.path(backup), to: w.original), "switch: backup keeps original")

    // Switching with lockDirectory=false from a locked dir restores 0555 and reports lockedAfter=true.
    let backup2 = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
    let noLock = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                          target: w.nonPublic, backupName: backup2, lockDirectory: false)
    check(noLock.ok && noLock.directoryModeAfter == 0o555 && noLock.lockedAfter, "switch no-lock from locked stays 0555")

    let restored = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                               backupName: backup2, restoreDirectoryMode: 0o755)
    check(restored.ok && !restored.lockedAfter && restored.directoryModeAfter == 0o755, "restore: unlocked 0755")
    check(isSymlink(link, to: w.cmcc), "restore: live link restored")
    check(restored.savedCurrentAs.map { isSymlink(w.path($0), to: w.nonPublic) } == true, "restore: displaced link preserved")
    check(!FileManager.default.fileExists(atPath: w.path(backup2)), "restore: backup consumed")
}

private func testValidationAndSafetyGuards() {
    let w = TestWorkspace("guards")
    defer { w.cleanup() }
    let link = w.path(CarrierPaths.carrier1)
    _ = symlink(w.original, link)

    chmod(w.links, 0o555)
    let missing = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                           target: (w.root as NSString).appendingPathComponent("missing"),
                                           backupName: "Carrier1Bundle.bundle.carrierswitch-x.bak", lockDirectory: true)
    if case .targetMissing = missing.error { check(true, "missing target rejected") } else { check(false, "missing target rejected") }
    check(isSymlink(link, to: w.original) && missing.status.directoryMode == 0o555, "missing target leaves state untouched")
    chmod(w.links, 0o755)

    let collision = "Carrier1Bundle.bundle.carrierswitch-collision.bak"
    try! "sentinel".write(toFile: w.path(collision), atomically: false, encoding: .utf8)
    let collRes = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                           target: w.cmcc, backupName: collision, lockDirectory: false)
    check(!collRes.ok && collRes.error == .backupExists(collision), "collision rejected")
    check((try? String(contentsOfFile: w.path(collision), encoding: .utf8)) == "sentinel", "collision sentinel preserved")

    check(CarrierEngine.switchLink(directoryPath: w.links, linkName: "Operator9Bundle.bundle",
                                   target: w.cmcc, backupName: collision, lockDirectory: false).error == .invalidLinkName("Operator9Bundle.bundle"),
          "bad link rejected")
    check(CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                   target: w.cmcc, backupName: "bad/name", lockDirectory: false).error == .invalidBackupName("bad/name"),
          "bad backup name rejected")
    check(CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                   target: "relative/target", backupName: "Carrier1Bundle.bundle.cs.bak", lockDirectory: false).error == .invalidPath("relative/target"),
          "relative target rejected")
    check(CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                      backupName: "Carrier1Bundle.bundle.nope.bak", restoreDirectoryMode: 0o755).error == .backupNotFound("Carrier1Bundle.bundle.nope.bak"),
          "unknown backup rejected")
    let missingDir = CarrierEngine.inspect(directoryPath: (w.root as NSString).appendingPathComponent("none"), linkName: CarrierPaths.carrier1)
    check(!missingDir.accessReady && !missingDir.directoryExists && missingDir.accessError == .directoryMissing, "missing directory reported")

    unlink(link)
    try! FileManager.default.createDirectory(atPath: link, withIntermediateDirectories: true)
    let sentinel = (link as NSString).appendingPathComponent("keep.txt")
    try! "keep".write(toFile: sentinel, atomically: false, encoding: .utf8)
    check(CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1).linkKind == .directory, "dir detected")
    let nonLink = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                           target: w.cmcc, backupName: "Carrier1Bundle.bundle.carrierswitch-n.bak", lockDirectory: false)
    check(!nonLink.ok && nonLink.error == .linkNotSymlink(CarrierPaths.carrier1), "non-symlink rejected")
    check(FileManager.default.fileExists(atPath: sentinel), "folder contents preserved")
}

private func testSlotIsolationAndLockToggle() {
    let w = TestWorkspace("slot2")
    defer { w.cleanup() }
    let link1 = w.path(CarrierPaths.carrier1)
    let link2 = w.path(CarrierPaths.carrier2)
    _ = symlink(w.original, link1)
    _ = symlink(w.nonPublic, link2)

    let b2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
    let sw2 = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier2,
                                       target: w.cmcc, backupName: b2, lockDirectory: true)
    check(sw2.ok && sw2.lockedAfter && isSymlink(link1, to: w.original) && isSymlink(link2, to: w.cmcc), "slot2 switch isolates slot1")
    check(w.backupNames(CarrierPaths.carrier1).isEmpty && w.backupNames(CarrierPaths.carrier2) == [b2], "backups scoped per slot")

    let lockNoop = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
    check(lockNoop.ok && lockNoop.lockedAfter && lockNoop.directoryModeAfter == 0o555, "lock no-op")
    let unlock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: false, linkName: CarrierPaths.carrier1)
    check(unlock.ok && !unlock.lockedAfter && unlock.directoryModeAfter == 0o755, "manual unlock")
    let relock = CarrierEngine.setBundleLinksLocked(directoryPath: w.links, locked: true, linkName: CarrierPaths.carrier1)
    check(relock.ok && relock.lockedAfter && relock.directoryModeAfter == 0o555, "manual relock")
    check(isSymlink(link2, to: w.cmcc), "lock toggle preserves symlinks")

    let rest2 = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier2, backupName: b2, restoreDirectoryMode: 0o755)
    check(rest2.ok && !rest2.lockedAfter && isSymlink(link2, to: w.nonPublic) && isSymlink(link1, to: w.original), "slot2 restore isolates slot1")
}

private func testCandidateResolutionAndUnverifiableTarget() {
    let w = TestWorkspace("candidates")
    defer { w.cleanup() }
    let link1 = w.path(CarrierPaths.carrier1)
    _ = symlink(w.original, link1)
    let missing = (w.root as NSString).appendingPathComponent("not-installed.bundle")

    check(CarrierEngine.targetPath(fromCandidates: [missing, w.nonPublic]) == w.nonPublic, "first existing candidate wins")
    check(CarrierEngine.targetPath(fromCandidates: [missing]) == nil, "nil when none exists")

    let res = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                       targetCandidates: [missing, w.nonPublic],
                                       backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100000-111111.bak", lockDirectory: false)
    check(res.ok && res.resultingTarget == w.nonPublic && isSymlink(link1, to: w.nonPublic), "switch resolves candidate")
    let none = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                        targetCandidates: [missing],
                                        backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100001-222222.bak", lockDirectory: false)
    if case .targetMissing = none.error { check(true, "no candidate fails cleanly") } else { check(false, "no candidate fails cleanly") }

    let protectedDir = (w.root as NSString).appendingPathComponent("protected")
    let hiddenTarget = (protectedDir as NSString).appendingPathComponent("46000")
    try! FileManager.default.createDirectory(atPath: hiddenTarget, withIntermediateDirectories: true)
    chmod(protectedDir, 0)
    let unverified = CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                              targetCandidates: [hiddenTarget],
                                              backupName: "Carrier1Bundle.bundle.carrierswitch-20261219-100002-333333.bak", lockDirectory: false)
    chmod(protectedDir, 0o755)
    check(unverified.ok && isSymlink(link1, to: hiddenTarget), "unverifiable target switches")
    if case .unverifiedTarget = unverified.warnings.first { check(true, "unverifiable target warning") } else { check(false, "unverifiable target warning") }
}

private func testAutomaticPruningAndManualBackup() {
    let w = TestWorkspace("prune")
    defer { w.cleanup() }
    let link1 = w.path(CarrierPaths.carrier1)
    _ = symlink(w.original, link1)
    _ = symlink(w.original, w.path(CarrierPaths.carrier2))

    let first = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
    let second = "Carrier1Bundle.bundle.carrierswitch-20261219-110000-BBBBBB.bak"
    let third = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-CCCCCC.bak"
    let slot2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"
    let manual = "Carrier1Bundle.bundle.bak"
    let oldReplaced = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
    let regular = "Carrier1Bundle.bundle.carrierswitch-notalink.bak"
    _ = symlink(w.nonPublic, w.path(manual))
    _ = symlink(w.nonPublic, w.path(oldReplaced))
    try! "keep".write(toFile: w.path(regular), atomically: false, encoding: .utf8)

    check(CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier2, target: w.cmcc, backupName: slot2, lockDirectory: false).ok, "slot2 switch")
    check(w.backupNames(CarrierPaths.carrier1).contains(oldReplaced), "slot2 switch leaves slot1 backups")

    check(CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1, target: w.cmcc, backupName: first, lockDirectory: true).ok, "first switch")
    check(Set(w.backupNames(CarrierPaths.carrier1)) == [first, manual], "old replaced pruned, manual kept")

    check(CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1, target: w.nonPublic, backupName: second, lockDirectory: true).ok, "second switch from locked dir")
    check(Set(w.backupNames(CarrierPaths.carrier1)) == [second, manual], "only newest automatic backup remains")

    check(!CarrierEngine.switchLink(directoryPath: w.links, linkName: CarrierPaths.carrier1,
                                    target: (w.root as NSString).appendingPathComponent("missing"),
                                    backupName: third, lockDirectory: true).ok, "failed switch rejected")
    check(Set(w.backupNames(CarrierPaths.carrier1)) == [second, manual], "failed switch leaves backups intact")

    let fromAuto = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupName: second, restoreDirectoryMode: 0o755)
    check(fromAuto.ok && isSymlink(link1, to: w.cmcc) && fromAuto.savedCurrentAs != nil, "restore from automatic backup works")
    check(Set(w.backupNames(CarrierPaths.carrier1)) == [fromAuto.savedCurrentAs!, manual], "restore from automatic leaves one automatic + manual")

    let fromManual = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupName: manual, restoreDirectoryMode: 0o755)
    check(fromManual.ok && w.backupNames(CarrierPaths.carrier1) == [fromManual.savedCurrentAs!], "restore from manual leaves single automatic backup")

    unlink(link1)
    _ = symlink(w.cmcc, w.path(third))
    let fromMissing = CarrierEngine.restoreBackup(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupName: third, restoreDirectoryMode: 0o755)
    check(fromMissing.ok && fromMissing.savedCurrentAs == nil, "restore into missing link")
    check(w.backupNames(CarrierPaths.carrier1) == [fromManual.savedCurrentAs!], "existing backup survives restore into missing link")

    check(FileManager.default.fileExists(atPath: w.path(regular)), "regular file untouched")
    check(w.backupNames(CarrierPaths.carrier2) == [slot2], "slot2 untouched")
}

private func testDeleteBackups() {
    let w = TestWorkspace("delete")
    defer { w.cleanup() }
    let link1 = w.path(CarrierPaths.carrier1)
    let oldSwitch = "Carrier1Bundle.bundle.carrierswitch-20261219-100000-AAAAAA.bak"
    let oldRestore = "Carrier1Bundle.bundle.carrierswitch.replaced-1700000000"
    let manual = "Carrier1Bundle.bundle.bak"
    let newest = "Carrier1Bundle.bundle.carrierswitch-20261219-120000-EEEEEE.bak"
    let slot2 = "Carrier2Bundle.bundle.carrierswitch-20261219-100000-DDDDDD.bak"
    let regular = "Carrier1Bundle.bundle.carrierswitch-notalink.bak"
    _ = symlink(w.cmcc, link1)
    _ = symlink(w.cmcc, w.path(CarrierPaths.carrier2))
    _ = symlink(w.original, w.path(oldSwitch))
    _ = symlink(w.nonPublic, w.path(oldRestore))
    _ = symlink(w.original, w.path(manual))
    _ = symlink(w.nonPublic, w.path(newest))
    _ = symlink(w.original, w.path(slot2))
    try! "keep".write(toFile: w.path(regular), atomically: false, encoding: .utf8)

    let items = CarrierEngine.inspect(directoryPath: w.links, linkName: CarrierPaths.carrier1).backups
    check(items.count == 4, "delete: lists 4 backups")
    for item in items { check(item.automatic == (item.name != manual), "delete: automatic flag") }

    let all: Set<String> = [oldSwitch, oldRestore, manual, newest]
    check(!CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: []).ok, "empty rejected")
    check(!CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [oldSwitch, slot2]).ok, "cross-slot rejected")
    check(!CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [oldSwitch, regular]).ok, "non-symlink rejected")
    check(!CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [CarrierPaths.carrier1]).ok, "live link rejected")
    check(!CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: ["../46000"]).ok, "traversal rejected")
    check(Set(w.backupNames(CarrierPaths.carrier1)) == all, "rejected calls remove nothing")

    let many = CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [oldSwitch, oldRestore, oldSwitch])
    check(many.ok && many.warnings.isEmpty && !many.lockedAfter, "batch delete succeeds")
    check(Set(w.backupNames(CarrierPaths.carrier1)) == [newest, manual], "only selected deleted")

    chmod(w.links, 0o555)
    let lockedDel = CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [manual])
    check(lockedDel.ok && lockedDel.lockedAfter && lockedDel.directoryModeAfter == 0o555, "delete from locked dir relocks")

    chmod(w.links, 0o755)
    unlink(link1)
    check(CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [newest]).error == .linkNotSymlink(CarrierPaths.carrier1),
          "refused if live link missing")
    try! FileManager.default.createDirectory(atPath: link1, withIntermediateDirectories: true)
    check(CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [newest]).error == .linkNotSymlink(CarrierPaths.carrier1),
          "refused if live link is dir")
    rmdir(link1)
    _ = symlink(w.cmcc, link1)
    check(CarrierEngine.deleteBackups(directoryPath: w.links, linkName: CarrierPaths.carrier1, backupNames: [newest]).ok && w.backupNames(CarrierPaths.carrier1).isEmpty,
          "last backup removable when live link valid")
    check(isSymlink(link1, to: w.cmcc) && FileManager.default.fileExists(atPath: w.original), "live link and bundle target untouched")
}

private func testTelephonySmoke() {
    let detection = CSDetectActiveDataSlot()
    check(detection.slot >= 0 && detection.slot <= 2, "telephony detection returns valid slot")
    check(!detection.source.isEmpty, "telephony detection reports source")
}

@main
enum CarrierEngineTests {
    static func main() {
        testInspectSwitchAndRestore()
        testValidationAndSafetyGuards()
        testSlotIsolationAndLockToggle()
        testCandidateResolutionAndUnverifiableTarget()
        testAutomaticPruningAndManualBackup()
        testDeleteBackups()
        testTelephonySmoke()
        if failures > 0 {
            fputs("\n\(failures) of \(checks) checks failed\n", stderr)
            exit(1)
        }
        print("PASS: \(checks) checks")
    }
}
