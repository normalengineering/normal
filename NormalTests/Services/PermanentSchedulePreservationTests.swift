import DeviceActivity
import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct PermanentSchedulePreservationTests {
    @Test func editingPermanentScheduleRulesPreservesAppliedStateWithoutRetroactiveFiring() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        let permanent = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(11))
        try h.update(permanent) { $0.selection = TokenFixtures.selection(apps: [1, 2]) }
        #expect(h.blocked == h.apps(1))

        h.wake(at: h.at(9, 5, dayOffset: 1))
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
        try h.update(laterSchedule) {
            $0.startHour = 11
            $0.startMinute = 0
        }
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
        h.blockGroup(h.group([1]))
        #expect(h.blocked == h.apps(1, 2))

        let permUnblock = try h.addSchedule([1], from: (9, 15), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(9, 20))
        #expect(h.blocked == h.apps(1, 2))

        h.passTime(to: h.at(9, 30))
        try h.update(permUnblock) {
            $0.startHour = 11
            $0.startMinute = 0
        }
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

    @Test func changingFiredPermanentUnblockToTimedReblocksWhenWindowEnds() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        h.blockAll()
        let schedule = try h.addSchedule([1], from: (12, 0), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(12, 5))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(12, 30))
        try h.update(schedule) {
            $0.isTimed = true
            $0.durationMinutes = 60
        }

        h.wake(at: h.at(12, 45))
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(13, 5))
        #expect(h.blocked == h.apps(1))
    }

    @Test func changingFiredPermanentBlockToTimedKeepsAppliedBlockAfterWindowEnds() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        let schedule = try h.addSchedule([1], from: (12, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(12, 5))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(12, 30))
        try h.update(schedule) {
            $0.isTimed = true
            $0.durationMinutes = 60
        }

        h.wake(at: h.at(13, 5))
        #expect(h.blocked == h.apps(1))
    }

    @Test func unblockAllAndGroupUnblockLiftPreservedPermanentBlock() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        let schedule = try h.addSchedule([1, 2], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1, 2))

        h.passTime(to: h.at(10, 0))
        try h.delete(schedule)
        #expect(h.blocked == h.apps(1, 2))

        h.passTime(to: h.at(10, 5))
        h.unblockGroupPermanently(h.group([1]))
        #expect(h.blocked == h.apps(2))

        h.passTime(to: h.at(10, 10))
        h.unblockAllPermanently()
        #expect(h.blocked.isEmpty)
    }

    @Test func preservedCustomWebsiteFollowsCustomDomainsSetting() throws {
        let h = BlockingHarness(mainApps: [], customDomains: ["example.com"], startingAt: 8)
        let schedule = try h.addSchedule([], domains: ["example.com"], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blockedDomains == ["example.com"])

        h.passTime(to: h.at(10, 0))
        try h.delete(schedule)
        #expect(h.blockedDomains == ["example.com"])

        h.store.setCustomDomainsEnabled(false)
        h.wake(at: h.at(10, 5))
        #expect(h.blockedDomains.isEmpty)

        h.store.setCustomDomainsEnabled(true)
        h.wake(at: h.at(10, 10))
        #expect(h.blockedDomains == ["example.com"])
    }

    @Test func permanentScheduleNextActivationFiresOnTimeAcrossDSTSpringForward() throws {
        var chicago = Calendar(identifier: .gregorian)
        chicago.timeZone = try #require(TimeZone(identifier: "America/Chicago"))

        let satStart = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 10, minute: 0))
        )
        let satUnblock = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 10, minute: 30))
        )
        let satEdit = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 11, minute: 0))
        )
        let sunBlocked = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 10, minute: 5))
        )
        let sunUnblock = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 10, minute: 10))
        )
        let sunAfterUnblock = try #require(
            chicago.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 11, minute: 5))
        )

        let selection = TokenFixtures.selection(apps: [1, 2])
        let schedule = BlockSchedule(
            name: "Daily",
            selection: selection,
            startHour: 10,
            startMinute: 0,
            durationMinutes: 1440,
            weekdays: Set(1...7),
            shouldBlock: true,
            isTimed: false,
            isEnabled: true
        )
        let dto = try #require(schedule.toDTO(activatedAt: satEdit, startsAfter: satEdit))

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
        manual.unblock(selection, customDomains: [], at: satUnblock)
        #expect(plan(at: satEdit).applications.isEmpty)

        #expect(plan(at: sunBlocked).applications == selection.applicationTokens)

        manual.unblock(selection, customDomains: [], at: sunUnblock)
        #expect(plan(at: sunAfterUnblock).applications.isEmpty)
    }

    @Test func editedPermanentScheduleFiresAtTheNextLocalStartAfterTravel() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let schedule = try h.addSchedule([1], from: (9, 0), minutes: 1440, block: true, timed: false)
        h.wake(at: h.at(9, 30))
        h.unblockAllPermanently()
        h.passTime(to: h.at(10))
        try h.update(schedule) { $0.selection = h.main.selection }
        h.openApp(at: h.at(10, 5))
        #expect(h.blocked.isEmpty)

        let homeStart = h.at(9, dayOffset: 1)
        let offset = Calendar.current.timeZone.secondsFromGMT(for: homeStart)
        var destination = Calendar.current
        destination.timeZone = try #require(TimeZone(secondsFromGMT: offset + 3600))
        let localStart = homeStart.addingTimeInterval(-3600)
        var manual = try #require(h.store.loadManualBlockState())
        func plan(at date: Date) -> ShieldPlan {
            ShieldResolver.plan(
                manual: manual, enabledSchedules: h.store.loadSchedules(), timedUnblocks: [],
                customDomainsEnabled: false, at: date, calendar: destination
            )
        }

        #expect(plan(at: localStart).applications == h.apps(1, 2))
        manual.unblockAll(at: localStart.addingTimeInterval(300))
        #expect(plan(at: homeStart).applications.isEmpty)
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
        try h.update(schedule) { $0.startMinute = 25 }
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(11, 20))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(11, 25))
        try h.update(schedule) {
            $0.startHour = 11
            $0.startMinute = 45
        }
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
        let service = ScheduleService(
            activityCenter: activity,
            sharedStore: store,
            clock: {
                let next = scheduleClockReadings.first ?? afterStart
                if scheduleClockReadings.count > 1 {
                    scheduleClockReadings.removeFirst()
                }
                return next
            }
        )
        try service.syncAndPersist(schedule, allSchedules: [schedule], screenTimeService: screenTime, hasEditAccess: { true })

        screenTimeNow = beforeStart
        try service.update(
            schedule, allSchedules: [schedule], screenTimeService: screenTime, hasEditAccess: { true },
            edit: {
                $0.selection = TokenFixtures.selection(apps: [1, 2])
            })

        screenTimeNow = atNineOhFive
        screenTime.reconcile()
        #expect(shields.currentShields().applications == TokenFixtures.selection(apps: [1, 2]).applicationTokens)
    }

    @Test(arguments: [10, 15, 30])
    func changingRunningTimedUnblockToPermanentStaysUnblocked(editMinute: Int) throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        h.blockAll()
        let schedule = try h.addSchedule([1], from: (9, 0), minutes: 120, block: false, timed: true)

        h.wake(at: h.at(9, 5))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, editMinute))
        let resolvedDuration = ScheduleFormSheet.resolvedDurationMinutes(
            isTimed: false,
            computedDurationMinutes: 45,
            existing: schedule
        )
        try h.update(schedule) {
            $0.isTimed = false
            $0.durationMinutes = resolvedDuration
        }

        #expect(schedule.durationMinutes == 120)
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(10, 59))
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(11, 5))
        #expect(h.blocked.isEmpty)
    }

    @Test func resolvedDurationMinutesPreservesExistingDurationAndDefaultsNewPermanentToMinimum() {
        let timed = BlockSchedule(
            name: "Timed",
            selection: TokenFixtures.selection(apps: [1]),
            startHour: 9,
            startMinute: 0,
            durationMinutes: 120,
            weekdays: Set(1...7),
            shouldBlock: false,
            isTimed: true
        )
        let shortPermanent = BlockSchedule(
            name: "Short",
            selection: TokenFixtures.selection(apps: [1]),
            startHour: 9,
            startMinute: 0,
            durationMinutes: 5,
            weekdays: Set(1...7),
            shouldBlock: false,
            isTimed: false
        )
        #expect(
            ScheduleFormSheet.resolvedDurationMinutes(
                isTimed: false,
                computedDurationMinutes: 60,
                existing: nil
            ) == BlockSchedule.minimumDurationMinutes
        )
        #expect(
            ScheduleFormSheet.resolvedDurationMinutes(
                isTimed: false,
                computedDurationMinutes: 90,
                existing: timed
            ) == 120
        )
        #expect(
            ScheduleFormSheet.resolvedDurationMinutes(
                isTimed: true,
                computedDurationMinutes: 90,
                existing: timed
            ) == 90
        )
        #expect(
            ScheduleFormSheet.resolvedDurationMinutes(
                isTimed: false,
                computedDurationMinutes: 120,
                existing: shortPermanent
            ) == BlockSchedule.minimumDurationMinutes
        )
    }

    @Test func failedPreserveRollsBackScheduleUpdateWithoutChangingStoreOrMonitor() throws {
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let screenTime = FakeScreenTimeService()
        let service = ScheduleService(activityCenter: activity, sharedStore: store)
        let schedule = BlockSchedule(
            name: "Bedtime",
            selection: TokenFixtures.selection(apps: [1]),
            startHour: 21,
            startMinute: 0,
            durationMinutes: 15,
            weekdays: Set(1...7),
            shouldBlock: true,
            isTimed: false,
            isEnabled: true
        )
        let container = try InMemoryModelContainer.make(storing: SelectedApps(selection: schedule.selection), schedule)
        try service.syncAndPersist(schedule, allSchedules: [schedule], screenTimeService: screenTime, hasEditAccess: { true })
        let originalDTO = try #require(store.schedules.first)
        let originalActivities = activity.monitoredActivityNames

        store.manualBlockState = nil
        #expect(throws: ScheduleRegistrationError.storageUnavailable) {
            try service.update(
                schedule, allSchedules: [schedule], screenTimeService: screenTime, hasEditAccess: { true },
                edit: {
                    $0.startHour = 22
                    $0.isEnabled = false
                })
        }

        let reader = ModelContext(container)
        let saved = try #require(reader.fetch(FetchDescriptor<BlockSchedule>()).first)
        #expect(saved.startHour == 21 && saved.isEnabled)
        let storedDTO = try #require(store.schedules.first)
        #expect(schedule.startHour == 21)
        #expect(schedule.isEnabled)
        #expect(store.schedules.count == 1)
        #expect(storedDTO.id == originalDTO.id)
        #expect(storedDTO.startHour == originalDTO.startHour)
        #expect(storedDTO.isEnabled == originalDTO.isEnabled)
        #expect(storedDTO.activatedAt == originalDTO.activatedAt)
        #expect(activity.monitoredActivityNames == originalActivities)
    }

    @Test func failedPreserveKeepsScheduleStoreAndMonitorIntactOnRemove() throws {
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let screenTime = FakeScreenTimeService()
        let service = ScheduleService(activityCenter: activity, sharedStore: store)
        let schedule = BlockSchedule(
            name: "Bedtime",
            selection: TokenFixtures.selection(apps: [1]),
            startHour: 21,
            startMinute: 0,
            durationMinutes: 15,
            weekdays: Set(1...7),
            shouldBlock: true,
            isTimed: false,
            isEnabled: true
        )
        let container = try InMemoryModelContainer.make(storing: SelectedApps(selection: schedule.selection), schedule)
        try service.syncAndPersist(schedule, allSchedules: [schedule], screenTimeService: screenTime, hasEditAccess: { true })
        let originalDTO = try #require(store.schedules.first)
        let originalActivities = activity.monitoredActivityNames

        store.manualBlockState = nil
        #expect(throws: ScheduleRegistrationError.storageUnavailable) {
            try service.remove(schedule, remaining: [], screenTimeService: screenTime, hasEditAccess: { true })
        }

        let reader = ModelContext(container)
        let saved = try #require(reader.fetch(FetchDescriptor<BlockSchedule>()).first)
        #expect(saved.startHour == 21 && saved.isEnabled)
        let storedDTO = try #require(store.schedules.first)
        #expect(store.schedules.count == 1)
        #expect(storedDTO.id == originalDTO.id)
        #expect(storedDTO.startHour == originalDTO.startHour)
        #expect(storedDTO.isEnabled == originalDTO.isEnabled)
        #expect(storedDTO.activatedAt == originalDTO.activatedAt)
        #expect(activity.monitoredActivityNames == originalActivities)
    }

    @Test(.timeLimit(.minutes(5))) func aFailedDeleteIsNotSavedLater() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try RejectingModelContainer(in: directory)
        let context = ModelContext(database.container)
        let h = BlockingHarness(pendingEdits: PendingEdits(container: database.container, directory: directory.appending(path: "edits")))
        let schedule = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        context.insert(h.main)
        context.insert(schedule)
        try context.save()
        h.wake(at: h.at(9))
        h.passTime(to: h.at(9, 10))
        _ = try h.unblockAllTimed(.thirtyMinutes)

        try database.reject(.delete, on: "ZBLOCKSCHEDULE")
        #expect(throws: ScheduleRegistrationError.storageUnavailable) { try h.delete(schedule) }
        try database.stopRejecting()
        try await database.waitForAutosave()

        let reader = ModelContext(database.container)
        #expect(try reader.fetch(FetchDescriptor<BlockSchedule>()).map(\.id) == [schedule.id])
        try #require(h.scheduleService.refreshBlocks(in: reader, screenTime: h.screenTime, timers: h.timedUnblock))
        h.wake(at: h.at(9, 40))
        #expect(h.blocked == h.apps(1))
    }

    @Test func timedUnblockSwitchedToPermanentAndBackReblocksWhenWindowEnds() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        h.blockAll()
        let schedule = try h.addSchedule([1], from: (9, 0), minutes: 120, block: false)
        let container = try InMemoryModelContainer.make(storing: h.main, schedule)

        h.passTime(to: h.at(9, 30))
        let permanentDuration = ScheduleFormSheet.resolvedDurationMinutes(
            isTimed: false,
            computedDurationMinutes: 45,
            existing: schedule
        )
        try h.update(schedule) {
            $0.isTimed = false
            $0.durationMinutes = permanentDuration
        }
        h.passTime(to: h.at(9, 32))
        let reader = ModelContext(container)
        let reopened = try #require(reader.fetch(FetchDescriptor<BlockSchedule>()).first)
        #expect(!reopened.isTimed)
        let reopenedDuration = reopened.durationMinutes
        try h.update(schedule) {
            $0.isTimed = true
            $0.durationMinutes = reopenedDuration
        }

        h.wake(at: h.at(10))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(11, 5))
        #expect(h.blocked == h.apps(1))
    }

    @Test func timedUnblockConvertedToPermanentDropsRemovedAppAndWebsiteImmediately() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["a.com", "b.com"], startingAt: 8)
        h.blockAll()
        let schedule = try h.addSchedule([1, 2], domains: ["a.com", "b.com"], from: (9, 0), minutes: 120, block: false)
        h.wake(at: h.at(9, 15))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 30))
        try h.update(schedule) {
            $0.isTimed = false
            $0.selection = TokenFixtures.selection(apps: [1])
            $0.customDomains = ["a.com"]
        }

        #expect(h.blocked == h.apps(2))
        #expect(h.blockedDomains == ["b.com"])
        h.wake(at: h.at(11, 5))
        #expect(h.blocked == h.apps(2))
        #expect(h.blockedDomains == ["b.com"])
    }

    @Test func permanentUnblockConvertedToRunningTimedUnblockReblocksRemovedAppAndWebsiteImmediately() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["a.com", "b.com"], startingAt: 8)
        h.blockAll()
        let schedule = try h.addSchedule([1, 2], domains: ["a.com", "b.com"], from: (9, 0), minutes: 120, block: false)
        h.wake(at: h.at(9, 15))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        h.passTime(to: h.at(9, 30))
        try h.update(schedule) {
            $0.isTimed = false
        }

        h.passTime(to: h.at(9, 32))
        try h.update(schedule) {
            $0.isTimed = true
            $0.selection = TokenFixtures.selection(apps: [1])
            $0.customDomains = ["a.com"]
        }

        #expect(h.blocked == h.apps(2))
        #expect(h.blockedDomains == ["b.com"])
        h.wake(at: h.at(11, 5))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["a.com", "b.com"])
    }

    @Test func timedUnblockConvertedToPermanentKeepsOtherSchedulesPreservedUnblockForRemovedItem() throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        h.blockAll()
        let firedPermanent = try h.addSchedule([2], from: (9, 0), minutes: 15, block: false, timed: false)
        let timed = try h.addSchedule([1, 2], from: (12, 0), minutes: 60, block: false, timed: true)

        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(10, 0))
        try h.delete(firedPermanent)
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(12, 30))
        try h.update(timed) {
            $0.isTimed = false
            $0.selection = TokenFixtures.selection(apps: [1])
        }

        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(13, 5))
        #expect(h.blocked.isEmpty)
    }

    @Test(arguments: [false, true])
    func editingRunningTimedUnblockKeepsOtherSchedulesPreservedUnblock(changeDuration: Bool) throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        h.blockAll()
        let permanent = try h.addSchedule([1], from: (9, 0), minutes: 15, block: false, timed: false)
        let lunch = try h.addSchedule([1], from: (12, 0), minutes: 60, block: false, timed: true)

        h.wake(at: h.at(9, 5))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(10, 0))
        try h.delete(permanent)
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(12, 30))
        try h.update(lunch) {
            if changeDuration {
                $0.durationMinutes = 90
            } else {
                $0.name = "Lunch Break"
            }
        }

        h.wake(at: h.at(13, changeDuration ? 35 : 5))
        #expect(h.blocked.isEmpty)
    }

    @Test func permanentBlockChangedToRunningTimedUnblockReblocksWhenWindowEnds() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        let schedule = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))

        h.passTime(to: h.at(9, 30))
        try h.update(schedule) {
            $0.isTimed = true
            $0.shouldBlock = false
            $0.durationMinutes = 120
        }
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(11, 5))
        #expect(h.blocked == h.apps(1))
    }

    @Test func timedUnblockChangedToPermanentBlockMidWindowReblocksImmediately() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        h.blockAll()
        let schedule = try h.addSchedule([1], from: (9, 0), minutes: 120, block: false)
        h.wake(at: h.at(9, 15))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(9, 30))
        try h.update(schedule) {
            $0.isTimed = false
            $0.shouldBlock = true
            $0.durationMinutes = 15
        }

        #expect(h.blocked == h.apps(1))
    }

    @Test func changingWorkToPermanentUnblockDoesNotExtendABreak() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        h.blockAll()
        let work = try h.addSchedule([1], from: (9, 0), minutes: 120, block: true)
        h.wake(at: h.at(9, 15))
        try h.unblockAllTimed(.thirtyMinutes)

        h.passTime(to: h.at(9, 20))
        try h.update(work) {
            $0.isTimed = false
            $0.shouldBlock = false
        }
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, 45))
        #expect(h.blocked == h.apps(1))
        h.wake(at: h.at(9, dayOffset: 1))
        #expect(h.blocked.isEmpty)
    }

    @Test func makingWorkPermanentKeepsAManualUnblockUntilTheNextStart() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        let work = try h.addSchedule([1], from: (9, 0), minutes: 120, block: true)
        h.wake(at: h.at(9, 30))
        h.unblockAllPermanently()

        h.passTime(to: h.at(10))
        try h.update(work) { $0.isTimed = false }
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func makingLunchPermanentKeepsAManualBlockAfterABreak() throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        let lunch = try h.addSchedule([1], from: (9, 0), minutes: 120, block: false)
        h.wake(at: h.at(9, 30))
        h.blockAll()
        h.passTime(to: h.at(9, 40))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(10))
        try h.update(lunch) { $0.isTimed = false }

        h.wake(at: h.at(10, 10))
        #expect(h.blocked == h.apps(1))
    }

    @Test(arguments: [true, false])
    func aFutureTimedUnblockReplacesThePermanentUnblockAtItsFirstStart(receivesStart: Bool) throws {
        let h = BlockingHarness(mainApps: [1, 2], startingAt: 8)
        h.blockAll()
        let schedule = try h.addSchedule([1, 2], from: (9, 0), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(11, 0))
        try h.update(schedule) {
            $0.isTimed = true
            $0.durationMinutes = 60
            $0.selection = TokenFixtures.selection(apps: [1])
        }

        #expect(h.blocked.isEmpty)
        if receivesStart {
            h.wake(at: h.at(9, dayOffset: 1))
            #expect(h.blocked == h.apps(2))
        }
        h.wake(at: h.at(10, dayOffset: 1))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test(arguments: [true, false])
    func stoppingLunchAfterAMissedStartRestoresTheUnderlyingBlock(deleting: Bool) throws {
        let h = BlockingHarness(mainApps: [1], startingAt: 8)
        h.blockAll()
        let lunch = try h.addSchedule([1], from: (9, 0), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(11))
        try h.update(lunch) {
            $0.isTimed = true
            $0.startHour = 12
            $0.durationMinutes = 60
        }
        #expect(h.blocked.isEmpty)

        h.passTime(to: h.at(12, 5))
        if deleting {
            try h.delete(lunch)
        } else {
            try h.toggle(lunch)
        }

        #expect(h.blocked == h.apps(1))
    }

    @Test(arguments: [false, true])
    func preservedWebsitesSurviveDeleteAndTogglingWebsites(deleteWhileHidden: Bool) throws {
        let sites = ["reddit.com", "news.com"]
        let h = BlockingHarness(mainApps: [1], customDomains: sites, startingAt: 8)
        let schedule = try h.addSchedule([1], domains: sites, from: (9, 0), minutes: 15, block: true, timed: false)
        h.wake(at: h.at(9, 5))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == Set(sites))

        h.passTime(to: h.at(10, 0))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(10, 5))
        if !deleteWhileHidden { try h.delete(schedule) }
        #expect(h.setCustomDomainsEnabled(false))
        h.openApp(at: h.at(10, 10))
        if deleteWhileHidden { try h.delete(schedule) }
        #expect(h.setCustomDomainsEnabled(true))
        #expect(h.updateMain(domains: ["reddit.com"]))

        h.wake(at: h.at(10, 35))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["reddit.com"])
    }
}
