import DeviceActivity
import FamilyControls
import Foundation
import Testing

@testable import Normal

@MainActor
struct TimerExpiryAndWidgetSyncTests {
    @Test func scheduleExpirationCallsOnExpirationWhenClockCrossesDeadlineDuringReconcile() throws {
        let deadline = Date(timeIntervalSinceReferenceDate: 1_000_000)
        var now = deadline.addingTimeInterval(-1000)
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let screenTime = ScreenTimeService(
            defaults: UserDefaults(suiteName: "exp-\(UUID().uuidString)")!,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        screenTime.blockAll(
            selection: TokenFixtures.selection(apps: [1]),
            customDomains: [],
            blockAllPreventsAppDelete: false
        )
        store.timedUnblocks = try [
            TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: TokenFixtures.selection(apps: [1]).toData(),
                endDate: deadline,
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: deadline.addingTimeInterval(-900)
            )
        ]
        now = deadline.addingTimeInterval(-10)
        screenTime.reconcile()
        #expect(shields.currentShields().applications.isEmpty)

        let ticks = [
            deadline.addingTimeInterval(-10),
            deadline.addingTimeInterval(-5),
            deadline.addingTimeInterval(-1),
            deadline.addingTimeInterval(1),
            deadline.addingTimeInterval(1),
        ]
        var tickIndex = 0
        var expirations = 0
        var dtoPresentDuringExpiration = false
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: {
                now = ticks[min(tickIndex, ticks.count - 1)]
                tickIndex += 1
                return now
            },
            onExpiration: {
                expirations += 1
                dtoPresentDuringExpiration = !store.timedUnblocks.isEmpty
                return screenTime.reconcile()
            }
        )

        service.reconcile(screenTimeService: screenTime)

