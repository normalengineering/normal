import DeviceActivity
import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct SelectionAndScheduleEditTests {
    @Test func removingBlockedAppsFromMainSelectionUnblocksThemImmediately() {
        let h = BlockingHarness(mainApps: [1, 2, 3], customDomains: ["a.com", "b.com"])
        h.blockAll()
        #expect(h.blocked == h.apps(1, 2, 3))
        #expect(h.blockedDomains == ["a.com", "b.com"])

        h.updateMain(apps: [1, 2], domains: ["a.com"])

        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["a.com"])
        #expect(!h.screenTime.isCustomDomainShielded("b.com"))
        #expect(h.screenTime.isCustomDomainShielded("a.com"))
    }

    @Test func removingAppFromMainSelectionStopsActiveScheduleFromOrphaningIt() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 9)
        let schedule = try h.addSchedule([1, 2], from: (9, 0), minutes: 120, block: true)
        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1, 2))

        h.updateMain(apps: [1])

        let narrowed = TokenFixtures.selection(apps: [1])
        #expect(h.blocked == h.apps(1))
        #expect(!schedule.selection.isSubset(of: narrowed))
        let storedSelection = try FamilyActivitySelection.fromData(#require(h.store.schedules.first?.selectionData))
        #expect(storedSelection == narrowed)
        h.wake(at: h.at(9, 30, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func emptyingMainSelectionDuringTimedUnblockCancelsTimerAndLiftsAppDeletion() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(10))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.timedUnblock.isMainUnblockActive)
        #expect(!h.appDeletionBlocked)

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [])

        #expect(!h.timedUnblock.isMainUnblockActive)
        h.wake(at: h.at(10, 35))
        #expect(h.blocked.isEmpty)
        #expect(!h.appDeletionBlocked)
    }

    @Test func editingPermanentScheduleRulesPreservesAppliedStateWithoutRetroactiveFiring() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        let permanent = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(11))
        permanent.selection = TokenFixtures.selection(apps: [1, 2])
        try h.save(permanent)
        #expect(h.blocked == h.apps(1))

        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func togglingAndDeletingOtherScheduleKeepsNeedsSyncScheduleConstrained() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 9, constrainSchedules: true)
        let scheduleA = try h.addSchedule([1, 2], from: (10, 0), minutes: 120, block: true)
        let scheduleB = try h.addSchedule([1], from: (13, 0), minutes: 60, block: true)

        h.passTime(to: h.at(9, 30))
        h.updateMain(apps: [1])

        let narrowed = TokenFixtures.selection(apps: [1])
        try h.toggle(scheduleB)
        let afterToggle = try FamilyActivitySelection.fromData(
            #require(h.store.schedules.first { $0.id == scheduleA.id }?.selectionData)
        )
        #expect(afterToggle == narrowed)

        try h.delete(scheduleB)
        let afterRemove = try FamilyActivitySelection.fromData(
            #require(h.store.schedules.first { $0.id == scheduleA.id }?.selectionData)
        )
        #expect(afterRemove == narrowed)

        h.openApp(at: h.at(9, 45))
        let afterReopen = try FamilyActivitySelection.fromData(
            #require(h.store.schedules.first { $0.id == scheduleA.id }?.selectionData)
        )
        #expect(afterReopen == narrowed)

        h.wake(at: h.at(10, 30))
        #expect(h.blocked == h.apps(1))
    }

    @Test func removingGroupAppsFromMainSelectionCancelsGroupTimedUnblock() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        let group = h.group([1, 2])
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [3])

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.blocked == h.apps(3))
    }

    @Test(arguments: [false, true])
    func renamingScheduleWithDisabledCustomDomainsDoesNotResetActivation(disabledAfterStart: Bool) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"], startingAt: 9, constrainSchedules: true)
        if !disabledAfterStart {
            h.settings.enableCustomDomains = false
            h.scheduleService.mirrorCustomDomainsEnabled(false)
        }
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

        h.passTime(to: h.at(9, 20))
        h.screenTime.unblock(selection: TokenFixtures.selection(apps: [1]))
        #expect(h.blocked.isEmpty)

        if disabledAfterStart {
            h.passTime(to: h.at(9, 30))
            h.setCustomDomainsEnabled(false)
        }

        h.passTime(to: h.at(9, 45))
        schedule.name = "Deep Focus"
        try h.save(schedule)
        #expect(h.blocked.isEmpty)
    }

    @Test func disablingCustomDomainsClearsManualDomainStateAgainstResurrection() {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"])
        h.blockAll()
        #expect(h.blockedDomains == ["reddit.com"])

        h.setCustomDomainsEnabled(false)
        #expect(h.blockedDomains.isEmpty)

        h.setCustomDomainsEnabled(true)
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func reEnablingCustomDomainsReSyncsScheduleDomainsToSharedStore() throws {
        let h = BlockingHarness(
            mainApps: [1, 2],
            customDomains: ["reddit.com"],
            startingAt: 9,
            constrainSchedules: true
        )
        let weekday = Calendar.current.component(.weekday, from: h.day)
        _ = try h.addSchedule(
            [1],
            domains: ["reddit.com"],
            from: (10, 0),
            minutes: 120,
            block: true,
            weekdays: [weekday]
        )
        #expect(h.store.schedules.first?.customDomains == ["reddit.com"])

        h.passTime(to: h.at(9, 15))
        h.setCustomDomainsEnabled(false)

        h.updateMain(apps: [1])
        #expect(h.store.schedules.first?.customDomains == [])

        h.passTime(to: h.at(9, 30))
        h.setCustomDomainsEnabled(true)

        #expect(h.store.schedules.first?.customDomains == ["reddit.com"])
        h.wake(at: h.at(10, 15))
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func reEnablingCustomDomainsMidScheduleResumesScheduledDomainWithoutResurrectingManualUnblock() throws {
        let h = BlockingHarness(
            mainApps: [1],
            customDomains: ["reddit.com", "news.com"],
            startingAt: 9,
            constrainSchedules: true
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
        h.screenTime.unblock(selection: FamilyActivitySelection(), customDomains: ["news.com"])
        #expect(h.blockedDomains == ["reddit.com"])

        h.passTime(to: h.at(9, 30))
        h.setCustomDomainsEnabled(false)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 45))
        h.setCustomDomainsEnabled(true)
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func reAddingAppToMainSelectionReconcilesActiveBlockScheduleImmediately() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        _ = try h.addSchedule([1, 2], from: (9, 0), minutes: 120, block: true)

        h.passTime(to: h.at(8, 30))
        h.updateMain(apps: [1])

        h.wake(at: h.at(9, 15))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(9, 30))
        h.updateMain(apps: [1, 2])
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test(arguments: [false, true])
    func materializedPermanentScheduleKeepsOrderingOverEarlierOppositeScheduleAfterTimedUnblockExpires(
        laterBlocks: Bool
    ) throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        let group = h.group([1])
        h.blockAll()

        h.passTime(to: h.at(9, 0))
        try h.unblockGroupTimed(group, .oneHour)
        #expect(h.blocked == h.apps(2))

        _ = try h.addSchedule([1], from: (9, 10), minutes: 15, block: !laterBlocks, timed: false)
        let laterSchedule = try h.addSchedule([1], from: (9, 15), minutes: 15, block: laterBlocks, timed: false)
        h.wake(at: h.at(9, 20))
        #expect(h.blocked == h.apps(2))

        h.passTime(to: h.at(9, 30))
        laterSchedule.startHour = 11
        laterSchedule.startMinute = 0
        try h.save(laterSchedule)
        #expect(h.blocked == h.apps(2))

        h.wake(at: h.at(10, 1))
        #expect(h.blocked == (laterBlocks ? h.apps(1, 2) : h.apps(2)))
    }

    @Test func materializedPermanentUnblockPreservesMidUnblockManualBlockUntilExpiry() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        let group = h.group([1])
        h.blockAll()

        h.passTime(to: h.at(9, 0))
        try h.unblockGroupTimed(group, .oneHour)
        #expect(h.blocked == h.apps(2))

        h.passTime(to: h.at(9, 5))
        h.screenTime.block(selection: TokenFixtures.selection(apps: [1]))
        #expect(h.blocked == h.apps(1, 2))

        let permUnblock = try h.addSchedule([1], from: (9, 15), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(9, 20))
        #expect(h.blocked == h.apps(1, 2))

        h.passTime(to: h.at(9, 30))
        permUnblock.startHour = 11
        permUnblock.startMinute = 0
        try h.save(permUnblock)
        #expect(h.blocked == h.apps(1, 2))

        h.wake(at: h.at(10, 1))
        #expect(h.blocked == h.apps(2))
    }

    @Test func disablingAndDeletingFiredPermanentBlockDuringTimedUnblockPreservesBlockAfterExpiry() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        let disabledSchedule = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        let deletedSchedule = try h.addSchedule([2], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1, 2))

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 5))
        try h.toggle(disabledSchedule)
        try h.delete(deletedSchedule)
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func disablingAndDeletingFiredPermanentUnblockDoesNotRestoreOlderManualBlock() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        h.blockAll()
        let disabledUnblock = try h.addSchedule([1], from: (9, 0), minutes: 15, block: false, timed: false)
        let deletedUnblock = try h.addSchedule([2], from: (9, 0), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(11, 0))
        try h.toggle(disabledUnblock)
        try h.delete(deletedUnblock)
        #expect(h.blocked.isEmpty)
    }

    @Test func editingMainSelectionDuringTimedUnblockDoesNotResurrectClearedCustomDomains() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["reddit.com"])
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)

        h.passTime(to: h.at(10, 5))
        h.setCustomDomainsEnabled(false)

        h.passTime(to: h.at(10, 10))
        h.setCustomDomainsEnabled(true)

        h.passTime(to: h.at(10, 15))
        h.updateMain(apps: [1, 2, 3])

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1, 2, 3))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func wideningPermanentScheduleViaMainSelectionOrCustomDomainsDoesNotFireRetroactively() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["reddit.com"], startingAt: 8)
        _ = try h.addSchedule([1, 2], domains: ["reddit.com"], from: (9, 0), minutes: 15, block: true, timed: false)

        h.passTime(to: h.at(8, 30))
        h.updateMain(apps: [1])
        h.setCustomDomainsEnabled(false)

        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(11, 0))
        h.updateMain(apps: [1, 2])
        h.setCustomDomainsEnabled(true)

        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked == h.apps(1, 2))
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

    @Test func updateMainSelectionPrunesAndCancelsCoexistingGroupTimedUnblockDuringMainTimedUnblock() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        h.settings.blockAllPreventsAppDelete = true
        let group = h.group([1, 2])
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.oneHour)

        h.passTime(to: h.at(10, 5))
        h.blockGroup(group)
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.timedUnblock.isMainUnblockActive)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))

        h.passTime(to: h.at(10, 10))
        h.updateMain(apps: [1, 3])
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        let narrowedDTO = try #require(h.store.timedUnblocks.first { $0.id == group.id.uuidString })
        #expect(try FamilyActivitySelection.fromData(narrowedDTO.selectionData) == TokenFixtures.selection(apps: [1]))

        h.passTime(to: h.at(10, 15))
        h.updateMain(apps: [3])
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.timedUnblock.isMainUnblockActive)

        let group3 = h.group([3])
        h.blockGroup(group3)
        try h.unblockGroupTimed(group3, .thirtyMinutes)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group3.id))

        h.passTime(to: h.at(10, 20))
        h.updateMain(apps: [])
        #expect(h.timedUnblock.activeUnblocks.isEmpty)
        #expect(h.blocked.isEmpty)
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
        let mixedDTO = try #require(h.store.timedUnblocks.first { $0.id == mixedGroup.id.uuidString })
        #expect(mixedDTO.customDomains.isEmpty)
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(11, 0))
        h.setCustomDomainsEnabled(true)
        h.blockAll()
        try h.unblockAllTimed(.thirtyMinutes)

        h.passTime(to: h.at(11, 5))
        h.setCustomDomainsEnabled(false)
        #expect(h.timedUnblock.isMainUnblockActive)
        let mainDTO = try #require(h.store.timedUnblocks.first { $0.id == TimedUnblockService.mainID })
        #expect(mainDTO.customDomains.isEmpty)

        h.wake(at: h.at(11, 35))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func emptyingMainSelectionWithoutMainTimedUnblockCancelsGroupTimersAndLiftsAppDeletion() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        h.settings.blockAllPreventsAppDelete = true
        let group = h.group([1])
        h.blockAll()

        h.passTime(to: h.at(10, 0))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.appDeletionBlocked)

        h.settings.blockAllPreventsAppDelete = false
        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [])
        #expect(h.timedUnblock.activeUnblocks.isEmpty)
        #expect(h.blocked.isEmpty)
        #expect(!h.appDeletionBlocked)
    }

    @Test func clearBlockedClearsMaterializedPermanentDomainScheduleAfterBlockAllMovedBaseline() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"], startingAt: 8, constrainSchedules: true)
        h.blockAll()

        let permanent = try h.addSchedule([], domains: ["reddit.com"], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blockedDomains == ["reddit.com"])

        h.passTime(to: h.at(9, 30))
        permanent.startHour = 11
        try h.save(permanent)
        let preserved = try #require(h.store.loadManualBlockState()?.customDomains.scheduleEntries["reddit.com"])
        #expect(preserved.isBlocked)

        h.passTime(to: h.at(9, 45))
        h.setCustomDomainsEnabled(false)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 50))
        h.setCustomDomainsEnabled(true)
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func wideningPermanentScheduleInsideRegistrationWindowPreservesManualUnblockAndWaitsForNextStart() throws {
        let h = BlockingHarness(
            mainApps: [1, 2],
            customDomains: ["reddit.com"],
            startingAt: 8,
            constrainSchedules: true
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
        h.screenTime.unblock(selection: TokenFixtures.selection(apps: [1]))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 10))
        h.setCustomDomainsEnabled(true)
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 12))
        permanent.selection = TokenFixtures.selection(apps: [1, 2])
        try h.save(permanent)
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.wake(at: h.at(9, 5, dayOffset: 1))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func removingAndRestoringTargetDuringActiveTimedScheduleRestoresCoverageWhilePreservingManualUnblock() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["reddit.com", "news.com"], startingAt: 9)
        _ = try h.addSchedule([1, 2], domains: ["reddit.com", "news.com"], from: (9, 0), minutes: 120, block: true)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["reddit.com", "news.com"])

        h.passTime(to: h.at(9, 10))
        h.screenTime.unblock(selection: TokenFixtures.selection(apps: [2]), customDomains: ["news.com"])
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
        h.updateMain(apps: [2])
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 50))
        h.updateMain(apps: [1, 2])
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func emptyingMainSelectionPreservesSeparatelyEnabledAppDeletionProtection() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        h.settings.blockAllPreventsAppDelete = true

        h.screenTime.enablePreventAppDelete()
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(9, 0))
        h.updateMain(apps: [])
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(10, 0))
        h.main.selection = TokenFixtures.selection(apps: [1, 2])
        h.blockAll()
        try h.unblockAllTimed(.thirtyMinutes)

        h.passTime(to: h.at(10, 5))
        h.updateMain(apps: [])
        h.wake(at: h.at(10, 35))
        #expect(h.appDeletionBlocked)
    }

    @Test func disablingCustomDomainsDuringWebsiteOnlyTimerPreservesNewerStandaloneAppDeletion() throws {
        let h = BlockingHarness(mainApps: [], customDomains: ["reddit.com"])
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(!h.appDeletionBlocked)

        h.passTime(to: h.at(10, 5))
        h.screenTime.enablePreventAppDelete()
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(10, 10))
        h.setCustomDomainsEnabled(false)
        #expect(!h.timedUnblock.isMainUnblockActive)
        #expect(h.appDeletionBlocked)

        h.wake(at: h.at(10, 35))
        #expect(h.appDeletionBlocked)
    }

    @Test func permanentScheduleWithFutureActivationNeverEmitsFutureClaimAcrossDSTSpringForward() throws {
        var chicago = Calendar(identifier: .gregorian)
        chicago.timeZone = try #require(TimeZone(identifier: "America/Chicago"))

        let satStart = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 10, minute: 0))
        )
        let futureActivation = satStart.addingTimeInterval(TimeInterval(1440 * 60))
        let sunBeforeActivation = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 10, minute: 5))
        )
        let sunManualUnblock = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 10, minute: 10))
        )
        let sunAfterActivation = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 11, minute: 5))
        )
        let sunLaterUnblock = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 11, minute: 10))
        )

        let selection = TokenFixtures.selection(apps: [1, 2])
        let dto = ScheduleDTO(
            id: UUID(),
            name: "Daily",
            selectionData: try selection.toData(),
            startHour: 10,
            startMinute: 0,
            durationMinutes: 1440,
            weekdays: Set(1...7),
            shouldBlock: true,
            isTimed: false,
            customDomains: [],
            isEnabled: true,
            activatedAt: futureActivation
        )

        var manual = ManualBlockState()
        func plan(at date: Date) -> ShieldPlan {
            ShieldResolver.plan(
                manual: manual,
                enabledSchedules: [dto],
                timedUnblocks: [],
                customDomainsEnabled: false,
                at: date,
                calendar: chicago
            )
        }

        manual.block(selection, customDomains: [], at: satStart)
        #expect(plan(at: sunBeforeActivation).applications == selection.applicationTokens)

        manual.unblock(selection, customDomains: [], at: sunManualUnblock)
        #expect(plan(at: sunManualUnblock).applications.isEmpty)
        #expect(plan(at: sunAfterActivation).applications == selection.applicationTokens)

        manual.unblock(selection, customDomains: [], at: sunLaterUnblock)
        #expect(plan(at: sunLaterUnblock).applications.isEmpty)
    }

    @Test(arguments: [true, false])
    func disablingCustomDomainsWhileBlockedWebsiteOnlyRespectsAppDeletionOwnership(blockAllOwned: Bool) {
        let h = BlockingHarness(mainApps: [], customDomains: ["reddit.com"], startingAt: 10)
        h.settings.blockAllPreventsAppDelete = blockAllOwned
        h.blockAll()
        if blockAllOwned {
            h.settings.blockAllPreventsAppDelete = false
        } else {
            h.passTime(to: h.at(10, 2))
            h.screenTime.enablePreventAppDelete()
        }
        #expect(h.blockedDomains == ["reddit.com"])
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(10, 5))
        h.setCustomDomainsEnabled(false)
        #expect(h.blockedDomains.isEmpty)
        #expect(h.appDeletionBlocked == !blockAllOwned)
    }

    @Test func editingEnabledPermanentScheduleStartTimeNeverFiresRetroactivelyAndFiresFutureStartOnTime() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        let schedule = try h.addSchedule([1], from: (10, 0), minutes: 60, block: true, timed: false)
        h.wake(at: h.at(10, 5))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(10, 20))
        h.unblockGroupPermanently(h.group([1]))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 30))
        schedule.startMinute = 15
        try h.save(schedule)
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(11, 20))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(11, 25))
        schedule.startHour = 11
        schedule.startMinute = 45
        try h.save(schedule)
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(11, 46))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(11, 50))
        h.unblockGroupPermanently(h.group([1]))
        h.wake(at: h.at(11, 46, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func syncAndPersistCapturesSingleDecisionTimeAcrossPermanentScheduleStart() throws {
        let day = Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: 1, to: .now)!)
        let weekday = Calendar.current.component(.weekday, from: day)
        let beforeStart = Calendar.current.date(bySettingHour: 8, minute: 59, second: 59, of: day)!
        let afterStart = Calendar.current.date(bySettingHour: 9, minute: 0, second: 1, of: day)!
        let atNineOhFive = Calendar.current.date(bySettingHour: 9, minute: 5, second: 0, of: day)!
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        var screenTimeNow = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: day)!
        let screenTime = ScreenTimeService(
            defaults: UserDefaults(suiteName: "single-clock-\(UUID().uuidString)")!,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { screenTimeNow }
        )
        let schedule = BlockSchedule(
            name: "Weekly",
            selection: TokenFixtures.selection(apps: [1]),
            startHour: 9,
            startMinute: 0,
            durationMinutes: 15,
            weekdays: [weekday],
            shouldBlock: true,
            isTimed: false,
            isEnabled: true
        )
        var scheduleClockReadings = [screenTimeNow, beforeStart, afterStart]
        var scheduleClockReads = 0
        let service = ScheduleService(
            activityCenter: activity,
            sharedStore: store,
            clock: {
                scheduleClockReads += 1
                let next = scheduleClockReadings.first ?? afterStart
                if scheduleClockReadings.count > 1 {
                    scheduleClockReadings.removeFirst()
                }
                return next
            }
        )
        try service.syncAndPersist(schedule, allSchedules: [schedule], screenTimeService: screenTime)

        scheduleClockReads = 0
        screenTimeNow = beforeStart
        schedule.selection = TokenFixtures.selection(apps: [1, 2])
        try service.syncAndPersist(schedule, allSchedules: [schedule], screenTimeService: screenTime)
        #expect(scheduleClockReads == 1)

        screenTimeNow = atNineOhFive
        screenTime.reconcile()
        #expect(shields.currentShields().applications == TokenFixtures.selection(apps: [1, 2]).applicationTokens)
    }

    @Test(arguments: [false, true])
    func cancellingMainTimerAfterDisablingAppDeleteSettingRespectsSavedOwnership(websiteOnly: Bool) throws {
        let h = BlockingHarness(
            mainApps: websiteOnly ? [] : [1],
            customDomains: websiteOnly ? ["reddit.com"] : [],
            startingAt: 10
        )
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        #expect(h.appDeletionBlocked)

        h.settings.blockAllPreventsAppDelete = false
        h.passTime(to: h.at(10, 5))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.appDeletionBlocked)

        h.passTime(to: h.at(10, 10))
        if websiteOnly {
            h.setCustomDomainsEnabled(false)
        } else {
            h.updateMain(apps: [])
        }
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
            startingAt: 9,
            constrainSchedules: true
        )
        let schedule = try h.addSchedule([1], domains: ["a.com", "b.com"], from: (9, 0), minutes: 120, block: true)
        let other = try h.addSchedule([2], from: (14, 0), minutes: 60, block: true)
        h.blockAll()
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["a.com", "b.com"])

        h.passTime(to: h.at(9, 30))
        h.updateMain(apps: rotatedApps, domains: ["a.com"])

        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["a.com"])
        let dtoAfterEdit = try #require(h.store.schedules.first { $0.id == schedule.id })
        #expect(try FamilyActivitySelection.fromData(dtoAfterEdit.selectionData) == TokenFixtures.selection(apps: [1]))
        #expect(dtoAfterEdit.customDomains == ["a.com"])

        try h.toggle(other)
        try h.delete(other)
        h.setCustomDomainsEnabled(false)
        h.openApp(at: h.at(9, 45))

        let dtoAfterSyncs = try #require(h.store.schedules.first { $0.id == schedule.id })
        #expect(try FamilyActivitySelection.fromData(dtoAfterSyncs.selectionData) == TokenFixtures.selection(apps: [1]))
        #expect(dtoAfterSyncs.customDomains.isEmpty)

        h.unblockAllPermanently()
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(9, 30, dayOffset: 1))
        #expect(h.blocked == h.apps(1))

        h.updateMain(apps: [], domains: [])
        let dtoAfterEmpty = try #require(h.store.schedules.first { $0.id == schedule.id })
        #expect(try FamilyActivitySelection.fromData(dtoAfterEmpty.selectionData).isEmpty)
        #expect(h.blocked.isEmpty)

        let manualOnly = BlockingHarness(mainApps: [1, 2], customDomains: ["a.com"], startingAt: 9)
        manualOnly.blockAll()
        manualOnly.updateMain(apps: rotatedApps, domains: ["a.com"])
        #expect(manualOnly.blocked == manualOnly.apps(1, 2))
        manualOnly.updateMain(apps: [], domains: ["a.com"])
        #expect(manualOnly.blocked.isEmpty)
        #expect(manualOnly.blockedDomains == ["a.com"])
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
        let h = BlockingHarness(mainApps: [1, 2, 3], startingAt: 9, constrainSchedules: true)
        let schedule = try h.addSchedule([1, 2, 3], from: (10, 0), minutes: 60, block: true)

        h.passTime(to: h.at(9, 10))
        h.updateMain(apps: [1])
        #expect(
            try FamilyActivitySelection.fromData(#require(h.store.schedules.first?.selectionData))
                == TokenFixtures.selection(apps: [1])
        )

        h.passTime(to: h.at(9, 20))
        h.updateMain(apps: [1, 2])
        #expect(
            try FamilyActivitySelection.fromData(#require(h.store.schedules.first?.selectionData))
                == TokenFixtures.selection(apps: [1, 2])
        )

        h.passTime(to: h.at(9, 30))
        h.updateMain(apps: [11, 12])
        #expect(
            try FamilyActivitySelection.fromData(#require(h.store.schedules.first?.selectionData))
                == TokenFixtures.selection(apps: [1, 2])
        )

        schedule.selection = TokenFixtures.selection(apps: [11])
        try h.save(schedule)
        #expect(
            try FamilyActivitySelection.fromData(#require(h.store.schedules.first?.selectionData))
                == TokenFixtures.selection(apps: [11])
        )
    }

    @Test func corruptOrMissingScheduleDTOConstrainsStrictlyToMainSelection() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 9, constrainSchedules: true)
        let schedule = try h.addSchedule([1, 2], from: (10, 0), minutes: 60, block: true)
        #expect(
            try FamilyActivitySelection.fromData(#require(h.store.schedules.first?.selectionData))
                == TokenFixtures.selection(apps: [1])
        )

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
        #expect(
            try FamilyActivitySelection.fromData(#require(h.store.schedules.first { $0.id == schedule.id }?.selectionData))
                == TokenFixtures.selection(apps: [1])
        )
    }

    @Test func emptyingAppsDuringMainTimedUnblockClearsPreRotationLeftovers() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["a.com"], startingAt: 8, constrainSchedules: true)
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

    @Test func emergencyUnblockPreservesNarrowedScheduleDTOAcrossRelaunchAndRotation() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3], startingAt: 9, constrainSchedules: true)
        _ = try h.addSchedule([1, 2, 3], from: (10, 0), minutes: 60, block: true)

        h.passTime(to: h.at(9, 10))
        h.updateMain(apps: [1])
        #expect(
            try FamilyActivitySelection.fromData(#require(h.store.schedules.first?.selectionData))
                == TokenFixtures.selection(apps: [1])
        )

        h.emergencyUnblock()
        h.openApp(at: h.at(9, 20))
        h.updateMain(apps: [11])
        #expect(
            try FamilyActivitySelection.fromData(#require(h.store.schedules.first?.selectionData))
                == TokenFixtures.selection(apps: [1])
        )
    }

    @Test func failedPermanentSchedulePreservationRetainsDTOAcrossAllWritesUntilPreservationSucceeds() throws {
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let screenTime = FakeScreenTimeService()
        let day = Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: 1, to: .now)!)
        var now = Calendar.current.date(bySettingHour: 9, minute: 30, second: 0, of: day)!
        let service = ScheduleService(activityCenter: activity, sharedStore: store, clock: { now })

        let schedule = BlockSchedule(
            name: "Work",
            selection: TokenFixtures.selection(apps: [1]),
            startHour: 9,
            startMinute: 0,
            durationMinutes: 15,
            weekdays: Set(1...7),
            shouldBlock: true,
            isTimed: false,
            isEnabled: true
        )
        let other = BlockSchedule(
            name: "Other",
            selection: TokenFixtures.selection(apps: [2]),
            startHour: 11,
            startMinute: 0,
            durationMinutes: 60,
            weekdays: Set(1...7),
            shouldBlock: true,
            isTimed: true,
            isEnabled: true
        )
        try service.syncAndPersist(schedule, allSchedules: [schedule, other], screenTimeService: screenTime)
        try service.syncAndPersist(other, allSchedules: [schedule, other], screenTimeService: screenTime)
        let originalDTO = try #require(store.schedules.first { $0.id == schedule.id })
        let activityName = SharedConstants.scheduleActivityName(for: schedule.id)

        screenTime.preservePermanentScheduleResult = false
        now = Calendar.current.date(bySettingHour: 9, minute: 35, second: 0, of: day)!

        #expect(throws: ScheduleRegistrationError.storageUnavailable) {
            try service.toggleEnabled(schedule, allSchedules: [schedule, other], screenTimeService: screenTime)
        }
        #expect(schedule.isEnabled)
        #expect(store.schedules.first { $0.id == schedule.id }?.isEnabled == true)

        schedule.startHour = 14
        #expect(throws: ScheduleRegistrationError.storageUnavailable) {
            try service.syncAndPersist(schedule, allSchedules: [schedule, other], screenTimeService: screenTime)
        }
        #expect(store.schedules.first { $0.id == schedule.id }?.startHour == originalDTO.startHour)
        #expect(store.schedules.first { $0.id == schedule.id }?.activatedAt == originalDTO.activatedAt)
        #expect(activity.monitoredActivityNames.contains(activityName))

        service.syncAllToSharedStore([other, schedule])
        #expect(store.schedules.first { $0.id == schedule.id }?.startHour == originalDTO.startHour)
        #expect(store.schedules.first { $0.id == schedule.id }?.activatedAt == originalDTO.activatedAt)

        other.startHour = 12
        try service.syncAndPersist(other, allSchedules: [schedule, other], screenTimeService: screenTime)
        #expect(store.schedules.first { $0.id == schedule.id }?.startHour == originalDTO.startHour)

        let main = SelectedApps(selection: TokenFixtures.selection(apps: [1, 2]))
        schedule.startHour = 9
        schedule.selection = TokenFixtures.selection(apps: [1, 2])
        service.syncConstrained(
            [schedule, other],
            constrainedTo: main.effectiveConstraint(customDomainsEnabled: false),
            screenTimeService: screenTime
        )
        #expect(
            try FamilyActivitySelection.fromData(#require(store.schedules.first { $0.id == schedule.id }?.selectionData))
                == TokenFixtures.selection(apps: [1])
        )

        #expect(throws: ScheduleRegistrationError.storageUnavailable) {
            try service.remove(schedule, remaining: [other], screenTimeService: screenTime)
        }
        #expect(store.schedules.contains { $0.id == schedule.id })
        #expect(activity.monitoredActivityNames.contains(activityName))

        service.syncAllToSharedStore([other])
        #expect(store.schedules.contains { $0.id == schedule.id })

        try service.remove(other, remaining: [], screenTimeService: screenTime)
        #expect(store.schedules.map(\.id) == [schedule.id])
        #expect(activity.monitoredActivityNames.contains(activityName))

        let timedUnblock = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            onExpiration: { screenTime.reconcile() }
        )
        let settings = Settings()
        BlockActions.updateMainSelection(
            from: TokenFixtures.selection(apps: [1, 2]),
            oldCustomDomains: [],
            to: FamilyActivitySelection(),
            newCustomDomains: [],
            schedules: [],
            settings: settings,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock,
            scheduleService: service
        )
        #expect(store.schedules.map(\.id) == [schedule.id])

        screenTime.preservePermanentScheduleResult = true
        BlockActions.updateMainSelection(
            from: TokenFixtures.selection(apps: [1, 2]),
            oldCustomDomains: [],
            to: FamilyActivitySelection(),
            newCustomDomains: [],
            schedules: [],
            settings: settings,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock,
            scheduleService: service
        )
        #expect(store.schedules.isEmpty)
        #expect(!activity.monitoredActivityNames.contains(activityName))
    }

    @Test func disableAllStopsOrphanedScheduleActivities() throws {
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let screenTime = FakeScreenTimeService()
        let service = ScheduleService(activityCenter: activity, sharedStore: store)
        let orphanName = SharedConstants.scheduleActivityName(for: UUID())
        activity.monitoredActivityNames.insert(orphanName)
        activity.monitoredActivityNames.insert(SharedConstants.usageLimitsActivityName)

        service.disableAll([], screenTimeService: screenTime)

        #expect(!activity.monitoredActivityNames.contains(orphanName))
        #expect(activity.monitoredActivityNames.contains(SharedConstants.usageLimitsActivityName))
    }

    @Test func exactMainStartDateManualBlockIsPreservedOnUnconfirmedRemoval() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let shields = InMemoryShieldStore()
        let activity = FakeDeviceActivityCenter()
        let screenTime = ScreenTimeService(
            defaults: UserDefaults(suiteName: "exact-boundary-\(UUID().uuidString)") ?? .standard,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base }
        )

        var manual = ManualBlockState()
        manual.block(TokenFixtures.selection(apps: [1]), customDomains: [], at: base)
        manual.block(TokenFixtures.selection(apps: [2]), customDomains: [], at: base.addingTimeInterval(-1))
        store.saveManualBlockState(manual)

        screenTime.updateMainList(
            from: TokenFixtures.selection(apps: [1, 2]),
            customDomains: [],
            to: TokenFixtures.selection(apps: [11, 12]),
            customDomains: [],
            addedBlockedAsOf: base.addingTimeInterval(-1),
            unconfirmedRemovalBefore: base
        )

        let updated = try #require(store.loadManualBlockState())
        let app1 = try #require(TokenFixtures.selection(apps: [1]).applicationTokens.first)
        let app2 = try #require(TokenFixtures.selection(apps: [2]).applicationTokens.first)
        #expect(updated.applications.entry(for: app1).isBlocked)
        #expect(!updated.applications.entry(for: app2).isBlocked)
    }

    @Test func blockActionsRejectsMainRemovalAndCustomDomainDisableWhenCleanupFails() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let screenTime = FakeScreenTimeService()
        let scheduleService = ScheduleService(activityCenter: activity, sharedStore: store, clock: { base })
        let timed = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { base },
            onExpiration: { screenTime.reconcile() }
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
        let disabledOK = BlockActions.setCustomDomainsEnabled(
            false,
            settings: settings,
            schedules: [schedule],
            mainSelection: SelectedApps(selection: FamilyActivitySelection(), customDomains: ["example.com"]),
            screenTimeService: screenTime,
            timedUnblockService: timed,
            scheduleService: scheduleService
        )
        #expect(!disabledOK)
        #expect(settings.enableCustomDomains)
        #expect(store.isCustomDomainsEnabled())
        #expect(store.schedules.first?.customDomains == ["example.com"])
        #expect(timed.isMainUnblockActive)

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

        screenTime.reconcileResult = true
        let disabledRetryOK = BlockActions.setCustomDomainsEnabled(
            false,
            settings: settings,
            schedules: [schedule],
            mainSelection: SelectedApps(selection: FamilyActivitySelection(), customDomains: ["example.com"]),
            screenTimeService: screenTime,
            timedUnblockService: timed,
            scheduleService: scheduleService
        )
        #expect(disabledRetryOK)
        #expect(!settings.enableCustomDomains)
        #expect(!store.isCustomDomainsEnabled())
        #expect(store.schedules.first?.customDomains.isEmpty == true)
        #expect(!timed.isMainUnblockActive)
    }

    @Test func setCustomDomainsEnabledRejectsEnablementWhenPermanentSchedulePreservationFails() throws {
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
            onExpiration: { screenTime.reconcile() }
        )
        let settings = Settings()
        settings.enableCustomDomains = false
        scheduleService.mirrorCustomDomainsEnabled(false)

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
            constrainedTo: main.effectiveConstraint(customDomainsEnabled: false)
        )
        #expect(store.schedules.first?.customDomains.isEmpty == true)

        screenTime.preservePermanentScheduleResult = false
        let enabledWhileLocked = BlockActions.setCustomDomainsEnabled(
            true,
            settings: settings,
            schedules: [schedule],
            mainSelection: main,
            screenTimeService: screenTime,
            timedUnblockService: timed,
            scheduleService: scheduleService
        )
        #expect(!enabledWhileLocked)
        #expect(!settings.enableCustomDomains)
        #expect(!store.isCustomDomainsEnabled())
        #expect(store.schedules.first?.customDomains.isEmpty == true)

        screenTime.preservePermanentScheduleResult = true
        let enabledAfterRecovery = BlockActions.setCustomDomainsEnabled(
            true,
            settings: settings,
            schedules: [schedule],
            mainSelection: main,
            screenTimeService: screenTime,
            timedUnblockService: timed,
            scheduleService: scheduleService
        )
        #expect(enabledAfterRecovery)
        #expect(settings.enableCustomDomains)
        #expect(store.isCustomDomainsEnabled())
        #expect(store.schedules.first?.customDomains == ["example.com"])
    }

    @Test func atomicMainUpdatePreservesPermanentScheduleAndClearsRemovedTargetInOneTransaction() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["other.com"], startingAt: 8, constrainSchedules: true)
        let schedule = try h.addSchedule([1, 2], domains: ["example.com"], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1, 2))

        h.passTime(to: h.at(10, 0))
        #expect(h.updateMain(apps: [1], domains: ["other.com", "example.com"]))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        let updatedDTO = try #require(h.store.schedules.first { $0.id == schedule.id })
        #expect(try FamilyActivitySelection.fromData(updatedDTO.selectionData) == TokenFixtures.selection(apps: [1]))
        #expect(updatedDTO.customDomains == ["example.com"])
        #expect(try #require(updatedDTO.activatedAt) > h.at(9, 15))
    }

    @Test(arguments: [10, 15, 30])
    func changingRunningTimedUnblockToPermanentStaysUnblocked(editMinute: Int) throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8, constrainSchedules: true)
        h.blockAll()
        let schedule = try h.addSchedule([1], from: (9, 0), minutes: 120, block: false, timed: true)

        h.wake(at: h.at(9, 5))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, editMinute))
        let resolvedDuration = ScheduleFormSheet.resolvedDurationMinutes(
            isTimed: false,
            computedDurationMinutes: 120,
            existingDurationMinutes: schedule.durationMinutes
        )
        schedule.isTimed = false
        schedule.durationMinutes = resolvedDuration
        try h.save(schedule)

        #expect(schedule.durationMinutes == 120)
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(10, 59))
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(11, 5))
        #expect(h.blocked.isEmpty)
    }

    @Test func resolvedDurationMinutesPreservesExistingDurationAndDefaultsNewPermanentToMinimum() {
        #expect(
            ScheduleFormSheet.resolvedDurationMinutes(
                isTimed: false,
                computedDurationMinutes: 60,
                existingDurationMinutes: nil
            ) == BlockSchedule.minimumDurationMinutes
        )
        #expect(
            ScheduleFormSheet.resolvedDurationMinutes(
                isTimed: false,
                computedDurationMinutes: 120,
                existingDurationMinutes: 120
            ) == 120
        )
        #expect(
            ScheduleFormSheet.resolvedDurationMinutes(
                isTimed: true,
                computedDurationMinutes: 120,
                existingDurationMinutes: 120
            ) == 120
        )
        #expect(
            ScheduleFormSheet.resolvedDurationMinutes(
                isTimed: false,
                computedDurationMinutes: 120,
                existingDurationMinutes: 5
            ) == BlockSchedule.minimumDurationMinutes
        )
    }

    @Test(arguments: [false, true])
    func deletedPermanentWebsiteScheduleDoesNotBlockAfterUpgradeWhenCustomDomainsWereDisabled(
        openAppBeforeDelete: Bool
    ) throws {
        let h = BlockingHarness(mainApps: [], customDomains: ["reddit.com"], startingAt: 8, constrainSchedules: true)
        let schedule = try h.addSchedule([], domains: ["reddit.com"], from: (9, 0), minutes: 15, block: true, timed: false)

        h.settings.enableCustomDomains = false
        h.store.setCustomDomainsEnabled(false)
        let legacyDTO = try #require(
            schedule.toDTO(activatedAt: h.at(8, 0))
        )
        h.store.schedules = [legacyDTO]

        h.wake(at: h.at(9, 10))
        #expect(h.blockedDomains.isEmpty)

        if openAppBeforeDelete {
            h.openApp(at: h.at(9, 30))
            #expect(h.blockedDomains.isEmpty)
        }

        h.passTime(to: h.at(9, 35))
        try h.delete(schedule)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 40))
        h.setCustomDomainsEnabled(true)
        #expect(h.blockedDomains.isEmpty)
        #expect(!h.screenTime.isCustomDomainShielded("reddit.com"))
    }

    @Test func upgradedMixedPermanentSchedulePreservesAppsWithoutPreservingDisabledWebsites() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"], startingAt: 8, constrainSchedules: true)
        let schedule = try h.addSchedule([1], domains: ["reddit.com"], from: (9, 0), minutes: 15, block: true, timed: false)

        h.settings.enableCustomDomains = false
        h.store.setCustomDomainsEnabled(false)
        let legacyDTO = try #require(schedule.toDTO(activatedAt: h.at(8, 0)))
        h.store.schedules = [legacyDTO]

        h.wake(at: h.at(9, 10))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.openApp(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 35))
        try h.delete(schedule)
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 40))
        h.setCustomDomainsEnabled(true)
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains.isEmpty)
    }

    @Test func enablingCustomDomainsDoesNotMaterializeOrphanedDisabledPermanentWebsiteSchedule() throws {
        let h = BlockingHarness(mainApps: [], customDomains: ["reddit.com"], startingAt: 8, constrainSchedules: true)
        h.settings.enableCustomDomains = false
        h.store.setCustomDomainsEnabled(false)

        let orphan = ScheduleDTO(
            id: UUID(),
            name: "Orphan",
            selectionData: try FamilyActivitySelection().toData(),
            startHour: 9,
            startMinute: 0,
            durationMinutes: 15,
            weekdays: Set(1...7),
            shouldBlock: true,
            isTimed: false,
            customDomains: ["reddit.com"],
            isEnabled: true,
            activatedAt: h.at(8, 0)
        )
        h.store.schedules = [orphan]

        h.passTime(to: h.at(9, 30))
        h.setCustomDomainsEnabled(true)

        #expect(h.blockedDomains.isEmpty)
        #expect(!h.screenTime.isCustomDomainShielded("reddit.com"))
    }

    @Test func repairingCorruptPermanentSchedulePreservesActiveBlock() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8, constrainSchedules: true)
        let schedule = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)

        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))

        let existing = try #require(h.store.schedules.first { $0.id == schedule.id })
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
        let repaired = try #require(h.store.schedules.first { $0.id == schedule.id })
        #expect(try FamilyActivitySelection.fromData(repaired.selectionData) == TokenFixtures.selection(apps: [1]))
        #expect(h.blocked == h.apps(1))
    }

    @Test(arguments: [false, true])
    func disablingOrDeletingCorruptPermanentSchedulePreservesActiveBlock(deleteSchedule: Bool) throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8, constrainSchedules: true)
        let schedule = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)

        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))

        let existing = try #require(h.store.schedules.first { $0.id == schedule.id })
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

        h.passTime(to: h.at(9, 30))
        if deleteSchedule {
            try h.delete(schedule)
        } else {
            try h.toggle(schedule)
        }

        #expect(h.blocked == h.apps(1))
    }

    @Test func blockedCountStaysWithinCurrentSelectionWhenPreviouslySelectedAppRemainsShielded() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8, constrainSchedules: true)
        try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(9, 10))
        try h.unblockAllTimed(.thirtyMinutes)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 15))
        #expect(h.updateMain(apps: [2]))

        h.wake(at: h.at(9, 45))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.screenTime.activeShieldCount() == 2)
        #expect(h.screenTime.blockedCount(selection: h.main.selection, customDomains: []) == 1)
        #expect(h.screenTime.blockStatus(selection: h.main.selection, customDomains: []) == .all)

        var plan = ShieldPlan()
        plan.formUnion(TokenFixtures.selection(apps: [1, 2]), customDomains: ["a.com", "b.com"])
        #expect(plan.shieldedCount == 4)
        #expect(plan.shieldedCount(for: TokenFixtures.selection(apps: [2, 3]), customDomains: ["b.com", "c.com"]) == 2)
        #expect(plan.shieldedCount(for: nil, customDomains: ["a.com"]) == 0)
    }
}
