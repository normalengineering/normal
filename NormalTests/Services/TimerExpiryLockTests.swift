import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings
import Testing

@testable import Normal

@MainActor
struct TimerExpiryLockTests {
    private struct FlakyStartError: Error {}

    private final class ObservingShields: ShieldApplying {
        var plan = ShieldPlan()
        let onApply: () -> Void

        init(onApply: @escaping () -> Void) {
            self.onApply = onApply
        }

        func currentShields() -> ShieldPlan {
            plan
        }

        func replaceHiddenApplications(_ tokens: Set<ApplicationToken>) {
            plan.hiddenApplications = tokens
        }

        func apply(_ plan: ShieldPlan) {
            onApply()
            self.plan = plan
        }
    }

    private func canAcquireNonBlockingLock(at url: URL) -> Bool {
        let fd = open(url.path(percentEncoded: false), O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        flock(fd, LOCK_UN)
        return true
    }

    private func makeMissingLockURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
    }

    @Test func startAndCancelNeverHoldFileLockDuringDeviceActivityCalls() throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "nolock-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let suiteName = "nolock-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        let store = FakeSharedStore()
        store.lockURL = lockURL
        let activity = FakeDeviceActivityCenter()
        var startLockStates: [Bool] = []
        var stopLockStates: [Bool] = []
        activity.didStart = { _ in startLockStates.append(self.canAcquireNonBlockingLock(at: lockURL)) }
        activity.didStop = { _ in stopLockStates.append(self.canAcquireNonBlockingLock(at: lockURL)) }

        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: InMemoryShieldStore(startBlocked: false),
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

        let groupID = UUID()
        try service.startGroup(
            duration: .fifteenMinutes,
            groupId: groupID,
            selection: TokenFixtures.selection(apps: [1]),
            screenTimeService: screenTime
        )
        now = base.addingTimeInterval(60)
        try service.startMain(
            duration: .fifteenMinutes,
            selection: TokenFixtures.selection(apps: [1, 2]),
            screenTimeService: screenTime
        )
        #expect(service.cancelGroup(groupId: groupID, screenTimeService: screenTime, hasEditAccess: { true }))
        service.clearAll()

