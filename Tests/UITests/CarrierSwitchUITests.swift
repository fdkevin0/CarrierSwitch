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

    private func confirmAlert(_ app: XCUIApplication) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons.element(boundBy: 1).tap()
    }

    private func dismissSummary(_ app: XCUIApplication) {
        let done = app.buttons[AccessibilityID.summaryDoneButton]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
    }

    func testAutoDetectedSlotAndUseDataSimShortcut() {
        let app = launchApp(dataSlot: 2, locked: true, withBackups: true)

        let slotPicker = app.segmentedControls[AccessibilityID.slotPicker]
        XCTAssertTrue(slotPicker.waitForExistence(timeout: 10))

        let ctmRow = app.buttons[AccessibilityID.targetRow("ctm")]
        let cmccRow = app.buttons[AccessibilityID.targetRow("cmcc")]
        let modeLabel = app.staticTexts[AccessibilityID.directoryModeLabel]

        waitUntil("value == 'active'", for: ctmRow)
        waitUntil("label == '0555'", for: modeLabel)

        slotPicker.buttons.element(boundBy: 0).tap()
        waitUntil("value == 'active'", for: cmccRow)

        let useData = app.buttons[AccessibilityID.useDataSlotButton]
        XCTAssertTrue(useData.waitForExistence(timeout: 5))
        useData.tap()
        waitUntil("value == 'active'", for: ctmRow)
    }

    func testBackupCleanupSwipeDeleteAndRestore() {
        let app = launchApp(dataSlot: 1, locked: true, withBackups: true)

        let cmccRow = app.buttons[AccessibilityID.targetRow("cmcc")]
        let cmhkRow = app.buttons[AccessibilityID.targetRow("cmhk")]
        let modeLabel = app.staticTexts[AccessibilityID.directoryModeLabel]
        XCTAssertTrue(cmccRow.waitForExistence(timeout: 10))
        waitUntil("value == 'active'", for: cmccRow)

        app.buttons[AccessibilityID.allBackupsLink].tap()

        let backupRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "backup-row-"))
        XCTAssertTrue(backupRows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(backupRows.count, 3)

        app.buttons[AccessibilityID.deleteOldBackupsButton].tap()
        confirmAlert(app)
        waitUntil("count == 2", for: backupRows)

        let manualRow = app.buttons[AccessibilityID.backupRow("Carrier1Bundle.bundle.bak")]
        manualRow.swipeLeft()
        let swipeDelete = app.buttons[AccessibilityID.swipeDeleteButton]
        XCTAssertTrue(swipeDelete.waitForExistence(timeout: 5))
        swipeDelete.tap()
        confirmAlert(app)
        waitUntil("count == 1", for: backupRows)

        backupRows.firstMatch.tap()
        confirmAlert(app)
        dismissSummary(app)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        waitUntil("value == 'active'", for: cmhkRow)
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
        confirmAlert(app)
        dismissSummary(app)
        waitUntil("value == 'active'", for: nonPublicRow)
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
        app.buttons[AccessibilityID.resetAccessCacheButton].tap()
        waitUntil("isEnabled == true", for: shareButton)
    }
}
