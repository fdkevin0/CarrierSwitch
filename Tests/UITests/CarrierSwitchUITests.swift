import XCTest

@MainActor
final class CarrierSwitchUITests: XCTestCase {
    private enum Timeout {
        static let launch: TimeInterval = 10
        static let transition: TimeInterval = 5
    }

    private var testRoot: String?

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        if let root = testRoot {
            let links = (root as NSString).appendingPathComponent("BundleLinks")
            chmod(links, 0o755)
            try? FileManager.default.removeItem(atPath: root)
            testRoot = nil
        }
    }

    private func launchApp(
        scenario: UITestLaunch.Scenario = .ready,
        dataSlot: Int = 1,
        locked: Bool = false,
        backups: UITestLaunch.BackupsPreset = .none
    ) -> XCUIApplication {
        let root = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("CarrierSwitchUITestRunner-\(UUID().uuidString)")
        testRoot = root

        let app = XCUIApplication()
        app.launchEnvironment[UITestLaunch.scenarioKey] = scenario.rawValue
        app.launchEnvironment[UITestLaunch.rootPathKey] = root
        app.launchEnvironment[UITestLaunch.dataSlotKey] = "\(dataSlot)"
        app.launchEnvironment[UITestLaunch.lockedKey] = locked ? "1" : "0"
        app.launchEnvironment[UITestLaunch.backupsKey] = backups.rawValue
        app.launch()
        return app
    }

    private func waitUntil(
        _ predicateFormat: String,
        for element: Any,
        timeout: TimeInterval = Timeout.transition
    ) {
        let exp = expectation(for: NSPredicate(format: predicateFormat), evaluatedWith: element)
        wait(for: [exp], timeout: timeout)
    }

    func testSwitchAndRestoreFlow() {
        let app = launchApp()

        let cmhkRow = app.buttons[AccessibilityID.targetRow("cmhk")]
        XCTAssertTrue(cmhkRow.waitForExistence(timeout: Timeout.launch))
        waitUntil("value == 'active'", for: cmhkRow)

        let cmccRow = app.buttons[AccessibilityID.targetRow("cmcc")]
        XCTAssertTrue(cmccRow.exists)
        cmccRow.tap()

        let switchAlert = app.alerts.firstMatch
        XCTAssertTrue(switchAlert.waitForExistence(timeout: Timeout.transition))
        switchAlert.buttons.element(boundBy: 1).tap()

        let summaryDone = app.buttons[AccessibilityID.summaryDoneButton]
        XCTAssertTrue(summaryDone.waitForExistence(timeout: Timeout.transition))
        summaryDone.tap()

        waitUntil("value == 'active'", for: cmccRow)

        let backupsLink = app.buttons[AccessibilityID.allBackupsLink]
        XCTAssertTrue(backupsLink.waitForExistence(timeout: Timeout.transition))
        backupsLink.tap()

        let backupRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "backup-row-")).firstMatch
        XCTAssertTrue(backupRow.waitForExistence(timeout: Timeout.transition))
        backupRow.tap()

        let restoreAlert = app.alerts.firstMatch
        XCTAssertTrue(restoreAlert.waitForExistence(timeout: Timeout.transition))
        restoreAlert.buttons.element(boundBy: 1).tap()

        XCTAssertTrue(summaryDone.waitForExistence(timeout: Timeout.transition))
        summaryDone.tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()
        waitUntil("value == 'active'", for: cmhkRow)
    }

    func testAutoDetectedDataSlotAndUseDataSimShortcut() {
        let app = launchApp(dataSlot: 2)

        let slotPicker = app.segmentedControls[AccessibilityID.slotPicker]
        XCTAssertTrue(slotPicker.waitForExistence(timeout: Timeout.launch))

        let ctmRow = app.buttons[AccessibilityID.targetRow("ctm")]
        waitUntil("value == 'active'", for: ctmRow)

        slotPicker.buttons.element(boundBy: 0).tap()
        let cmhkRow = app.buttons[AccessibilityID.targetRow("cmhk")]
        waitUntil("value == 'active'", for: cmhkRow)

        let useDataButton = app.buttons[AccessibilityID.useDataSlotButton]
        XCTAssertTrue(useDataButton.waitForExistence(timeout: Timeout.transition))
        useDataButton.tap()

        waitUntil("value == 'active'", for: ctmRow)
    }

    func testDirectoryLockToggleAndSwitchWhileLocked() {
        let app = launchApp(locked: true)

        let modeLabel = app.staticTexts[AccessibilityID.directoryModeLabel]
        XCTAssertTrue(modeLabel.waitForExistence(timeout: Timeout.launch))
        waitUntil("label == '0555'", for: modeLabel)

        let nonPublicRow = app.buttons[AccessibilityID.targetRow("nonPublic")]
        XCTAssertTrue(nonPublicRow.waitForExistence(timeout: Timeout.transition))
        nonPublicRow.tap()

        let switchAlert = app.alerts.firstMatch
        XCTAssertTrue(switchAlert.waitForExistence(timeout: Timeout.transition))
        switchAlert.buttons.element(boundBy: 1).tap()

        let summaryDone = app.buttons[AccessibilityID.summaryDoneButton]
        XCTAssertTrue(summaryDone.waitForExistence(timeout: Timeout.transition))
        summaryDone.tap()

        waitUntil("value == 'active'", for: nonPublicRow)
        waitUntil("label == '0555'", for: modeLabel)

        let lockToggle = app.switches[AccessibilityID.lockDirectoryToggle]
        XCTAssertTrue(lockToggle.waitForExistence(timeout: Timeout.transition))
        lockToggle.switches.firstMatch.tap()
        waitUntil("label == '0755'", for: modeLabel)
    }

    func testBackupManagementPruneOldAndDeleteManual() {
        let app = launchApp(backups: .withOldAndManual)

        let backupsLink = app.buttons[AccessibilityID.allBackupsLink]
        XCTAssertTrue(backupsLink.waitForExistence(timeout: Timeout.launch))
        backupsLink.tap()

        let backupQuery = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "backup-row-"))
        XCTAssertTrue(backupQuery.firstMatch.waitForExistence(timeout: Timeout.transition))
        XCTAssertEqual(backupQuery.count, 3)

        let deleteOldButton = app.buttons[AccessibilityID.deleteOldBackupsButton]
        XCTAssertTrue(deleteOldButton.waitForExistence(timeout: Timeout.transition))
        deleteOldButton.tap()

        let pruneAlert = app.alerts.firstMatch
        XCTAssertTrue(pruneAlert.waitForExistence(timeout: Timeout.transition))
        pruneAlert.buttons.element(boundBy: 1).tap()

        waitUntil("count == 2", for: backupQuery)

        let manualRow = app.buttons[AccessibilityID.backupRow("Carrier1Bundle.bundle.bak")]
        XCTAssertTrue(manualRow.exists)
        manualRow.swipeLeft()

        let swipeDelete = app.buttons[AccessibilityID.swipeDeleteButton]
        XCTAssertTrue(swipeDelete.waitForExistence(timeout: Timeout.transition))
        swipeDelete.tap()

        let deleteAlert = app.alerts.firstMatch
        XCTAssertTrue(deleteAlert.waitForExistence(timeout: Timeout.transition))
        deleteAlert.buttons.element(boundBy: 1).tap()

        waitUntil("count == 1", for: backupQuery)
    }

    func testNeedsAccessShowsContentUnavailableAndNavigatesToDiagnostics() {
        let app = launchApp(scenario: .needsAccess)

        let chooseFolder = app.buttons[AccessibilityID.chooseFolderButton]
        XCTAssertTrue(chooseFolder.waitForExistence(timeout: Timeout.launch))
        XCTAssertTrue(app.buttons[AccessibilityID.retryAccessButton].exists)
        XCTAssertFalse(app.buttons[AccessibilityID.targetRow("nonPublic")].exists)

        let diagButton = app.buttons[AccessibilityID.diagnosticsButton]
        XCTAssertTrue(diagButton.exists)
        diagButton.tap()

        let shareButton = app.buttons[AccessibilityID.shareDiagnosticsButton]
        XCTAssertTrue(shareButton.waitForExistence(timeout: Timeout.transition))
        waitUntil("isEnabled == true", for: shareButton)

        app.swipeUp()
        let resetCacheButton = app.buttons[AccessibilityID.resetAccessCacheButton]
        XCTAssertTrue(resetCacheButton.waitForExistence(timeout: Timeout.transition))
        resetCacheButton.tap()
        waitUntil("isEnabled == true", for: shareButton)
    }
}