        #expect(!startLockStates.isEmpty)
        #expect(!stopLockStates.isEmpty)
        #expect(startLockStates.allSatisfy { $0 })
        #expect(stopLockStates.allSatisfy { $0 })
    }

    @Test func firstNestedFileLockOnNewFileDoesNotDeadlock() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "nested-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lockURL = dir.appending(path: "shields.lock")

        let result = SharedFileLock.withLock(at: lockURL) {
            SharedFileLock.withLock(at: lockURL) {
                42
            }
        }
        #expect(result == 42)
    }

    @Test func reconcileHoldsFileLockWhileApplyingShieldsAndPrunesExpiredRecords() throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "apply-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        store.lockURL = lockURL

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

        var lockWasHeldDuringApply = false
        let shields = ObservingShields {
            lockWasHeldDuringApply = !self.canAcquireNonBlockingLock(at: lockURL)
        }

        let plan = ShieldReconciler.reconcile(
            sharedStore: store,
            shields: shields,
            monitoredActivities: [],
            at: base
        )

        #expect(plan != nil)
        #expect(lockWasHeldDuringApply)
        #expect(shields.currentShields().applications == TokenFixtures.selection(apps: [1]).applicationTokens)
        #expect(store.timedUnblocks.isEmpty)
    }

    @Test func removeTimedUnblocksPreservesReusedIDWithDifferentRecord() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let expiredMain = try TimedUnblockDTO(
            id: TimedUnblockService.mainID,
            selectionData: TokenFixtures.selection(apps: [1]).toData(),
            endDate: base.addingTimeInterval(-60),
            activityName: SharedConstants.mainTimedUnblockActivityName,
            isGroupUnblock: false,
            startDate: base.addingTimeInterval(-960)
        )
        let replacement = try TimedUnblockDTO(
            id: TimedUnblockService.mainID,
            selectionData: TokenFixtures.selection(apps: [1]).toData(),
            endDate: base.addingTimeInterval(900),
            activityName: SharedConstants.mainTimedUnblockActivityName,
            isGroupUnblock: false,
            startDate: base
        )
        store.timedUnblocks = [replacement]

        store.removeTimedUnblocks(matching: [expiredMain])

        #expect(store.timedUnblocks == [replacement])
    }

    @Test(arguments: [false, true])
    func reconcileSkipsAndKeepsHeartbeatArmedWhenLockUnavailable(missingContainer: Bool) throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let shields = InMemoryShieldStore(startBlocked: false)
        let activity = FakeDeviceActivityCenter()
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

        store.lockURL = missingContainer ? nil : makeMissingLockURL()
        let skipped = ShieldReconciler.reconcile(
            sharedStore: store,
            shields: shields,
            monitoredActivities: activity.monitoredActivityNames,
            at: base
        )

        #expect(skipped == nil)
        #expect(shields.currentShields().applications.isEmpty)
        #expect(store.timedUnblocks == [expiredMain])
        activity.syncHeartbeat(sharedStore: store, at: base)
        #expect(activity.registeredSchedule(for: heartbeat) != nil)
    }

    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func expireRetriesAutomaticallyAfterTransientLockFailure(shortened: Bool) async throws {
        let deadline = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let now = deadline.addingTimeInterval(1)
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let selection = TokenFixtures.selection(apps: [1])
        let suiteName = "retry-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var manual = ManualBlockState()
        manual.blockAll(selection, customDomains: [], at: deadline.addingTimeInterval(-3600))
        store.saveManualBlockState(manual)
        func timer(endingAt end: Date) throws -> TimedUnblockDTO {
            try TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: selection.toData(),
                endDate: end,
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: deadline.addingTimeInterval(-900)
            )
        }
        store.timedUnblocks = [try timer(endingAt: shortened ? deadline.addingTimeInterval(1800) : deadline)]
        store.lockURL = makeMissingLockURL()

        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        let (updates, recovery) = AsyncStream.makeStream(of: Void.self)
        var screenTimeUnavailable = true
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            expirationRetryDelay: .milliseconds(10),
            onExpirationAt: { date in
                if screenTimeUnavailable {
                    screenTimeUnavailable = false
                    return false
                }
                guard screenTime.reconcile(at: date) else { return false }
                recovery.yield(())
                return true
            }
        )

        if shortened {
            try #require(service.isMainUnblockActive)
            store.timedUnblocks = [try timer(endingAt: deadline)]
        }
        try #require(!service.reconcile(screenTimeService: screenTime))
        try #require(!service.isMainUnblockActive)
        #expect(store.timedUnblocks.count == 1)
        #expect(shields.currentShields().applications.isEmpty)

        store.lockURL = FakeSharedStore.testLockURL
        var iterator = updates.makeAsyncIterator()
        _ = try #require(await iterator.next())

        #expect(store.timedUnblocks.isEmpty)
        #expect(shields.currentShields().applications == selection.applicationTokens)
        #expect(!service.isMainUnblockActive)
    }

    @Test func refreshPreservesFutureTimersWhenLockIsUnavailable() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let selection = TokenFixtures.selection(apps: [1])
        let suiteName = "refresh-lock-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: InMemoryShieldStore(startBlocked: false),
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

        _ = screenTime.blockAll(selection: selection, customDomains: [], blockAllPreventsAppDelete: false)
        now = base.addingTimeInterval(60)
        try service.startMain(duration: .fifteenMinutes, selection: selection, screenTimeService: screenTime)
        let expectedEnd = try #require(service.mainUnblockEndDate)

        store.lockURL = makeMissingLockURL()
        now = base.addingTimeInterval(120)
        service.refresh(screenTimeService: screenTime)

        #expect(service.isMainUnblockActive)
        #expect(service.mainUnblockEndDate == expectedEnd)
    }

    @Test func refreshWhenTimerExpiresMidReconcileNeverHoldsLockDuringHeartbeatStop() throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "refresh-expire-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let suiteName = "refresh-expire-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        var tickDuringRefresh = false
        let store = SharedStore(defaults: defaults, lockURL: lockURL)
        let activity = FakeDeviceActivityCenter()
        let selection = TokenFixtures.selection(apps: [1])
        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: InMemoryShieldStore(startBlocked: false),
            sharedStore: store,
            activityCenter: activity,
            clock: { now }
        )
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: {
                let current = now
                if tickDuringRefresh {
                    now = now.addingTimeInterval(5)
                }
                return current
            },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )

        _ = screenTime.blockAll(selection: selection, customDomains: [], blockAllPreventsAppDelete: false)
        try service.startMain(duration: .fifteenMinutes, selection: selection, screenTimeService: screenTime)
        let endDate = try #require(service.mainUnblockEndDate)

        var stopLockStates: [Bool] = []
        activity.didStop = { _ in
            stopLockStates.append(self.canAcquireNonBlockingLock(at: lockURL))
        }

        now = endDate.addingTimeInterval(-1)
        tickDuringRefresh = true
        service.refresh(screenTimeService: screenTime)

        #expect(!stopLockStates.isEmpty)
        #expect(stopLockStates.allSatisfy { $0 })
        #expect(!service.isMainUnblockActive)
        #expect(store.loadTimedUnblocks().isEmpty)
    }

    @Test func expiredBreakReblocksEvenIfSavingItsReplacementFails() throws {
        let h = BlockingHarness(mainApps: [1])
        h.activity.activityLimit = 1
        h.blockAll()
        h.passTime(to: h.at(8, 1))
        try h.unblockAllTimed(.fifteenMinutes)

        h.passTime(to: h.at(8, 16))
        let unavailable = makeMissingLockURL()
        h.activity.didStart = { [store = h.store] name in
            if name.rawValue == SharedConstants.mainTimedUnblockActivityName { store.lockURL = unavailable }
        }
        #expect(throws: BlockActionError.reconciliationFailed) { try h.unblockAllTimed(.oneHour) }
        #expect(h.blocked == h.apps(1))
    }

    @Test func oldCallbackCannotEndAReplacementCoveredByTheHeartbeat() throws {
        let h = BlockingHarness(mainApps: [1])
        h.blockAll()
        h.passTime(to: h.at(8, 1))
        try h.unblockAllTimed(.fifteenMinutes)
        let oldCallback = try h.registeredEnd(of: SharedConstants.mainTimedUnblockActivityName)
        h.passTime(to: h.at(8, 5))
        h.activity.startError = DeviceActivityCenter.MonitoringError.excessiveActivities
        #expect(try h.unblockAllTimed(.oneHour) == .mayEndLate)

        h.wake(at: oldCallback)
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1))
    }

    @Test func failedRestartKeepsTheOnlyExpiryMonitor() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        activity.activityLimit = 1
        let group = UUID()
        let name = DeviceActivityName(SharedConstants.groupTimedUnblockActivityName(for: group))
        let service = TimedUnblockService(
            activityCenter: activity, sharedStore: store, clock: { base }, onExpirationAt: { _ in true }
        )
        let selection = TokenFixtures.selection(apps: [1])
        let screenTime = FakeScreenTimeService()
        try service.startGroup(duration: .fifteenMinutes, groupId: group, selection: selection, screenTimeService: screenTime)
        let previous = try #require(activity.registeredSchedule(for: name))
        let stored = store.timedUnblocks

        #expect(throws: DeviceActivityCenter.MonitoringError.excessiveActivities) {
            try service.startGroup(duration: .oneHour, groupId: group, selection: selection, screenTimeService: screenTime)
        }
        #expect(activity.registeredSchedule(for: name) == previous)
        #expect(store.timedUnblocks == stored)
    }

    @Test func heartbeatEndsOriginalBreakWhenRestartAndRestoreBothFail() throws {
        let h = BlockingHarness(mainApps: [1])
        h.blockAll()
        h.passTime(to: h.at(8, 1))
        try h.unblockAllTimed(.fifteenMinutes)
        let original = h.store.timedUnblocks
        let heartbeat = DeviceActivityName(SharedConstants.reblockHeartbeatActivityName)
        h.activity.stopMonitoring([heartbeat])
        h.activity.didStart = { [weak activity = h.activity] name in
            guard name == heartbeat else { return }
            activity?.nextStartErrorAfterDroppingMonitor = FlakyStartError()
            activity?.startError = FlakyStartError()
        }

        h.passTime(to: h.at(8, 5))
        #expect(throws: FlakyStartError.self) { try h.unblockAllTimed(.oneHour) }
        #expect(h.activity.monitoredActivityNames == [heartbeat.rawValue])
        #expect(h.store.timedUnblocks == original)
        h.wake(at: h.at(8, 16))
        #expect(h.blocked == h.apps(1))
    }

    @Test func startMainRestoresPreviousScheduleWhenStartMonitoringFails() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let selection = TokenFixtures.selection(apps: [1])
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            onExpirationAt: { _ in true }
        )

        try service.startMain(
            duration: .fifteenMinutes,
            selection: selection,
            screenTimeService: FakeScreenTimeService()
        )
        let mainActivity = DeviceActivityName(SharedConstants.mainTimedUnblockActivityName)
        let previousSchedule = try #require(activity.registeredSchedule(for: mainActivity))
        let previousStored = store.timedUnblocks

        now = base.addingTimeInterval(60)
        activity.nextStartErrorAfterDroppingMonitor = FlakyStartError()
        #expect(throws: FlakyStartError.self) {
            try service.startMain(
                duration: .oneHour,
                selection: selection,
                screenTimeService: FakeScreenTimeService()
            )
        }

        #expect(activity.registeredSchedule(for: mainActivity) == previousSchedule)
        #expect(store.timedUnblocks == previousStored)
    }

    @Test(arguments: [true, false])
    func failedRestartKeepsOriginalGroupDeadlineAndHeartbeat(unavailableAtStart: Bool) throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var now = base
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let groupID = UUID()
        let groupActivity = DeviceActivityName(SharedConstants.groupTimedUnblockActivityName(for: groupID))
        let selection = TokenFixtures.selection(apps: [1])
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { now },
            onExpirationAt: { _ in true }
        )

        try service.startGroup(
            duration: .fifteenMinutes,
            groupId: groupID,
            selection: selection,
            screenTimeService: FakeScreenTimeService()
        )
        let originalSchedule = try #require(activity.registeredSchedule(for: groupActivity))
        let heartbeat = DeviceActivityName(SharedConstants.reblockHeartbeatActivityName)
        let originalHeartbeat = try #require(activity.registeredSchedule(for: heartbeat))
        if unavailableAtStart {
            store.lockURL = nil
            store.timedUnblocks = []
        } else {
            store.timedUnblocks = [
                try TimedUnblockDTO(
                    id: groupID.uuidString,
                    selectionData: selection.toData(),
                    endDate: base.addingTimeInterval(900),
                    activityName: groupActivity.rawValue,
                    isGroupUnblock: true
                )
            ]
            let unavailable = makeMissingLockURL()
            activity.didStart = { name in
                if name == groupActivity { store.lockURL = unavailable }
            }
        }
        let originalStored = store.timedUnblocks
        now = base.addingTimeInterval(60)
        #expect(throws: BlockActionError.reconciliationFailed) {
            try service.startGroup(
                duration: .oneHour,
                groupId: groupID,
                selection: selection,
                screenTimeService: FakeScreenTimeService()
            )
        }

        #expect(activity.registeredSchedule(for: groupActivity) == originalSchedule)
        #expect(activity.registeredSchedule(for: heartbeat) == originalHeartbeat)
        #expect(store.timedUnblocks == originalStored)
    }

    @Test func reconcileSweepsOrphanedTimedUnblockActivitiesWithoutHoldingLock() throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "orphan-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        store.lockURL = lockURL
        let activity = FakeDeviceActivityCenter()
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { base },
            onExpirationAt: { _ in true }
        )

        let activeGroup = UUID()
        let orphanedGroup = UUID()
        let scheduleID = UUID()
        let window = DeviceActivityScheduleFactory.window(from: base, to: base.addingTimeInterval(900))
        let activeGroupName = DeviceActivityName(SharedConstants.groupTimedUnblockActivityName(for: activeGroup))
        let orphanedGroupName = DeviceActivityName(SharedConstants.groupTimedUnblockActivityName(for: orphanedGroup))
        let orphanedMainName = DeviceActivityName(SharedConstants.mainTimedUnblockActivityName)
        let scheduleName = DeviceActivityName(SharedConstants.scheduleActivityName(for: scheduleID))
        let usageName = DeviceActivityName(SharedConstants.usageLimitsActivityName)

        try service.startGroup(
            duration: .fifteenMinutes,
            groupId: activeGroup,
            selection: TokenFixtures.selection(apps: [1]),
            screenTimeService: FakeScreenTimeService()
        )
        try activity.startMonitoring(orphanedGroupName, during: window, events: [:])
        try activity.startMonitoring(orphanedMainName, during: window, events: [:])
        try activity.startMonitoring(scheduleName, during: window, events: [:])
        try activity.startMonitoring(usageName, during: window, events: [:])

        var stopLockStates: [Bool] = []
        activity.didStop = { _ in
            stopLockStates.append(self.canAcquireNonBlockingLock(at: lockURL))
        }

        service.reconcile(screenTimeService: FakeScreenTimeService())

        #expect(activity.registeredSchedule(for: orphanedGroupName) == nil)
        #expect(activity.registeredSchedule(for: orphanedMainName) == nil)
        #expect(activity.registeredSchedule(for: activeGroupName) != nil)
        #expect(activity.registeredSchedule(for: scheduleName) != nil)
        #expect(activity.registeredSchedule(for: usageName) != nil)
        #expect(!stopLockStates.isEmpty)
        #expect(stopLockStates.allSatisfy { $0 })
    }

    @Test func updateMainSelectionDoesNotResurrectOrDiffEmptyAfterMonitorPrunedTimer() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let suiteName = "pruned-main-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initialSelection = TokenFixtures.selection(apps: [1, 2])
        let updatedSelection = TokenFixtures.selection(apps: [1])
        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base }
        )
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { base },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )

        #expect(
            screenTime.blockAll(
                selection: initialSelection,
                customDomains: ["a.com"],
                blockAllPreventsAppDelete: false
            )
        )
        try service.startMain(
            duration: .fifteenMinutes,
            selection: initialSelection,
            customDomains: ["a.com"],
            screenTimeService: screenTime
        )
        store.timedUnblocks = []

        let main = SelectedApps(selection: initialSelection, customDomains: ["a.com"])
        let editor = MainSelectionEditor(
            screenTime: screenTime, timers: service, scheduleService: ScheduleService(activityCenter: activity, sharedStore: store), schedules: [],
            hasEditAccess: { true })
        #expect(!editor.save(main, selection: updatedSelection, domains: [], settings: Settings()))
        #expect(main.selection == initialSelection)

        #expect(!service.isMainUnblockActive)
        #expect(store.timedUnblocks.isEmpty)
        #expect(shields.currentShields().applications == initialSelection.applicationTokens)
    }

    @Test func updateGroupSelectionDoesNotResurrectAfterMonitorPrunedTimer() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let activity = FakeDeviceActivityCenter()
        let groupID = UUID()
        let service = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { base },
            onExpirationAt: { _ in true }
        )

        try service.startGroup(
            duration: .fifteenMinutes,
            groupId: groupID,
            selection: TokenFixtures.selection(apps: [1]),
            screenTimeService: FakeScreenTimeService()
        )
        store.timedUnblocks = []

        #expect(
            service.updateGroupSelection(
                groupId: groupID,
                selection: TokenFixtures.selection(apps: [2]),
                screenTimeService: FakeScreenTimeService(), hasEditAccess: { true }
            )
        )

        #expect(!service.isGroupUnblockActive(groupId: groupID))
        #expect(store.timedUnblocks.isEmpty)
    }
}
