import FamilyControls
import Foundation
import Observation
import Testing

@testable import Normal

@MainActor
struct MainSelectionEditTests {
    @Test(.timeLimit(.minutes(5)))
    func anOpenEditorObservesABlockStartedByTheMonitor() async throws {
        let h = BlockingHarness(mainApps: [1])
        try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        func access() -> EditProtectionState {
            EditProtectionPolicy.state(
                mode: .unblockAll, session: .blocked, keys: [], activeShieldCount: h.screenTime.activeShieldCount()
            )
        }

        let (changes, observer) = AsyncStream.makeStream(of: Void.self)
        let initial = withObservationTracking {
            access()
        } onChange: {
            observer.yield(())
        }
        #expect(initial == .open)
        h.passTime(to: h.at(9))
        _ = try #require(
            ShieldReconciler.reconcile(
                notifyApp: true,
                sharedStore: h.store, shields: h.shields, monitoredActivities: h.activity.monitoredActivityNames, at: h.clock.now
            ))
        var updates = changes.makeAsyncIterator()
        _ = try #require(await updates.next())
        #expect(access() == .requiresUnblockAll)
    }

    @Test func editAccessCanExpireBetweenOpeningThePickerAndSaving() {
        let h = BlockingHarness(mainApps: [1])
        let deadline = h.at(9)
        let editor = MainSelectionEditor(
            screenTime: h.screenTime, timers: h.timedUnblock, scheduleService: h.scheduleService, schedules: [],
            hasEditAccess: { h.clock.now < deadline }
        )
        #expect(editor.canOpenPicker())
        h.passTime(to: deadline)

        #expect(!editor.save(h.main, selection: TokenFixtures.selection(apps: [2]), domains: [], settings: h.settings))
        #expect(h.main.selection.applicationTokens == h.apps(1))
    }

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

        try #require(h.updateMain(apps: [2, 3]))
        #expect(h.blocked.isEmpty)
        try #require(h.updateMain(apps: [1, 2, 3]))
        try h.addSchedule([1, 3], from: (9, 5), minutes: 15, block: true)

        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1, 3))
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

    @Test func replacingTokensDuringAScheduleOnlyBreakDoesNotCreateAPermanentBlock() throws {
        let h = BlockingHarness(mainApps: [1])
        try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        h.wake(at: h.at(11))
        try h.unblockAllTimed(.thirtyMinutes)

        #expect(h.updateMain(apps: [11]))
        h.wake(at: h.at(11, 30))
        #expect(h.blocked.isEmpty)
    }

    @Test func replacementsDoNotInheritABlockAllSupersededByAPermanentUnblock() throws {
        let h = BlockingHarness(mainApps: [1])
        h.blockAll()
        try h.addSchedule([1], from: (10, 0), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(11))

        #expect(h.updateMain(apps: [11]))
        #expect(h.blocked.isEmpty)
    }

    @Test(arguments: [false, true])
    func blockingAGroupCannotChangeWhichReplacementsInheritBlockAll(permanentRelease: Bool) throws {
        let h = BlockingHarness(mainApps: [1])
        h.blockAll()
        if permanentRelease {
            try h.addSchedule([1], from: (9, 0), minutes: 15, block: false, timed: false)
        }
        h.wake(at: h.at(10))
        h.blockGroup(h.group([1]))
        h.passTime(to: h.at(11))
        try h.unblockAllTimed(.thirtyMinutes)

        try #require(h.updateMain(apps: [2]))
        h.wake(at: h.at(11, 30))
        #expect(h.blocked == (permanentRelease ? [] : h.apps(2)))
    }

    @Test func repeatedReplacementsKeepBlockAllThroughTheOriginalDeadline() throws {
        let h = BlockingHarness(mainApps: [1])
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(9, 15))
        #expect(h.updateMain(apps: [11]))
        let replacement = TokenFixtures.selection(apps: [21, 22], webDomains: [23])
        #expect(h.editor.save(h.main, selection: replacement, domains: [], settings: h.settings))
        #expect(h.shields.currentShields().selection.isEmpty)

        h.wake(at: h.at(9, 30))
        #expect(h.shields.currentShields().selection == replacement)
    }

    @Test func aScheduledBreakCannotTurnIntoAnUnblockAllTimerWhenTokensChange() throws {
        let h = BlockingHarness(mainApps: [1])
        #expect(h.setCustomDomainsEnabled(true))
        h.blockAll()
        try h.addSchedule([1], from: (12, 0), minutes: 60, block: false)
        h.wake(at: h.at(12, 15))

        let replacement = TokenFixtures.selection(apps: [11], webDomains: [12])
        #expect(h.editor.save(h.main, selection: replacement, domains: ["example.com"], settings: h.settings))
        #expect(h.blocked == h.apps(11))
        #expect(h.shields.currentShields().webDomains.isEmpty)
        #expect(h.blockedDomains.isEmpty)
        #expect(!h.timedUnblock.isMainUnblockActive)
    }

    @Test func removingTheLastPausedGroupAppCancelsItsTimerWithoutBlockingNewApps() throws {
        let h = BlockingHarness(mainApps: [1])
        let group = h.group([1])
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)

        #expect(h.updateMain(apps: [11]))
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        h.wake(at: h.at(9, 30))
        #expect(h.blocked.isEmpty)
    }

    @Test func disablingWebsitesPreservesTheAppBreakAndRetiresTheWebsiteBreak() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com", "b.com"])
        let mixed = h.group([1], domains: ["a.com"])
        let website = h.group([], domains: ["b.com"])
        h.blockAll()
        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(mixed, .thirtyMinutes)
        try h.unblockGroupTimed(website, .fifteenMinutes)

        #expect(h.setCustomDomainsEnabled(false))
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: website.id))
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: mixed.id))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(10, 30))
        #expect(h.blocked == h.apps(1))
    }

    @Test func anOlderWebsiteRemovalIsNotUndoneByAGroupTimerEnding() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["old.com"])
        let group = h.group([1], domains: ["old.com"])
        h.blockGroup(group)
        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.main.customDomains = []

        #expect(h.updateMain(apps: [2]))
        h.wake(at: h.at(10, 30))
        #expect(h.blockedDomains.isEmpty)
    }

    enum PickerItem: CaseIterable {
        case app, category, website

        func selection(_ id: UInt8) -> FamilyActivitySelection {
            switch self {
            case .app: TokenFixtures.selection(apps: [id])
            case .category: TokenFixtures.selection(apps: [], categories: [id])
            case .website: TokenFixtures.selection(apps: [], webDomains: [id])
            }
        }
    }

    @Test(arguments: PickerItem.allCases)
    func replacementsInheritBlockAllOnlyFromTheirOwnKind(paused: PickerItem) throws {
        let h = BlockingHarness()
        h.main.selection = TokenFixtures.selection(apps: [1], categories: [1], webDomains: [1])
        h.blockAll()
        h.passTime(to: h.at(9))
        h.unblockGroupPermanently(AppGroup(name: "Open", selection: h.main.selection.subtracting(paused.selection(1))))
        try h.unblockGroupTimed(AppGroup(name: "Break", selection: paused.selection(1)), .thirtyMinutes)

        let replacement = TokenFixtures.selection(apps: [2], categories: [2], webDomains: [2])
        try #require(h.editor.save(h.main, selection: replacement, domains: [], settings: h.settings))
        #expect(h.shields.currentShields().selection == paused.selection(2))
    }

    @Test func aPausedWebsiteCannotTransferBlockAllToPreviouslyUnblockedApps() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["news.com"])
        h.blockAll()
        h.passTime(to: h.at(9))
        h.unblockGroupPermanently(h.group([1]))
        try h.unblockGroupTimed(h.group([], domains: ["news.com"]), .thirtyMinutes)

        #expect(h.updateMain(apps: [11]))
        h.wake(at: h.at(9, 30))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains == ["news.com"])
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