        #expect(!service.isMainUnblockActive)
        #expect(dtoPresentDuringExpiration)
        #expect(store.timedUnblocks.isEmpty)
        #expect(expirations == 1)
        #expect(shields.currentShields().applications == TokenFixtures.selection(apps: [1]).applicationTokens)
    }

    @Test func expiredTimedUnblockDTOIsRetainedAndKeepsHeartbeatUntilReconciliationSucceeds() throws {
        let deadline = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let heartbeat = DeviceActivityName(SharedConstants.reblockHeartbeatActivityName)

        let screenTime = FakeScreenTimeService()
        screenTime.reconcileResult = false
        let (reconcileActivity, reconcileStore, reconcileService) = try makeTickingTimedUnblock(
            deadline: deadline,
            ticks: [
                deadline.addingTimeInterval(1),
                deadline.addingTimeInterval(1),
                deadline.addingTimeInterval(1),
            ],
            onExpiration: { true }
        )
        reconcileService.reconcile(screenTimeService: screenTime)
        #expect(!reconcileService.isMainUnblockActive)
        #expect(reconcileStore.timedUnblocks.count == 1)
        #expect(reconcileActivity.registeredSchedule(for: heartbeat) != nil)

        screenTime.reconcileResult = true
        reconcileService.reconcile(screenTimeService: screenTime)
        #expect(reconcileStore.timedUnblocks.isEmpty)
        #expect(reconcileActivity.registeredSchedule(for: heartbeat) == nil)

        let backwardClockScreenTime = FakeScreenTimeService()
        backwardClockScreenTime.reconcileResult = false
        let (backwardActivity, backwardStore, backwardService) = try makeTickingTimedUnblock(
            deadline: deadline,
            ticks: [
                deadline.addingTimeInterval(-10),
                deadline.addingTimeInterval(-5),
                deadline.addingTimeInterval(1),
                deadline.addingTimeInterval(-30),
                deadline.addingTimeInterval(-30),
                deadline.addingTimeInterval(1),
                deadline.addingTimeInterval(-30),
                deadline.addingTimeInterval(1),
            ],
            onExpiration: { true }
        )
        backwardService.reconcile(screenTimeService: backwardClockScreenTime)
        #expect(!backwardService.isMainUnblockActive)
        #expect(backwardClockScreenTime.reconcileDates == [deadline.addingTimeInterval(1)])
        #expect(backwardStore.timedUnblocks.count == 1)
        #expect(backwardActivity.registeredSchedule(for: heartbeat) != nil)

        backwardClockScreenTime.reconcileResult = true
        backwardService.reconcile(screenTimeService: backwardClockScreenTime)
        #expect(
            backwardClockScreenTime.reconcileDates == [
                deadline.addingTimeInterval(1),
                deadline.addingTimeInterval(1),
            ]
        )
        #expect(backwardStore.timedUnblocks.isEmpty)
        #expect(backwardActivity.registeredSchedule(for: heartbeat) == nil)

        let (expireActivity, expireStore, expireService) = try makeTickingTimedUnblock(
            deadline: deadline,
            ticks: [
                deadline.addingTimeInterval(-10),
                deadline.addingTimeInterval(-5),
                deadline.addingTimeInterval(-1),
                deadline.addingTimeInterval(1),
                deadline.addingTimeInterval(1),
            ],
            onExpiration: { false }
        )
        expireService.reconcile(screenTimeService: screenTime)
        #expect(!expireService.isMainUnblockActive)
        #expect(expireStore.timedUnblocks.count == 1)
        #expect(expireActivity.registeredSchedule(for: heartbeat) != nil)

        expireService.reconcile(screenTimeService: screenTime)
        #expect(expireStore.timedUnblocks.isEmpty)
        #expect(expireActivity.registeredSchedule(for: heartbeat) == nil)
    }

    @Test func monitorReconcileRetiresExpiredTimersUpdatesHeartbeatAndPreservesReusedID() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore()
        let heartbeat = DeviceActivityName(SharedConstants.reblockHeartbeatActivityName)

        var manual = ManualBlockState()
        manual.blockAll(TokenFixtures.selection(apps: [1]), customDomains: [], at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)

        let expiredMain = try TimedUnblockDTO(
            id: TimedUnblockService.mainID,
            selectionData: TokenFixtures.selection(apps: [1]).toData(),
            endDate: base.addingTimeInterval(-60),
            activityName: SharedConstants.mainTimedUnblockActivityName,
            isGroupUnblock: false,
            startDate: base.addingTimeInterval(-960)
        )
        store.timedUnblocks = [expiredMain]
        activity.syncHeartbeat(sharedStore: store, at: base)
        #expect(activity.registeredSchedule(for: heartbeat) != nil)

        let replacement = try TimedUnblockDTO(
            id: TimedUnblockService.mainID,
            selectionData: TokenFixtures.selection(apps: [1]).toData(),
            endDate: base.addingTimeInterval(900),
            activityName: SharedConstants.mainTimedUnblockActivityName,
            isGroupUnblock: false,
            startDate: base
        )
        store.timedUnblocks = [replacement]
        #expect(!store.removeTimedUnblocks(matching: [expiredMain]))
        #expect(store.timedUnblocks == [replacement])

        store.timedUnblocks = [expiredMain]
        let plan = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: base
        )
        #expect(plan != nil)
        #expect(shields.currentShields().applications == TokenFixtures.selection(apps: [1]).applicationTokens)
        #expect(store.timedUnblocks.isEmpty)
        #expect(activity.registeredSchedule(for: heartbeat) == nil)
    }

    @Test func sharedFileLockSkipsReconciliationWhenLockCannotOpen() throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let shields = InMemoryShieldStore()
        let activity = FakeDeviceActivityCenter()
        let heartbeat = DeviceActivityName(SharedConstants.reblockHeartbeatActivityName)

        let expiredMain = try TimedUnblockDTO(
            id: TimedUnblockService.mainID,
            selectionData: TokenFixtures.selection(apps: [1]).toData(),
            endDate: base.addingTimeInterval(-60),
            activityName: SharedConstants.mainTimedUnblockActivityName,
            isGroupUnblock: false,
            startDate: base.addingTimeInterval(-960)
        )
        store.timedUnblocks = [expiredMain]
        activity.syncHeartbeat(sharedStore: store, at: base)

        let skipped = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: base,
            lockURL: missingDir
        )
        #expect(skipped == nil)
        #expect(store.timedUnblocks == [expiredMain])
        #expect(activity.registeredSchedule(for: heartbeat) != nil)
    }

    @Test func monitorReconcileUpdatesWidgetBlockStatusWhenGroupTimerExpires() throws {
        let suiteName = "widget-expiry-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SharedStore(defaults: defaults)
        let widgetStore = WidgetSharedStore(defaults: defaults)
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let groupID = UUID()
        let selection = TokenFixtures.selection(apps: [1])
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let endDate = base.addingTimeInterval(900)

        var manual = ManualBlockState()
        manual.blockAll(selection, customDomains: [], at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        store.saveTimedUnblocks([
            try TimedUnblockDTO(
                id: groupID.uuidString,
                selectionData: selection.toData(),
                endDate: endDate,
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
                isGroupUnblock: true,
                startDate: base
            )
        ])
        widgetStore.saveBlockStatuses([groupID.uuidString: WidgetBlockStatus.unblocked.rawValue])

        #expect(widgetStore.groupState(forGroupId: groupID, now: base.addingTimeInterval(60)) == .unblocked(until: endDate))

        let expiryNow = endDate.addingTimeInterval(5)
        let plan = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: expiryNow
        )

        #expect(plan != nil)
        #expect(store.loadTimedUnblocks().isEmpty)
        #expect(shields.currentShields().applications == selection.applicationTokens)
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupID, now: expiryNow) == .blocked)
    }

    @Test func monitorReconcileKeepsWidgetUnblockedWhenActiveScheduleMaintainsUnblock() throws {
        let suiteName = "widget-schedule-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SharedStore(defaults: defaults)
        let widgetStore = WidgetSharedStore(defaults: defaults)
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let groupID = UUID()
        let selection = TokenFixtures.selection(apps: [1])
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let start = try #require(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: dayStart))
        let expiry = try #require(calendar.date(bySettingHour: 9, minute: 30, second: 0, of: dayStart))
        let weekday = calendar.component(.weekday, from: start)

        var manual = ManualBlockState()
        manual.blockAll(selection, customDomains: [], at: start.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)

        let scheduleID = UUID()
        store.saveSchedules([
            try ScheduleDTO(
                id: scheduleID,
                name: "Morning Unblock",
                selectionData: selection.toData(),
                startHour: 9,
                startMinute: 0,
                durationMinutes: 120,
                weekdays: [weekday],
                shouldBlock: false,
                isTimed: true,
                customDomains: [],
                isEnabled: true,
                activatedAt: start.addingTimeInterval(-3600)
            )
        ])
        store.saveTimedUnblocks([
            try TimedUnblockDTO(
                id: groupID.uuidString,
                selectionData: selection.toData(),
                endDate: expiry,
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
                isGroupUnblock: true,
                startDate: start.addingTimeInterval(60)
            )
        ])
        widgetStore.saveBlockStatuses([groupID.uuidString: WidgetBlockStatus.unblocked.rawValue])

        let plan = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: expiry.addingTimeInterval(5)
        )

        #expect(plan != nil)
        #expect(store.loadTimedUnblocks().isEmpty)
        #expect(shields.currentShields().applications.isEmpty)
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .unblocked)
        #expect(widgetStore.groupState(forGroupId: groupID, now: expiry.addingTimeInterval(5)) == .unblocked(until: nil))
    }

    @Test func monitorReconcileUpdatesCachedGroupStatusesWhenMainTimerExpires() throws {
        let suiteName = "widget-main-expiry-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SharedStore(defaults: defaults)
        let widgetStore = WidgetSharedStore(defaults: defaults)
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let mainSelection = TokenFixtures.selection(apps: [1, 2])
        let groupA = UUID()
        let groupB = UUID()
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let mainEnd = base.addingTimeInterval(900)
        let activeGroupEnd = base.addingTimeInterval(1800)

        var manual = ManualBlockState()
        manual.blockAll(mainSelection, customDomains: [], at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        store.saveTimedUnblocks([
            try TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: mainSelection.toData(),
                endDate: mainEnd,
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: base
            ),
            try TimedUnblockDTO(
                id: groupB.uuidString,
                selectionData: TokenFixtures.selection(apps: [2]).toData(),
                endDate: activeGroupEnd,
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupB),
                isGroupUnblock: true,
                startDate: base
            ),
        ])
        widgetStore.saveBlockStatuses([
            groupA.uuidString: WidgetBlockStatus.unblocked.rawValue,
            groupB.uuidString: WidgetBlockStatus.unblocked.rawValue,
        ])

        let afterMainExpiry = mainEnd.addingTimeInterval(5)
        let firstPlan = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: afterMainExpiry
        )
        #expect(firstPlan != nil)
        #expect(widgetStore.groupState(forGroupId: groupB, now: afterMainExpiry) == .unblocked(until: activeGroupEnd))

        let afterAllExpiry = activeGroupEnd.addingTimeInterval(5)
        store.saveTimedUnblocks([
            try TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: mainSelection.toData(),
                endDate: mainEnd,
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: base
            )
        ])
        let secondPlan = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: afterAllExpiry
        )
        #expect(secondPlan != nil)
        #expect(widgetStore.groupState(forGroupId: groupA, now: afterAllExpiry) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupB, now: afterAllExpiry) == .blocked)
    }

    private func makeTickingTimedUnblock(
        deadline: Date,
        ticks: [Date],
        onExpiration: @escaping @MainActor @Sendable () -> Bool
    ) throws -> (FakeDeviceActivityCenter, FakeSharedStore, TimedUnblockService) {
        let activity = FakeDeviceActivityCenter()
        let store = FakeSharedStore()
        store.timedUnblocks = try [
            TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: TokenFixtures.selection(apps: [1]).toData(),
                endDate: deadline,
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: deadline.addingTimeInterval(-900)
            )
        ]
        var tickIndex = 0
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: {
                let value = ticks[min(tickIndex, ticks.count - 1)]
                tickIndex += 1
                return value
            },
            onExpiration: onExpiration
        )
        return (activity, store, service)
    }
}
