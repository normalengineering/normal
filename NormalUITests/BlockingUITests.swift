import Vision
import XCTest

final class BlockingUITests: XCTestCase {
    private let timeout: TimeInterval = 20

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestMode", "-uiTestSkipOnboarding"] + extra
        app.launch()
        return app
    }

    private func require(_ element: XCUIElement, _ message: String) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), message)
    }

    private func confirmBypass(_ app: XCUIApplication) {
        let button = app.buttons["keySelect.confirmBlockWithoutKey"]
        require(button, "Bypass confirmation sheet should appear")
        button.tap()
    }

    private func blockViaBypass(_ app: XCUIApplication) {
        app.buttons["home.blockAll"].tap()

        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Choose-key sheet with bypass should appear")
        bypass.tap()

        confirmBypass(app)

        require(app.staticTexts["All Selected Apps Blocked"], "Apps should be blocked after bypass")
    }

    func testBlockAllThenPermanentUnblock() {
        let app = launch()

        require(app.staticTexts["No Active Blocks"], "Starts unblocked")
        XCTAssertTrue(app.buttons["home.blockAll"].exists)

        blockViaBypass(app)
        XCTAssertTrue(app.buttons["home.unblockAll"].exists)
        XCTAssertFalse(app.buttons["home.blockAll"].exists)

        app.buttons["home.unblockAll"].tap()
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblock should require choosing the registered key")
        keyRow.tap()

        let permanent = app.buttons["timedUnblock.permanent"]
        require(permanent, "Unblock duration sheet should appear after key scan")
        permanent.tap()
        app.buttons["timedUnblock.confirm"].tap()

        require(app.staticTexts["No Active Blocks"], "Apps should be unblocked again")
        XCTAssertTrue(app.buttons["home.blockAll"].waitForExistence(timeout: timeout))
    }

    func testBlockedWebsitesWithoutAppsCanBeUnblockedFromHome() {
        let app = launch(["-uiTestCustomDomains", "-uiTestWebsitesOnly", "-uiTestStartBlocked"])

        let unblock = app.buttons["home.unblockAll"]
        require(unblock, "Home should offer Unblock All while only websites are blocked")
        unblock.tap()
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblock should require choosing the registered key")
        keyRow.tap()

        let permanent = app.buttons["timedUnblock.permanent"]
        require(permanent, "Unblock duration sheet should appear after key scan")
        permanent.tap()
        app.buttons["timedUnblock.confirm"].tap()

        require(app.staticTexts["No Active Blocks"], "Websites should be unblocked")
    }

    func testLocationKeyIsCheckedFromThePicker() {
        let app = launch(["-uiTestSeedLocationKey"])
        blockViaBypass(app)

        app.buttons["home.unblockAll"].tap()
        let locationRow = app.buttons["keySelect.row.LOCATION"]
        require(locationRow, "The picker should offer the location key")
        locationRow.tap()

        let permanent = app.buttons["timedUnblock.permanent"]
        require(permanent, "A verified location should continue to the duration sheet")
        permanent.tap()
        app.buttons["timedUnblock.confirm"].tap()

        require(app.staticTexts["No Active Blocks"], "Apps should be unblocked")
    }

    func testLocationKeyCheckCanBeClosedWhenOutOfRange() {
        let app = launch(["-uiTestSeedLocationKey", "-uiTestLocationKeyFarAway"])
        blockViaBypass(app)

        app.buttons["home.unblockAll"].tap()
        let locationRow = app.buttons["keySelect.row.LOCATION"]
        require(locationRow, "The picker should offer the location key")
        locationRow.tap()

        require(app.staticTexts["You're not in an unlock area"], "Away from the key, the check should say so")
        let close = app.buttons["locationUnlock.close"]
        require(close, "The location check should have a close button")
        XCTAssertEqual(close.label, "Close")
        close.tap()

        require(app.buttons["keySelect.row.QR"], "Closing should return to Choose Key")
        XCTAssertFalse(close.exists, "The location check should be gone")
    }

    func testBlockingDisablesKeysTab() {
        let app = launch()
        blockViaBypass(app)

        app.mainTab("Keys").tap()
        require(
            app.staticTexts["Unblock all apps to add or delete keys."],
            "Keys tab should show the locked footer while blocked"
        )
        XCTAssertFalse(app.buttons["keys.addButton"].isEnabled, "Add Key should be disabled while blocked")
    }

    func testPreventAppDeleteReflectsBlockedState() {
        let app = launch()
        turnOnPreventAppDeleteOnBlockAll(app)

        let toggle = app.switches["home.preventDeleteToggle"]
        require(toggle, "Prevent-delete toggle should be on Home")
        XCTAssertEqual(toggle.value as? String, "0", "Starts off when nothing is blocked")

        blockViaBypass(app)
        XCTAssertEqual(
            app.switches["home.preventDeleteToggle"].value as? String,
            "1",
            "Blocking with the setting on should disable app deletion"
        )
    }

    func testTurningOffPreventAppDeleteNeedsAKey() {
        let app = launch()
        turnOnPreventAppDeleteOnBlockAll(app)
        blockViaBypass(app)
        let toggle = app.switches["home.preventDeleteToggle"]
        requireValue("1", of: toggle, "Blocking should disable app deletion")

        tapSwitch(toggle)
        requireKeyWithoutBypass(app)
        requireValue("0", of: toggle, "Passing the key should turn the toggle off")
    }

    func testBlockAdultWebsitesTurnsOnWithoutAKeyAndOffWithOne() {
        let app = launch()
        app.buttons["nav.settings"].tap()
        let toggle = app.switches["settings.blockAdultContentToggle"]
        require(toggle, "Settings should show the adult content toggle")
        XCTAssertEqual(toggle.value as? String, "0", "Starts off")

        tapSwitch(toggle)
        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Turning on should offer blocking without a key")
        bypass.tap()
        confirmBypass(app)
        requireValue("1", of: toggle, "Bypass should turn the filter on")

        tapSwitch(toggle)
        requireKeyWithoutBypass(app)
        requireValue("0", of: toggle, "Passing the key should turn the filter off")
    }

    private func tapSwitch(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    private func turnOnPreventAppDeleteOnBlockAll(_ app: XCUIApplication) {
        app.buttons["nav.settings"].tap()
        let toggle = app.switches["Prevent App Deletion on Block All"]
        require(toggle, "Settings should show the Block All app deletion toggle")
        XCTAssertEqual(toggle.value as? String, "0", "Starts off on a new install")
        tapSwitch(toggle)
        requireValue("1", of: toggle, "Tapping should turn the setting on")
        app.buttons["Close"].tap()
    }

    private func requireKeyWithoutBypass(_ app: XCUIApplication) {
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Turning off should ask for a key")
        XCTAssertFalse(app.buttons["keySelect.blockWithoutKey"].exists, "Turning off must not offer a bypass")
        keyRow.tap()
    }

    private func requireValue(_ value: String, of element: XCUIElement, _ message: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, message)
    }

    func testTimedUnblockBannerThenBlockNowReblocks() {
        let app = launch()
        blockViaBypass(app)

        app.buttons["home.unblockAll"].tap()
        app.buttons["keySelect.row.QR"].tap()

        let confirm = app.buttons["timedUnblock.confirm"]
        require(confirm, "Timed unblock sheet should appear")
        confirm.tap()

        require(app.staticTexts["Timed Unblock Active"], "Timed-unblock banner should show")
        let blockNow = app.buttons["home.blockAllNow"]
        require(blockNow, "Banner should offer Block All Now")
        blockNow.tap()

        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Block All Now should allow bypass")
        bypass.tap()
        confirmBypass(app)

        require(app.staticTexts["All Selected Apps Blocked"], "Block All Now should re-block")
        XCTAssertFalse(app.staticTexts["Timed Unblock Active"].exists, "Banner should be gone")
    }

    func testGroupBlockThenUnblockRepresentsKeyAndDurationSheets() {
        let app = launch(["-uiTestSeedGroupKey"])
        app.mainTab("Groups").tap()

        let blockButton = app.buttons["group.blockButton"]
        require(blockButton, "Group block button should render")
        blockButton.tap()

        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Group block should offer bypass")
        bypass.tap()
        confirmBypass(app)

        // Re-presenting the key sheet for the group unblock is the regression: hosted on
        // the card row it wedged and never reappeared.
        let unblockButton = app.buttons["group.unblockButton"]
        require(unblockButton, "Group unblock button should render after blocking")
        unblockButton.tap()

        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblocking the group must re-present the key sheet")
        keyRow.tap()

        // After the key scan the duration picker (also hoisted off the card) must present.
        let permanent = app.buttons["timedUnblock.permanent"]
        require(permanent, "Group unblock duration sheet should appear after key scan")
        permanent.tap()
        app.buttons["timedUnblock.confirm"].tap()

        require(app.buttons["group.blockButton"], "Group should be unblocked again")
    }

    func testCardsKeepWholeWordsAtTheLargestTextSize() throws {
        let app = launch([
            "-uiTestSeedSchedule", "-uiTestSeedGroupKey",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])

        app.mainTab("Schedules").tap()
        let days = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier IN %@", ["schedule.weekdayStrip", "schedule.weekdayChips"]))
            .firstMatch
        require(days, "The schedule card should render")
        let schedule = try screenLines()
        XCTAssertTrue(schedule.contains { $0.contains("Block") }, "\"Block\" should stay one word: \(schedule)")
        XCTAssertTrue(schedule.contains { $0.contains("Permanent") }, "\"Permanent\" should stay one word: \(schedule)")

        app.mainTab("Groups").tap()
        require(app.buttons["group.blockButton"], "The group card should render")
        let group = try screenLines()
        XCTAssertTrue(group.contains { $0.contains("Unblocked") }, "\"Unblocked\" should stay one word: \(group)")
    }

    func testGroupTimedUnblockRowKeepsWholeWordsAtTheLargestTextSize() throws {
        let app = launch([
            "-uiTestSeedGroupKey", "-uiTestStartBlocked", "-uiTestDefaultDuration", "900",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        app.mainTab("Groups").tap()

        let unblockButton = app.buttons["group.unblockButton"]
        require(unblockButton, "The group should start blocked")
        unblockButton.tap()
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblocking the group should ask for a key")
        keyRow.tap()

        require(app.buttons["Block Now"], "The group card should show the timed unblock")
        let lines = try screenLines()
        XCTAssertTrue(lines.contains { $0.contains("Block Now") }, "\"Block Now\" should stay on one line: \(lines)")
    }

    private func screenLines() throws -> [String] {
        sleep(1)
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    func testStatusShowsDailyLimitIconsInOneRow() {
        let app = launch(["-uiTestSeedUsageLimit"])
        let status = app.buttons["home.statusLink"]
        require(status, "Home should link to Status")
        status.tap()

        let row = app.descendants(matching: .any)["selectionIcons.row"].firstMatch
        require(row, "The daily limit should show its icons")
        let more = app.descendants(matching: .any)["selectionIcons.overflow"].firstMatch
        require(more, "Eight apps should end in a count of the ones that don't fit")
        XCTAssertLessThan(row.frame.height, more.frame.height * 1.5, "The icons should sit in one row, not a column")
    }

    func testCardIconRowsKeepTheOverflowCountReadableAtTheLargestTextSize() {
        let app = launch([
            "-uiTestCrowdedSelections", "-uiTestSeedGroupKey",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        app.mainTab("Groups").tap()

        let more = app.descendants(matching: .any)["selectionIcons.overflow"].firstMatch
        require(more, "Ten items should end in a count of the ones that don't fit")
        XCTAssertGreaterThanOrEqual(more.frame.width, more.frame.height * 0.9, "The count should not be squeezed")
        XCTAssertTrue(more.label.hasSuffix("more"), "VoiceOver should read the count: \(more.label)")
        let row = app.descendants(matching: .any)["selectionIcons.row"].firstMatch
        XCTAssertLessThanOrEqual(row.frame.maxX, app.windows.firstMatch.frame.maxX, "The row should fit on screen")
    }

    func testBlockWithoutKeyIsUsableAtTheLargestTextSize() {
        let app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        app.buttons["home.blockAll"].tap()

        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Choose Key should offer Block Without Key")
        bypass.tap()

        let confirm = app.buttons["keySelect.confirmBlockWithoutKey"]
        require(confirm, "The Block Without Key confirmation should show")
        for _ in 0..<4 where !confirm.isHittable { app.swipeUp() }
        XCTAssertTrue(confirm.isHittable, "Block Without Key should be reachable at the largest text size")
        confirm.tap()

        require(app.buttons["home.unblockAll"], "Blocking without a key should block")
    }

    func testScheduleCardShowsDayChipsWhenTheyFit() {
        let app = launch(["-uiTestSeedSchedule"])
        app.mainTab("Schedules").tap()

        require(app.descendants(matching: .any)["schedule.weekdayChips"], "The days should show as chips when they fit")
        XCTAssertFalse(app.descendants(matching: .any)["schedule.weekdayStrip"].exists)
    }

    func testScheduleCardShowsAWeekStripWhenDayChipsDontFit() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Day chips fit on iPad's wider cards at every text size")
        let app = launch([
            "-uiTestSeedSchedule",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ])
        app.mainTab("Schedules").tap()

        let strip = app.descendants(matching: .any)["schedule.weekdayStrip"]
        require(strip, "The days should switch to the week strip instead of breaking words")
        let weekdays = Calendar.current.weekdaySymbols[1...5]
        XCTAssertEqual(strip.label, weekdays.formatted(.list(type: .and)))
        XCTAssertFalse(app.descendants(matching: .any)["schedule.weekdayChips"].exists)
    }

    func testGroupDefaultDurationSkipsTheDurationSheet() {
        let app = launch(["-uiTestSeedGroupKey"])
        app.mainTab("Groups").tap()

        let group = app.staticTexts["Test Group"]
        require(group, "Seeded group should render")
        group.tap()

        let picker = app.buttons["groupForm.defaultDuration"]
        require(picker, "Edit Group should offer a default duration")
        picker.tap()
        if #available(iOS 18.0, *) {
            XCTAssertTrue(app.buttons["App Default (None)"].waitForExistence(timeout: timeout), "The menu should say what App Default is")
        }
        let fourHours = app.buttons["4 hours"]
        require(fourHours, "The menu should list the unblock durations")
        fourHours.tap()
        app.buttons["Update"].tap()

        let blockButton = app.buttons["group.blockButton"]
        require(blockButton, "Group block button should render")
        blockButton.tap()
        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Group block should offer bypass")
        bypass.tap()
        confirmBypass(app)

        let unblockButton = app.buttons["group.unblockButton"]
        require(unblockButton, "Group unblock button should render after blocking")
        unblockButton.tap()
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblocking the group should ask for a key")
        keyRow.tap()

        require(app.staticTexts["Timed Unblock"], "The group's default should start the unblock")
        XCTAssertFalse(app.buttons["timedUnblock.confirm"].exists, "The group's default should skip the duration sheet")
    }

    func testGroupDefaultDurationCanBeSetWhileBlocked() {
        let app = launch(["-uiTestSeedGroupKey", "-uiTestStartBlocked"])
        app.mainTab("Groups").tap()

        let group = app.staticTexts["Test Group"]
        require(group, "Seeded group should render")
        group.tap()

        let picker = app.buttons["groupForm.defaultDuration"]
        require(picker, "The blocked group should show its default duration")
        picker.tap()
        let fourHours = app.buttons["4 hours"]
        require(fourHours, "The menu should list the unblock durations")
        fourHours.tap()
        let chosen = app.buttons.matching(identifier: "groupForm.defaultDuration")
            .matching(NSPredicate(format: "label CONTAINS '4 hours' OR value CONTAINS '4 hours'"))
            .firstMatch
        require(chosen, "The default duration should be editable while blocked")
        app.buttons["Done"].tap()

        let unblockButton = app.buttons["group.unblockButton"]
        require(unblockButton, "The group should still be blocked")
        unblockButton.tap()
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblocking the group should ask for a key")
        keyRow.tap()

        require(app.staticTexts["Timed Unblock"], "The default set while blocked should start the unblock")
        XCTAssertFalse(app.buttons["timedUnblock.confirm"].exists, "The default set while blocked should skip the duration sheet")
    }

    func testFailedDefaultDurationUnblockShowsError() {
        let app = launch(["-uiTestDefaultDuration", "900", "-uiTestTimedUnblockFails"])
        blockViaBypass(app)

        app.buttons["home.unblockAll"].tap()
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblock should require choosing the registered key")
        keyRow.tap()

        dismissUnblockFailure(app)
        require(app.buttons["home.unblockAll"], "Apps should stay blocked")
    }

    func testDefaultDurationUnblockAtTheTimerLimitSaysItMayEndLate() {
        let app = launch(["-uiTestDefaultDuration", "900", "-uiTestTimerLimitReached", "-uiTestSeedSchedule"])
        blockViaBypass(app)

        app.buttons["home.unblockAll"].tap()
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblock should require choosing the registered key")
        keyRow.tap()

        requireMayEndLateAlert(app)
        require(app.staticTexts["Timed Unblock Active"], "The timed unblock should still start")
    }

    func testDurationSheetUnblockAtTheTimerLimitSaysItMayEndLate() {
        let app = launch(["-uiTestTimerLimitReached", "-uiTestSeedSchedule"])
        blockViaBypass(app)

        app.buttons["home.unblockAll"].tap()
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblock should require choosing the registered key")
        keyRow.tap()
        let confirm = app.buttons["timedUnblock.confirm"]
        require(confirm, "Timed unblock sheet should appear")
        confirm.tap()

        requireMayEndLateAlert(app)
        require(app.staticTexts["Timed Unblock Active"], "The timed unblock should still start")
    }

    private func requireMayEndLateAlert(_ app: XCUIApplication) {
        let alert = app.alerts["Unblocked"]
        require(alert, "An unblock without its own iOS timer should say so")
        XCTAssertTrue(
            alert.staticTexts[
                "iOS only tracks 20 schedules and timers at once, so this unblock may end up to 30 minutes late."
            ].exists,
            "The alert should explain why the unblock may end late"
        )
        alert.buttons["OK"].tap()
    }

    func testFailedDefaultDurationGroupUnblockShowsError() {
        let app = launch(["-uiTestSeedGroupKey", "-uiTestDefaultDuration", "900", "-uiTestTimedUnblockFails"])
        app.mainTab("Groups").tap()

        let blockButton = app.buttons["group.blockButton"]
        require(blockButton, "Group block button should render")
        blockButton.tap()
        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Group block should offer bypass")
        bypass.tap()
        confirmBypass(app)

        let unblockButton = app.buttons["group.unblockButton"]
        require(unblockButton, "Group unblock button should render after blocking")
        unblockButton.tap()
        let keyRow = app.buttons["keySelect.row.QR"]
        require(keyRow, "Unblocking the group should ask for a key")
        keyRow.tap()

        dismissUnblockFailure(app)
        require(unblockButton, "The group should stay blocked after a failed unblock")
    }

    func testFailedUnlockLinkShowsError() throws {
        let app = launch(["-uiTestSeedGroupKey", "-uiTestTimedUnblockFails", "-uiTestSlowScan"])
        let groupID = "6E0A1C9B-2D4F-4B7A-9C3E-5F8D1A2B3C4D"

        app.open(try XCTUnwrap(URL(string: "normal://block?group=\(groupID)")))
        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Block link should offer bypass")
        bypass.tap()
        confirmBypass(app)
        require(app.buttons["group.unblockButton"], "Group should be blocked")

        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "normal://unlock?group=\(groupID)&duration=3600&key=QR")))

        dismissUnblockFailure(app)
        require(app.buttons["group.unblockButton"], "The failed link should leave the group blocked")
    }

    func testUnlockLinkDuringBypassConfirmationFallsBackToKeySelection() throws {
        let app = launch(["-uiTestSeedGroupKey", "-uiTestTimedUnblockFails"])
        let groupID = "6E0A1C9B-2D4F-4B7A-9C3E-5F8D1A2B3C4D"

        app.open(try XCTUnwrap(URL(string: "normal://block?group=\(groupID)")))
        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Block link should offer bypass")
        bypass.tap()
        let confirm = app.buttons["keySelect.confirmBlockWithoutKey"]
        require(confirm, "Bypass confirmation should appear")

        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "normal://unlock?group=\(groupID)&duration=3600")))

        XCTAssertTrue(confirm.waitForNonExistence(timeout: timeout), "Unlock link should dismiss the bypass confirmation")
        require(app.buttons["keySelect.row.QR"], "Unlock link should ask for a key")
        XCTAssertFalse(bypass.exists, "Unlock should not offer a keyless path")
        XCTAssertTrue(app.buttons["group.blockButton"].exists, "Group state should be untouched")

        app.buttons["keySelect.row.QR"].tap()
        dismissUnblockFailure(app)
    }

    private func dismissUnblockFailure(_ app: XCUIApplication) {
        let alert = app.alerts["Couldn't Unblock"]
        require(alert, "A failed unblock should say so")
        alert.buttons["OK"].tap()
    }

    func testUnlockLinkWithQRKeySkipsKeyPicker() throws {
        let app = launch(["-uiTestSeedGroupKey"])
        let groupID = "6E0A1C9B-2D4F-4B7A-9C3E-5F8D1A2B3C4D"

        app.open(try XCTUnwrap(URL(string: "normal://block?group=\(groupID)")))
        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Block link should offer bypass")
        bypass.tap()
        confirmBypass(app)
        require(app.buttons["group.unblockButton"], "Group should be blocked")

        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "normal://unlock?group=\(groupID)&duration=3600&key=QR")))

        require(app.buttons["Block Now"], "A requested QR key should scan without waiting on the key picker")
    }

    func testSeededScheduleAppears() {
        let app = launch(["-uiTestSeedSchedule"])

        app.mainTab("Schedules").tap()
        require(app.staticTexts["Test Schedule"], "Seeded schedule card should render")
        XCTAssertEqual(
            app.switches["schedule.enabledToggle"].label, "Test Schedule", "VoiceOver should say which schedule the switch controls"
        )
    }

    func testReenablingWebsitesChecksSitesKeptDuringAppRepairsAndScheduleEdits() {
        let app = launch([
            "-uiTestSeedSchedule", "-uiTestSeedGroupKey", "-uiTestHiddenWebsite", "-uiTestReplacedSelection",
        ])
        app.mainTab("Schedules").tap()
        app.staticTexts["Test Schedule"].tap()
        app.buttons["Update"].tap()
        app.mainTab("Groups").tap()
        app.staticTexts["Test Group"].tap()
        app.cells.buttons.firstMatch.tap()
        app.buttons["Done"].tap()
        require(app.buttons["group.blockButton"], "Choosing an available app should repair the group")
        app.staticTexts["Test Group"].tap()
        app.buttons["Update"].tap()

        app.buttons["nav.settings"].tap()
        app.swipeUp()
        let toggle = app.switches["Enable Custom Websites"]
        tapSwitch(toggle)
        requireValue("1", of: toggle, "Custom Websites should be on again")
        app.buttons["Close"].tap()

        require(app.staticTexts["Needs Update"], "The repaired group should still have its missing website")
        app.mainTab("Schedules").tap()
        require(app.staticTexts["OFF"], "The retained website is missing from App Select")
    }

    func testCustomWebsitesCannotBeTurnedOffWhileOnlyAppsAreBlocked() {
        let app = launch(["-uiTestCustomDomains", "-uiTestStartBlocked"])
        app.buttons["nav.settings"].tap()
        require(app.switches["Prevent App Deletion on Block All"], "Settings should open")
        let toggle = app.switches["Enable Custom Websites"]
        for _ in 0..<4 where !toggle.exists { app.swipeUp() }
        require(toggle, "Settings should show the Custom Websites toggle")
        XCTAssertEqual(toggle.value as? String, "1", "Starts on")
        XCTAssertFalse(toggle.isEnabled, "Turning off should be unavailable while apps are blocked")
    }

    func testDeletingAWebsiteAsksFirstWhileAScheduleUsesIt() {
        let app = launch(["-uiTestSeedSchedule", "-uiTestCustomDomains", "-uiTestCrowdedSelections"])
        app.mainTab("App Select").tap()
        app.buttons["appSelect.customDomainsLink"].tap()

        let website = app.buttons["customDomains.delete.apple.com"]
        require(website, "The seeded website should be listed")
        app.cells.containing(.button, identifier: website.identifier).firstMatch.swipeLeft()
        app.buttons["Delete"].tap()
        require(app.alerts["Delete Website?"], "Normal should ask, because the schedule turns off")
        app.alerts.buttons["Cancel"].tap()

        website.tap()
        require(app.alerts["Delete Website?"], "Cancel should keep the website")
        app.alerts.buttons["Delete"].tap()
        XCTAssertTrue(website.waitForNonExistence(timeout: timeout), "Delete should remove the website")

        let other = app.buttons["customDomains.delete.bbc.com"]
        other.tap()
        XCTAssertTrue(other.waitForNonExistence(timeout: timeout), "The schedule is off now, so Normal should not ask")
    }

    func testBlockLinkOpensTheStaleGroupWithoutOfferingABlock() throws {
        let app = launch(["-uiTestSeedGroupKey", "-uiTestCustomDomains", "-uiTestWebsitesOnly"])
        app.open(try XCTUnwrap(URL(string: "normal://block?group=6E0A1C9B-2D4F-4B7A-9C3E-5F8D1A2B3C4D")))

        require(app.staticTexts["Needs Update"], "The link should open the group that needs an update")
        XCTAssertFalse(app.buttons["keySelect.blockWithoutKey"].exists)
    }

    func testWebsiteOnlyScheduleCanBeCreated() {
        let app = launch(["-uiTestCustomDomains", "-uiTestWebsitesOnly"])

        app.mainTab("Schedules").tap()
        let add = app.buttons["Add Schedule"]
        require(add, "Schedules should allow adding when only Custom Websites are selected")
        XCTAssertTrue(add.isEnabled, "Add Schedule should be enabled for website-only selections")
        add.tap()

        let nameField = app.textFields["schedule.nameField"]
        require(nameField, "New Schedule form should open")
        nameField.tap()
        nameField.typeText("Web Only")

        let websitesLink = app.buttons["customDomains.subsetLink"]
        require(websitesLink, "Custom Domains picker should appear")
        websitesLink.tap()

        let domainRow = app.buttons["customDomains.row.example.com"]
        require(domainRow, "Seeded custom domain should be selectable")
        domainRow.tap()

        app.navigationBars["Custom Domains"].buttons.element(boundBy: 0).tap()
        let save = app.buttons["Save"]
        require(save, "Save button should be reachable")
        XCTAssertTrue(save.isEnabled, "Save should enable once a custom website is selected")
        save.tap()

        require(app.staticTexts["Web Only"], "Saved website-only schedule should appear in Schedules")
        require(
            app.descendants(matching: .any)["selectionIcons.row"].firstMatch,
            "The card should show the saved website"
        )
    }

    func testWebsiteOnlyItemsStayEditableWhileWebsitesAreOff() {
        let app = launch(["-uiTestSeedGroupKey", "-uiTestSeedSchedule", "-uiTestHiddenWebsite", "-uiTestWebsitesOnly"])

        for (tab, card, hint, field) in [
            ("Groups", "Test Group", "Turn on Custom Websites in Settings to block this group.", "Group Name"),
            ("Schedules", "Test Schedule", "Turn on Custom Websites in Settings to use this schedule.", "schedule.nameField"),
        ] {
            app.mainTab(tab).tap()
            require(app.staticTexts[card], "The seeded card should appear")
            app.staticTexts[card].tap()
            let name = app.textFields[field]
            require(name, "The form should open")
            name.tap()
            name.typeText(" 2")
            app.buttons["Update"].tap()
            require(app.staticTexts["\(card) 2"], "The new name should be saved")
            require(app.staticTexts[hint], "The card should still have its website and say how to use it")
        }
    }

    func testWebsiteCanBeSelectedByTappingBesideItsName() {
        let app = launch(["-uiTestCustomDomains", "-uiTestWebsitesOnly"])

        app.mainTab("Schedules").tap()
        let add = app.buttons["Add Schedule"]
        require(add, "Schedules should offer to add one")
        add.tap()
        let websitesLink = app.buttons["customDomains.subsetLink"]
        require(websitesLink, "Custom Domains picker should appear")
        websitesLink.tap()

        let domainRow = app.buttons["customDomains.row.example.com"]
        require(domainRow, "Seeded custom domain should be selectable")
        domainRow.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()

        app.navigationBars["Custom Domains"].buttons.element(boundBy: 0).tap()
        require(websitesLink, "The form should return")
        XCTAssertEqual(websitesLink.label, "Custom Domains, 1", "Tapping the empty part of the row should select the website")
    }

    func testAppRowsTellVoiceOverWhetherTheyAreSelected() {
        let app = launch(["-uiTestSeedGroupKey"])

        app.mainTab("Groups").tap()
        let card = app.staticTexts["Test Group"]
        require(card, "Seeded group card should render")
        card.tap()
        let selectApps = app.buttons["Select Apps, 1"]
        require(selectApps, "The group form should show its app count")
        selectApps.tap()

        let rows = app.buttons.matching(identifier: "selectApps.row")
        let selected = rows.matching(NSPredicate(format: "isSelected == true"))
        let other = rows.matching(NSPredicate(format: "isSelected == false")).firstMatch
        require(other, "The app list should show an app that is not selected")
        XCTAssertEqual(selected.count, 1, "VoiceOver should say which app is selected")
        XCTAssertFalse(other.label.contains("Circle"), "VoiceOver should not read the empty circle")
        other.tap()
        XCTAssertEqual(selected.count, 2, "VoiceOver should say that the tapped app is selected too")
    }

    func testWebsiteIconsOnCardsTellVoiceOverTheWebsite() {
        let app = launch(["-uiTestSeedGroupKey", "-uiTestCrowdedSelections", "-uiTestCustomDomains"])

        app.mainTab("Groups").tap()
        let icons = app.descendants(matching: .any)["selectionIcons.row"].firstMatch
        require(icons, "The group card should show its icons")
        XCTAssertTrue(
            icons.descendants(matching: .any)["apple.com"].exists, "VoiceOver should read the website, not its first letter"
        )
    }

    func testDuplicateScheduleAddsDisabledCopy() {
        let app = launch(["-uiTestSeedSchedule"])

        app.mainTab("Schedules").tap()
        let original = app.staticTexts["Test Schedule"]
        require(original, "Seeded schedule card should render")
        original.press(forDuration: 1)

        let duplicate = app.buttons["Duplicate"]
        require(duplicate, "Schedule context menu should offer Duplicate")
        duplicate.tap()

        require(app.staticTexts["Test Schedule Copy"], "Duplicate should add a copy named after the original")
        let toggles = app.switches.matching(identifier: "schedule.enabledToggle")
        XCTAssertEqual(toggles.count, 2, "Original and copy should both be listed")
        XCTAssertEqual(toggles.element(boundBy: 0).value as? String, "1", "Original should stay enabled")
        XCTAssertEqual(toggles.element(boundBy: 1).value as? String, "0", "Copy should start disabled, below the original")
    }

    func testDuplicateScheduleUnavailableWhileBlocked() {
        let app = launch(["-uiTestSeedSchedule", "-uiTestStartBlocked"])

        app.mainTab("Schedules").tap()
        let original = app.staticTexts["Test Schedule"]
        require(original, "Seeded schedule card should render")
        original.press(forDuration: 1)

        let duplicate = app.buttons["Duplicate"]
        require(duplicate, "Schedule context menu should list Duplicate")
        XCTAssertFalse(duplicate.isEnabled, "Duplicate should be unavailable while apps are blocked")
    }

    func testNeedsSyncScheduleOpensReadOnlyWhenBlocked() {
        let app = launch([
            "-uiTestSeedSchedule", "-uiTestCustomDomains", "-uiTestCrowdedSelections",
            "-uiTestWebsitesOnly", "-uiTestStartBlocked",
        ])

        app.mainTab("Schedules").tap()
        let card = app.staticTexts["Test Schedule"]
        require(card, "Seeded schedule card should render")
        require(app.staticTexts["OFF"], "A schedule with missing websites should be off on launch")
        card.tap()

        require(app.navigationBars["Schedule"], "Needs-sync schedule should open read-only while blocked")

        app.buttons["customDomains.subsetLink"].tap()
        let website = app.buttons["customDomains.row.apple.com"]
        require(website, "The schedule should still show a saved website removed from App Select")
        XCTAssertFalse(website.isEnabled, "The saved website must be read-only while blocked")
    }

    func testScheduleAndItsWebsitesAreReadOnlyWithoutAGlobalKey() {
        let app = launch(["-uiTestNoKeys", "-uiTestSeedSchedule", "-uiTestCustomDomains", "-uiTestWebsitesOnly"])

        app.mainTab("Schedules").tap()
        let card = app.staticTexts["Test Schedule"]
        require(card, "Seeded schedule card should render")
        card.tap()

        let websitesLink = app.buttons["customDomains.subsetLink"]
        require(websitesLink, "Schedule form should open when tapping card without a global key")
        websitesLink.tap()

        let domainRow = app.buttons["customDomains.row.example.com"]
        require(domainRow, "The user can inspect the schedule's websites")
        XCTAssertFalse(domainRow.isEnabled, "Changing a website requires a global key")
        require(app.staticTexts["Add a key in the Keys tab to manage schedules."], "Explain how to enable editing")

        app.navigationBars["Custom Domains"].buttons.element(boundBy: 0).tap()
        let done = app.navigationBars["Schedule"].buttons["Done"]
        require(done, "The schedule should stay read-only after inspecting its websites")
        XCTAssertFalse(app.buttons["Update"].exists)
        app.swipeUp()
        XCTAssertFalse(app.buttons["Delete Schedule"].exists)
        done.tap()
        require(card, "Done should return to the existing schedule")
    }

    func testTogglingScheduleShowsNoticeAtActivityLimit() {
        let app = launch(["-uiTestSeedSchedule", "-uiTestTimerLimitReached"])

        app.mainTab("Schedules").tap()
        let toggle = app.switches["schedule.enabledToggle"]
        require(toggle, "Schedule enable toggle should exist")

        toggle.tap()
        let disable = app.buttons["Disable"]
        require(disable, "Disable confirmation should appear")
        disable.tap()

        toggle.tap()
        let enable = app.buttons["Enable"]
        require(enable, "Enable confirmation should appear")
        enable.tap()

        require(app.alerts["Schedule Notice"], "Activity limit error should present the Schedule Notice alert")
    }

    func testBypassConfirmationSkippedWhenSettingIsOn() {
        let app = launch(["-uiTestSkipBypassConfirm"])

        app.buttons["home.blockAll"].tap()
        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Choose-key sheet with bypass should appear")
        bypass.tap()

        require(app.staticTexts["All Selected Apps Blocked"], "Bypass should block without confirming")
        XCTAssertFalse(
            app.buttons["keySelect.confirmBlockWithoutKey"].exists,
            "Confirmation sheet should be skipped"
        )
    }

    func testDontShowAgainTurnsOnTheSettingsToggle() {
        let app = launch()

        app.buttons["home.blockAll"].tap()
        let bypass = app.buttons["keySelect.blockWithoutKey"]
        require(bypass, "Choose-key sheet with bypass should appear")
        bypass.tap()

        let dontShowAgain = app.buttons["keySelect.dontShowAgain"]
        require(dontShowAgain, "Confirmation sheet should offer 'Don't show this again'")
        dontShowAgain.tap()
        confirmBypass(app)

        require(app.staticTexts["All Selected Apps Blocked"], "Apps should be blocked after bypass")

        let settings = app.buttons["nav.settings"]
        require(settings, "Settings button should exist")
        settings.tap()

        let toggle = app.switches["Skip Block Without Key Confirmation"]
        require(toggle, "Settings should expose the linked toggle")
        XCTAssertEqual(toggle.value as? String, "1", "Ticking the box should turn the setting on")
    }
}
