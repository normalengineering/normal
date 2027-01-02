import Vision
import XCTest

final class NormalUITests: XCTestCase {
    private let timeout: TimeInterval = 15

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    private func require(_ element: XCUIElement, _ message: String) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), message)
    }

    private func requireEnabled(_ element: XCUIElement, _ message: String) {
        let predicate = NSPredicate(format: "isEnabled == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, message)
    }

    @MainActor
    func testOnboardingWelcomeAppearsAndSkipReachesMainUI() {
        let app = launch(["-uiTestMode"])

        require(app.staticTexts["Welcome to Normal"], "Onboarding welcome should appear on first launch")

        let skip = app.buttons["onboarding.skip"]
        require(skip, "Welcome skip button should exist")
        skip.tap()

        require(app.mainTab("Keys"), "Main tab bar should be visible after skipping onboarding")
        XCTAssertFalse(app.staticTexts["Welcome to Normal"].exists, "Onboarding should be dismissed")
    }

    @MainActor
    func testOnboardingGetStartedAdvancesToPermissionStep() {
        let app = launch(["-uiTestMode"])

        let getStarted = app.buttons["onboarding.getStarted"]
        require(getStarted, "Get Started button should exist on welcome step")
        getStarted.tap()

        require(app.buttons["Grant Permission"], "Get Started should advance to the Screen Time permission step")
    }

    @MainActor
    func testOnboardingFinishViewFAQOpensSettingsFAQ() {
        let app = launch(["-uiTestMode"])

        let getStarted = app.buttons["onboarding.getStarted"]
        require(getStarted, "Get Started button should exist on welcome step")
        getStarted.tap()
        XCTAssertTrue(getStarted.waitForNonExistence(timeout: timeout), "Welcome card should be dismissed")

        let skipPermission = app.buttons["Skip"]
        require(skipPermission, "Permission step should offer Skip")
        skipPermission.tap()

        for _ in 0..<5 {
            let next = app.buttons["Next"]
            require(next, "Each tab walkthrough step should offer Next")
            next.tap()
        }

        require(app.staticTexts["You're All Set"], "Tab walkthrough should end on the finish card")
        let viewFAQ = app.buttons["onboarding.viewFAQ"]
        require(viewFAQ, "Finish card should offer View FAQ")
        viewFAQ.tap()

        let faqTab = app.tabBars.buttons["FAQ"]
        require(faqTab, "View FAQ should open Settings")
        XCTAssertTrue(faqTab.isSelected, "Settings should open on the FAQ tab")
        require(
            app.staticTexts["Can I prevent disabling Normal via Settings? I want to make it impossible to access blocked apps."],
            "FAQ should list the Settings bypass guide"
        )
    }

    @MainActor
    func testAddKeyViaScanCreatesKey() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding"])

        let keysTab = app.mainTab("Keys")
        require(keysTab, "Keys tab should be reachable when onboarding is skipped")
        keysTab.tap()

        let addButton = app.buttons["keys.addButton"]
        require(addButton, "Add Key button should exist")
        addButton.tap()

        let nameField = app.textFields["key.nameField"]
        require(nameField, "Key name field should appear in the new-key sheet")
        nameField.tap()
        nameField.typeText("Test Key")

        let scanButton = app.buttons["key.scanButton"]
        require(scanButton, "Scan button should exist")
        scanButton.tap()

        require(app.staticTexts["Key Linked"], "Scan should link a key via the stubbed scanner")

        let save = app.buttons["key.saveButton"]
        require(save, "Save button should exist")
        save.tap()

        require(app.staticTexts["Test Key"], "Saved key should appear in the keys list")
    }

    @MainActor
    func testAddLocationKeyCreatesKey() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding"])

        let keysTab = app.mainTab("Keys")
        require(keysTab, "Keys tab should be reachable when onboarding is skipped")
        keysTab.tap()

        let addButton = app.buttons["keys.addButton"]
        require(addButton, "Add Key button should exist")
        addButton.tap()

        let nameField = app.textFields["key.nameField"]
        require(nameField, "Key name field should appear in the new-key sheet")
        nameField.tap()
        nameField.typeText("Office")

        let locationSegment = app.buttons["Location"]
        require(locationSegment, "Location key type should be selectable")
        locationSegment.tap()

        let setLocation = app.buttons["key.locationButton"]
        require(setLocation, "Set Location button should appear for a location key")
        setLocation.tap()

        let pickerSave = app.buttons["locationPicker.saveButton"]
        require(pickerSave, "Location picker save button should exist")
        requireEnabled(pickerSave, "Location picker save should enable once a pin is set")
        pickerSave.tap()

        require(app.staticTexts["Location Set"], "Picking a location should mark it as set")

        let save = app.buttons["key.saveButton"]
        require(save, "Save button should exist")
        requireEnabled(save, "Save should enable once a location is captured")
        save.tap()

        require(app.staticTexts["Office"], "Saved location key should appear in the keys list")
    }

    @MainActor
    func testLocationPickerShowsMapAndCurrentLocationControl() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding"])

        let keysTab = app.mainTab("Keys")
        require(keysTab, "Keys tab should be reachable when onboarding is skipped")
        keysTab.tap()

        let addButton = app.buttons["keys.addButton"]
        require(addButton, "Add Key button should exist")
        addButton.tap()

        let locationSegment = app.buttons["Location"]
        require(locationSegment, "Location key type should be selectable")
        locationSegment.tap()

        let setLocation = app.buttons["key.locationButton"]
        require(setLocation, "Set Location button should appear for a location key")
        setLocation.tap()

        require(app.otherElements["locationPicker.map"], "Location picker should show the map")
        require(
            app.buttons["locationPicker.useCurrentButton"],
            "Location picker should offer a current-location control"
        )
    }

    @MainActor
    func testLocationKeyInfoClosesWithTheCloseButton() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestSeedLocationKey"])
        app.mainTab("Keys").tap()
        app.buttons["keys.addButton"].tap()
        let locationSegment = app.buttons["Location"]
        require(locationSegment, "Location key type should be selectable")
        locationSegment.tap()
        app.buttons["key.locationButton"].tap()

        let map = app.otherElements["locationPicker.map"].firstMatch
        require(map, "Location picker should show the map")
        sleep(2)
        map.tap()

        let close = app.buttons["locationKeyInfo.close"]
        require(close, "Tapping a saved key's area should show its details")
        XCTAssertEqual(close.label, "Close")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: timeout), "Close should dismiss the details")
        require(map, "Closing the details should return to the map")
    }

    @MainActor
    func testOnlyTapsOnTheMapItselfDropAPin() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestSeedLocationKey"])
        app.mainTab("Keys").tap()
        app.buttons["keys.addButton"].tap()
        let locationSegment = app.buttons["Location"]
        require(locationSegment, "Location key type should be selectable")
        locationSegment.tap()
        app.buttons["key.locationButton"].tap()

        let locationButton = app.buttons["Tracking"]
        require(locationButton, "The map should have a location button")
        sleep(2)
        locationButton.tap()

        let save = app.buttons["locationPicker.saveButton"]
        XCTAssertFalse(save.isEnabled, "The location button should not drop a pin")

        locationButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -1)).tap()
        requireEnabled(save, "A tap on the map should drop a pin")
    }

    @MainActor
    func testUpdatingSelectionWarnsThatSchedulesMayBeAffected() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestSeedSchedule"])

        let appSelectTab = app.mainTab("App Select")
        require(appSelectTab, "App Select tab should be reachable")
        appSelectTab.tap()

        let update = app.buttons["Update Selected Apps"]
        require(update, "The seeded main list should offer to update the selection")
        update.tap()

        let alert = app.alerts["Selection may affect existing schedules"]
        require(alert, "Updating the selection with a schedule saved should warn about schedules")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: timeout), "Cancel should dismiss the warning")
    }

    @MainActor
    func testCustomDomainsEditorHiddenWhenToggleOff() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding"])

        let appSelectTab = app.mainTab("App Select")
        require(appSelectTab, "App Select tab should be reachable")
        appSelectTab.tap()

        XCTAssertFalse(
            app.buttons["appSelect.customDomainsLink"].waitForExistence(timeout: 3),
            "Custom Domains entry should be hidden while the setting is off"
        )
    }

    @MainActor
    func testCustomDomainsEditorAddsDomainWhenToggleOn() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestCustomDomains"])

        let appSelectTab = app.mainTab("App Select")
        require(appSelectTab, "App Select tab should be reachable")
        appSelectTab.tap()

        let link = app.buttons["appSelect.customDomainsLink"]
        require(link, "Custom Domains entry should appear when the setting is on")
        link.tap()

        let field = app.textFields["customDomains.field"]
        require(field, "Custom Domains field should appear on the editor page")
        field.tap()
        field.typeText("reddit.com")

        let addButton = app.buttons["customDomains.addButton"]
        require(addButton, "Add button should exist")
        addButton.tap()

        require(app.staticTexts["reddit.com"], "Added domain should appear in the list")
    }

    @MainActor
    func testCustomDomainsEditorAddsButDoesNotRemoveWhileBlocked() {
        let app = launch([
            "-uiTestMode", "-uiTestSkipOnboarding", "-uiTestCustomDomains", "-uiTestWebsitesOnly", "-uiTestStartBlocked",
        ])
        require(app.buttons["home.unblockAll"], "The seeded website should start blocked")
        XCTAssertFalse(app.buttons["home.blockAll"].exists, "Everything selected should already be blocked")

        let appSelectTab = app.mainTab("App Select")
        require(appSelectTab, "App Select tab should be reachable")
        appSelectTab.tap()

        let picker = app.buttons["Select Apps"]
        require(picker, "The app selection should be visible")
        XCTAssertFalse(picker.isEnabled, "A blocked website must prevent opening the app picker")
        let link = app.buttons["appSelect.customDomainsLink"]
        require(link, "Custom Domains row should remain visible while blocked")
        link.tap()

        require(app.staticTexts["example.com"], "The blocked website should be listed")
        XCTAssertFalse(
            app.buttons["customDomains.delete.example.com"].exists,
            "Websites can't be removed while blocked"
        )

        let field = app.textFields["customDomains.field"]
        require(field, "Websites can be added while blocked")
        field.tap()
        field.typeText("reddit.com")
        app.buttons["customDomains.addButton"].tap()

        require(app.staticTexts["reddit.com"], "Added website should appear in the list")
        XCTAssertFalse(
            app.buttons["customDomains.delete.reddit.com"].exists,
            "A website added while blocked can't be removed either"
        )

        app.navigationBars.buttons.element(boundBy: 0).tap()
        require(link, "Going back should return to App Select")
        app.mainTab("Home").tap()
        require(app.buttons["home.blockAll"], "The added website stays unblocked until Block All is tapped")

        app.buttons["home.statusLink"].tap()
        for (domain, state) in [("example.com", "Blocked"), ("reddit.com", "Unblocked")] {
            let badge = app.descendants(matching: .any)["status.customDomain.\(domain)"].firstMatch
            require(badge, "Status should list \(domain)")
            XCTAssertEqual(badge.label, state, "\(domain) should show its own state")
        }
    }

    @MainActor
    func testGroupKeyHiddenFromKeysTabAndVisibleInViewer() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestSeedGroupKey"])

        let keysTab = app.mainTab("Keys")
        require(keysTab, "Keys tab should be reachable")
        keysTab.tap()

        require(app.staticTexts["Test Key"], "Global key should appear in the Keys tab")
        XCTAssertFalse(app.staticTexts["Group Key"].exists, "A group-only key must not appear in the Keys tab list")

        let groupKeysLink = app.buttons["keys.groupKeysLink"]
        require(groupKeysLink, "Group Keys row should appear when group keys exist")
        groupKeysLink.tap()

        require(app.staticTexts["Group Key"], "Group key should appear in the Group Keys viewer")
        require(app.staticTexts["Test Group"], "Viewer should show the linked group name")
    }

    func testDeletingAGroupKeyAsksFirst() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestSeedGroupKey"])
        let keysTab = app.mainTab("Keys")
        require(keysTab, "Keys tab should be reachable")
        keysTab.tap()
        let groupKeysLink = app.buttons["keys.groupKeysLink"]
        require(groupKeysLink, "Group Keys row should appear when group keys exist")
        groupKeysLink.tap()
        let key = app.cells.containing(.staticText, identifier: "Group Key").firstMatch
        require(key, "Group key should appear in the Group Keys viewer")

        key.swipeLeft()
        app.buttons["Delete"].tap()
        let question = app.alerts["Delete Key?"]
        require(question, "Deleting should ask first")
        question.buttons["Cancel"].tap()
        require(key, "Cancel should keep the key")

        key.swipeLeft()
        app.buttons["Delete"].tap()
        question.buttons["Delete"].tap()
        require(app.staticTexts["No Group Keys"], "Confirming should delete the key")
    }

    func testHomeShowsMaxDailyLimitsNextToBlockStatus() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestSeedUsageLimit"])

        require(app.buttons["home.statusLink"], "Home should show the block status")
        let link = app.buttons["home.maxDailyLimitsLink"]
        require(link, "Home should show Max Daily Limits when a limit exists")
        require(app.staticTexts["0 of 1 Reached"], "Home should say no limit has been reached")
        link.tap()
        require(app.navigationBars["Max Daily Limits"], "The row should open Max Daily Limits")
    }

    func testHomeShowsReachedMaxDailyLimits() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestSeedOlderUsageLimit", "-uiTestUsageMinutesToday", "46"])

        require(app.buttons["home.maxDailyLimitsLink"], "Home should show Max Daily Limits when a limit exists")
        require(app.staticTexts["1 of 1 Reached"], "Home should count reached limits")
    }

    func testHomeShowsMaxDailyLimitsWithoutAppSelect() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestWebsitesOnly", "-uiTestSeedUsageLimit"])

        require(app.staticTexts["Please select apps to block in the selection tab."], "Home should ask for App Select")
        require(app.buttons["home.maxDailyLimitsLink"], "Daily limits work on their own, so Home should still show them")
        XCTAssertFalse(app.buttons["home.statusLink"].exists, "There's no block status without App Select")
    }

    func testHomeHidesMaxDailyLimitsWithoutLimits() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding"])

        require(app.buttons["home.statusLink"], "Home should show the block status")
        XCTAssertFalse(app.buttons["home.maxDailyLimitsLink"].exists, "Home should show nothing extra without daily limits")
    }

    func testMaxDailyLimitsEmptyStateAndEditors() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding"])

        let settings = app.buttons["nav.settings"]
        require(settings, "Settings button should exist")
        settings.tap()
        let link = app.buttons["settings.maxDailyLimitsLink"]
        require(link, "Settings should show the Max Daily Limits row")
        link.tap()
        require(app.staticTexts["No Max Daily Limits"], "Empty state should explain limits")

        let guideAdd = app.buttons["usage.emptyAddLimit"]
        require(guideAdd, "The guide should offer to add a limit")
        guideAdd.tap()
        let save = app.buttons["usage.save"]
        require(save, "Editor should open")
        XCTAssertFalse(save.isEnabled, "A limit can't be saved without apps")
        app.buttons["Cancel"].tap()

        app.swipeUp()
        let resetRow = app.buttons["usage.resetTime"]
        require(resetRow, "Reset time row should be listed")
        resetRow.tap()
        let resetSave = app.buttons["usage.resetSave"]
        require(resetSave, "Reset time page should open")
        XCTAssertFalse(resetSave.isEnabled, "An unchanged reset time can't be saved")
    }

    func testRaisingASpentLimitAboveTodaysUseLiftsIt() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestSeedOlderUsageLimit", "-uiTestUsageMinutesToday", "46"])
        openSpentLimit(app)

        let counts = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Time already used today counts.")).firstMatch
        require(counts, "An older limit should say time used earlier today counts")

        raiseLimit(app, toMinutes: "50")
        require(app.staticTexts["Available"], "Raising a spent limit above today's use should lift it")
        XCTAssertFalse(app.staticTexts["Limit Reached"].exists, "The raised limit should no longer show as reached")
    }

    func testRaisingASpentLimitThatTodaysUseStillPassesKeepsItBlocked() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding", "-uiTestSeedOlderUsageLimit", "-uiTestUsageMinutesToday", "60"])
        openSpentLimit(app)

        raiseLimit(app, toMinutes: "50")
        require(app.staticTexts["Limit Reached"], "A raised limit that today's use already passes should stay blocked")
        XCTAssertFalse(app.staticTexts["Available"].exists, "The catch-up while saving should not be cleared")
    }

    private func openSpentLimit(_ app: XCUIApplication) {
        let settings = app.buttons["nav.settings"]
        require(settings, "Settings button should exist")
        settings.tap()
        let link = app.buttons["settings.maxDailyLimitsLink"]
        require(link, "Settings should show the Max Daily Limits row")
        link.tap()
        let reached = app.staticTexts["Limit Reached"]
        require(reached, "The older limit should be spent for today")
        reached.tap()
    }

    private func raiseLimit(_ app: XCUIApplication, toMinutes minutes: String) {
        let wheel = app.pickerWheels.element(boundBy: 1)
        require(wheel, "The editor should show the minutes wheel")
        wheel.adjust(toPickerWheelValue: minutes)
        let update = app.buttons["usage.save"]
        requireEnabled(update, "Raising an unlocked limit should be allowed")
        update.tap()
    }

    func testFAQQuestionsTellVoiceOverWhetherTheyAreOpen() {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding"])
        app.buttons["nav.settings"].tap()
        let faqTab = app.tabBars.buttons["FAQ"]
        require(faqTab, "Settings should have an FAQ tab")
        faqTab.tap()
        let guide = app.buttons["Can I prevent disabling Normal via Settings? I want to make it impossible to access blocked apps."]
        require(guide, "The FAQ should list the Settings guide")
        guide.tap()

        let question = app.buttons["Method 1: Shortcuts automation"]
        let answer = app.staticTexts["Step 1: Create the automation"]
        require(question, "The guide should show its nested questions")
        XCTAssertEqual(question.value as? String, "Collapsed")
        XCTAssertFalse(answer.exists, "VoiceOver should not reach a hidden answer")

        question.tap()
        require(answer, "The answer should appear")
        XCTAssertEqual(question.value as? String, "Expanded")

        question.tap()
        XCTAssertTrue(answer.waitForNonExistence(timeout: timeout), "The answer should be hidden again")
        XCTAssertEqual(question.value as? String, "Collapsed")
    }

    @MainActor
    func testFAQAnswersAreNotCutOff() throws {
        try requireFAQIsNotCutOff([])
    }

    @MainActor
    func testFAQAnswersAreNotCutOffAtLargeTextSizes() throws {
        try requireFAQIsNotCutOff(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
    }

    @MainActor
    private func requireFAQIsNotCutOff(_ extra: [String]) throws {
        let app = launch(["-uiTestMode", "-uiTestSkipOnboarding"] + extra)
        app.buttons["nav.settings"].tap()
        let faqTab = app.tabBars.buttons["FAQ"]
        require(faqTab, "Settings should have an FAQ tab")
        faqTab.tap()

        var opened = Set<String>()
        var cutOff = Set<String>()
        var previousPage: [String] = []
        for _ in 0..<300 {
            let headers = app.buttons.matching(identifier: "expandableSection").allElementsBoundByIndex
            if let next = headers.first(where: { $0.isHittable && !opened.contains($0.label) }) {
                opened.insert(next.label)
                next.tap()
                sleep(1)
                continue
            }
            let page = try visibleLines(in: app)
            cutOff.formUnion(page.filter { $0.hasSuffix("\u{2026}") || $0.hasSuffix("...") })
            if page == previousPage { break }
            previousPage = page
            app.swipeUp(velocity: .slow)
            sleep(1)
        }

        XCTAssertGreaterThan(opened.count, 10, "Every FAQ question should have been opened")
        XCTAssertEqual(cutOff, [], "FAQ text should never end in an ellipsis")
    }

    @MainActor
    private func visibleLines(in app: XCUIApplication) throws -> [String] {
        let screenshot = XCUIScreen.main.screenshot().image
        guard let image = screenshot.cgImage else { return [] }
        let scale = screenshot.scale
        let top = app.buttons["Close"].frame.maxY * scale
        let bottom = app.tabBars.firstMatch.frame.minY * scale
        guard bottom > top, let band = image.cropping(to: CGRect(x: 0, y: top, width: CGFloat(image.width), height: bottom - top)) else {
            return []
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: band).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
}
