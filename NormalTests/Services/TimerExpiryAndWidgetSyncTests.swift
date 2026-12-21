import DeviceActivity
import FamilyControls
import Foundation
import SwiftData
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

    @Test func monitorReconcileUpdatesCachedGroupStatusesIndependentlyWhenMainTimerExpires() throws {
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
        let groupC = UUID()
        let groupD = UUID()
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let mainEnd = base.addingTimeInterval(900)
        let activeGroupEnd = base.addingTimeInterval(1800)

        var manual = ManualBlockState()
        manual.blockAll(mainSelection, customDomains: [], at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        store.saveWidgetGroupSelections([
            WidgetGroupSelectionDTO(
                id: groupA,
                selectionData: try TokenFixtures.selection(apps: [1]).toData(),
                customDomains: []
            ),
            WidgetGroupSelectionDTO(
                id: groupB,
                selectionData: try TokenFixtures.selection(apps: [2]).toData(),
                customDomains: []
            ),
            WidgetGroupSelectionDTO(
                id: groupC,
                selectionData: try TokenFixtures.selection(apps: [3]).toData(),
                customDomains: []
            ),
            WidgetGroupSelectionDTO(
                id: groupD,
                selectionData: try TokenFixtures.selection(apps: [1, 3]).toData(),
                customDomains: []
            ),
        ])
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
            groupC.uuidString: WidgetBlockStatus.unblocked.rawValue,
            groupD.uuidString: WidgetBlockStatus.unblocked.rawValue,
        ])

        let afterMainExpiry = mainEnd.addingTimeInterval(5)
        let firstPlan = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: afterMainExpiry
        )
        #expect(firstPlan != nil)
        #expect(widgetStore.blockStatus(forGroupId: groupA) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupA, now: afterMainExpiry) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupB, now: afterMainExpiry) == .unblocked(until: activeGroupEnd))
        #expect(widgetStore.blockStatus(forGroupId: groupC) == .unblocked)
        #expect(widgetStore.groupState(forGroupId: groupC, now: afterMainExpiry) == .unblocked(until: nil))
        #expect(widgetStore.blockStatus(forGroupId: groupD) == .partial)
        #expect(widgetStore.groupState(forGroupId: groupD, now: afterMainExpiry) == .blocked)

        let afterAllExpiry = activeGroupEnd.addingTimeInterval(5)
        let secondPlan = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: afterAllExpiry
        )
        #expect(secondPlan != nil)
        #expect(widgetStore.blockStatus(forGroupId: groupA) == .blocked)
        #expect(widgetStore.blockStatus(forGroupId: groupB) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupB, now: afterAllExpiry) == .blocked)
        #expect(widgetStore.blockStatus(forGroupId: groupC) == .unblocked)
        #expect(widgetStore.groupState(forGroupId: groupC, now: afterAllExpiry) == .unblocked(until: nil))
    }

    @Test func monitorReconcileLeavesUnknownGroupsUnchangedOnMainExpiryWithoutPersistedSelections() throws {
        let suiteName = "widget-main-no-selections-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SharedStore(defaults: defaults)
        let widgetStore = WidgetSharedStore(defaults: defaults)
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let mainSelection = TokenFixtures.selection(apps: [1])
        let unrelatedGroup = UUID()
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let mainEnd = base.addingTimeInterval(900)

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
            )
        ])
        widgetStore.saveBlockStatuses([unrelatedGroup.uuidString: WidgetBlockStatus.unblocked.rawValue])

        let plan = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: mainEnd.addingTimeInterval(5)
        )

        #expect(plan != nil)
        #expect(widgetStore.blockStatus(forGroupId: unrelatedGroup) == .unblocked)
    }

    @Test(.timeLimit(.minutes(5)))
    nonisolated func monitorCleanupSerializesWithConcurrentTimerWritesAndHeartbeat() throws {
        let suiteName = "concurrent-cleanup-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let lockURL = FileManager.default.temporaryDirectory.appending(path: "timer-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }

        let store = SharedStore(defaults: defaults, lockURL: lockURL)
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let expiredA = try TimedUnblockDTO(
            id: TimedUnblockService.mainID,
            selectionData: TokenFixtures.selection(apps: [1]).toData(),
            endDate: base.addingTimeInterval(-60),
            activityName: SharedConstants.mainTimedUnblockActivityName,
            isGroupUnblock: false,
            startDate: base.addingTimeInterval(-960)
        )
        let groupID = UUID()
        let newB = try TimedUnblockDTO(
            id: groupID.uuidString,
            selectionData: TokenFixtures.selection(apps: [2]).toData(),
            endDate: base.addingTimeInterval(900),
            activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
            isGroupUnblock: true,
            startDate: base
        )
        let heartbeat = DeviceActivityName(SharedConstants.reblockHeartbeatActivityName)

        var manual = ManualBlockState()
        manual.blockAll(TokenFixtures.selection(apps: [1, 2]), customDomains: [], at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        store.saveTimedUnblocks([expiredA])

        let activity = SynchronizedDeviceActivityCenter()
        activity.syncHeartbeat(sharedStore: store, at: base)
        #expect(activity.registeredSchedule(for: heartbeat) != nil)

        let enteredApply = DispatchSemaphore(value: 0)
        let releaseApply = DispatchSemaphore(value: 0)
        let shields = BlockingShields(
            onApply: {
                enteredApply.signal()
                releaseApply.wait()
            }
        )

        let group = DispatchGroup()
        let monitorQueue = DispatchQueue(label: "test.monitor.reconcile")
        let writerQueue = DispatchQueue(label: "test.app.writer")

        group.enter()
        monitorQueue.async {
            ShieldReconciler.reconcileMonitor(
                sharedStore: store,
                shields: shields,
                activityCenter: activity,
                at: base
            )
            group.leave()
        }
        #expect(enteredApply.wait(timeout: .now() + 5) == .success)

        let writerStarted = DispatchSemaphore(value: 0)
        let writerFinished = DispatchSemaphore(value: 0)
        group.enter()
        writerQueue.async {
            writerStarted.signal()
            SharedFileLock.withLock(at: lockURL) {
                store.upsertTimedUnblock(newB)
                activity.syncHeartbeat(sharedStore: store, at: base)
            }
            writerFinished.signal()
            group.leave()
        }
        #expect(writerStarted.wait(timeout: .now() + 5) == .success)
        #expect(writerFinished.wait(timeout: .now() + 0.05) == .timedOut)
        releaseApply.signal()

        #expect(group.wait(timeout: .now() + 5) == .success)
        #expect(store.loadTimedUnblocks() == [newB])
        #expect(activity.registeredSchedule(for: heartbeat) != nil)

        store.saveTimedUnblocks([expiredA])
        let writerHolding = DispatchSemaphore(value: 0)
        let releaseWriter = DispatchSemaphore(value: 0)
        let monitorFinished = DispatchSemaphore(value: 0)
        let passThroughShields = BlockingShields(onApply: {})

        group.enter()
        writerQueue.async {
            SharedFileLock.withLock(at: lockURL) {
                writerHolding.signal()
                releaseWriter.wait()
                store.upsertTimedUnblock(newB)
                activity.syncHeartbeat(sharedStore: store, at: base)
            }
            group.leave()
        }
        #expect(writerHolding.wait(timeout: .now() + 5) == .success)

        group.enter()
        monitorQueue.async {
            ShieldReconciler.reconcileMonitor(
                sharedStore: store,
                shields: passThroughShields,
                activityCenter: activity,
                at: base
            )
            monitorFinished.signal()
            group.leave()
        }
        #expect(monitorFinished.wait(timeout: .now() + 0.05) == .timedOut)
        releaseWriter.signal()

        #expect(group.wait(timeout: .now() + 5) == .success)
        #expect(store.loadTimedUnblocks() == [newB])
        #expect(activity.registeredSchedule(for: heartbeat) != nil)
    }

    @Test func removeAllRestrictionsAndEmergencyUnblockFailClosedWhenLockCannotOpen() throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let suiteName = "emergency-fail-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let selection = TokenFixtures.selection(apps: [1])

        let setupScreenTime = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base }
        )
        #expect(setupScreenTime.blockAll(selection: selection, customDomains: [], blockAllPreventsAppDelete: true))
        #expect(setupScreenTime.blockAdultContent())
        #expect(shields.currentShields().applications == selection.applicationTokens)
        #expect(shields.currentShields().blocksAdultContent)

        let activeTimer = try TimedUnblockDTO(
            id: TimedUnblockService.mainID,
            selectionData: selection.toData(),
            endDate: base.addingTimeInterval(900),
            activityName: SharedConstants.mainTimedUnblockActivityName,
            isGroupUnblock: false,
            startDate: base
        )
        store.timedUnblocks = [activeTimer]
        store.lockURL = missingDir

        let lockedScreenTime = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base.addingTimeInterval(60) }
        )
        let timedUnblock = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { base.addingTimeInterval(60) },
            onExpirationAt: { lockedScreenTime.reconcile(at: $0) }
        )
        let scheduleService = ScheduleService(activityCenter: activity, sharedStore: store, clock: { base })
        let usageLimitService = UsageLimitService(
            activityCenter: activity,
            sharedStore: store,
            ledger: InMemoryUsageLimitLedger(),
            limitShield: InMemoryDailyLimitShield()
        )
        let schedule = BlockSchedule(
            name: "Work",
            selection: selection,
            startHour: 9,
            startMinute: 0,
            durationMinutes: 60,
            weekdays: [2, 3, 4, 5, 6],
            shouldBlock: true,
            isTimed: true,
            isEnabled: true
        )

        #expect(!lockedScreenTime.removeAllRestrictions())
        #expect(shields.currentShields().applications == selection.applicationTokens)
        #expect(shields.currentShields().blocksAdultContent)
        #expect(store.adultContentEnabled)
        #expect(store.manualBlockState != nil)

        var recordedUse = false
        #expect(
            !BlockActions.emergencyUnblock(
                schedules: [schedule],
                screenTimeService: lockedScreenTime,
                timedUnblockService: timedUnblock,
                scheduleService: scheduleService,
                usageLimitService: usageLimitService,
                recordUse: { recordedUse = true }
            )
        )
        #expect(!recordedUse)
        #expect(schedule.isEnabled)
        #expect(store.timedUnblocks == [activeTimer])
        #expect(shields.currentShields().applications == selection.applicationTokens)

        store.lockURL = nil
        let unlockedScreenTime = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base.addingTimeInterval(120) }
        )
        var shieldsIntactWhenRecorded = false
        #expect(
            BlockActions.emergencyUnblock(
                schedules: [schedule],
                screenTimeService: unlockedScreenTime,
                timedUnblockService: timedUnblock,
                scheduleService: scheduleService,
                usageLimitService: usageLimitService,
                recordUse: {
                    recordedUse = true
                    shieldsIntactWhenRecorded = !shields.currentShields().applications.isEmpty
                }
            )
        )
        #expect(recordedUse)
        #expect(shieldsIntactWhenRecorded)
        #expect(shields.currentShields().applications.isEmpty)
    }

    @Test func permanentAndTimedUnblockThrowWhenReconciliationCannotRun() throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let store = FakeSharedStore()
        store.lockURL = missingDir
        let activity = FakeDeviceActivityCenter()
        let screenTime = FakeScreenTimeService()
        let timedUnblock = TimedUnblockService(activityCenter: activity, sharedStore: store, onExpiration: { true })
        let settings = Settings()
        let main = SelectedApps(selection: TokenFixtures.selection(apps: [1]))
        let group = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]))
        let mainGrant = try #require(UnblockGrant(.all(main), proof: KeyProof(keyGroupID: nil)))
        let groupGrant = try #require(UnblockGrant(.group(group), proof: KeyProof(keyGroupID: nil)))

        #expect(throws: BlockActionError.reconciliationFailed) {
            try BlockActions.unblock(
                mainGrant,
                for: .timed(.fifteenMinutes),
                settings: settings,
                screenTimeService: screenTime,
                timedUnblockService: timedUnblock
            )
        }
        #expect(activity.startCalls.isEmpty)
        #expect(store.timedUnblocks.isEmpty)

        #expect(throws: BlockActionError.reconciliationFailed) {
            try BlockActions.unblock(
                groupGrant,
                for: .timed(.fifteenMinutes),
                settings: settings,
                screenTimeService: screenTime,
                timedUnblockService: timedUnblock
            )
        }
        #expect(activity.startCalls.isEmpty)

        store.lockURL = nil
        screenTime.reconcileResult = false
        #expect(throws: BlockActionError.reconciliationFailed) {
            try BlockActions.unblock(
                mainGrant,
                for: .permanent,
                settings: settings,
                screenTimeService: screenTime,
                timedUnblockService: timedUnblock
            )
        }
    }

    @Test func widgetSyncPersistsGroupSelectionsAndRespectsFileLock() throws {
        let suiteName = "widget-sync-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let lockURL = FileManager.default.temporaryDirectory.appending(path: "widget-sync-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }

        let store = SharedStore(defaults: defaults, lockURL: lockURL)
        let widgetStore = WidgetSharedStore(defaults: defaults)
        let screenTime = FakeScreenTimeService()
        screenTime.stubBlockStatus = .all
        let settings = Settings()
        settings.enableCustomDomains = true
        let group = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]), customDomains: ["x.com"])

        WidgetSync.sync(
            groups: [group],
            keys: [],
            settings: settings,
            screenTimeService: screenTime,
            sharedStore: store,
            widgetStore: widgetStore,
            reloadsTimelines: false
        )

        #expect(widgetStore.blockStatus(forGroupId: group.id) == .blocked)
        let savedSelections = store.loadWidgetGroupSelections()
        #expect(savedSelections.count == 1)
        #expect(savedSelections.first?.id == group.id)
        #expect(savedSelections.first?.customDomains == ["x.com"])

        settings.enableCustomDomains = false
        let domainOnlyGroup = AppGroup(name: "Web", selection: FamilyActivitySelection(), customDomains: ["x.com"])
        WidgetSync.sync(
            groups: [group, domainOnlyGroup],
            keys: [],
            settings: settings,
            screenTimeService: screenTime,
            sharedStore: store,
            widgetStore: widgetStore,
            reloadsTimelines: false
        )
        #expect(store.loadWidgetGroupSelections().first { $0.id == domainOnlyGroup.id }?.customDomains == ["x.com"])

        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var manual = ManualBlockState()
        manual.blockAll(TokenFixtures.selection(apps: [1]), customDomains: ["x.com"], at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        store.setCustomDomainsEnabled(false)
        ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: InMemoryShieldStore(startBlocked: false),
            activityCenter: FakeDeviceActivityCenter(),
            at: base
        )
        #expect(widgetStore.blockStatus(forGroupId: domainOnlyGroup.id) == .unblocked)

        store.setCustomDomainsEnabled(true)
        ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: InMemoryShieldStore(startBlocked: false),
            activityCenter: FakeDeviceActivityCenter(),
            at: base
        )
        #expect(widgetStore.blockStatus(forGroupId: domainOnlyGroup.id) == .blocked)

        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let lockedStore = SharedStore(defaults: defaults, lockURL: missingDir)
        screenTime.stubBlockStatus = .none
        WidgetSync.sync(
            groups: [group],
            keys: [],
            settings: settings,
            screenTimeService: screenTime,
            sharedStore: lockedStore,
            widgetStore: widgetStore,
            reloadsTimelines: false
        )
        #expect(widgetStore.blockStatus(forGroupId: group.id) == .blocked)
    }

    @Test func liveActivitySelectionExcludesPendingEndActivitiesDuringQuickRename() {
        let groupID = UUID().uuidString
        let snapshots = [
            LiveActivitySnapshot(activityID: "a1", unblockID: groupID, title: "A", isRunning: true),
            LiveActivitySnapshot(activityID: "b1", unblockID: groupID, title: "B", isRunning: true),
        ]

        let selection = LiveActivityManager.selectRunning(
            from: snapshots,
            endingActivityIDs: ["a1"],
            titles: [groupID: "A"]
        )

        #expect(selection.keptByUnblockID == [groupID: "b1"])
        #expect(selection.toEndActivityIDs.isEmpty)

        let duplicateSelection = LiveActivityManager.selectRunning(
            from: snapshots,
            endingActivityIDs: [],
            titles: [groupID: "B"]
        )
        #expect(duplicateSelection.keptByUnblockID == [groupID: "b1"])
        #expect(duplicateSelection.toEndActivityIDs == ["a1"])
    }

    @Test func startFreshRetriesOnNextReconcileAfterLockFailure() throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let suiteName = "start-fresh-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let selection = TokenFixtures.selection(apps: [1])
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

        var staleManual = ManualBlockState()
        staleManual.blockAll(selection, customDomains: [], at: base.addingTimeInterval(-3600))
        staleManual.setAppDeletionBlocked(true, at: base.addingTimeInterval(-3600))
        store.saveManualBlockState(staleManual)

        let shields = InMemoryShieldStore(startBlocked: false)
        store.lockURL = missingDir
        let failedLaunch = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base }
        )
        #expect(!failedLaunch.startFresh())
        #expect(store.loadManualBlockState() == staleManual)

        store.lockURL = nil
        let recoveredLaunch = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base.addingTimeInterval(60) }
        )
        #expect(recoveredLaunch.reconcile())
        #expect(shields.currentShields().applications.isEmpty)
        #expect(!shields.denyAppRemoval)
        #expect(store.loadManualBlockState()?.applications.blockedTokens.isEmpty == true)

        #expect(recoveredLaunch.blockAll(selection: selection, customDomains: [], blockAllPreventsAppDelete: true))
        #expect(shields.currentShields().applications == selection.applicationTokens)
        #expect(shields.denyAppRemoval)
    }

    @Test(.timeLimit(.minutes(5)))
    func expireRetriesAutomaticallyAfterTransientLockFailure() async throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let deadline = Date(timeIntervalSinceReferenceDate: 1_000_000)
        var now = deadline.addingTimeInterval(1)
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let selection = TokenFixtures.selection(apps: [1])

        var manual = ManualBlockState()
        manual.blockAll(selection, customDomains: [], at: deadline.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        store.timedUnblocks = try [
            TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: selection.toData(),
                endDate: deadline,
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: deadline.addingTimeInterval(-900)
            )
        ]
        store.lockURL = missingDir

        let screenTime = ScreenTimeService(
            defaults: UserDefaults(suiteName: "retry-\(UUID().uuidString)")!,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        var onRecovered: CheckedContinuation<Void, Never>?
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            expirationRetryDelay: .milliseconds(10),
            onExpirationAt: { date in
                let ok = screenTime.reconcile(at: date)
                if ok {
                    onRecovered?.resume()
                    onRecovered = nil
                }
                return ok
            }
        )

        now = deadline.addingTimeInterval(1)
        service.reconcile(screenTimeService: screenTime)
        #expect(store.timedUnblocks.count == 1)
        #expect(shields.currentShields().applications.isEmpty)

        await withCheckedContinuation { continuation in
            onRecovered = continuation
            store.lockURL = nil
        }

        #expect(store.timedUnblocks.isEmpty)
        #expect(shields.currentShields().applications == selection.applicationTokens)
        #expect(!service.isMainUnblockActive)
    }

    @Test func selectionUpdatesReturnFalseWithoutMutatingStateWhenLockOrReconcileFails() throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let originalSelection = TokenFixtures.selection(apps: [1])
        let updatedSelection = TokenFixtures.selection(apps: [1, 2])
        let screenTime = ScreenTimeService(
            defaults: UserDefaults(suiteName: "sel-update-\(UUID().uuidString)")!,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )

        #expect(service.updateMainSelection(updatedSelection, screenTimeService: screenTime))
        let groupID = UUID()
        #expect(service.updateGroupSelection(groupId: groupID, selection: updatedSelection))

        #expect(screenTime.blockAll(selection: originalSelection, customDomains: [], blockAllPreventsAppDelete: false))
        now = base.addingTimeInterval(60)
        try service.startMain(
            duration: .fifteenMinutes,
            selection: originalSelection,
            customDomains: ["a.com"],
            screenTimeService: screenTime
        )
        let originalManual = store.loadManualBlockState()
        let originalMainDTO = try #require(store.timedUnblocks.first { $0.id == TimedUnblockService.mainID })

        store.lockURL = missingDir
        #expect(
            !service.updateMainSelection(
                updatedSelection,
                customDomains: ["b.com"],
                screenTimeService: screenTime
            )
        )
        #expect(store.loadManualBlockState() == originalManual)
        #expect(store.timedUnblocks.first { $0.id == TimedUnblockService.mainID } == originalMainDTO)

        store.lockURL = nil
        let failingScreenTime = FakeScreenTimeService()
        failingScreenTime.reconcileResult = false
        #expect(
            !service.updateMainSelection(
                updatedSelection,
                customDomains: ["b.com"],
                screenTimeService: failingScreenTime
            )
        )
        #expect(store.timedUnblocks.first { $0.id == TimedUnblockService.mainID } == originalMainDTO)

        now = base.addingTimeInterval(120)
        try service.startGroup(
            duration: .fifteenMinutes,
            groupId: groupID,
            selection: originalSelection,
            customDomains: ["a.com"],
            screenTimeService: screenTime
        )
        let originalGroupDTO = try #require(store.timedUnblocks.first { $0.id == groupID.uuidString })

        store.lockURL = missingDir
        #expect(
            !service.updateGroupSelection(
                groupId: groupID,
                selection: updatedSelection,
                customDomains: ["b.com"]
            )
        )
        #expect(store.timedUnblocks.first { $0.id == groupID.uuidString } == originalGroupDTO)

        store.lockURL = nil
        now = originalGroupDTO.endDate.addingTimeInterval(1)
        #expect(
            !service.updateGroupSelection(
                groupId: groupID,
                selection: updatedSelection,
                customDomains: ["b.com"]
            )
        )
        #expect(store.timedUnblocks.first { $0.id == groupID.uuidString } == originalGroupDTO)

        #expect(screenTime.unblockAll(blockAllPreventsAppDelete: false))
        store.timedUnblocks = [
            TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: try originalSelection.toData(),
                endDate: now.addingTimeInterval(-60),
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: now.addingTimeInterval(-960)
            )
        ]
        #expect(service.updateMainSelection(updatedSelection, screenTimeService: screenTime))
        #expect(store.timedUnblocks.isEmpty)
    }

    @Test func refreshPreservesFutureTimersOnLockFailureAndClearAllRemovesStoredTimers() throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let selection = TokenFixtures.selection(apps: [1])
        let screenTime = ScreenTimeService(
            defaults: UserDefaults(suiteName: "refresh-lock-\(UUID().uuidString)")!,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )

        #expect(screenTime.blockAll(selection: selection, customDomains: [], blockAllPreventsAppDelete: false))
        now = base.addingTimeInterval(60)
        try service.startMain(duration: .fifteenMinutes, selection: selection, screenTimeService: screenTime)
        let expectedEnd = service.mainUnblockEndDate
        #expect(expectedEnd != nil)

        store.lockURL = missingDir
        now = base.addingTimeInterval(120)
        service.refresh(screenTimeService: screenTime)
        #expect(service.isMainUnblockActive)
        #expect(service.mainUnblockEndDate == expectedEnd)

        let emptyStore = FakeSharedStore()
        let freshService = TimedUnblockService(
            activityCenter: activity,
            sharedStore: emptyStore,
            clock: { now },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )
        let groupID = UUID()
        emptyStore.timedUnblocks = try [
            TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: selection.toData(),
                endDate: now.addingTimeInterval(900),
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: now
            ),
            TimedUnblockDTO(
                id: groupID.uuidString,
                selectionData: TokenFixtures.selection(apps: [2]).toData(),
                endDate: now.addingTimeInterval(900),
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
                isGroupUnblock: true,
                startDate: now
            ),
        ]
        #expect(!freshService.isMainUnblockActive)
        #expect(!freshService.isGroupUnblockActive(groupId: groupID))
        #expect(freshService.hasGroupUnblock(groupId: groupID))
        let freshScreenTime = ScreenTimeService(
            defaults: UserDefaults(suiteName: "refresh-clear-\(UUID().uuidString)")!,
            shield: InMemoryShieldStore(startBlocked: false),
            sharedStore: emptyStore,
            activityCenter: activity,
            clock: { now }
        )
        #expect(
            BlockActions.blockAll(
                mainSelection: SelectedApps(selection: selection),
                settings: Settings(),
                screenTimeService: freshScreenTime,
                timedUnblockService: freshService
            )
        )
        #expect(emptyStore.timedUnblocks.isEmpty)
        #expect(!freshService.isMainUnblockActive)
    }

    @Test func groupEditUpdatesWidgetSelectionSnapshotSoMonitorPublishesEditedStatus() throws {
        let suiteName = "group-edit-widget-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let stSuiteName = "group-edit-st-\(UUID().uuidString)"
        let stDefaults = try #require(UserDefaults(suiteName: stSuiteName))
        defer { stDefaults.removePersistentDomain(forName: stSuiteName) }

        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        let store = SharedStore(defaults: defaults)
        let widgetStore = WidgetSharedStore(defaults: defaults)
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let app1 = TokenFixtures.selection(apps: [1])
        let app2 = TokenFixtures.selection(apps: [2])
        let groupID = UUID()

        let screenTime = ScreenTimeService(
            defaults: stDefaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )

        #expect(screenTime.blockAll(selection: app2, customDomains: [], blockAllPreventsAppDelete: false))
        store.saveWidgetGroupSelections([
            WidgetGroupSelectionDTO(id: groupID, selectionData: try app1.toData(), customDomains: [])
        ])
        widgetStore.saveBlockStatuses([groupID.uuidString: WidgetBlockStatus.unblocked.rawValue])

        now = base.addingTimeInterval(60)
        try service.startGroup(
            duration: .fifteenMinutes,
            groupId: groupID,
            selection: app1,
            customDomains: [],
            storedCustomDomains: [],
            screenTimeService: screenTime
        )
        #expect(
            service.updateGroupSelection(
                groupId: groupID,
                selection: app2,
                customDomains: [],
                storedCustomDomains: []
            )
        )

        let expiry = try #require(service.groupUnblockEndDate(groupId: groupID)).addingTimeInterval(5)
        let plan = ShieldReconciler.reconcileMonitor(
            sharedStore: store,
            shields: shields,
            activityCenter: activity,
            at: expiry
        )
        #expect(plan != nil)
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupID, now: expiry) == .blocked)
    }

    @Test func appSideExpiryPublishesWidgetStatusBeforePruningAndGroupEditSyncsDuringMainTimer() throws {
        let suiteName = "app-expiry-widget-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let stSuiteName = "app-expiry-st-\(UUID().uuidString)"
        let stDefaults = try #require(UserDefaults(suiteName: stSuiteName))
        defer { stDefaults.removePersistentDomain(forName: stSuiteName) }

        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        let store = SharedStore(defaults: defaults)
        let widgetStore = WidgetSharedStore(defaults: defaults)
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let app1 = TokenFixtures.selection(apps: [1])
        let app2 = TokenFixtures.selection(apps: [2])
        let groupID = UUID()

        let screenTime = ScreenTimeService(
            defaults: stDefaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )

        #expect(screenTime.blockAll(selection: app2, customDomains: [], blockAllPreventsAppDelete: false))
        store.saveWidgetGroupSelections([
            WidgetGroupSelectionDTO(id: groupID, selectionData: try app1.toData(), customDomains: [])
        ])
        widgetStore.saveBlockStatuses([groupID.uuidString: WidgetBlockStatus.unblocked.rawValue])

        now = base.addingTimeInterval(60)
        try service.startMain(duration: .fifteenMinutes, selection: app2, screenTimeService: screenTime)

        let lockedStore = SharedStore(defaults: defaults, lockURL: missingDir)
        let lockedService = TimedUnblockService(
            activityCenter: activity,
            sharedStore: lockedStore,
            clock: { now },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )
        #expect(
            lockedService.updateGroupSelection(
                groupId: groupID,
                selection: app2,
                customDomains: [],
                storedCustomDomains: []
            )
        )
        #expect(
            (try? FamilyActivitySelection.fromData(try #require(store.loadWidgetGroupSelections().first?.selectionData)))
                == app1
        )

        #expect(
            service.updateGroupSelection(
                groupId: groupID,
                selection: app2,
                customDomains: [],
                storedCustomDomains: []
            )
        )

        let expiry = try #require(service.mainUnblockEndDate).addingTimeInterval(5)
        now = expiry
        service.reconcile(screenTimeService: screenTime)

        #expect(store.loadTimedUnblocks().isEmpty)
        #expect(widgetStore.blockStatus(forGroupId: groupID) == .blocked)
        #expect(widgetStore.groupState(forGroupId: groupID, now: expiry) == .blocked)
    }

    @Test func intentPerformAndSyncPublishesWidgetSnapshotUnderSameLockAndFailsClosed() throws {
        let suiteName = "intent-sync-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let lockURL = FileManager.default.temporaryDirectory.appending(path: "intent-sync-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }

        let container = try ModelContainer(
            for: AppGroup.self,
            Key.self,
            Settings.self,
            SelectedApps.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let settings = Settings()
        let group = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]), customDomains: ["x.com"])
        container.mainContext.insert(settings)
        container.mainContext.insert(group)
        try container.mainContext.save()

        let store = SharedStore(defaults: defaults, lockURL: lockURL)
        let widgetStore = WidgetSharedStore(defaults: defaults)
        let screenTime = FakeScreenTimeService()
        screenTime.stubBlockStatus = .all
        let timedUnblock = TimedUnblockService(
            activityCenter: FakeDeviceActivityCenter(),
            sharedStore: store,
            onExpiration: { true }
        )
        let intents = IntentContext(
            container: container,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock
        )

        var actionCount = 0
        let synced = try intents.performAndSync(
            settings: settings,
            syncsExternalSurfaces: true,
            reloadsExternalSurfaces: false,
            widgetStore: widgetStore
        ) {
            actionCount += 1
        }
        #expect(synced)
        #expect(actionCount == 1)
        #expect(widgetStore.blockStatus(forGroupId: group.id) == .blocked)
        #expect(store.loadWidgetGroupSelections().first?.id == group.id)

        let missingDir = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
        let lockedStore = SharedStore(defaults: defaults, lockURL: missingDir)
        let lockedIntents = IntentContext(
            container: container,
            screenTimeService: screenTime,
            timedUnblockService: TimedUnblockService(
                activityCenter: FakeDeviceActivityCenter(),
                sharedStore: lockedStore,
                onExpiration: { true }
            )
        )
        let lockedResult = try lockedIntents.performAndSync(
            settings: settings,
            syncsExternalSurfaces: true,
            reloadsExternalSurfaces: false,
            widgetStore: widgetStore
        ) {
            actionCount += 1
        }
        #expect(!lockedResult)
        #expect(actionCount == 1)
    }

    @Test func startMainReconcilesWithoutCanceledGroupTimerAndRetiresExpiredRecordFirst() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let app1 = TokenFixtures.selection(apps: [1])
        let app2 = TokenFixtures.selection(apps: [2])
        let both = TokenFixtures.selection(apps: [1, 2])
        let suiteName = "start-main-order-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )

        now = base.addingTimeInterval(150)
        #expect(screenTime.blockAll(selection: both, customDomains: [], blockAllPreventsAppDelete: false))
        let groupID = UUID()
        now = base.addingTimeInterval(200)
        try service.startGroup(
            duration: .fifteenMinutes,
            groupId: groupID,
            selection: app2,
            screenTimeService: screenTime
        )
        #expect(shields.currentShields().applications == app1.applicationTokens)

        now = base.addingTimeInterval(120)
        let failingScreenTime = FakeScreenTimeService()
        failingScreenTime.reconcileResult = false
        #expect(throws: BlockActionError.reconciliationFailed) {
            try service.startMain(
                duration: .fifteenMinutes,
                selection: app1,
                screenTimeService: failingScreenTime
            )
        }
        #expect(service.isGroupUnblockActive(groupId: groupID))
        #expect(store.timedUnblocks.map(\.id) == [groupID.uuidString])

        try service.startMain(
            duration: .fifteenMinutes,
            selection: app1,
            screenTimeService: screenTime
        )
        #expect(!service.isGroupUnblockActive(groupId: groupID))
        #expect(store.timedUnblocks.map(\.id) == [TimedUnblockService.mainID])
        #expect(shields.currentShields().applications == both.applicationTokens)

        let expiredMain = try #require(store.timedUnblocks.first)
        let mainActivity = DeviceActivityName(SharedConstants.mainTimedUnblockActivityName)
        let previousSchedule = try #require(activity.registeredSchedule(for: mainActivity))
        let replacementActivity = FlakyStartDeviceActivityCenter(backing: activity)
        let replacementService = TimedUnblockService(
            activityCenter: replacementActivity,
            sharedStore: store,
            clock: { now },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )
        now = base.addingTimeInterval(250)
        replacementActivity.failNextStart = true
        #expect(throws: FlakyStartError.self) {
            try replacementService.startMain(
                duration: .oneHour,
                selection: both,
                screenTimeService: screenTime
            )
        }
        #expect(activity.registeredSchedule(for: mainActivity) == previousSchedule)
        #expect(store.timedUnblocks == [expiredMain])

        now = expiredMain.endDate.addingTimeInterval(10)
        #expect(throws: BlockActionError.reconciliationFailed) {
            try service.startMain(
                duration: .fifteenMinutes,
                selection: both,
                screenTimeService: failingScreenTime
            )
        }
        #expect(store.timedUnblocks == [expiredMain])
    }

    private struct FlakyStartError: Error {}

    private final class FlakyStartDeviceActivityCenter: DeviceActivityProviding {
        private let backing: FakeDeviceActivityCenter
        var failNextStart = false

        init(backing: FakeDeviceActivityCenter) {
            self.backing = backing
        }

        var monitoredActivityNames: Set<String> {
            backing.monitoredActivityNames
        }

        func startMonitoring(
            _ activityName: DeviceActivityName,
            during schedule: DeviceActivitySchedule,
            events: [DeviceActivityEvent.Name: DeviceActivityEvent]
        ) throws {
            if failNextStart {
                failNextStart = false
                throw FlakyStartError()
            }
            try backing.startMonitoring(activityName, during: schedule, events: events)
        }

        func stopMonitoring(_ activityNames: [DeviceActivityName]) {
            backing.stopMonitoring(activityNames)
        }

        func registeredSchedule(for activityName: DeviceActivityName) -> DeviceActivitySchedule? {
            backing.registeredSchedule(for: activityName)
        }

        func events(for activityName: DeviceActivityName) -> [DeviceActivityEvent.Name: DeviceActivityEvent] {
            backing.events(for: activityName)
        }
    }

    private final class BlockingShields: ShieldApplying, @unchecked Sendable {
        private let lock = NSLock()
        private var plan = ShieldPlan()
        private let onApply: @Sendable () -> Void

        init(onApply: @escaping @Sendable () -> Void) {
            self.onApply = onApply
        }

        func currentShields() -> ShieldPlan {
            lock.withLock { plan }
        }

        func apply(_ plan: ShieldPlan) {
            onApply()
            lock.withLock { self.plan = plan }
        }
    }

    private final class SynchronizedDeviceActivityCenter: DeviceActivityProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var monitored: Set<String> = []
        private var schedules: [String: DeviceActivitySchedule] = [:]

        var monitoredActivityNames: Set<String> {
            lock.withLock { monitored }
        }

        func startMonitoring(
            _ activityName: DeviceActivityName,
            during schedule: DeviceActivitySchedule,
            events _: [DeviceActivityEvent.Name: DeviceActivityEvent]
        ) throws {
            lock.withLock {
                monitored.insert(activityName.rawValue)
                schedules[activityName.rawValue] = schedule
            }
        }

        func stopMonitoring(_ activityNames: [DeviceActivityName]) {
            lock.withLock {
                monitored.subtract(activityNames.map(\.rawValue))
                for name in activityNames {
                    schedules.removeValue(forKey: name.rawValue)
                }
            }
        }

        func registeredSchedule(for activityName: DeviceActivityName) -> DeviceActivitySchedule? {
            lock.withLock { schedules[activityName.rawValue] }
        }

        func events(for _: DeviceActivityName) -> [DeviceActivityEvent.Name: DeviceActivityEvent] {
            [:]
        }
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
