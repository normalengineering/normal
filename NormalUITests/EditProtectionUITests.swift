import XCTest
import notify

final class EditProtectionUITests: XCTestCase {
    private let timeout: TimeInterval = 15
    private let interruption = "Your changes weren't saved. Unblock all apps, then try again."

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestMode", "-uiTestSkipOnboarding"] + arguments
        app.launch()
        return app
    }

    @discardableResult
    private func visible(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), file: file, line: line)
        return element
    }

    private func queueBlock(_ request: String) {
        let pending = XCTDarwinNotificationExpectation(notificationName: request + ".ready")
        notify_post(request)
        wait(for: [pending], timeout: timeout)
    }

    private func submitRepairAsBlockStarts(_ app: XCUIApplication, request: String) {
        queueBlock(request)
        let done = app.buttons["Done"]
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: timeout))
    }

    private func unblockAll(_ app: XCUIApplication) {
        app.mainTab("Home").tap()
        visible(app.buttons["home.unblockAll"]).tap()
        visible(app.buttons["keySelect.row.QR"]).tap()
        visible(app.buttons["timedUnblock.permanent"]).tap()
        app.buttons["timedUnblock.confirm"].tap()
        visible(app.buttons["home.blockAll"])
    }

    func testGroupRepairInterruptedByABlockCanBeSavedAfterUnblocking() {
        let request = "org.normalengineering.test.\(UUID().uuidString)"
        let app = launch(["-uiTestSeedGroupKey", "-uiTestReplacedSelection", "-uiTestPendingBlock", request])
        app.mainTab("Groups").tap()
        visible(app.staticTexts["Test Group"]).tap()
        visible(app.cells.buttons.firstMatch).tap()
        submitRepairAsBlockStarts(app, request: request)
        visible(app.staticTexts[interruption])

        unblockAll(app)
        app.mainTab("Groups").tap()
        visible(app.staticTexts["Your changes weren't saved. Tap to try again."])
        visible(app.staticTexts["Test Group"]).tap()
        visible(app.buttons["Done"]).tap()
        visible(app.buttons["group.blockButton"])
    }

    func testGroupRepairKeepsPicksWhenABlockStartsBeforeDone() {
        let request = "org.normalengineering.test.\(UUID().uuidString)"
        let app = launch(["-uiTestSeedGroupKey", "-uiTestReplacedSelection", "-uiTestPendingBlock", request])
        app.mainTab("Groups").tap()
        visible(app.staticTexts["Test Group"]).tap()
        visible(app.cells.buttons.firstMatch).tap()
        queueBlock(request)

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: timeout))
        visible(app.staticTexts[interruption])

        unblockAll(app)
        app.mainTab("Groups").tap()
        visible(app.staticTexts["Test Group"]).tap()
        XCTAssertTrue(visible(app.buttons["Done"]).isEnabled)
    }

    private func interruptedScheduleRepair() -> XCUIApplication {
        let request = "org.normalengineering.test.\(UUID().uuidString)"
        let app = launch(
            ["-uiTestSeedSchedule", "-uiTestHiddenWebsite", "-uiTestCustomDomains", "-uiTestWebsitesOnly", "-uiTestPendingBlock", request]
        )
        app.mainTab("Schedules").tap()
        visible(app.staticTexts["Test Schedule"]).tap()
        visible(app.buttons["customDomains.row.example.com"]).tap()
        submitRepairAsBlockStarts(app, request: request)
        visible(app.staticTexts[interruption])

        unblockAll(app)
        return app
    }

    func testRetryKeepsOnlyTheChosenWebsiteWhenTheOriginalReturns() {
        let app = interruptedScheduleRepair()
        app.mainTab("App Select").tap()
        visible(app.buttons["appSelect.customDomainsLink"]).tap()
        let field = visible(app.textFields["customDomains.field"])
        field.tap()
        field.typeText("news.com")
        app.buttons["customDomains.addButton"].tap()
        visible(app.staticTexts["news.com"])
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.mainTab("Schedules").tap()
        let retry = visible(app.staticTexts["Your changes weren't saved. Tap to try again."])
        visible(app.staticTexts["Test Schedule"]).tap()
        let done = visible(app.buttons["Done"])
        XCTAssertTrue(done.isEnabled)
        app.buttons["customDomains.row.example.com"].tap()
        XCTAssertFalse(done.isEnabled)
        app.buttons["Cancel"].tap()

        let schedule = visible(app.staticTexts["Test Schedule"])
        XCTAssertFalse(retry.exists)
        schedule.tap()
        visible(app.buttons["Update"])
    }

    func testCancelDiscardsAnInterruptedScheduleRepair() {
        let app = interruptedScheduleRepair()
        app.mainTab("Schedules").tap()
        let schedule = app.staticTexts["Test Schedule"]
        visible(app.staticTexts["OFF"])
        let retry = visible(app.staticTexts["Your changes weren't saved. Tap to try again."])
        visible(schedule).tap()
        let done = app.buttons["Done"]
        XCTAssertTrue(visible(done).isEnabled)
        XCTAssertFalse(retry.exists)
        app.buttons["Cancel"].tap()
        visible(schedule).tap()
        XCTAssertFalse(visible(done).isEnabled)
    }
}
