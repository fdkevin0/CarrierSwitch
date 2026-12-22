import XCTest

final class CarrierSwitchUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ args: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        return app
    }

    @discardableResult
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, down: Bool = false) -> Bool {
        for _ in 0..<12 {
            if element.exists && element.isHittable { return true }
            if down { app.swipeDown() } else { app.swipeUp() }
        }
        return element.exists && element.isHittable
    }

    private func confirmSwitch(in app: XCUIApplication) {
        let btn = app.buttons["switch-button"]
        XCTAssertTrue(scrollTo(btn, in: app) && btn.isEnabled)
        btn.tap()
        let alert = app.alerts["确认切换？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["备份并切换"].tap()
        XCTAssertTrue(app.staticTexts["切换完成"].waitForExistence(timeout: 6))
    }

    func testSwitchFlowWithRealEngine() {
        let app = launch("--test-ready")
        let cmcc = app.buttons["target-cmcc"]
        XCTAssertTrue(cmcc.waitForExistence(timeout: 8))
        cmcc.tap()

        let btn = app.buttons["switch-button"]
        XCTAssertTrue(scrollTo(btn, in: app) && btn.label.contains("CMCC"))
        confirmSwitch(in: app)
        XCTAssertTrue(app.staticTexts["中国移动 · 46000"].exists && app.staticTexts["CMHK · 45412"].exists)
        app.buttons["完成"].tap()
        XCTAssertTrue(btn.waitForExistence(timeout: 3) && btn.label.contains("当前已是此配置"))
    }

    func testSlotAndCarrierChoices() {
        let app = launch("--test-ready")
        XCTAssertTrue(app.buttons["slot-2"].waitForExistence(timeout: 8))
        app.buttons["slot-2"].tap()
        XCTAssertTrue(app.staticTexts["卡2 · 当前指向"].waitForExistence(timeout: 3) && app.buttons["slot-2"].isSelected)

        let cmhk = app.buttons["target-cmhk"]
        XCTAssertTrue(scrollTo(cmhk, in: app)); cmhk.tap()
        for id in ["check-slot", "check-data", "check-restart"] {
            let row = app.buttons[id]
            XCTAssertTrue(scrollTo(row, in: app)); row.tap()
        }
        confirmSwitch(in: app)
        XCTAssertTrue(app.staticTexts["CMHK · 45412"].exists && app.staticTexts["CTM · 45501"].exists)
        app.buttons["完成"].tap()
    }

    func testAutoDetectsCurrentDataCard() {
        let app = launch("--test-ready", "--test-auto-slot2")
        XCTAssertTrue(app.staticTexts["当前蜂窝数据卡：卡2 · CTM（自动识别）"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["slot-2"].isSelected)
        app.buttons["slot-1"].tap()
        XCTAssertTrue(app.staticTexts["卡1 · 当前指向"].waitForExistence(timeout: 3))
        let useData = app.buttons["use-data-slot"]
        XCTAssertTrue(useData.waitForExistence(timeout: 3)); useData.tap()
        XCTAssertTrue(app.staticTexts["卡2 · 当前指向"].waitForExistence(timeout: 3))
    }

    func testNeedsAccessAndDiagnostics() {
        let app = launch("--test-needs-access")
        XCTAssertTrue(app.staticTexts["尚未取得文件访问权限"].waitForExistence(timeout: 8))
        let diag = app.buttons["diagnostics-button"]
        XCTAssertTrue(scrollTo(diag, in: app)); diag.tap()
        XCTAssertTrue(app.staticTexts["当前环境"].waitForExistence(timeout: 4))
        app.buttons["关闭"].tap()
        XCTAssertTrue(app.staticTexts["尚未取得文件访问权限"].waitForExistence(timeout: 3))
    }

    func testAllBackupsAndRestoreFlow() {
        let app = launch("--test-ready", "--test-with-backup")
        let allBackups = app.buttons["all-backups-button"]
        XCTAssertTrue(allBackups.waitForExistence(timeout: 8))
        XCTAssertTrue(scrollTo(allBackups, in: app)); allBackups.tap()
        XCTAssertTrue(app.navigationBars["全部历史备份"].waitForExistence(timeout: 4))
        let restore = app.buttons["restore-backup-button"]
        XCTAssertTrue(restore.waitForExistence(timeout: 3)); restore.tap()
        let alert = app.alerts["恢复这个备份？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3)); alert.buttons["恢复"].tap()
        XCTAssertTrue(app.staticTexts["已恢复备份"].waitForExistence(timeout: 6) && app.staticTexts["CMHK · 45412"].exists)
        app.buttons["完成"].tap()
        XCTAssertTrue(allBackups.waitForExistence(timeout: 3))
    }

    func testDeleteOldAndSingleBackups() {
        let app = launch("--test-ready", "--test-with-backup", "--test-old-backups")
        let allBackups = app.buttons["all-backups-button"]
        XCTAssertTrue(allBackups.waitForExistence(timeout: 8))
        XCTAssertTrue(scrollTo(allBackups, in: app)); allBackups.tap()

        let deletes = app.buttons.matching(identifier: "delete-backup-button")
        let cleanUp = app.buttons["delete-old-backups-button"]
        XCTAssertTrue(cleanUp.waitForExistence(timeout: 4) && deletes.count == 3)

        cleanUp.tap()
        let cleanAlert = app.alerts["删除 1 份旧的自动备份？"]
        XCTAssertTrue(cleanAlert.waitForExistence(timeout: 3)); cleanAlert.buttons["取消"].tap()
        XCTAssertEqual(deletes.count, 3)

        cleanUp.tap()
        XCTAssertTrue(cleanAlert.waitForExistence(timeout: 3)); cleanAlert.buttons["删除"].tap()
        expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: deletes)
        waitForExpectations(timeout: 4)
        XCTAssertTrue(!cleanUp.exists && app.staticTexts["手工备份"].exists)

        for remaining in [1, 0] {
            deletes.element(boundBy: 0).tap()
            let alert = app.alerts["删除这个备份？"]
            XCTAssertTrue(alert.waitForExistence(timeout: 3)); alert.buttons["删除"].tap()
            expectation(for: NSPredicate(format: "count == \(remaining)"), evaluatedWith: deletes)
            waitForExpectations(timeout: 4)
        }
        XCTAssertTrue(app.staticTexts["还没有历史备份"].waitForExistence(timeout: 3))
    }

    func testManualBundleLinksLockToggle() {
        let app = launch("--test-ready")
        let toggle = app.switches["bundlelinks-lock-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8) && (toggle.value as? String) == "1")

        let cmcc = app.buttons["target-cmcc"]
        XCTAssertTrue(scrollTo(cmcc, in: app)); cmcc.tap()

        XCTAssertTrue(scrollTo(toggle, in: app, down: true)); toggle.tap()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 4)
        XCTAssertTrue(app.staticTexts["已锁定 0555 · 打开后才能开始切卡"].exists)

        let btn = app.buttons["switch-button"]
        XCTAssertTrue(scrollTo(btn, in: app) && btn.label == "请先打开上方总开关" && !btn.isEnabled)

        XCTAssertTrue(scrollTo(toggle, in: app, down: true)); toggle.tap()
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle)
        waitForExpectations(timeout: 4)
        XCTAssertTrue(app.staticTexts["已解锁 0755 · 可以开始切卡"].exists)

        confirmSwitch(in: app)
        app.buttons["完成"].tap()
        XCTAssertTrue(scrollTo(toggle, in: app, down: true) && (toggle.value as? String) == "0")
    }
}
