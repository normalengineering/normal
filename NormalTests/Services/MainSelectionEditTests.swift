import FamilyControls
import Foundation
import Testing

@testable import Normal

@MainActor
struct MainSelectionEditTests {
    @Test func aBlockStartingWhileThePickerIsOpenRejectsTheEditBeforeTheMonitorWakes() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        h.passTime(to: h.at(9))

        #expect(!h.updateMain(apps: [2]))
        #expect(h.main.selection.applicationTokens == h.apps(1, 2))
        #expect(h.blocked == h.apps(1))
    }

    @Test func openingThePickerRefreshesAnEndedBlockBeforeTheMonitorWakes() throws {
        let h = BlockingHarness(mainApps: [1])
        try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        h.wake(at: h.at(9))
        #expect(!h.editor.canOpenPicker())

        h.passTime(to: h.at(10))
        try #require(h.blocked == h.apps(1))
        #expect(h.editor.canOpenPicker())
        #expect(h.blocked.isEmpty)
    }

    @Test func aWebsiteAdditionCannotBeUsedToReplaceABlockedAppOrRemoveAnotherSite() {
        let h = BlockingHarness(mainApps: [1], customDomains: ["first.com"])
        h.blockAll()

        #expect(h.updateMain(domains: ["first.com", "second.com"]))
        #expect(!h.updateMain(domains: ["second.com"]))
        #expect(!h.updateMain(apps: [2], domains: ["first.com", "second.com", "third.com"]))
        #expect(h.main.selection.applicationTokens == h.apps(1))
        #expect(h.main.customDomains == ["first.com", "second.com"])
        #expect(h.blocked == h.apps(1))
    }

    @Test func removingAnAppDuringAGroupBreakDoesNotWidenTheBreakOrBringTheAppBackAtExpiry() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let group = h.group([1, 2])
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)

        #expect(h.updateMain(apps: [2, 3]))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(2))
    }

    @Test func anotherBlockedGroupPreventsAnEditDuringAPartialBreak() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(h.group([1]), .thirtyMinutes)

        #expect(!h.updateMain(apps: [1]))
        #expect(h.main.selection.applicationTokens == h.apps(1, 2))
        #expect(h.blocked == h.apps(2))
    }
    @Test(arguments: [false, true])
    func emptySelectionOnlyReleasesAppDeletionSetByBlockAll(separate: Bool) throws {
        let h = BlockingHarness(mainApps: [1])
        h.settings.blockAllPreventsAppDelete = true
        if separate { #expect(h.screenTime.enablePreventAppDelete()) }
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)

        #expect(h.updateMain(apps: []))
        #expect(!h.timedUnblock.isMainUnblockActive)
        h.wake(at: h.at(9, 30))
        #expect(h.screenTime.isAppDeleteDisabled == separate)
        #expect(h.blocked.isEmpty)
    }

    @Test func removingAnAppAfterAGroupUnblockCannotRestoreAnOlderScheduleBlock() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        h.wake(at: h.at(11))
        try #require(h.blocked == h.apps(1))
        h.unblockGroupPermanently(h.group([1]))
        h.passTime(to: h.at(11, 5))

        try #require(h.updateMain(apps: [2]))
        #expect(h.blocked.isEmpty)
    }
}
