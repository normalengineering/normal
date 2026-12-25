import Foundation
import Testing

@testable import Normal

@MainActor
struct OutOfSyncScheduleTests {
    @Test(arguments: [[1], [11, 12]] as [[UInt8]])
    func scheduleDoesNotRunUntilItsAppsAreBackInAppSelect(editedApps: [UInt8]) throws {
        let h = BlockingHarness(mainApps: [1, 2])
        try h.addSchedule([1, 2], from: (9, 0), minutes: 60, block: true)

        h.updateMain(apps: editedApps)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(12))
        h.updateMain(apps: [1, 2, 3])
        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func removingAWebsiteStopsSchedulesThatListIt() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com", "b.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 60, block: true)

        h.updateMain(domains: ["b.com"])
        h.wake(at: h.at(9, 5))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.updateMain(domains: ["a.com", "b.com"])
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["a.com"])
    }

    @Test func reselectingAppsStartsTheScheduleAgain() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let schedule = try h.addSchedule([1, 2], from: (9, 0), minutes: 60, block: true)
        h.updateMain(apps: [11, 12])

        h.passTime(to: h.at(9, 5))
        try h.reselect(schedule, apps: [11], enable: true)
        #expect(h.blocked == h.apps(11))

        h.passTime(to: h.at(9, 10))
        h.unblockAllPermanently()
        #expect(h.blocked.isEmpty)
    }

    @Test(arguments: [true, false])
    func reselectedScheduleStaysOffUntilYouTurnItOn(wasEnabled: Bool) throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: 60, block: true)
        if !wasEnabled {
            try h.toggle(work)
        }
        h.updateMain(apps: [11, 12])

        h.passTime(to: h.at(9, 5))
        try h.reselect(work, apps: [11], enable: false)
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked.isEmpty)

        try h.toggle(work)
        #expect(h.blocked == h.apps(11))
    }

    @Test(arguments: [true, false], [30, 120])
    func reselectedPermanentScheduleStartsLikeWithItsSwitch(wasEnabled: Bool, minutesLate: Int) throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: 60, block: true, timed: false)
        if !wasEnabled {
            try h.toggle(work)
            h.passTime(to: h.at(9, 20))
        }
        h.updateMain(apps: [1])

        h.passTime(to: h.at(9).addingTimeInterval(.minutes(minutesLate)))
        try h.reselect(work, apps: [1], enable: true)
        #expect(h.blocked == (minutesLate < 60 ? h.apps(1) : []))

        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func reenabledScheduleBlocksAppsYouUnblockedDuringItsWindow() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: 60, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        h.unblockGroupPermanently(h.group([1, 2]))
        h.updateMain(apps: [1, 3])

        h.passTime(to: h.at(9, 10))
        try h.reselect(work, apps: [1, 3], enable: true)

        #expect(h.blocked == h.apps(1, 3))
    }

    @Test func permanentScheduleWaitsForItsNextStartAfterItsAppsReturn() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        try h.addSchedule([1, 2], from: (9, 0), minutes: 1440, block: true, timed: false)
        h.passTime(to: h.at(8, 30))
        h.unblockAllPermanently()

        for day in 0...1 {
            h.updateMain(apps: [1])
            h.passTime(to: h.at(11, 0, dayOffset: day))
            h.updateMain(apps: [1, 2])
            #expect(h.blocked.isEmpty)
        }

        h.wake(at: h.at(9, 5, dayOffset: 2))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func returningPermanentScheduleRunsAtItsNextStart() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: 480, block: true, timed: false)
        h.updateMain(apps: [1])

        h.passTime(to: h.at(11))
        h.updateMain(apps: [1, 2])
        #expect(h.blocked.isEmpty)

        for hour in [10, 14] {
            work.startHour = hour
            try h.save(work)
            #expect(h.blocked.isEmpty)
        }

        h.wake(at: h.at(14, 5))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func returningItemsKeepANewerPermanentUnblock() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 480, block: true)
        h.wake(at: h.at(9, 30))
        h.unblockAllPermanently()

        h.updateMain(domains: [])
        h.updateMain(domains: ["a.com"])

        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func editingAppSelectDuringATimedUnblockStopsTheRunningSchedule() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        try h.addSchedule([1, 2], from: (9, 0), minutes: 480, block: true)
        h.wake(at: h.at(9, 5))
        h.passTime(to: h.at(10))
        try h.unblockAllTimed(.thirtyMinutes)

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [1])
        h.openApp(at: h.at(10, 35))

        #expect(h.blocked.isEmpty)
    }

    @Test(arguments: [(true, 480), (false, 15)])
    func scheduleReselectedDuringATimedUnblockBlocksAgainAfterIt(timed: Bool, minutes: Int) throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: minutes, block: true, timed: timed)
        h.wake(at: h.at(9, 5))
        h.passTime(to: h.at(10))
        try h.unblockAllTimed(.thirtyMinutes)

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [1])
        try h.reselect(work, apps: [1], enable: true)
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1))
    }

    @Test func unblockScheduleThatLiftsNothingStops() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 480, block: false)
        try h.addSchedule([1], from: (10, 0), minutes: 60, block: true)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)
        h.blockAll()

        h.passTime(to: h.at(10, 5))
        h.setCustomWebsites(true)
        h.wake(at: h.at(11, 5))

        #expect(h.blocked == h.apps(1))
    }

    @Test(arguments: [true, false])
    func editingAppSelectDuringAnUnblockScheduleKeepsAppsOpenUntilItEnds(timed: Bool) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        h.blockAll()
        try h.addSchedule([1], domains: ["a.com"], from: (12, 0), minutes: 60, block: false, timed: timed)

        h.passTime(to: h.at(12, 5))
        h.updateMain(domains: [])
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(13, 5))
        #expect(h.blocked == (timed ? h.apps(1) : []))

        h.blockAll()
        for day in 1...7 {
            h.wake(at: h.at(12, 5, dayOffset: day))
            #expect(h.blocked == h.apps(1))
        }
        h.updateMain(domains: ["a.com"])
        #expect(h.blocked == h.apps(1))
    }

    @Test func permanentUnblockScheduleStaysOpenWhenItsAppsReturn() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        h.blockAll()
        try h.addSchedule([1, 2], from: (12, 0), minutes: 15, block: false, timed: false)

        h.passTime(to: h.at(15))
        h.updateMain(apps: [1])
        h.updateMain(apps: [1, 2])

        #expect(h.blocked.isEmpty)
    }

    @Test(arguments: [1, 7])
    func unblockScheduleComingBackWaitsForItsNextWindow(daysApart: Int) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        let today = Calendar.current.component(.weekday, from: h.day)
        try h.addSchedule(
            [1], domains: ["a.com"], from: (12, 0), minutes: 60, block: false,
            weekdays: daysApart == 1 ? Set(1...7) : [today]
        )
        h.updateMain(domains: [])
        h.blockAll()

        h.passTime(to: h.at(12, 5))
        h.updateMain(domains: ["a.com"])
        #expect(h.blocked == h.apps(1))

        for day in 1..<daysApart {
            h.wake(at: h.at(12, 0, dayOffset: day))
            #expect(h.blocked == h.apps(1))
        }
        h.wake(at: h.at(12, 0, dayOffset: daysApart))
        #expect(h.blocked.isEmpty)
    }

    @Test(arguments: [true, false])
    func unblockScheduleReselectedWhileBlockedOpensAppsLaterOnlyIfItWasOn(wasEnabled: Bool) throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let lunch = try h.addSchedule([1], from: (12, 0), minutes: 60, block: false)
        if !wasEnabled {
            try h.toggle(lunch)
        }
        h.updateMain(apps: [11, 12])
        h.blockAll()

        h.passTime(to: h.at(12, 5))
        try h.reselect(lunch, apps: [11], enable: true)
        #expect(h.blocked == h.apps(11, 12))

        h.wake(at: h.at(12, 0, dayOffset: 1))
        #expect(h.blocked == (wasEnabled ? h.apps(12) : h.apps(11, 12)))
    }

    @Test(arguments: [true, false])
    func unblockScheduleReselectedDuringATimerOutlastsItOnlyIfNothingIsBlocked(somethingIsBlocked: Bool) throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["a.com"])
        let lunch = try h.addSchedule([1], domains: ["a.com"], from: (12, 0), minutes: 60, block: false)
        h.updateMain(domains: [])
        h.blockAll()
        h.passTime(to: h.at(11, 55))
        try h.unblockGroupTimed(h.group(somethingIsBlocked ? [1] : [1, 2]), .fifteenMinutes)

        h.passTime(to: h.at(12, 5))
        try h.reselect(lunch, apps: [1], enable: true)
        h.wake(at: h.at(12, 11))

        #expect(h.blocked == (somethingIsBlocked ? h.apps(1, 2) : h.apps(2)))
    }

    @Test func unblockScheduleReselectedDuringATimerKeepsABlockMadeDuringIt() throws {
        let h = BlockingHarness(mainApps: [1])
        let lunch = try h.addSchedule([1], from: (12, 0), minutes: 60, block: false)
        h.blockAll()
        h.passTime(to: h.at(11, 55))
        try h.unblockAllTimed(.fifteenMinutes)
        h.updateMain(apps: [11])
        h.passTime(to: h.at(12, 1))
        h.blockGroup(h.group([11]))

        h.passTime(to: h.at(12, 2))
        try h.reselect(lunch, apps: [11], enable: true)
        h.wake(at: h.at(12, 15))

        #expect(h.blocked == h.apps(11))
    }

    @Test func outOfSyncScheduleHoldsItsBlockUntilAManualBlockReplacesIt() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        let work = try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 480, block: true)
        try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)
        h.wake(at: h.at(9, 5))
        h.setCustomWebsites(true)
        #expect(h.scheduleService.isHoldingBlock(work))

        h.blockAll()
        #expect(!h.scheduleService.isHoldingBlock(work))
    }

    @Test func scheduleThatStillHoldsABlockCannotBeReselected() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        let work = try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 480, block: true)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)
        h.wake(at: h.at(9, 5))
        h.setCustomWebsites(true)

        try h.reselect(work, apps: [1], enable: false)

        #expect(h.blocked == h.apps(1))
    }

    @Test func outOfSyncScheduleHoldsABlockThatAnUnblockScheduleWouldLift() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        let work = try h.addSchedule([1], domains: ["a.com"], from: (10, 0), minutes: 60, block: true)
        try h.addSchedule([1], from: (9, 0), minutes: 180, block: false)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)
        h.blockAll()

        h.wake(at: h.at(10, 5))
        h.setCustomWebsites(true)
        #expect(h.scheduleService.isHoldingBlock(work))
    }

    @Test func returningUnblockScheduleNeverLiftsALiveWebsiteBlock() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com", "b.com"])
        try h.addSchedule([], domains: ["a.com", "b.com"], from: (12, 0), minutes: 60, block: false)
        h.updateMain(domains: ["b.com"])
        h.blockAll()

        h.passTime(to: h.at(12, 5))
        h.updateMain(domains: ["a.com", "b.com"])

        #expect(h.blockedDomains == ["b.com"])
    }

    @Test func waitingUnblockScheduleMadePermanentRunsAtItsNewStart() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        let lunch = try h.addSchedule([1], domains: ["a.com"], from: (12, 0), minutes: 120, block: false)
        h.updateMain(domains: [])
        h.blockAll()
        h.passTime(to: h.at(12, 5))
        h.updateMain(domains: ["a.com"])

        h.unblockAllPermanently()
        lunch.isTimed = false
        lunch.startHour = 13
        try h.save(lunch)
        h.blockAll()
        h.wake(at: h.at(13, 5))

        #expect(h.blocked.isEmpty)
    }

    @Test(arguments: [true, false])
    func returningUnblockScheduleNeverLiftsAHiddenBlock(hiddenByBlock: Bool) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        try h.addSchedule([1], from: (12, 30), minutes: 30, block: hiddenByBlock)
        try h.addSchedule([1], domains: ["a.com"], from: (12, 0), minutes: 120, block: false)
        h.updateMain(domains: [])

        h.passTime(to: h.at(12, 35))
        h.updateMain(domains: ["a.com"])
        h.wake(at: h.at(13, 5))

        #expect(h.blocked == h.apps(1))
    }

    @Test func removingAnAppFromARunningUnblockScheduleReblocksOnlyThatApp() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["a.com"])
        h.blockAll()
        let lunch = try h.addSchedule([1, 2], domains: ["a.com"], from: (12, 0), minutes: 60, block: false)
        h.passTime(to: h.at(12, 5))
        h.updateMain(domains: [])

        try h.reselect(lunch, apps: [2], enable: true)

        #expect(h.blocked == h.apps(1))
    }

    @Test func missingWebsitesDoNotStopASchedulesAppsWhileCustomWebsitesIsOff() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 60, block: true)
        h.updateMain(domains: [])

        h.setCustomWebsites(false)
        h.wake(at: h.at(9, 5))

        #expect(h.blocked == h.apps(1))
    }

    @Test(arguments: [[], [1]] as [[UInt8]])
    func turningOnCustomWebsitesNeverBlocksARemovedWebsite(apps: [UInt8]) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule(apps, domains: ["a.com"], from: (9, 0), minutes: 60, block: true)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)

        h.passTime(to: h.at(9, 5))
        h.setCustomWebsites(true)

        #expect(h.blockedDomains.isEmpty)
    }

    @Test func turningOnCustomWebsitesKeepsARunningUnblockScheduleOpen() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com", "b.com"])
        try h.addSchedule([1], domains: ["b.com"], from: (9, 0), minutes: 480, block: true)
        try h.addSchedule([1], domains: ["a.com", "b.com"], from: (12, 0), minutes: 60, block: false)
        h.updateMain(domains: ["b.com"])
        h.setCustomWebsites(false)

        h.passTime(to: h.at(12, 5))
        h.setCustomWebsites(true)

        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)
    }

    @Test(arguments: [[], ["a.com"]])
    func turningOnCustomWebsitesNeverEndsALiveBlockEarly(shorterBlockDomains: [String]) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 480, block: true)
        try h.addSchedule([1], domains: shorterBlockDomains, from: (9, 0), minutes: 60, block: true)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)

        h.passTime(to: h.at(9, 5))
        h.setCustomWebsites(true)
        h.wake(at: h.at(10, 5))
        #expect(h.blocked == h.apps(1))

        for day in 1...7 {
            h.wake(at: h.at(10, 5, dayOffset: day))
            #expect(h.blocked.isEmpty)
        }
    }

    @Test func turningOnCustomWebsitesKeepsABlockThatWaitedForItsStart() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 60, block: true, timed: false)
        h.updateMain(domains: [])
        h.passTime(to: h.at(9, 5))
        h.setCustomWebsites(false)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 5, dayOffset: 1))
        h.setCustomWebsites(true)
        #expect(h.blocked == h.apps(1))
    }

    @Test func turningOnCustomWebsitesKeepsABlockThatStartedAfterAnUnblock() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        let work = try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 480, block: true)
        try h.toggle(work)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)

        h.passTime(to: h.at(9, 15))
        h.unblockAllPermanently()
        h.passTime(to: h.at(9, 30))
        try h.toggle(work)
        h.setCustomWebsites(true)

        #expect(h.blocked == h.apps(1))
    }

    @Test func openingTheAppAfterTheClockMovesBackKeepsAPermanentBlock() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 10)
        try h.addSchedule([1], from: (9, 0), minutes: 480, block: true, timed: false)

        h.openApp(at: h.at(9, 30))

        #expect(h.blocked == h.apps(1))
    }

    @Test func runningPermanentBlockContinuesWhenItsWebsiteReturnsAfterItsNextStart() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 60, block: true, timed: false)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)
        h.passTime(to: h.at(9, 5))
        h.setCustomWebsites(true)

        h.passTime(to: h.at(9, 5, dayOffset: 1))
        h.updateMain(domains: ["a.com"])

        #expect(h.blocked == h.apps(1))
    }

    @Test func permanentBlockUnblockedWhileOutOfSyncWaitsForItsNextStart() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 60, block: true, timed: false)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)
        h.passTime(to: h.at(9, 5))
        h.setCustomWebsites(true)
        h.passTime(to: h.at(10))
        h.unblockAllPermanently()

        h.passTime(to: h.at(10, 0, dayOffset: 1))
        h.updateMain(domains: ["a.com"])
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, 5, dayOffset: 2))
        #expect(h.blocked == h.apps(1))
    }

    @Test(arguments: [true, false])
    func openingTheAppDuringATimerKeepsARunningOutOfSyncSchedule(timed: Bool) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 480, block: true, timed: timed)
        h.updateMain(domains: [])
        h.setCustomWebsites(false)
        h.passTime(to: h.at(9, 5))
        h.setCustomWebsites(true)

        h.passTime(to: h.at(10))
        try h.unblockAllTimed(.fifteenMinutes)
        h.openApp(at: h.at(10, 5))
        h.wake(at: h.at(10, 20))

        #expect(h.blocked == h.apps(1))
    }

    @Test func scheduleAlreadyOutOfSyncBeforeAnAppUpdateFinishesItsWindow() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["a.com"])
        try h.addSchedule([1], domains: ["a.com"], from: (9, 0), minutes: 480, block: true)
        h.main.selection = TokenFixtures.selection(apps: [11])

        h.openApp(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["a.com"])

        try h.unblockAllTimed(.thirtyMinutes)
        h.setCustomWebsites(false)
        h.setCustomWebsites(true)
        h.wake(at: h.at(9, 40))
        #expect(h.blockedDomains == ["a.com"])

        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked.isEmpty)
    }

    @Test func outOfSyncScheduleFreesItsMonitoringSlot() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let schedule = try h.addSchedule([1, 2], from: (9, 0), minutes: 60, block: true)
        let name = SharedConstants.scheduleActivityName(for: schedule.id)
        #expect(h.activity.monitoredActivityNames.contains(name))

        h.updateMain(apps: [1])
        #expect(!h.activity.monitoredActivityNames.contains(name))
    }
}
