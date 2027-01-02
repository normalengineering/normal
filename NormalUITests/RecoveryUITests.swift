import XCTest

final class RecoveryUITests: XCTestCase {
    private let timeout: TimeInterval = 20

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestMode", "-uiTestSkipOnboarding"] + extra
        app.launch()
        return app
    }

    private func require(_ element: XCUIElement, _ message: String) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), message)
    }

    private func saveScannedKey(_ name: String, in app: XCUIApplication) {
        let field = app.textFields["key.nameField"]
        require(field, "New Key sheet should open")
        field.tap()
        field.typeText(name)
        app.buttons["key.scanButton"].tap()
        require(app.staticTexts["Key Linked"], "Stubbed scanner should link the key")
        app.buttons["key.saveButton"].tap()
    }

    private func leaveAndReturn(to app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: timeout), "The app should go to the background")
        app.activate()
    }

    private func openEmergencyTab(_ app: XCUIApplication) {
        let settings = app.buttons["nav.settings"]
        require(settings, "Settings button should exist")
        settings.tap()
        let emergencyTab = app.tabBars.buttons["Emergency"]
        require(emergencyTab, "Settings should have an Emergency tab")
        emergencyTab.tap()
    }

    func testEmergencyUnblockRescuesNoKeyBlockedUser() {
        let app = launch(["-uiTestNoKeys", "-uiTestStartBlocked"])

        require(app.staticTexts["All Selected Apps Blocked"], "Should start blocked")
        XCTAssertEqual(
            app.switches["home.preventDeleteToggle"].value as? String, "1",
            "Start with app-deletion prevented (the locked-out state)"
        )

        openEmergencyTab(app)
        require(app.staticTexts["3 of 3 remaining"], "Three emergency unblocks to start")

        app.buttons["emergency.unblockButton"].tap()
        let confirm = app.alerts.buttons["Unblock All Apps"]
        require(confirm, "Confirmation alert should appear")
        confirm.tap()
        let ok = app.alerts.buttons["OK"]
        require(ok, "Success alert should appear")
        ok.tap()

        require(app.staticTexts["2 of 3 remaining"], "A use should be consumed")
        app.buttons["Close"].tap()

        require(app.staticTexts["No Active Blocks"], "Emergency unblock must clear all blocks")
        XCTAssertEqual(
            app.switches["home.preventDeleteToggle"].value as? String, "0",
            "Emergency unblock must re-enable app deletion (the escape hatch)"
        )
    }

    func testNoKeysUnblockAlertIsDismissibleNotBricking() {
        let app = launch(["-uiTestNoKeys", "-uiTestStartBlocked"])

        require(app.staticTexts["All Selected Apps Blocked"], "Should start blocked")
        app.buttons["home.unblockAll"].tap()

        let alert = app.alerts["Add a Key First"]
        require(alert, "No-keys unblock attempt must surface a recoverable alert")
        alert.buttons["Not Now"].tap()

        XCTAssertTrue(
            app.staticTexts["All Selected Apps Blocked"].waitForExistence(timeout: timeout),
            "Dismissing the alert returns to a usable screen, not a dead end"
        )
    }

    func testBlockingWithoutKeysOffersTheKeysTab() {
        let app = launch(["-uiTestNoKeys"])

        let blockAll = app.buttons["home.blockAll"]
        require(blockAll, "Block All should show without a key")
        blockAll.tap()

        let alert = app.alerts["Add a Key First"]
        require(alert, "Blocking without a key should explain why")
        alert.buttons["Go to Keys"].tap()

        require(app.staticTexts["No Keys Yet"], "Go to Keys should open the Keys tab")
    }

    func testBlockingWorksAfterAddingAKeyFromTheAlert() {
        let app = launch(["-uiTestNoKeys"])

        app.buttons["home.blockAll"].tap()
        let alert = app.alerts["Add a Key First"]
        require(alert, "Blocking without a key should explain why")
        alert.buttons["Go to Keys"].tap()

        let addButton = app.buttons["keys.addButton"]
        require(addButton, "Go to Keys should open the Keys tab")
        addButton.tap()
        saveScannedKey("Test Key", in: app)
        require(app.staticTexts["Test Key"], "Saved key should appear in the keys list")

        app.mainTab("Home").tap()
        app.buttons["home.blockAll"].tap()
        require(app.buttons["keySelect.blockWithoutKey"], "Block should open the key sheet once a key exists")
    }

    func testBlockingAgainAfterNotNowShowsTheAlertAgain() {
        let app = launch(["-uiTestNoKeys"])

        app.buttons["home.blockAll"].tap()
        let alert = app.alerts["Add a Key First"]
        require(alert, "Blocking without a key should explain why")
        alert.buttons["Not Now"].tap()

        app.buttons["home.blockAll"].tap()
        require(app.alerts["Add a Key First"], "Tapping Block again should show the alert again")
    }

    func testBlockingAllWithOnlyGroupKeysExplainsWhy() {
        let app = launch(["-uiTestNoKeys", "-uiTestSeedGroupKey"])

        let blockAll = app.buttons["home.blockAll"]
        require(blockAll, "Block All should show with only group keys")
        blockAll.tap()

        let alert = app.alerts["Add a Key First"]
        require(alert, "Blocking all apps with only group keys should explain why")
        XCTAssertTrue(
            alert.staticTexts["Group keys only unblock their own group. Add a key in the Keys tab to block."].exists,
            "The alert should say group keys aren't enough"
        )
        alert.buttons["Not Now"].tap()

        XCTAssertTrue(blockAll.waitForExistence(timeout: timeout), "Not Now should stay on Home")
    }

    func testGroupWithOnlyItsOwnKeyRequiresGlobalKeyToBlock() {
        let app = launch(["-uiTestNoKeys", "-uiTestSeedGroupKey"])

        app.mainTab("Groups").tap()
        let block = app.buttons["group.blockButton"]
        require(block, "Seeded group should show a Block button")
        block.tap()

        let alert = app.alerts["Add a Key First"]
        require(alert, "Blocking a group without a global key should explain why")
        XCTAssertTrue(
            alert.staticTexts["Group keys only unblock their own group. Add a key in the Keys tab to block."].exists,
            "The alert should require a global key before blocking"
        )
        alert.buttons["Go to Keys"].tap()

        require(app.staticTexts["No Keys Yet"], "Go to Keys should open the Keys tab")
    }

    func testGroupsWithoutKeysLinkToTheKeysTab() {
        let app = launch(["-uiTestNoKeys"])

        app.mainTab("Groups").tap()
        let goToKeys = app.buttons["Go to Keys"]
        require(goToKeys, "The No Keys screen should link to the Keys tab")
        goToKeys.tap()

        require(app.staticTexts["No Keys Yet"], "Go to Keys should open the Keys tab")
    }

    func testGroupCannotBeEditedOrDeletedWithoutGlobalKey() {
        let app = launch(["-uiTestNoKeys", "-uiTestSeedGroupKey"])

        app.mainTab("Groups").tap()
        require(
            app.staticTexts["Add a key in the Keys tab to manage groups."],
            "Groups tab should explain that a global key is needed to manage groups"
        )
        app.staticTexts["Test Group"].tap()

        require(app.buttons["Done"], "Existing group should open read-only without a global key")
        XCTAssertFalse(app.buttons["Update"].exists, "Update should not appear in read-only mode")
        XCTAssertFalse(app.buttons["Delete Group"].exists, "Delete Group should not appear in read-only mode")
    }

    func testWebsiteOnlyGroupKeepsItsKeyWhenChoosingWebsites() {
        let app = launch(["-uiTestCustomDomains", "-uiTestWebsitesOnly"])

        app.mainTab("Groups").tap()
        let create = app.buttons["Create Group"]
        require(create, "Website-only selection should allow creating a group")
        create.tap()

        let nameField = app.textFields["Group Name"]
        require(nameField, "New Group form should open")
        nameField.tap()
        nameField.typeText("Websites")

        let add = app.buttons["Add Key"]
        if !add.exists || !add.isHittable { app.swipeUp() }
        add.tap()
        saveScannedKey("Desk", in: app)
        require(app.staticTexts["Desk"], "The draft group should include its key")

        let domainsLink = app.buttons["customDomains.subsetLink"]
        if !domainsLink.exists || !domainsLink.isHittable { app.swipeDown() }
        require(domainsLink, "Custom Domains picker link should appear")
        domainsLink.tap()

        let domainRow = app.buttons["customDomains.row.example.com"]
        require(domainRow, "Main selection domain should be selectable")
        domainRow.tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()

        let save = app.buttons["Save"]
        require(save, "Save button should be visible")
        XCTAssertTrue(save.isEnabled, "Website-only group should be savable")
        save.tap()

        require(app.staticTexts["Websites"], "Saved website-only group should appear in Groups")
        app.mainTab("Keys").tap()
        let groupKeys = app.buttons["keys.groupKeysLink"]
        require(groupKeys, "The group key should survive website selection")
        groupKeys.tap()
        require(app.staticTexts["Desk"], "The saved group should still have its key")
    }

    private func openNewGroup(addingKey name: String) -> XCUIApplication {
        let app = launch([])

        app.mainTab("Groups").tap()
        let create = app.buttons["Create Group"]
        require(create, "Groups should offer to create one")
        create.tap()
        let add = app.buttons["Add Key"]
        require(app.textFields["Group Name"], "New Group form should open")
        if !add.exists || !add.isHittable { app.swipeUp() }
        add.tap()
        saveScannedKey(name, in: app)
        require(app.staticTexts[name], "The draft group should include its key")
        return app
    }

    func testDeletingANewGroupsKeyKeepsTheFormOpen() {
        let app = openNewGroup(addingKey: "Desk")

        app.staticTexts["Desk"].tap()
        let delete = app.buttons["key.deleteButton"]
        require(delete, "The draft key should open")
        delete.tap()
        app.alerts.buttons["Delete"].tap()

        XCTAssertTrue(app.staticTexts["Desk"].waitForNonExistence(timeout: timeout), "The form should no longer list the key")
        require(app.navigationBars["New Group"], "The form should stay open")
    }

    func testSwipingAwayANewGroupsKeyDoesNotAsk() {
        let app = openNewGroup(addingKey: "Desk")

        app.cells.containing(.staticText, identifier: "Desk").firstMatch.swipeLeft()
        app.buttons["Delete"].tap()

        XCTAssertTrue(app.staticTexts["Desk"].waitForNonExistence(timeout: timeout), "The form should no longer list the key")
        require(app.navigationBars["New Group"], "The form should stay open")
    }

    func testCancellingANewGroupDiscardsItsDraftKey() {
        let app = openNewGroup(addingKey: "Desk")

        app.buttons["Cancel"].tap()

        app.mainTab("Keys").tap()
        require(app.staticTexts["Test Key"], "The global key should stay")
        XCTAssertFalse(app.buttons["keys.groupKeysLink"].exists, "Cancelling should not leave a group key behind")
    }

    func testSchedulesWithoutKeysLinkToTheKeysTab() {
        let app = launch(["-uiTestNoKeys"])

        app.mainTab("Schedules").tap()
        let goToKeys = app.buttons["Go to Keys"]
        require(goToKeys, "The No Keys screen should link to the Keys tab")
        goToKeys.tap()

        require(app.staticTexts["No Keys Yet"], "Go to Keys should open the Keys tab")
    }

    func testGoToKeysFromSettingsClosesSettings() {
        let app = launch(["-uiTestNoKeys"])

        app.buttons["nav.settings"].tap()
        let toggle = app.switches["settings.blockAdultContentToggle"]
        require(toggle, "Settings should show the adult content toggle")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()

        let alert = app.alerts["Add a Key First"]
        require(alert, "Turning on a filter without a key should explain why")
        alert.buttons["Go to Keys"].tap()

        XCTAssertTrue(toggle.waitForNonExistence(timeout: timeout), "Go to Keys should close Settings")
        require(app.staticTexts["No Keys Yet"], "Go to Keys should open the Keys tab")
    }

    func testEmergencyUnblockDisablesAfterThreeUses() {
        let app = launch([])

        openEmergencyTab(app)
        for use in 1...3 {
            let button = app.buttons["emergency.unblockButton"]
            require(button, "Emergency button available on use \(use)")
            XCTAssertTrue(button.isEnabled, "Still enabled before use \(use)")
            button.tap()
            app.alerts.buttons["Unblock All Apps"].tap()
            app.alerts.buttons["OK"].tap()
        }

        require(app.staticTexts["0 of 3 remaining"], "All uses consumed")
        XCTAssertFalse(
            app.buttons["emergency.unblockButton"].isEnabled,
            "Emergency unblock disables when exhausted"
        )
    }

    func testEmergencyUnblockDisablesSchedules() {
        let app = launch(["-uiTestSeedSchedule"])

        app.mainTab("Schedules").tap()
        let toggle = app.switches["schedule.enabledToggle"]
        require(toggle, "Seeded schedule toggle should exist")
        XCTAssertEqual(toggle.value as? String, "1", "Seeded schedule starts enabled")

        openEmergencyTab(app)
        app.buttons["emergency.unblockButton"].tap()
        app.alerts.buttons["Unblock All Apps"].tap()
        app.alerts.buttons["OK"].tap()
        app.buttons["Close"].tap()

        app.mainTab("Schedules").tap()
        XCTAssertEqual(
            app.switches["schedule.enabledToggle"].value as? String, "0",
            "Emergency unblock must toggle schedules off so they can't re-block"
        )
    }

    func testLegacyKeyWithoutScanKindShowsQRCodeLabel() {
        let app = launch([])

        app.mainTab("Keys").tap()
        require(app.staticTexts["Test Key"].firstMatch, "Seeded key card should be visible")
        require(
            app.staticTexts["QR Code"].firstMatch,
            "A key created without a recorded scan kind (the upgrade case) must default to 'QR Code'"
        )
    }

    func testTappingBesideTheKeyTypeExplainsWhyItCannotChange() {
        let app = launch([])

        app.mainTab("Keys").tap()
        let card = app.staticTexts["Test Key"].firstMatch
        require(card, "Seeded key card should be visible")
        card.tap()
        let keyType = app.buttons["QR Code / Barcode"]
        require(keyType, "The key form should show the key's type")
        keyType.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()

        require(app.alerts["Can't Change Key Type"], "Tapping the empty part of the row should show the explanation")
    }

    func testCannotDeleteLastKey() {
        let app = launch([])

        app.mainTab("Keys").tap()
        let card = app.staticTexts["Test Key"].firstMatch
        require(card, "The single seeded key card should be visible")
        card.press(forDuration: 1.3)

        let delete = app.buttons["Delete"].firstMatch
        require(delete, "Context menu should offer Delete")
        delete.tap()

        require(
            app.alerts["Can't Delete Key"],
            "Deleting the last key must be blocked so unblock stays possible"
        )
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["Test Key"].firstMatch.exists, "Key must still exist")
    }

    func testLeavingTheAppKeepsUnsavedKeyChanges() {
        let app = launch([])

        app.mainTab("Keys").tap()
        app.staticTexts["Test Key"].tap()
        let name = app.textFields["key.nameField"]
        require(name, "The key form should open")
        name.tap()
        name.typeText(" 2")
        leaveAndReturn(to: app)
        app.buttons["key.saveButton"].tap()

        require(app.staticTexts["Test Key 2"], "The new name should survive leaving the app")
    }

    func testLeavingTheAppKeepsUnsavedScheduleChanges() {
        let app = launch(["-uiTestSeedSchedule"])

        app.mainTab("Schedules").tap()
        app.staticTexts["Test Schedule"].tap()
        let name = app.textFields["schedule.nameField"]
        require(name, "The schedule form should open")
        name.tap()
        name.typeText(" 2")
        leaveAndReturn(to: app)

        require(name, "The form should stay open")
        XCTAssertEqual(name.value as? String, "Test Schedule 2", "The new name should survive leaving the app")
    }

    func testLeavingTheAppKeepsUnsavedGroupAndKeyChanges() {
        let app = launch(["-uiTestSeedGroupKey"])

        app.mainTab("Groups").tap()
        app.staticTexts["Test Group"].tap()
        let groupName = app.textFields["Group Name"]
        require(groupName, "The group form should open")
        groupName.tap()
        groupName.typeText(" 2\n")
        let key = app.staticTexts["Group Key"]
        for _ in 0..<5 where !(key.exists && key.isHittable) { app.swipeUp() }
        key.tap()
        let keyName = app.textFields["key.nameField"]
        require(keyName, "The key form should open")
        keyName.tap()
        keyName.typeText(" 2")
        leaveAndReturn(to: app)
        app.buttons["key.saveButton"].tap()

        require(app.staticTexts["Group Key 2"], "The key's new name should survive leaving the app")
        app.buttons["Update"].tap()
        require(app.staticTexts["Test Group 2"], "The group's new name should survive leaving the app")
    }

    func testFirstGlobalKeyCanBeAddedWhileBlocked() {
        let app = launch(["-uiTestNoKeys", "-uiTestSeedGroupKey", "-uiTestStartBlocked"])

        app.mainTab("Keys").tap()
        let addButton = app.buttons["keys.addButton"]
        require(addButton, "Keys tab should show Add Key")
        XCTAssertTrue(addButton.isEnabled, "Adding a first global key must remain allowed while blocked")
        addButton.tap()

        saveScannedKey("Recovery Key", in: app)

        require(app.staticTexts["Recovery Key"].firstMatch, "First global key should save while blocked")
        require(
            app.staticTexts["Unblock all apps to add or delete keys."],
            "Keys tab should lock adding more keys once a global key exists"
        )
        XCTAssertFalse(app.buttons["keys.addButton"].isEnabled, "Add Key should disable after saving the first global key")
    }

    func testHomeCanClearBlocksOutsideTheCurrentSelection() {
        let app = launch(["-uiTestReplacedSelection", "-uiTestStartBlocked"])
        let unblock = app.buttons["home.unblockAll"]
        require(unblock, "Home must offer recovery when only old tokens are blocked")
        XCTAssertFalse(app.buttons["home.blockAll"].exists, "Block All could replace the old blocks without a key")
        XCTAssertFalse(app.staticTexts["No Active Blocks"].exists)
        unblock.tap()
        let key = app.buttons["keySelect.row.QR"]
        require(key, "Recovery must require a global key")
        key.tap()
        require(app.staticTexts["No Active Blocks"], "The new selection should remain open")
        XCTAssertTrue(app.buttons["home.blockAll"].exists, "Block All should return after recovery")
        XCTAssertFalse(unblock.exists)
    }

    func testOrphanedShieldsCanBeUnblockedOnHomeWhenSelectionIsEmpty() {
        let app = launch(["-uiTestEmptySelection", "-uiTestStartBlocked"])

        require(
            app.staticTexts["Please select apps to block in the selection tab."],
            "Empty selection should still show the empty-selection guidance"
        )
        let unblockAll = app.buttons["home.unblockAll"]
        require(unblockAll, "Orphaned shields should still offer Unblock All on Home")
        let preventDelete = app.switches["home.preventDeleteToggle"]
        require(preventDelete, "Active Prevent App Deletion should stay reachable on Home")
        XCTAssertEqual(preventDelete.value as? String, "1")

        unblockAll.tap()
        let qrKey = app.buttons["keySelect.row.QR"]
        require(qrKey, "Unblocking orphaned shields should prompt for a global key")
        qrKey.tap()
        XCTAssertFalse(app.buttons["timedUnblock.confirm"].exists, "Orphaned-shield unblock must be permanent and skip duration selection")
        XCTAssertTrue(
            unblockAll.waitForNonExistence(timeout: timeout),
            "Unblock All should disappear once orphaned shields are cleared"
        )
        XCTAssertEqual(preventDelete.value as? String, "1", "Unblock All must keep independently enabled deletion protection")

        preventDelete.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        require(qrKey, "Disabling Prevent App Deletion should prompt for a global key")
        qrKey.tap()
        XCTAssertTrue(
            preventDelete.waitForNonExistence(timeout: timeout),
            "Prevent App Deletion toggle should disappear cleanly once turned off"
        )
    }
}
