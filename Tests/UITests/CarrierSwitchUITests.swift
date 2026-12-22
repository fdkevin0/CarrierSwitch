import XCTest

final class CarrierSwitchUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ args: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + args
        app.launch()
        return app
    }

    func testSwitchAndRestoreFlow() {
        let app = launch("--test-ready")

        let cmcc = app.buttons["China Mobile, 46000 · Mainland China"]
        XCTAssertTrue(cmcc.waitForExistence(timeout: 8))
        cmcc.tap()

        let switchButton = app.buttons["switch-button"]
        XCTAssertTrue(switchButton.isEnabled)
        switchButton.tap()

        let confirmAlert = app.alerts["Switch Carrier Bundle?"]
        XCTAssertTrue(confirmAlert.waitForExistence(timeout: 3))
        confirmAlert.buttons["Switch"].tap()

        XCTAssertTrue(app.staticTexts["Switched"].waitForExistence(timeout: 6))
        app.buttons["Done"].tap()

        XCTAssertFalse(switchButton.isEnabled)

        app.swipeUp()
        let backupsLink = app.buttons["all-backups-link"]
        XCTAssertTrue(backupsLink.waitForExistence(timeout: 4))
        backupsLink.tap()

        XCTAssertTrue(app.navigationBars["All Backups"].waitForExistence(timeout: 4))
        let restoreButton = app.buttons["restore-backup-button"]
        XCTAssertTrue(restoreButton.waitForExistence(timeout: 3))
        restoreButton.tap()

        let restoreAlert = app.alerts["Restore Backup?"]
        XCTAssertTrue(restoreAlert.waitForExistence(timeout: 3))
        restoreAlert.buttons["Restore"].tap()

        XCTAssertTrue(app.staticTexts["Restored"].waitForExistence(timeout: 6))
        app.buttons["Done"].tap()
    }

    func testSlotPickerAndDirectoryLockToggle() {
        let app = launch("--test-ready")

        let slotPicker = app.segmentedControls["slot-picker"]
        XCTAssertTrue(slotPicker.waitForExistence(timeout: 8))
        slotPicker.buttons["SIM 2"].tap()
        let symlinkRow = app.staticTexts["symlink-row"]
        let slotChanged = expectation(for: NSPredicate(format: "label CONTAINS 'Carrier2Bundle.bundle'"), evaluatedWith: symlinkRow)
        wait(for: [slotChanged], timeout: 4)

        let switchButton = app.buttons["switch-button"]
        XCTAssertTrue(switchButton.isEnabled)

        app.swipeUp()
        let writableToggle = app.switches["bundlelinks-writable-toggle"]
        XCTAssertTrue(writableToggle.waitForExistence(timeout: 4))
        writableToggle.switches.firstMatch.tap()

        let disabledExpectation = expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: switchButton)
        wait(for: [disabledExpectation], timeout: 4)
    }

    func testNeedsAccessAndDiagnosticsNavigation() {
        let app = launch("--test-needs-access")

        XCTAssertTrue(app.buttons["Choose Folder…"].waitForExistence(timeout: 8))
        let diag = app.buttons["diagnostics-button"]
        XCTAssertTrue(diag.exists)
        diag.tap()

        XCTAssertTrue(app.navigationBars["Diagnostics"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["Environment"].waitForExistence(timeout: 3))
    }
}
