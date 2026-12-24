import DeviceActivity
import FamilyControls
import Foundation
import Testing

@testable import Normal

@MainActor
struct MainSelectionEditTests {
    @Test func removingAppsAndWebsitesDuringTimedUnblockKeepsThemUnblockedAfterExpiry() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3], customDomains: ["a.com", "b.com"])
        h.blockAll()
        #expect(h.blocked == h.apps(1, 2, 3))
        #expect(h.blockedDomains == ["a.com", "b.com"])

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [1, 2], domains: ["a.com"])

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["a.com"])
    }

    @Test func removingAppFromMainSelectionStopsActiveScheduleFromOrphaningIt() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 9)
        let schedule = try h.addSchedule([1, 2], from: (9, 0), minutes: 120, block: true)
        h.wake(at: h.at(9, 10))
        #expect(h.blocked == h.apps(1, 2))

        h.passTime(to: h.at(9, 15))
        try h.unblockAllTimed(.fifteenMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 20))
        h.updateMain(apps: [1])
        #expect(!schedule.selection.isSubset(of: TokenFixtures.selection(apps: [1])))

        h.wake(at: h.at(9, 35))
        #expect(h.blocked == h.apps(1))
        h.wake(at: h.at(9, 30, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func togglingAndDeletingOtherScheduleKeepsNeedsSyncScheduleConstrained() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 9)
        _ = try h.addSchedule([1, 2], from: (10, 0), minutes: 120, block: true)
        let scheduleB = try h.addSchedule([1], from: (13, 0), minutes: 60, block: true)

        h.passTime(to: h.at(9, 30))
        h.updateMain(apps: [1])

        try h.toggle(scheduleB)
        try h.delete(scheduleB)
        h.openApp(at: h.at(9, 45))

        h.wake(at: h.at(10, 30))
        #expect(h.blocked == h.apps(1))
    }

    @Test func removingGroupAppsFromMainSelectionCancelsGroupTimedUnblock() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        let group = h.group([1, 2])
        h.blockGroup(group)
        #expect(h.blocked == h.apps(1, 2))

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [3])

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        h.wake(at: h.at(10, 35))
        #expect(h.blocked.isEmpty)
    }

    @Test func wideningPermanentScheduleViaMainSelectionDoesNotFireRetroactively() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        _ = try h.addSchedule([1, 2], from: (9, 0), minutes: 15, block: true, timed: false)

        h.passTime(to: h.at(8, 30))
        h.updateMain(apps: [1])

        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(10, 0))
        h.unblockGroupPermanently(h.group([1]))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(11, 0))
        h.updateMain(apps: [1, 2])
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func updateMainSelectionPrunesAndCancelsCoexistingGroupTimedUnblockDuringMainTimedUnblock() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        h.settings.blockAllPreventsAppDelete = true
        let group = h.group([1, 2])
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.oneHour)

        h.passTime(to: h.at(10, 5))
        h.blockGroup(group)
        h.passTime(to: h.at(10, 6))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.timedUnblock.isMainUnblockActive)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))

        h.passTime(to: h.at(10, 10))
        h.updateMain(apps: [1, 3])
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 15))
        h.updateMain(apps: [3])
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.timedUnblock.isMainUnblockActive)

        let group3 = h.group([3])
        h.blockGroup(group3)
        h.passTime(to: h.at(10, 17))
        try h.unblockGroupTimed(group3, .thirtyMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group3.id))

        h.passTime(to: h.at(10, 20))
        h.updateMain(apps: [])
        #expect(h.timedUnblock.activeUnblocks.isEmpty)
        #expect(h.blocked.isEmpty)
        #expect(!h.appDeletionBlocked)

        h.wake(at: h.at(11, 5))
        #expect(h.blocked.isEmpty)
        #expect(!h.appDeletionBlocked)
    }

    @Test func emptyingMainSelectionWithoutMainTimedUnblockCancelsGroupTimersAndKeepsAppDeletion() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        h.settings.blockAllPreventsAppDelete = true
        let group = h.group([1, 2])
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.appDeletionBlocked)

        h.settings.blockAllPreventsAppDelete = false
        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [])
        #expect(h.timedUnblock.activeUnblocks.isEmpty)
        #expect(h.blocked.isEmpty)
        #expect(h.appDeletionBlocked)
    }

    @Test func removingAndRestoringTargetDuringActiveTimedScheduleRestoresCoverageWhilePreservingManualUnblock() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["reddit.com", "news.com"], startingAt: 9)
        _ = try h.addSchedule([1, 2], domains: ["reddit.com", "news.com"], from: (9, 0), minutes: 120, block: true)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["reddit.com", "news.com"])

        h.passTime(to: h.at(9, 10))
        _ = h.screenTime.unblock(selection: TokenFixtures.selection(apps: [2]), customDomains: ["news.com"])
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["reddit.com"])

        h.passTime(to: h.at(9, 15))
        try h.unblockAllTimed(.fifteenMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 20))
        h.updateMain(domains: ["news.com"])

        h.wake(at: h.at(9, 35))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 40))
        h.updateMain(domains: ["reddit.com", "news.com"])
        #expect(h.blockedDomains == ["reddit.com"])

        h.passTime(to: h.at(9, 45))
        try h.unblockAllTimed(.fifteenMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 50))
        h.updateMain(apps: [2])

        h.wake(at: h.at(10, 5))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains == ["reddit.com"])

        h.passTime(to: h.at(10, 10))
        _ = h.screenTime.unblock(selection: FamilyActivitySelection(), customDomains: ["reddit.com"])
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(10, 15))
        h.updateMain(apps: [1, 2])
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func emptyingMainSelectionPreservesSeparatelyEnabledAppDeletionProtection() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        h.settings.blockAllPreventsAppDelete = true

        _ = h.screenTime.enablePreventAppDelete()
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(9, 0))
        h.updateMain(apps: [])
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(10, 0))
        h.main.selection = TokenFixtures.selection(apps: [1, 2])
        h.blockAll()
        h.passTime(to: h.at(10, 1))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [])
        h.wake(at: h.at(10, 35))
        #expect(h.appDeletionBlocked)
    }

    @Test func cancellingMainTimerAfterDisablingAppDeleteSettingRespectsSavedOwnership() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 10)
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        #expect(h.appDeletionBlocked)

        h.settings.blockAllPreventsAppDelete = false
        h.passTime(to: h.at(10, 5))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(10, 10))
        h.updateMain(apps: [])
        #expect(!h.timedUnblock.isMainUnblockActive)
        #expect(!h.appDeletionBlocked)

        h.wake(at: h.at(10, 40))
        #expect(!h.appDeletionBlocked)
    }

    @Test(arguments: [[11, 2], [11, 12]])
    func tokenRotationDuringMainSelectionEditNeverUnblocksManualOrScheduledBlocks(rotatedApps: [UInt8]) throws {
        let h = BlockingHarness(
            mainApps: [1, 2],
            customDomains: ["a.com", "b.com"],
            startingAt: 9
        )
        _ = try h.addSchedule([1], domains: ["a.com", "b.com"], from: (9, 0), minutes: 120, block: true)
        let other = try h.addSchedule([2], from: (14, 0), minutes: 60, block: true)
        let allGroup = h.group([1, 2], domains: ["a.com", "b.com"])
        h.blockAll()
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["a.com", "b.com"])

        h.passTime(to: h.at(9, 15))
        try h.unblockGroupTimed(allGroup, .fifteenMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 20))
        h.updateMain(apps: rotatedApps, domains: ["a.com"])

        h.wake(at: h.at(9, 35))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["a.com"])

        h.passTime(to: h.at(9, 40))
        h.unblockAllPermanently()
        #expect(h.blocked.isEmpty)

        try h.toggle(other)
        try h.delete(other)
        h.openApp(at: h.at(9, 45))

        h.wake(at: h.at(9, 30, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["a.com"])

        h.passTime(to: h.at(9, 40, dayOffset: 1))
        try h.unblockAllTimed(.fifteenMinutes)
        h.passTime(to: h.at(9, 45, dayOffset: 1))
        h.updateMain(apps: [], domains: [])

        h.wake(at: h.at(10, 5, dayOffset: 1))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func tokenRotationDuringGroupTimedUnblockPreservesTimerAndReblocksAtExpiry() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["a.com"], startingAt: 9)
        let group = h.group([1])
        h.blockGroup(group)
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(10, 0))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [11, 12], domains: ["a.com"])

        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(11, 0))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        h.passTime(to: h.at(11, 5))
        h.updateMain(apps: [], domains: ["a.com"])
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.blocked.isEmpty)
    }

    @Test func tokenRotationDuringMainTimedUnblockRemovesUncheckedAppAndReblocksKeptRotatedApps() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3], startingAt: 9)
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [11, 12])
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(11, 12))
    }

    @Test func previousRemovalStaysRemovedIfRemainingTokensLaterRotate() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3], startingAt: 9)
        let schedule = try h.addSchedule([1, 2, 3], from: (10, 0), minutes: 60, block: true)

        h.passTime(to: h.at(9, 10))
        h.updateMain(apps: [1])
        h.wake(at: h.at(10, 15))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(11, 10))
        h.wake(at: h.at(11, 10))
        #expect(h.blocked.isEmpty)

        h.updateMain(apps: [1, 2])
        h.wake(at: h.at(10, 15, dayOffset: 1))
        #expect(h.blocked == h.apps(1, 2))

        h.wake(at: h.at(11, 10, dayOffset: 1))
        h.updateMain(apps: [11, 12])
        h.wake(at: h.at(10, 15, dayOffset: 2))
        #expect(h.blocked == h.apps(1, 2))

        h.wake(at: h.at(11, 10, dayOffset: 2))
        try h.update(schedule) { $0.selection = TokenFixtures.selection(apps: [11]) }
        h.wake(at: h.at(10, 15, dayOffset: 3))
        #expect(h.blocked == h.apps(11))
    }

    @Test func corruptOrMissingScheduleDTOConstrainsStrictlyToMainSelection() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 9)
        _ = try h.addSchedule([1, 2], from: (10, 0), minutes: 60, block: true)

        let existing = try #require(h.store.schedules.first)
        h.store.schedules = [
            ScheduleDTO(
                id: existing.id,
                name: existing.name,
                selectionData: Data([0xFF]),
                startHour: existing.startHour,
                startMinute: existing.startMinute,
                durationMinutes: existing.durationMinutes,
                weekdays: existing.weekdays,
                shouldBlock: existing.shouldBlock,
                isTimed: existing.isTimed,
                customDomains: existing.customDomains,
                isEnabled: existing.isEnabled,
                activatedAt: existing.activatedAt
            )
        ]

        h.openApp(at: h.at(9, 30))
        h.wake(at: h.at(10, 15))
        #expect(h.blocked == h.apps(1))
    }

    @Test func emptyingAppsDuringMainTimedUnblockClearsPreRotationLeftovers() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["a.com"], startingAt: 8)
        let schedule = try h.addSchedule([1, 2], domains: ["a.com"], from: (9, 0), minutes: 15, block: true, timed: false)

        h.passTime(to: h.at(8, 30))
        h.updateMain(apps: [11, 12], domains: ["a.com"])

        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["a.com"])

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 2))
        try h.delete(schedule)

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [], domains: ["a.com"])

        h.wake(at: h.at(10, 35))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains == ["a.com"])
    }

    @Test func tokenRotationDuringMainTimedUnblockPreservesPostTimerGroupBlockAndTimer() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 9)
        let group = h.group([1])
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.oneHour)

        h.passTime(to: h.at(10, 5))
        h.blockGroup(group)
        h.passTime(to: h.at(10, 6))
        try h.unblockGroupTimed(group, .fifteenMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 10))
        h.updateMain(apps: [11, 12])
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(10, 25))
        #expect(h.blocked == h.apps(1))
    }

    @Test func exactMainStartDateManualBlockIsPreservedOnUnconfirmedRemoval() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 9)
        let group1 = h.group([1])
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)
        h.blockGroup(group1)
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(10, 1))
        try h.unblockGroupTimed(group1, .fifteenMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [11, 12])
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(10, 20))
        #expect(h.blocked == h.apps(1))

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1, 11, 12))
    }

    @Test func webDomainsAndCategoriesFollowConfirmedRemovalsRotationAndAppsToCategoryReplacement() throws {
        let h = BlockingHarness(mainApps: [], startingAt: 8)
        let initial = TokenFixtures.selection(apps: [1], categories: [1, 2], webDomains: [3, 4])
        h.main.selection = initial
        _ = try h.addSchedule(selection: initial, from: (9, 0), minutes: 120, block: true)

        h.passTime(to: h.at(8, 30))
        h.updateMain(selection: TokenFixtures.selection(apps: [], categories: [1, 2], webDomains: [3]))

        h.wake(at: h.at(9, 15))
        #expect(h.blocked.isEmpty)
        #expect(h.shields.currentShields().categories == [TokenFixtures.category(1), TokenFixtures.category(2)])
        #expect(h.shields.currentShields().webDomains == [TokenFixtures.webDomain(3)])

        h.passTime(to: h.at(9, 20))
        try h.unblockAllTimed(.fifteenMinutes)
        h.passTime(to: h.at(9, 25))
        h.updateMain(selection: TokenFixtures.selection(apps: [], categories: [11], webDomains: [13]))

        h.wake(at: h.at(9, 40))
        #expect(
            h.shields.currentShields().categories
                == [TokenFixtures.category(1), TokenFixtures.category(2), TokenFixtures.category(11)]
        )
        #expect(h.shields.currentShields().webDomains == [TokenFixtures.webDomain(3), TokenFixtures.webDomain(13)])
    }

    @Test func blockActionsRejectsMainRemovalWhenCleanupFails() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let screenTime = FakeScreenTimeService()
        let scheduleService = ScheduleService(activityCenter: activity, sharedStore: store, clock: { base })
        let timed = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { base },
            onExpirationAt: { _ in screenTime.reconcile() }
        )
        let settings = Settings()
        settings.enableCustomDomains = true
        scheduleService.mirrorCustomDomainsEnabled(true)

        let schedule = BlockSchedule(
            name: "Work",
            selection: TokenFixtures.selection(apps: [1]),
            startHour: 9,
            startMinute: 0,
            durationMinutes: 60,
            weekdays: Set(1...7),
            shouldBlock: true,
            isTimed: true,
            isEnabled: true,
            customDomains: ["example.com"]
        )
        let main = SelectedApps(selection: TokenFixtures.selection(apps: [1]), customDomains: ["example.com"])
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
        let mainRemovedOK = BlockActions.updateMainSelection(
            from: TokenFixtures.selection(apps: [1]),
            oldCustomDomains: ["example.com"],
            to: FamilyActivitySelection(),
            newCustomDomains: [],
            schedules: [schedule],
            settings: settings,
            screenTimeService: screenTime,
            timedUnblockService: timed,
            scheduleService: scheduleService
        )
        #expect(!mainRemovedOK)
        #expect(store.schedules.first?.customDomains == ["example.com"])
        #expect(timed.isMainUnblockActive)
    }

    @Test func atomicMainUpdatePreservesPermanentScheduleAndClearsRemovedTargetInOneTransaction() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["other.com"], startingAt: 8)
        _ = try h.addSchedule([1, 2], domains: ["example.com"], from: (9, 0), minutes: 15, block: true, timed: false)
        let group = h.group([1, 2])
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1, 2))

        h.passTime(to: h.at(9, 30))
        try h.unblockGroupTimed(group, .fifteenMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 35))
        #expect(h.updateMain(apps: [1], domains: ["other.com", "example.com"]))

        h.wake(at: h.at(9, 55))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["example.com"])
    }

    @Test func togglingCustomDomainsRestoresActiveTimedScheduleWebsitesWithoutStrippingOnDisable() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"], startingAt: 8)
        let schedule = try h.addSchedule([1], domains: ["reddit.com"], from: (9, 0), minutes: 60, block: true)

        h.settings.enableCustomDomains = false
        h.scheduleService.syncCustomDomainsToggle(
            false,
            schedules: [schedule],
            hasCompletedOnboarding: true,
            screenTimeService: h.screenTime,
            constrainedTo: h.mainConstraint
        )
        #expect(h.store.schedules.first?.customDomains == ["reddit.com"])

        h.openApp(at: h.at(8, 30))
        #expect(h.store.schedules.first?.customDomains.isEmpty == true)

        h.wake(at: h.at(9, 15))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.settings.enableCustomDomains = true
        h.scheduleService.syncCustomDomainsToggle(
            true,
            schedules: [schedule],
            hasCompletedOnboarding: true,
            screenTimeService: h.screenTime,
            constrainedTo: h.mainConstraint
        )
        #expect(h.store.schedules.first?.customDomains == ["reddit.com"])
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["reddit.com"])
    }
}
