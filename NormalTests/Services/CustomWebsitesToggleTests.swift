import DeviceActivity
import FamilyControls
import Foundation
import Testing

@testable import Normal

@MainActor
struct CustomWebsitesToggleTests {
    @Test func renamingScheduleAfterDisablingCustomDomainsDoesNotResetActivation() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"], startingAt: 9)
        let weekday = Calendar.current.component(.weekday, from: h.day)
        let schedule = try h.addSchedule(
            [1],
            domains: ["reddit.com"],
            from: (9, 0),
            minutes: 120,
            block: true,
            weekdays: [weekday]
        )
        h.wake(at: h.at(9, 10))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["reddit.com"])

        h.passTime(to: h.at(9, 20))
        _ = h.screenTime.unblock(selection: TokenFixtures.selection(apps: [1]), customDomains: ["reddit.com"])
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 30))
        h.setCustomDomainsEnabled(false)

        h.passTime(to: h.at(9, 45))
        try h.update(schedule) { $0.name = "Deep Focus" }
        #expect(h.blocked.isEmpty)
    }

    @Test func turningOffDuringTimedUnblockClearsWebsiteBlocks() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"])
        h.blockAll()
        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(10, 5))
        h.setCustomDomainsEnabled(false)

        h.wake(at: h.at(10, 35))
        h.setCustomDomainsEnabled(true)
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func reEnablingCustomDomainsMidScheduleResumesScheduledDomainWithoutResurrectingManualUnblock() throws {
        let h = BlockingHarness(
            mainApps: [1],
            customDomains: ["reddit.com", "news.com"],
            startingAt: 9
        )
        let weekday = Calendar.current.component(.weekday, from: h.day)
        _ = try h.addSchedule(
            [1],
            domains: ["reddit.com", "news.com"],
            from: (9, 0),
            minutes: 120,
            block: true,
            weekdays: [weekday]
        )
        h.wake(at: h.at(9, 5))
        #expect(h.blockedDomains == ["reddit.com", "news.com"])

        h.passTime(to: h.at(9, 10))
        _ = h.screenTime.unblock(selection: FamilyActivitySelection(), customDomains: ["news.com"])
        #expect(h.blockedDomains == ["reddit.com"])

        h.passTime(to: h.at(9, 15))
        try h.unblockAllTimed(.fifteenMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 20))
        h.setCustomDomainsEnabled(false)
        #expect(h.blockedDomains.isEmpty)

        h.wake(at: h.at(9, 35))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 45))
        h.setCustomDomainsEnabled(true)
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func reEnablingCustomDomainsDuringTimedUnblockBlocksWebsitesAtExpiry() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["reddit.com"])
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)

        h.passTime(to: h.at(10, 5))
        h.setCustomDomainsEnabled(false)

        h.passTime(to: h.at(10, 10))
        h.setCustomDomainsEnabled(true)
        h.updateMain(apps: [1, 2, 3])

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1, 2, 3))
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func disablingCustomDomainsDuringWebsiteOnlyTimedUnblockLiftsAppDeletionWithoutSuppressingRunningSchedule()
        throws
    {
        let h = BlockingHarness(mainApps: [], customDomains: ["reddit.com"], startingAt: 9)
        h.settings.blockAllPreventsAppDelete = true
        _ = try h.addSchedule([], domains: ["reddit.com"], from: (9, 0), minutes: 120, block: true)
        h.blockAll()
        #expect(h.blockedDomains == ["reddit.com"])
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(9, 10))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.timedUnblock.isMainUnblockActive)
        #expect(!h.appDeletionBlocked)

        h.passTime(to: h.at(9, 15))
        h.setCustomDomainsEnabled(false)
        #expect(!h.settings.enableCustomDomains)
        #expect(!h.timedUnblock.isMainUnblockActive)
        #expect(!h.appDeletionBlocked)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 20))
        h.setCustomDomainsEnabled(true)
        #expect(h.blockedDomains == ["reddit.com"])
        #expect(!h.appDeletionBlocked)

        h.wake(at: h.at(9, 45))
        #expect(!h.appDeletionBlocked)
    }

    @Test func disablingCustomDomainsStripsMixedTimersAndCancelsDomainOnlyGroupTimer() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com", "news.com"])
        let mixedGroup = h.group([1], domains: ["reddit.com"])
        let domainGroup = h.group([], domains: ["news.com"])
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockGroupTimed(mixedGroup, .thirtyMinutes)
        try h.unblockGroupTimed(domainGroup, .thirtyMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(10, 5))
        h.setCustomDomainsEnabled(false)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: mixedGroup.id))
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: domainGroup.id))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(11, 0))
        h.setCustomDomainsEnabled(true)
        h.blockAll()
        h.passTime(to: h.at(11, 1))
        try h.unblockAllTimed(.thirtyMinutes)

        h.passTime(to: h.at(11, 5))
        h.setCustomDomainsEnabled(false)
        #expect(h.timedUnblock.isMainUnblockActive)

        h.wake(at: h.at(11, 35))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func disablingCustomDomainsClearsPreservedPermanentWebsiteSchedule() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"], startingAt: 8)
        h.blockAll()

        let permanent = try h.addSchedule([], domains: ["reddit.com"], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blockedDomains == ["reddit.com"])

        h.passTime(to: h.at(9, 20))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 30))
        try h.update(permanent) { $0.startHour = 11 }

        h.passTime(to: h.at(9, 45))
        h.setCustomDomainsEnabled(false)

        h.wake(at: h.at(9, 55))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(10, 0))
        h.setCustomDomainsEnabled(true)
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func wideningPermanentScheduleViaCustomDomainsInsideRegistrationWindowWaitsForNextStart() throws {
        let h = BlockingHarness(
            mainApps: [1, 2],
            customDomains: ["reddit.com"],
            startingAt: 8
        )
        h.settings.enableCustomDomains = false
        h.scheduleService.mirrorCustomDomainsEnabled(false)

        let permanent = try h.addSchedule(
            [1],
            domains: ["reddit.com"],
            from: (9, 0),
            minutes: 15,
            block: true,
            timed: false
        )

        h.wake(at: h.at(9, 1))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 5))
        _ = h.screenTime.unblock(selection: TokenFixtures.selection(apps: [1]))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 10))
        h.setCustomDomainsEnabled(true)
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 12))
        try h.update(permanent) { $0.selection = TokenFixtures.selection(apps: [1, 2]) }
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func blockActionsRejectsCustomDomainToggleWhenCleanupOrPreservationFails() throws {
        let day = Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: 1, to: .now)!)
        let now = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: day)!
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let screenTime = FakeScreenTimeService()
        let scheduleService = ScheduleService(activityCenter: activity, sharedStore: store, clock: { now })
        let timed = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            onExpirationAt: { _ in screenTime.reconcile() }
        )
        let settings = Settings()
        settings.enableCustomDomains = true
        scheduleService.mirrorCustomDomainsEnabled(true)

        let main = SelectedApps(selection: TokenFixtures.selection(apps: [1]), customDomains: ["example.com"])
        let schedule = BlockSchedule(
            name: "Work",
            selection: TokenFixtures.selection(apps: [1]),
            startHour: 9,
            startMinute: 0,
            durationMinutes: 15,
            weekdays: Set(1...7),
            shouldBlock: true,
            isTimed: false,
            isEnabled: true,
            customDomains: ["example.com"]
        )
        try scheduleService.syncAndPersist(
            schedule,
            allSchedules: [schedule],
            screenTimeService: screenTime,
            constrainedTo: main.effectiveConstraint(customDomainsEnabled: true)
        )
        try timed.startMain(
            duration: .fifteenMinutes,
            selection: FamilyActivitySelection(),
            customDomains: ["example.com"],
            screenTimeService: screenTime,
            blockAllPreventsAppDelete: true
        )

        screenTime.reconcileResult = false
        #expect(
            !BlockActions.setCustomDomainsEnabled(
                false,
                settings: settings,
                schedules: [schedule],
                mainSelection: SelectedApps(selection: FamilyActivitySelection(), customDomains: ["example.com"]),
                screenTimeService: screenTime,
                timedUnblockService: timed,
                scheduleService: scheduleService
            )
        )
        #expect(settings.enableCustomDomains)
        #expect(store.isCustomDomainsEnabled())
        #expect(store.schedules.first?.customDomains == ["example.com"])
        #expect(timed.isMainUnblockActive)

        screenTime.reconcileResult = true
        #expect(
            BlockActions.setCustomDomainsEnabled(
                false,
                settings: settings,
                schedules: [schedule],
                mainSelection: main,
                screenTimeService: screenTime,
                timedUnblockService: timed,
                scheduleService: scheduleService
            )
        )
        #expect(!settings.enableCustomDomains)

        screenTime.preserveScheduleResult = false
        #expect(
            !BlockActions.setCustomDomainsEnabled(
                true,
                settings: settings,
                schedules: [schedule],
                mainSelection: main,
                screenTimeService: screenTime,
                timedUnblockService: timed,
                scheduleService: scheduleService
            )
        )
        #expect(!settings.enableCustomDomains)
        #expect(!store.isCustomDomainsEnabled())
        #expect(store.schedules.first?.customDomains.isEmpty == true)
    }

    @Test(arguments: [false, true])
    func upgradedMixedPermanentSchedulePreservesAppsWithoutPreservingDisabledWebsites(
        openAppBeforeDelete: Bool
    ) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"], startingAt: 8)
        let schedule = try h.addSchedule([1], domains: ["reddit.com"], from: (9, 0), minutes: 15, block: true, timed: false)

        h.settings.enableCustomDomains = false
        h.store.setCustomDomainsEnabled(false)
        let legacyDTO = try #require(schedule.toDTO(activatedAt: h.at(8, 0)))
        h.store.schedules = [legacyDTO]

        h.wake(at: h.at(9, 10))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        if openAppBeforeDelete {
            h.openApp(at: h.at(9, 30))
            #expect(h.blocked == h.apps(1))
            #expect(h.blockedDomains.isEmpty)
        }

        h.passTime(to: h.at(9, 35))
        try h.delete(schedule)
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 40))
        h.setCustomDomainsEnabled(true)
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func turningOnWithEmptyAppSelectKeepsGroupBlocked() {
        let h = BlockingHarness(mainApps: [])
        h.blockGroup(h.group([1]))
        h.passTime(to: h.at(9, 0))
        #expect(h.setCustomDomainsEnabled(true))
        #expect(h.settings.enableCustomDomains)
        #expect(h.store.isCustomDomainsEnabled())
        #expect(h.blocked == h.apps(1))
    }

    @Test(arguments: [false, true])
    func disablingCustomDomainsIsRejectedWhenShieldsAreActive(hasCustomDomains: Bool) {
        let domains = hasCustomDomains ? ["reddit.com"] : []
        let h = BlockingHarness(mainApps: [1], customDomains: domains, startingAt: 9)
        h.settings.enableCustomDomains = true
        h.store.setCustomDomainsEnabled(true)
        h.blockAll()

        let disabled = BlockActions.setCustomDomainsEnabled(
            false,
            settings: h.settings,
            schedules: h.schedules,
            mainSelection: h.main,
            screenTimeService: h.screenTime,
            timedUnblockService: h.timedUnblock,
            scheduleService: h.scheduleService
        )
        #expect(!disabled)
        #expect(h.settings.enableCustomDomains)
        #expect(h.store.isCustomDomainsEnabled())
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == Set(domains))
    }

    @Test func togglingCustomDomainsOnDomainOnlyAppSelectPreservesAppOnlyGroupBlockAndTimer() throws {
        let h = BlockingHarness(mainApps: [], customDomains: ["reddit.com"], startingAt: 9)
        let appGroup = h.group([1])
        h.blockGroup(appGroup)
        h.passTime(to: h.at(10, 0))
        try h.unblockGroupTimed(appGroup, .thirtyMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: appGroup.id))

        h.passTime(to: h.at(10, 5))
        #expect(h.setCustomDomainsEnabled(false))
        #expect(!h.settings.enableCustomDomains)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: appGroup.id))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 10))
        #expect(h.setCustomDomainsEnabled(true))
        #expect(h.settings.enableCustomDomains)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: appGroup.id))

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)
    }
}
