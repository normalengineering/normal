import XCTest
import notify

final class EditProtectionUITests: XCTestCase {
    private let timeout: TimeInterval = 15
    private let interruption = "Your changes weren't saved. Unblock all apps, then try again."

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ arguments: [String] = [], withKey: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestMode", "-uiTestSkipOnboarding"] + arguments
        if withKey { app.launchArguments += ["-uiTestEditProtection", "requireKey"] }
        app.launch()
        return app
    }

    @discardableResult
    private func visible(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), file: file, line: line)
        return element
    }

    private func openSettings(_ app: XCUIApplication) {
        app.buttons["nav.settings"].tap()
        visible(app.buttons["settings.editProtectionLink"]).tap()
    }

    private func closeSettings(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let close = visible(app.buttons["Close"])
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: timeout))
    }

    private func editButton(_ id: String, in app: XCUIApplication) -> XCUIElement {
        let matches = app.buttons.matching(identifier: "editProtection.\(id)")
        visible(matches.firstMatch)
        return matches.allElementsBoundByIndex.first(where: \.isHittable) ?? matches.firstMatch
    }

    private func unblockEditing(_ app: XCUIApplication) {
        editButton("unblockButton", in: app).tap()
        visible(app.buttons["keySelect.row.QR"]).tap()
        visible(app.buttons["timedUnblock.confirm"]).tap()
        XCTAssertTrue(editButton("blockButton", in: app).isHittable)
    }

    private func blockAll(_ app: XCUIApplication) {
        app.mainTab("Home").tap()
        visible(app.buttons["home.blockAll"]).tap()
        visible(app.buttons["keySelect.row.QR"]).tap()
        visible(app.buttons["home.unblockAll"])
    }

    private func emergencyUnblock(_ app: XCUIApplication) {
        app.buttons["nav.settings"].tap()
        app.tabBars.buttons["Emergency"].tap()
        app.buttons["emergency.unblockButton"].tap()
        app.alerts.buttons["Unblock All Apps"].tap()
        app.alerts.buttons["OK"].tap()
        app.buttons["Close"].tap()
    }

    func testAppSelectBecomesAvailableWhenStorageRecoversWithoutAnotherTap() {
        let request = "normal.storage.\(UUID().uuidString)"
        let app = launch(["-uiTestRestoreStorage", request], withKey: false)
        app.mainTab("App Select").tap()
        let picker = visible(app.buttons["Update Selected Apps"])
        let checking = visible(app.staticTexts["Checking your blocks…"])
        XCTAssertFalse(picker.isEnabled)

        notify_post(request)

        XCTAssertTrue(checking.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(picker.isEnabled)
    }

    func testOptingInRequiresVerificationEvenWhenNothingIsBlocked() {
        let app = launch(withKey: false)
        app.mainTab("App Select").tap()
        let picker = app.buttons["Update Selected Apps"]
        XCTAssertTrue(visible(picker).isEnabled)
        openSettings(app)
        XCTAssertTrue(visible(app.buttons["settings.editProtection.unblockAll"]).isSelected)
        app.buttons["settings.editProtection.requireKey"].tap()
        closeSettings(app)

        XCTAssertFalse(visible(picker).isEnabled)
        unblockEditing(app)
        XCTAssertTrue(picker.isEnabled)
        app.buttons["editProtection.blockButton"].tap()
        visible(app.buttons["editProtection.unblockButton"])
        XCTAssertFalse(picker.isEnabled)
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
        let app = launch(["-uiTestSeedGroupKey", "-uiTestReplacedSelection", "-uiTestPendingBlock", request], withKey: false)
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
        unblockEditing(app)
        visible(app.staticTexts["Test Group"]).tap()
        visible(app.cells.buttons.firstMatch).tap()
        queueBlock(request)

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: timeout))
        visible(app.staticTexts[interruption])

        unblockAll(app)
        app.mainTab("Groups").tap()
        editButton("blockButton", in: app).tap()
        visible(app.staticTexts["Your changes weren't saved. Tap Unblock Editing, then try again."])
        unblockEditing(app)
        visible(app.staticTexts["Test Group"]).tap()
        XCTAssertTrue(visible(app.buttons["Done"]).isEnabled)
    }

    func testLocationKeyDetailsAllowVerificationWithoutClosingTheMap() {
        let app = launch(["-uiTestSeedLocationKey"])
        app.mainTab("Keys").tap()
        unblockEditing(app)
        visible(app.buttons["keys.addButton"]).tap()
        visible(app.buttons["Location"]).tap()
        app.swipeUp()
        visible(app.buttons["key.locationButton"]).tap()
        visible(app.otherElements["locationPicker.map"].firstMatch).tap()
        let delete = visible(app.buttons["Delete Key"])

        editButton("blockButton", in: app).tap()
        XCTAssertFalse(delete.isEnabled)
        unblockEditing(app)

        XCTAssertTrue(visible(delete).isEnabled)
    }

    func testNewGroupKeepsTheUnsavedKeyWhenABlockStartsAtSave() {
        let request = "org.normalengineering.test.\(UUID().uuidString)"
        let app = launch(["-uiTestPendingBlock", request])
        app.mainTab("Groups").tap()
        unblockEditing(app)
        visible(app.buttons["Create Group"]).tap()
        visible(app.textFields["Group Name"])
        let add = app.buttons["Add Key"]
        if !add.exists || !add.isHittable { app.swipeUp() }
        add.tap()
        let name = visible(app.textFields["key.nameField"])
        name.tap()
        name.typeText("Desk")
        app.buttons["key.scanButton"].tap()
        visible(app.staticTexts["Key Linked"])

        queueBlock(request)
        app.buttons["key.saveButton"].tap()

        let alert = visible(app.alerts["Couldn't Save Key"])
        XCTAssertTrue(alert.staticTexts["Unblock all apps and websites before editing."].exists)
        alert.buttons["OK"].tap()
        XCTAssertEqual(visible(name).value as? String, "Desk")
        visible(app.staticTexts["Key Linked"])
        XCTAssertFalse(app.buttons["key.saveButton"].isEnabled)
    }

    private func selectWebsite(_ app: XCUIApplication) {
        visible(app.buttons["customDomains.subsetLink"]).tap()
        visible(app.buttons["customDomains.row.example.com"]).tap()
        app.navigationBars["Custom Domains"].buttons.element(boundBy: 0).tap()
    }

    func testNewGroupKeepsItsNameWhenABlockStarts() {
        let request = "org.normalengineering.test.\(UUID().uuidString)"
        let app = launch(["-uiTestCustomDomains", "-uiTestWebsitesOnly", "-uiTestPendingBlock", request], withKey: false)
        app.mainTab("Groups").tap()
        visible(app.buttons["Create Group"]).tap()
        let name = visible(app.textFields["Group Name"])
        name.tap()
        name.typeText("Work")
        selectWebsite(app)
        let bar = visible(app.navigationBars["New Group"])
        XCTAssertTrue(bar.buttons["Save"].isEnabled)
        queueBlock(request)

        XCUIDevice.shared.press(.home)
        app.activate()
        visible(app.staticTexts["Work"])
        XCTAssertFalse(bar.buttons["Save"].isEnabled)
        bar.buttons["Cancel"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: timeout))
    }

    func testNewScheduleKeepsCancelAndSaveWhenABlockStarts() {
        let request = "org.normalengineering.test.\(UUID().uuidString)"
        let app = launch(["-uiTestCustomDomains", "-uiTestWebsitesOnly", "-uiTestPendingBlock", request], withKey: false)
        app.mainTab("Schedules").tap()
        visible(app.buttons["Add Schedule"]).tap()
        let name = visible(app.textFields["schedule.nameField"])
        name.tap()
        name.typeText("Work")
        selectWebsite(app)
        let bar = visible(app.navigationBars["New Schedule"])
        XCTAssertTrue(bar.buttons["Save"].isEnabled)
        queueBlock(request)

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(name.wait(for: \.isEnabled, toEqual: false, timeout: timeout))
        XCTAssertFalse(bar.buttons["Save"].isEnabled)
        bar.buttons["Cancel"].tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: timeout))
    }

    private func interruptedScheduleRepair() -> XCUIApplication {
        let request = "org.normalengineering.test.\(UUID().uuidString)"
        let app = launch(
            ["-uiTestSeedSchedule", "-uiTestHiddenWebsite", "-uiTestCustomDomains", "-uiTestWebsitesOnly", "-uiTestPendingBlock", request],
            withKey: false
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

    func testKeyVerificationWhileBlockedDoesNotUnblockOnCancel() {
        let app = launch(["-uiTestStartBlocked", "-uiTestCustomDomains", "-uiTestWebsitesOnly"])
        app.mainTab("App Select").tap()
        let update = visible(app.buttons["Select Apps"])
        XCTAssertFalse(update.isEnabled)
        unblockEditing(app)
        update.tap()
        let warning = visible(app.alerts["Update selected apps?"])
        visible(warning.staticTexts["Saving changes will unblock all apps and websites and end all breaks."])
        warning.buttons["Continue"].tap()
        let picker = app.navigationBars["App Select"]
        XCTAssertFalse(visible(picker.buttons["Save"]).isEnabled)
        visible(picker.buttons["Cancel"]).tap()
        app.mainTab("Home").tap()
        visible(app.buttons["home.unblockAll"])
    }

    func testStartingABlockDuringATimedEditSessionOnlyAllowsTheMainPicker() {
        let app = launch(["-uiTestSeedSchedule", "-uiTestSeedUsageLimit"])
        app.mainTab("Keys").tap()
        XCTAssertFalse(visible(app.buttons["keys.addButton"]).isEnabled)
        unblockEditing(app)
        XCTAssertTrue(app.buttons["keys.addButton"].isEnabled)
        blockAll(app)
        app.mainTab("App Select").tap()
        visible(app.buttons["Update Selected Apps"]).tap()
        let warning = visible(app.alerts["Update selected apps?"])
        let message = warning.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        XCTAssertTrue(message.contains("Schedules may need updating."))
        XCTAssertTrue(message.contains("Max Daily Limits still apply."))
        warning.buttons["Cancel"].tap()
        app.mainTab("Schedules").tap()
        XCTAssertFalse(visible(app.switches["schedule.enabledToggle"]).isEnabled)
        app.mainTab("Home").tap()
        visible(app.buttons["editProtection.blockButton"]).tap()
        visible(app.buttons["home.unblockAll"])
    }

    func testBlockedWebsiteCannotBeDeletedOrDisabledDuringVerifiedSession() {
        let app = launch(["-uiTestCustomDomains", "-uiTestWebsitesOnly"])
        app.mainTab("Keys").tap()
        unblockEditing(app)
        blockAll(app)
        app.mainTab("App Select").tap()
        app.buttons["appSelect.customDomainsLink"].tap()
        visible(app.staticTexts["example.com"])
        XCTAssertFalse(app.buttons["customDomains.delete.example.com"].exists)
        XCTAssertTrue(app.textFields["customDomains.field"].isEnabled)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["nav.settings"].tap()
        let toggle = app.switches["Enable Custom Websites"]
        for _ in 0..<4 where !toggle.isHittable { app.swipeUp() }
        XCTAssertFalse(visible(toggle).isEnabled)
    }

    func testEmergencyUnblockAllowsReplacementKeyButDoesNotOverrideLaterBlocks() {
        let app = launch(["-uiTestStartBlocked", "-uiTestSeedSchedule"])
        emergencyUnblock(app)
        visible(app.buttons["editProtection.blockButton"])
        app.mainTab("App Select").tap()
        visible(app.buttons["editProtection.blockButton"])
        app.mainTab("Keys").tap()
        XCTAssertTrue(visible(app.buttons["keys.addButton"]).isEnabled)
        blockAll(app)
        app.mainTab("Keys").tap()
        XCTAssertFalse(visible(app.buttons["keys.addButton"]).isEnabled)
        app.mainTab("Schedules").tap()
        XCTAssertFalse(visible(app.switches["schedule.enabledToggle"]).isEnabled)
    }

    func testSwitchingModesEndsAnActiveSessionAndRequiresProofToDowngradeAgain() {
        let app = launch()
        app.mainTab("Keys").tap()
        unblockEditing(app)
        openSettings(app)
        let standard = app.buttons["settings.editProtection.unblockAll"]
        standard.tap()
        XCTAssertTrue(standard.isSelected)
        app.buttons["settings.editProtection.requireKey"].tap()
        closeSettings(app)
        visible(app.buttons["editProtection.unblockButton"])
        openSettings(app)
        standard.tap()
        let qr = visible(app.buttons["keySelect.row.QR"])
        XCTAssertFalse(app.buttons["keySelect.blockWithoutKey"].exists)
        qr.tap()
        XCTAssertTrue(app.buttons["editProtection.defaultDuration"].waitForNonExistence(timeout: timeout))
        XCTAssertTrue(visible(standard).isSelected)
    }

    func testGroupSheetCanAuthorizePickAndReturnToReadOnlyWithoutClosing() {
        let app = launch(["-uiTestSeedGroupKey"])
        app.mainTab("Groups").tap()
        visible(app.staticTexts["Test Group"]).tap()
        visible(app.buttons["Done"])
        XCTAssertFalse(app.buttons["Update"].exists)
        unblockEditing(app)
        visible(app.buttons["Update"])
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Select Apps'")).firstMatch.tap()
        visible(app.navigationBars["Select Apps"].buttons["Cancel"]).tap()
        editButton("blockButton", in: app).tap()
        visible(app.buttons["Done"])
        XCTAssertFalse(app.buttons["Update"].exists)
    }

    func testCannotOptInWithOnlyAGroupKey() {
        let app = launch(["-uiTestNoKeys", "-uiTestSeedGroupKey"], withKey: false)
        openSettings(app)
        XCTAssertFalse(visible(app.buttons["settings.editProtection.requireKey"]).isEnabled)
    }

    func testGroupKeyOnlyAllowsFirstGlobalKeyWhileKeepingExistingKeysProtected() {
        let app = launch(["-uiTestNoKeys", "-uiTestSeedGroupKey", "-uiTestStartBlocked"])
        app.mainTab("Keys").tap()
        XCTAssertTrue(visible(app.buttons["keys.addButton"]).isEnabled)
        app.buttons["keys.groupKeysLink"].tap()
        visible(app.staticTexts["Group Key"])
        visible(app.staticTexts["Unblock all apps to delete keys."])
        XCTAssertFalse(app.buttons["editProtection.unblockButton"].exists)
    }

    func testDefaultDurationStartsSessionRightAfterVerification() {
        let app = launch()
        openSettings(app)
        app.buttons["editProtection.defaultDuration"].tap()
        app.buttons["4 hours"].tap()
        closeSettings(app)
        app.mainTab("Keys").tap()
        app.buttons["editProtection.unblockButton"].tap()
        app.buttons["keySelect.row.QR"].tap()
        visible(app.buttons["editProtection.blockButton"])
        XCTAssertTrue(app.buttons["keys.addButton"].isEnabled)
    }

    func testDefaultKeyUsesLocationAndNoneRestoresChoice() {
        let app = launch(["-uiTestSeedLocationKey"])
        openSettings(app)
        let keyPicker = app.buttons["editProtection.defaultKey"]
        keyPicker.tap()
        app.buttons["Location"].tap()
        closeSettings(app)
        app.mainTab("Keys").tap()
        app.buttons["editProtection.unblockButton"].tap()
        let confirm = visible(app.buttons["timedUnblock.confirm"])
        let cancel = app.navigationBars.buttons["Cancel"]
        cancel.tap()
        if !confirm.waitForNonExistence(timeout: 2) { cancel.tap() }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: timeout))
        openSettings(app)
        keyPicker.tap()
        app.buttons["None"].tap()
        closeSettings(app)
        app.buttons["editProtection.unblockButton"].tap()
        visible(app.buttons["keySelect.row.QR"])
        visible(app.buttons["keySelect.row.LOCATION"])
    }

    func testEditingControlsAreReachableAtLargestTextSize() {
        let app = launch(["-uiTestSeedSchedule", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        app.mainTab("Schedules").tap()
        app.buttons["editProtection.unblockButton"].tap()
        app.buttons["keySelect.row.QR"].tap()
        let confirm = visible(app.buttons["timedUnblock.confirm"])
        for _ in 0..<4 where !confirm.isHittable { app.swipeUp() }
        confirm.tap()
        XCTAssertTrue(visible(app.buttons["editProtection.blockButton"]).isHittable)
        app.buttons["nav.settings"].tap()
        for identifier in ["settings.editProtectionLink", "editProtection.defaultDuration", "4 hours"] {
            let button = app.buttons[identifier]
            for _ in 0..<4 where !button.isHittable { app.swipeUp() }
            visible(button).tap()
        }
    }
}
