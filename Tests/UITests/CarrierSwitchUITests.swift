import XCTest

@MainActor
final class CarrierSwitchUITests: XCTestCase {
    private var testRoot: String?

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        if let root = testRoot {
            chmod((root as NSString).appendingPathComponent("BundleLinks"), 0o755)
            try? FileManager.default.removeItem(atPath: root)
            testRoot = nil
        }
    }

    private func launchApp(
        scenario: UITestLaunch.Scenario = .ready,
        dataSlot: Int = 1,
        locked: Bool = false,
        withBackups: Bool = false
    ) -> XCUIApplication {
        let root = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("CarrierSwitchUITestRunner-\(UUID().uuidString)")
        testRoot = root

        let app = XCUIApplication()
        app.launchEnvironment[UITestLaunch.scenarioKey] = scenario.rawValue
        app.launchEnvironment[UITestLaunch.rootPathKey] = root
        app.launchEnvironment[UITestLaunch.dataSlotKey] = "\(dataSlot)"
        app.launchEnvironment[UITestLaunch.lockedKey] = locked ? "1" : "0"
        app.launchEnvironment[UITestLaunch.backupsKey] = withBackups ? "1" : "0"
        app.launch()
        return app
    }

    private func waitUntil(_ predicate: String, for element: Any, timeout: TimeInterval = 5) {
        wait(for: [expectation(for: NSPredicate(format: predicate), evaluatedWith: element)], timeout: timeout)
    }

    private func confirmAlert(_ app: XCUIApplication, action label: String) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let button = alert.buttons[label]
        XCTAssertTrue(button.waitForExistence(timeout: 2))
        button.tap()
    }

    private func confirmDialog(_ app: XCUIApplication, action label: String) {
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        let button = sheet.buttons[label]
        XCTAssertTrue(button.waitForExistence(timeout: 2))
        button.tap()
    }

    private func dismissSummary(_ app: XCUIApplication) {
        let done = app.buttons[AccessibilityID.summaryDoneButton]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        waitUntil("exists == false", for: done)
    }

    func testAutoDetectedSlotAndUseDataSimShortcut() {
        let app = launchApp(dataSlot: 2, locked: true, withBackups: true)

        let slotPicker = app.segmentedControls[AccessibilityID.slotPicker]
        XCTAssertTrue(slotPicker.waitForExistence(timeout: 10))

        let ctmRow = app.buttons[AccessibilityID.targetRow("ctm")]
        let cmccRow = app.buttons[AccessibilityID.targetRow("cmcc")]
        let modeLabel = app.staticTexts[AccessibilityID.directoryModeLabel]

        waitUntil("selected == true", for: ctmRow)
        waitUntil("label == '0555'", for: modeLabel)

        slotPicker.buttons["SIM 1"].tap()
        waitUntil("selected == true", for: cmccRow)

        let useData = app.buttons[AccessibilityID.useDataSlotButton]
        XCTAssertTrue(useData.waitForExistence(timeout: 5))
        useData.tap()
        waitUntil("selected == true", for: ctmRow)
    }

    func testBackupCleanupSwipeDeleteAndRestore() {
        let app = launchApp(dataSlot: 1, locked: true, withBackups: true)

        let cmccRow = app.buttons[AccessibilityID.targetRow("cmcc")]
        let cmhkRow = app.buttons[AccessibilityID.targetRow("cmhk")]
        let modeLabel = app.staticTexts[AccessibilityID.directoryModeLabel]
        XCTAssertTrue(cmccRow.waitForExistence(timeout: 10))
        waitUntil("selected == true", for: cmccRow)

        app.swipeUp()
        let allBackups = app.buttons[AccessibilityID.allBackupsLink]
        XCTAssertTrue(allBackups.waitForExistence(timeout: 5))
        allBackups.tap()

        let backupRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "backup-row-"))
        XCTAssertTrue(backupRows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(backupRows.count, 3)

        app.buttons[AccessibilityID.deleteOldBackupsButton].tap()
        confirmDialog(app, action: "Delete")
        waitUntil("count == 2", for: backupRows)

        let manualRow = app.buttons[AccessibilityID.backupRow("Carrier1Bundle.bundle.bak")]
        manualRow.swipeLeft()
        let swipeDelete = app.buttons[AccessibilityID.swipeDeleteButton]
        XCTAssertTrue(swipeDelete.waitForExistence(timeout: 5))
        swipeDelete.tap()
        confirmDialog(app, action: "Delete")
        waitUntil("count == 1", for: backupRows)

        backupRows.firstMatch.tap()
        confirmDialog(app, action: "Restore")
        dismissSummary(app)

        let backButton = app.navigationBars["All Backups"]
            .descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'BackButton' OR label IN {'Back', 'CarrierSwitch'}"))
            .firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.tap()
        app.swipeDown()
        waitUntil("selected == true", for: cmhkRow)
        waitUntil("label == '0755'", for: modeLabel)
    }

    func testDirectoryLockToggleAndSwitchWhileLocked() {
        let app = launchApp(dataSlot: 1, locked: false, withBackups: false)

        let modeLabel = app.staticTexts[AccessibilityID.directoryModeLabel]
        XCTAssertTrue(modeLabel.waitForExistence(timeout: 10))
        waitUntil("label == '0755'", for: modeLabel)

        let lockSwitch = app.switches[AccessibilityID.lockDirectoryToggle].switches.firstMatch
        lockSwitch.tap()
        waitUntil("label == '0555'", for: modeLabel)

        let nonPublicRow = app.buttons[AccessibilityID.targetRow("nonPublic")]
        nonPublicRow.tap()
        confirmAlert(app, action: "Switch")
        dismissSummary(app)
        waitUntil("selected == true", for: nonPublicRow)
        waitUntil("label == '0555'", for: modeLabel)

        lockSwitch.tap()
        waitUntil("label == '0755'", for: modeLabel)
    }

    func testNeedsAccessAndDiagnosticsFlow() {
        let app = launchApp(scenario: .needsAccess)

        XCTAssertTrue(app.buttons[AccessibilityID.chooseFolderButton].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons[AccessibilityID.retryAccessButton].exists)
        XCTAssertFalse(app.buttons[AccessibilityID.targetRow("nonPublic")].exists)

        app.buttons[AccessibilityID.diagnosticsButton].tap()
        let shareButton = app.buttons[AccessibilityID.shareDiagnosticsButton]
        XCTAssertTrue(shareButton.waitForExistence(timeout: 5))
        waitUntil("isEnabled == true", for: shareButton)

        app.swipeUp()
        let resetButton = app.buttons[AccessibilityID.resetAccessCacheButton]
        XCTAssertTrue(resetButton.waitForExistence(timeout: 5))
        resetButton.tap()

        waitUntil("isEnabled == true", for: resetButton)
        waitUntil("isEnabled == true", for: shareButton)
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }
}
