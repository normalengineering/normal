import DeviceActivity
import FamilyControls
import Foundation
import Observation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct InterruptedEditTests {
    private let directory: URL
    private let container: ModelContainer
    private let h: BlockingHarness

    init() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        self.directory = directory
        container = try InMemoryModelContainer.make()
        let edits = PendingEdits(container: container, directory: directory.appending(path: "active"))
        h = BlockingHarness(mainApps: [1, 2], pendingEdits: edits)
        container.mainContext.insert(h.main)
        container.mainContext.insert(h.settings)
        try container.mainContext.save()
    }

    @Test(arguments: [false, true])
    func aDisabledPermanentUnblockKeepsItsEffectAfterRelaunch(schedulePublished: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lunch = try h.addSchedule([1], from: (9, 0), minutes: 15, block: false, timed: false)
        try persist(lunch)
        h.blockGroup(h.group([1]))
        h.wake(at: h.at(10))
        try #require(h.blocked.isEmpty)
        let next = relaunchSnapshot()
        try h.toggle(lunch)
        if schedulePublished { next.store.schedules = h.store.schedules }

        try reopen(next, at: h.at(10, 5))

        let reader = ModelContext(container)
        let saved = try #require(reader.fetch(FetchDescriptor<BlockSchedule>()).first)
        #expect(!saved.isEnabled)
        #expect(next.blocked.isEmpty)
        next.blockGroup(next.group([1]))
        next.wake(at: h.at(9, dayOffset: 1))
        #expect(next.blocked == next.apps(1))
    }

    @Test(arguments: [false, true])
    func aTimedUnblockEnabledMidWindowCannotReviveAnOlderUnblock(schedulePublished: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.blockAll()
        let lunch = try h.addSchedule([1, 2], from: (9, 0), minutes: 60, block: false, timed: false)
        try persist(lunch)
        h.wake(at: h.at(10, 5))
        try h.toggle(lunch)
        try #require(h.blocked.isEmpty)
        let next = relaunchSnapshot()
        try h.update(lunch) {
            $0.selection = TokenFixtures.selection(apps: [1])
            $0.isTimed = true
            $0.isEnabled = true
            $0.startHour = 10
        }
        if schedulePublished { next.store.schedules = h.store.schedules }

        next.passTime(to: h.at(11, 5))
        try #require(next.scheduleService.recoverPendingEdits(screenTimeService: next.screenTime))

        #expect(next.blocked == next.apps(1, 2))
    }

    @Test(arguments: [false, true])
    func aPermanentEditUsesItsActualDecisionTimeAfterRelaunch(afterNextStart: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        try persist(work)
        h.wake(at: h.at(10))
        try #require(h.blocked == h.apps(1))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(10, 5))
        let next = relaunchSnapshot()
        try h.update(work) { $0.selection = TokenFixtures.selection(apps: [2]) }

        if afterNextStart {
            try reopen(next, at: h.at(9, 1, dayOffset: 1))
            #expect(next.blocked == next.apps(1, 2))
        } else {
            try reopen(next, at: h.at(10, 6))
            next.wake(at: h.at(10, 30))
            #expect(next.blocked == next.apps(1))
        }
    }

    private func pendingWorkAfterFailedLaunch() throws -> BlockingHarness {
        let work = try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        try h.toggle(work)
        try persist(work)
        let next = relaunchSnapshot()
        try h.toggle(work)
        next.passTime(to: h.at(10))
        try failRefresh(next)
        return next
    }

    @Test(arguments: [false, true])
    func pendingWorkProtectsAppSelectWhenStartupCouldNotGetTheLock(saving: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try pendingWorkAfterFailedLaunch()

        if saving {
            #expect(!next.updateMain(apps: [2]))
        } else {
            #expect(!next.editor.canOpenPicker())
        }
        #expect(next.blocked.isEmpty)
        try #require(refresh(next))
        #expect(next.blocked == next.apps(1))
    }

    @Test(arguments: [false, true])
    func anUncommittedOrOutOfSyncActivationCannotBlockOnRelaunch(missingItem: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        try h.toggle(work)
        try persist(work)
        let next = relaunchSnapshot()
        try h.toggle(work)
        if missingItem {
            h.main.selection = TokenFixtures.selection(apps: [2])
        } else {
            work.isEnabled = false
        }
        try container.mainContext.save()

        next.passTime(to: h.at(10))
        #expect(next.editor.canOpenPicker())
        #expect(next.blocked.isEmpty)
    }

    @Test func aRejectedPermanentEditCannotTakeEffectOnRelaunchWithoutARollbackSave() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        try persist(work)
        h.wake(at: h.at(10))
        let unavailable = FakeScreenTimeService()
        h.store.manualBlockState = nil

        work.selection = TokenFixtures.selection(apps: [2])
        #expect(throws: ScheduleRegistrationError.storageUnavailable) {
            try h.scheduleService.syncAndPersist(
                work, allSchedules: h.schedules, screenTimeService: unavailable, hasEditAccess: { true })
        }

        try reopen(h, at: h.at(10, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func aPendingDeletionCannotRestoreAnAppRemovedDuringABreak() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        try persist(work)
        h.wake(at: h.at(10))
        try h.unblockAllTimed(.thirtyMinutes)
        let next = relaunchSnapshot()
        try h.delete(work)
        next.passTime(to: h.at(10, 5))

        try withoutCleanup {
            #expect(!refresh(next))
            #expect(!next.updateMain(apps: [2]))
        }
        try #require(refresh(next))
        #expect(next.updateMain(apps: [2]))
        try #require(next.scheduleService.recoverPendingEdits(screenTimeService: next.screenTime))
        next.wake(at: h.at(10, 31))
        #expect(next.blocked.isEmpty)
    }

    @Test(arguments: [false, true])
    func aSavedBlockTakesEffectWhileCleanupIsUnavailable(schedulePublished: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        try h.toggle(work)
        try persist(work)
        let next = relaunchSnapshot()
        try h.toggle(work)
        if schedulePublished {
            next.store.schedules = h.store.schedules
            next.store.manualBlockState = h.store.manualBlockState
        }
        next.passTime(to: h.at(10))

        try withoutCleanup {
            #expect(!next.editor.canOpenPicker())
            #expect(next.blocked == next.apps(1))
        }
    }

    @Test func aPendingDeletionCannotUndoEmergencyUnblockAfterTheClockMovesBack() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        try persist(work)
        h.wake(at: h.at(10))
        try h.unblockAllTimed(.thirtyMinutes)
        let next = relaunchSnapshot()
        try h.delete(work)
        next.store.schedules = h.store.schedules
        next.store.manualBlockState = h.store.manualBlockState
        next.wake(at: h.at(10, 31))
        next.passTime(to: h.at(8))
        try #require(next.blocked == next.apps(1))

        try verifyEmergencyUseSurvivesCleanupFailure(next)
        #expect(next.blocked == next.apps(1))

        try #require(next.emergencyUnblock())
        try reopen(next, at: h.at(8, 5))
        #expect(next.blocked.isEmpty)
    }

    private func verifyEmergencyUseSurvivesCleanupFailure(_ next: BlockingHarness) throws {
        try withoutCleanup {
            var spent = false
            let unblocked = next.emergencyUnblock { spent = true }
            #expect(!unblocked)
            #expect(!spent)
        }
    }

    private func withoutCleanup(in folder: String = "relaunch", _ action: () throws -> Void) throws {
        let files = FileManager.default
        let path = directory.appending(path: folder).path
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        try action()
    }

    private func permanentUnblock() throws -> BlockSchedule {
        let shared = directory.appending(path: "active/shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        h.store.lockURL = shared.appending(path: "shields.lock")
        h.blockAll()
        let lunch = try h.addSchedule([1, 2], from: (9, 0), minutes: 15, block: false, timed: false)
        try persist(lunch)
        h.wake(at: h.at(10, 5))
        try #require(h.blocked.isEmpty)
        return lunch
    }

    private func scheduleFutureUnblock(_ lunch: BlockSchedule) throws {
        try h.update(lunch) {
            $0.isTimed = true
            $0.startHour = 11
            $0.selection = TokenFixtures.selection(apps: [1])
        }
    }

    @Test func aFailedStartRecordCannotReplaceThePermanentUnblock() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lunch = try permanentUnblock()

        try withoutCleanup(in: "active/shared") {
            #expect(throws: ScheduleRegistrationError.storageUnavailable) { try scheduleFutureUnblock(lunch) }
        }

        let saved = try #require(ModelContext(container).fetch(FetchDescriptor<BlockSchedule>()).first)
        #expect(!saved.isTimed)
        h.wake(at: h.at(11, 30))
        #expect(h.blocked.isEmpty)
    }

    private func interruptedTimedUnblock(duringBreak: Bool = false) throws -> (next: BlockingHarness, previous: [ScheduleDTO]) {
        let lunch = try permanentUnblock()
        if duringBreak { try h.unblockAllTimed(.oneHour) }
        let previous = h.store.schedules
        let next = relaunchSnapshot(copyPublishedRule: true)
        try scheduleFutureUnblock(lunch)
        next.store.lockURL = directory.appending(path: "relaunch/shared/shields.lock")
        return (next, previous)
    }

    enum MissingEvidence: CaseIterable {
        case olderWriter, differentActivation, damagedFile
    }

    @Test(arguments: MissingEvidence.allCases)
    func anUnconfirmedStartCannotRestoreAnUnblock(evidence: MissingEvidence) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try interruptedTimedUnblock().next
        switch evidence {
        case .olderWriter:
            next.store.schedules[0].pendingUnblockID = nil
        case .differentActivation:
            let lunch = try #require(h.schedules.first)
            try h.toggle(lunch)
            let reenabled = relaunchSnapshot(copyPublishedRule: true, folder: "reenabled")
            try h.toggle(lunch)
            next.store.schedules = reenabled.store.schedules
        case .damagedFile:
            try Data().write(to: directory.appending(path: "relaunch/shared/pending-unblock-start.plist"))
        }

        try reopen(next, at: h.at(10, 30))

        #expect(next.blocked == next.apps(1, 2))
    }

    @Test func editingWaitsUntilADamagedScheduleFileCanBeRemoved() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = relaunchSnapshot()
        let folder = directory.appending(path: "relaunch")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "pending-schedule.plist"))

        try withoutCleanup {
            #expect(!refresh(next))
        }

        try #require(refresh(next))
        #expect(next.editor.canOpenPicker())
    }

    @Test func aFinishedEditCannotPreventBlockingWhenItsStartRecordBecomesReadOnly() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try pendingStartDuringBreak()
        try FileManager.default.removeItem(at: directory.appending(path: "relaunch/pending-schedule.plist"))
        next.passTime(to: h.at(11))

        try withoutCleanup(in: "relaunch/shared") {
            try #require(
                BlockActions.blockAll(
                    mainSelection: next.main, settings: next.settings,
                    screenTimeService: next.screenTime, timedUnblockService: next.timedUnblock
                ))
            #expect(next.apps(2).isSubset(of: next.blocked))
        }
        next.wake(at: h.at(11, 30))
        #expect(next.blocked == next.apps(1, 2))
    }

    private func pendingStartDuringBreak() throws -> BlockingHarness {
        let next = try interruptedTimedUnblock(duringBreak: true).next
        next.store.manualBlockState = h.store.manualBlockState
        next.passTime(to: h.at(10, 30))
        try withoutCleanup {
            try #require(!next.timedUnblock.reconcile(screenTimeService: next.screenTime))
        }
        return next
    }

    private func waitForDeadlineChange(_ timers: TimedUnblockService, from originalDeadline: Date?) async throws {
        let (changes, observer) = AsyncStream.makeStream(of: Void.self)
        let deadline = withObservationTracking {
            timers.mainUnblockEndDate
        } onChange: {
            observer.yield(())
        }
        try #require(deadline == originalDeadline)
        var updates = changes.makeAsyncIterator()
        _ = try #require(await updates.next())
    }

    private func mainBreakWithSecondReader(_ duration: TimedUnblockDuration) throws -> (BlockingHarness, TimedUnblockService) {
        let h = BlockingHarness(mainApps: [1])
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(duration)
        let reader = TimedUnblockService(
            activityCenter: h.activity, sharedStore: h.store, clock: { h.clock.now },
            expirationRetryDelay: .seconds(120), onExpirationAt: { h.screenTime.reconcile(at: $0) }
        )
        return (h, reader)
    }

    @Test(.timeLimit(.minutes(5)))
    func aFailedRefreshCannotPostponeTheReplacementBreak() async throws {
        let (h, reader) = try mainBreakWithSecondReader(.fifteenMinutes)
        h.passTime(to: h.at(9).addingTimeInterval(2))
        try h.unblockAllTimed(.fifteenMinutes)
        let replacement = try #require(h.timedUnblock.mainUnblockEndDate)
        let unavailable = FakeScreenTimeService()
        unavailable.reconcileResult = false
        h.passTime(to: h.at(9, 15))
        try #require(!reader.reconcile(screenTimeService: unavailable))

        h.passTime(to: replacement)
        try await waitForDeadlineChange(reader, from: replacement)

        #expect(!reader.isMainUnblockActive)
        #expect(h.blocked == h.apps(1))
    }

    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func failedRefreshesKeepTheEarlierWake(shortened: Bool) async throws {
        let (h, reader) = try mainBreakWithSecondReader(.thirtyMinutes)
        if shortened {
            h.passTime(to: h.at(9, 15).addingTimeInterval(-2))
            try h.unblockAllTimed(.fifteenMinutes)
        } else {
            h.store.timedUnblocks = []
        }
        h.passTime(to: h.at(9, 30).addingTimeInterval(-2))
        h.store.lockURL = nil
        try #require(!reader.reconcile(screenTimeService: h.screenTime))
        try #require(!reader.isMainUnblockActive)
        try #require(!reader.reconcile(screenTimeService: h.screenTime))
        h.store.lockURL = FakeSharedStore.testLockURL

        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(9, 30))
        try await waitForDeadlineChange(reader, from: nil)

        #expect(reader.mainUnblockEndDate == h.at(10).addingTimeInterval(-2))
        #expect(h.blocked.isEmpty)
    }

    @Test(.timeLimit(.minutes(5)))
    func anOldDeadlineCannotStopAnotherMonitorBeforeRestrictionsReturn() async throws {
        let h = BlockingHarness()
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.fifteenMinutes)
        let reader = TimedUnblockService(
            activityCenter: h.activity, sharedStore: h.store, clock: { h.clock.now },
            prepareSchedules: { _ in false }, onExpirationAt: { h.screenTime.reconcile(at: $0) }
        )
        h.passTime(to: h.at(9, 5))
        try h.unblockAllTimed(.oneHour)
        let other = SharedConstants.groupTimedUnblockActivityName(for: UUID())
        h.activity.monitoredActivityNames.insert(other)

        h.passTime(to: h.at(9, 15))
        try await waitForDeadlineChange(reader, from: h.at(9, 15))

        #expect(reader.mainUnblockEndDate == h.at(10, 5))
        #expect(h.activity.monitoredActivityNames.contains(other))
        try #require(h.timedUnblock.reconcile(screenTimeService: h.screenTime))
        #expect(!h.activity.monitoredActivityNames.contains(other))
    }

    @Test(.timeLimit(.minutes(5)), arguments: [true, false])
    func anExpiredBreakKeepsItsMonitorUntilBlocksCanReturn(foreground: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try pendingStartDuringBreak()
        let timer = try #require(next.store.timedUnblocks.first)
        let heartbeat = SharedConstants.reblockHeartbeatActivityName
        next.activity.stopMonitoring([.init(heartbeat)])
        do {
            let path = directory.appending(path: "relaunch/shared").path
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }

            next.passTime(to: timer.endDate)
            if foreground {
                #expect(!refresh(next))
            } else {
                try await waitForDeadlineChange(next.timedUnblock, from: timer.endDate)
            }
            #expect(!next.timedUnblock.isMainUnblockActive)
            #expect(next.store.timedUnblocks == [timer])
            #expect(next.activity.monitoredActivityNames.contains(heartbeat))
            #expect(next.activity.monitoredActivityNames.contains(timer.activityName))
        }

        try #require(refresh(next))
        #expect(next.blocked == next.apps(2))
        #expect(next.store.timedUnblocks.isEmpty)
        #expect(!next.activity.monitoredActivityNames.contains(timer.activityName))
    }

    @Test(arguments: [false, true])
    func aFailedRefreshClearsTheCountdownForARemovedBreak(lockUnavailable: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try pendingStartDuringBreak()
        let deadline = try #require(next.timedUnblock.mainUnblockEndDate)
        let monitor = SharedConstants.groupTimedUnblockActivityName(for: UUID())
        next.activity.monitoredActivityNames.insert(monitor)
        next.store.timedUnblocks = []
        next.passTime(to: h.at(11))
        try #require(deadline > next.clock.now)

        if lockUnavailable {
            try failRefresh(next)
        } else {
            try withoutCleanup(in: "relaunch/shared") {
                try #require(!refresh(next))
            }
        }
        #expect(!next.timedUnblock.isMainUnblockActive)
        #expect(next.activity.monitoredActivityNames.contains(monitor))
    }

    @Test func anUnavailableStartRecordKeepsTheBreakUntilUnblockAllCanRetry() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try pendingStartDuringBreak()
        let timer = try #require(next.store.timedUnblocks.first)
        next.passTime(to: h.at(11))
        func unblockAll() throws {
            try BlockActions.unblockOrphanedShields(
                proof: KeyProof(keyGroupID: nil), settings: next.settings,
                screenTimeService: next.screenTime, timedUnblockService: next.timedUnblock
            )
        }
        try withoutCleanup(in: "relaunch/shared") {
            #expect(!next.screenTime.reconcile())
            #expect(throws: BlockActionError.reconciliationFailed) { try unblockAll() }
            #expect(next.store.timedUnblocks == [timer])
            #expect(next.timedUnblock.mainUnblockEndDate == timer.endDate)
            #expect(next.activity.monitoredActivityNames.contains(timer.activityName))
        }

        try unblockAll()
        #expect(next.store.timedUnblocks.isEmpty)
        next.wake(at: h.at(11, 30))
        #expect(next.blocked.isEmpty)
    }

    @Test(arguments: [false, true])
    func anUnpublishedUnblockLastsUntilTheFirstStart(blockOneAppAgain: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try interruptedTimedUnblock().next
        if blockOneAppAgain {
            var history = try #require(next.store.manualBlockState)
            history.block(TokenFixtures.selection(apps: [1]), customDomains: [], at: h.at(10, 25))
            next.store.manualBlockState = history
        }

        try reopen(next, at: h.at(10, 30))

        #expect(next.blocked == (blockOneAppAgain ? next.apps(1) : []))
        next.wake(at: h.at(11, 15))
        #expect(next.blocked == next.apps(1, 2))
    }

    enum Rollback: CaseIterable {
        case clockOnly, previousDayWindow, manualHistory, scheduleList
    }

    @Test(arguments: Rollback.allCases)
    func aCompletedTimedStartStaysAppliedWhenTheClockMovesBack(rollback: Rollback) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (next, previous) = try interruptedTimedUnblock()
        next.store.manualBlockState = h.store.manualBlockState
        switch rollback {
        case .clockOnly, .previousDayWindow:
            next.wake(at: rollback == .clockOnly ? h.at(11) : h.at(11, 5, dayOffset: -1))
            try #require(next.blocked == next.apps(2))
        case .manualHistory, .scheduleList:
            next.wake(at: h.at(11, 30))
            try #require(next.blocked == next.apps(1, 2))
            if rollback == .manualHistory {
                next.store.manualBlockState = h.store.manualBlockState
            } else {
                next.store.schedules = previous
            }
        }

        try reopen(next, at: h.at(10, 30))
        #expect(next.blocked == next.apps(1, 2))
    }

    @Test func anUncommittedDeletionCannotCancelTheNextStart() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        try persist(work)
        let original = work.duplicate(named: work.name)
        original.id = work.id
        original.isEnabled = true
        let next = relaunchSnapshot()
        try h.delete(work)
        let writer = ModelContext(container)
        writer.insert(original)
        try writer.save()

        next.passTime(to: h.at(9, 5))
        #expect(!next.editor.canOpenPicker())
        #expect(next.blocked == next.apps(1))
    }

    enum LunchChange: CaseIterable {
        case makePermanent, disable, delete
    }

    @Test(arguments: LunchChange.allCases)
    func aLateMonitorCannotEraseAnEarlierUnblockKeptByTheSavedEdit(change: LunchChange) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.blockAll()
        let lunch = try h.addSchedule([1, 2], from: (9, 0), minutes: 15, block: false, timed: false)
        try persist(lunch)
        h.wake(at: h.at(11))
        try h.update(lunch) {
            $0.isTimed = true
            $0.selection = TokenFixtures.selection(apps: [1])
        }
        h.passTime(to: h.at(12))
        let next = relaunchSnapshot()
        switch change {
        case .makePermanent: try h.update(lunch) { $0.isTimed = false }
        case .disable: try h.toggle(lunch)
        case .delete: try h.delete(lunch)
        }

        next.wake(at: h.at(9, dayOffset: 1))
        next.passTime(to: h.at(9, 5, dayOffset: 1))
        next.blockGroup(next.group([1]))
        try reopen(next, at: h.at(10, dayOffset: 1))

        #expect(next.blocked == next.apps(1))
    }

    @Test(arguments: [false, true])
    func anInterruptedLunchRepairCannotHideABlockFromAppSelect(saving: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lunch = try h.addSchedule([1, 2], from: (9, 0), minutes: 120, block: false)
        h.blockGroup(h.group([1]))
        h.wake(at: h.at(9, 10))
        try h.update(lunch) { $0.isTimed = false }
        h.main.selection = TokenFixtures.selection(apps: [1])
        lunch.selection = h.main.selection
        lunch.isEnabled = false
        try persist(lunch)

        if saving {
            #expect(!h.updateMain(apps: []))
            #expect(h.blocked.isEmpty)
            try #require(refresh(h))
        } else {
            #expect(!h.editor.canOpenPicker())
        }
        #expect(h.blocked == h.apps(1))
    }

    @Test func anUnavailableRecoveryFileDoesNotCommitTheChange() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        try persist(work)
        try Data().write(to: directory)

        #expect(throws: ScheduleRegistrationError.storageUnavailable) {
            try h.update(work) { $0.selection = TokenFixtures.selection(apps: [2]) }
        }

        let reader = ModelContext(container)
        let saved = try #require(reader.fetch(FetchDescriptor<BlockSchedule>()).first)
        #expect(saved.selection.applicationTokens == h.apps(1))
        h.wake(at: h.at(10))
        #expect(h.blocked == h.apps(1))
    }

    @Test(arguments: [false, true])
    func anInterruptedReplacementOutlastsTheOriginalBreak(mainBreak: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = h.group([1, 2])
        if mainBreak { h.blockAll() } else { h.blockGroup(group) }
        h.passTime(to: h.at(9))
        if mainBreak {
            try h.unblockAllTimed(.thirtyMinutes)
        } else {
            try h.unblockGroupTimed(group, .thirtyMinutes)
        }
        h.passTime(to: h.at(9, 5))
        let next = relaunchSnapshot()
        try #require(h.updateMain(apps: [2, 3]))

        try reopen(next, at: h.at(9, 31))

        let expected = mainBreak ? next.apps(2, 3) : next.apps(2)
        #expect(next.blocked == expected)
    }

    private func groupOnBreak() throws -> AppGroup {
        let group = h.group([1, 2])
        container.mainContext.insert(group)
        try container.mainContext.save()
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 5))
        return group
    }

    @Test(arguments: [false, true])
    func anInterruptedGroupEditUsesTheSavedSelectionAfterTheBreak(committed: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.main.selection = TokenFixtures.selection(apps: [1, 2, 3])
        let work = try h.addSchedule([2], from: (9, 10), minutes: 15, block: true)
        try persist(work)
        let group = try groupOnBreak()
        let next = relaunchSnapshot()
        try h.editGroup(group, apps: [1, 3])
        if !committed {
            group.selection = TokenFixtures.selection(apps: [1, 2])
            try container.mainContext.save()
        }

        try reopen(next, at: h.at(9, 15))
        #expect(next.blocked == (committed ? next.apps(2) : []))

        next.wake(at: h.at(9, 31))
        let expected = committed ? next.apps(1, 3) : next.apps(1, 2)
        #expect(next.blocked == expected)
    }

    private func interruptedGroupEdit() throws -> (AppGroup, BlockingHarness) {
        let group = try groupOnBreak()
        let next = relaunchSnapshot()
        try h.editGroup(group, apps: [1])
        return (group, next)
    }

    @Test func aNewGroupSaveCannotReplaceAnUnfinishedEdit() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (group, next) = try interruptedGroupEdit()
        next.passTime(to: h.at(9, 10))

        let saved = BlockActions.saveGroupSelection(
            next.mainConstraint, for: group, timedUnblockService: next.timedUnblock,
            screenTimeService: next.screenTime, hasEditAccess: { next.blocked.isEmpty }
        )

        #expect(!saved)
        try #require(refresh(next))
        next.wake(at: h.at(9, 30))
        #expect(next.blocked == next.apps(1))
    }

    @Test func recoveryCannotRestoreABreakThatEndedBeforeTheClockMovedBack() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (_, next) = try interruptedGroupEdit()
        next.wake(at: h.at(9, 30))

        try reopen(next, at: h.at(9, 10))

        #expect(next.blocked == next.apps(1))
    }

    @Test func recoveryCannotRestoreABreakAfterEmergencyUnblock() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (group, next) = try interruptedGroupEdit()

        next.passTime(to: h.at(9, 8))
        try verifyEmergencyUseSurvivesCleanupFailure(next)
        try #require(next.emergencyUnblock())
        try reopen(next, at: h.at(9, 10))
        #expect(!next.timedUnblock.isGroupUnblockActive(groupId: group.id))
        next.wake(at: h.at(9, 30))
        #expect(next.blocked.isEmpty)
    }

    @Test func aMonitorWakeDuringAGroupSaveCannotEndTheBreakEarly() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = try groupOnBreak()

        var restart: BlockingHarness?
        h.store.didSaveTimedUnblocks = { [store = h.store] timers in
            let next = BlockingHarness()
            next.store.manualBlockState = store.loadManualBlockState()
            next.store.timedUnblocks = timers
            restart = next
        }
        defer { h.store.didSaveTimedUnblocks = nil }
        try h.editGroup(group, apps: [1])

        let monitor = try #require(restart)
        monitor.wake(at: h.at(9, 10))
        #expect(monitor.blocked.isEmpty)
        monitor.wake(at: h.at(9, 30))
        #expect(monitor.blocked == monitor.apps(1))
    }

    private func interruptedGroupDeletion() throws -> (UUID, BlockingHarness) {
        let group = try groupOnBreak()
        let id = group.id
        container.mainContext.insert(Key(name: "Desk", type: .qr, rawValue: "GROUP", groupID: id))
        try container.mainContext.save()
        let next = relaunchSnapshot()
        try #require(
            BlockActions.deleteGroup(
                group, from: container.mainContext, timedUnblockService: h.timedUnblock,
                screenTimeService: h.screenTime, hasEditAccess: { h.blocked.isEmpty }
            ))
        return (id, next)
    }

    @Test func recoveryFreesTheMonitorWhenTheStoredTimerWasAlreadyRemoved() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (id, next) = try interruptedGroupDeletion()
        let name = SharedConstants.groupTimedUnblockActivityName(for: id)
        next.store.manualBlockState = h.store.manualBlockState
        next.store.timedUnblocks = h.store.timedUnblocks
        try #require(next.activity.monitoredActivityNames.contains(name))
        next.passTime(to: h.at(9, 10))

        next.blockGroup(next.group([1]))

        #expect(!next.activity.monitoredActivityNames.contains(name))
    }

    @Test(arguments: [false, true])
    func aGroupDeletionIsFinishedAfterRelaunchOnlyIfItWasSaved(saved: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = try groupOnBreak()
        let next = relaunchSnapshot()
        _ = h.timedUnblock.cancelGroup(
            groupId: group.id, screenTimeService: h.screenTime, hasEditAccess: { h.blocked.isEmpty },
            commit: {
                if saved { try group.deleteCascading(from: container.mainContext) }
                try FileManager.default.copyItem(
                    at: directory.appending(path: "active"), to: directory.appending(path: "relaunch"))
                throw CancellationError()
            })

        try reopen(next, at: h.at(9, 10))
        next.wake(at: h.at(9, 30))

        #expect(next.blocked == (saved ? [] : next.apps(1, 2)))
    }

    @Test(arguments: [false, true])
    func editingWaitsUntilAGroupDeletionCanRemoveItsRecoveryFile(saved: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = try groupOnBreak()
        let folder = directory.appending(path: "active").path
        _ = h.timedUnblock.cancelGroup(
            groupId: group.id, screenTimeService: h.screenTime, hasEditAccess: { h.blocked.isEmpty },
            commit: {
                if saved { try group.deleteCascading(from: container.mainContext) }
                try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
                if !saved { throw CancellationError() }
            })
        #expect(h.screenTime.isCheckingBlocks)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        try reopen(h, at: h.at(9, 10))
        h.wake(at: h.at(9, 30))

        #expect(h.blocked == (saved ? [] : h.apps(1, 2)))
    }

    private func failEmergencyRecovery(_ next: BlockingHarness) {
        let unavailable = FakeScreenTimeService()
        unavailable.reconcileResult = false

        let unblocked = BlockActions.emergencyUnblock(
            schedules: next.schedules, screenTimeService: unavailable, timedUnblockService: next.timedUnblock,
            scheduleService: next.scheduleService, usageLimitService: next.usageLimits, recordUse: {}
        )

        #expect(!unblocked)
    }

    @Test(arguments: [false, true])
    func deletingAGroupKeepsItsMonitorUntilTheOtherGroupBlocksAgain(interrupted: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.blockGroup(h.group([1]))
        let id: UUID
        let next: BlockingHarness
        if interrupted {
            (id, next) = try interruptedGroupDeletion()
            next.passTime(to: h.at(9, 10))
            failEmergencyRecovery(next)
        } else {
            let group = try groupOnBreak()
            id = group.id
            next = h
            let screenTime = FakeScreenTimeService()
            let applied = h.timedUnblock.cancelGroup(
                groupId: id, screenTimeService: screenTime, hasEditAccess: { h.blocked.isEmpty },
                commit: {
                    container.mainContext.delete(group)
                    try container.mainContext.save()
                    screenTime.reconcileResult = false
                })
            #expect(!applied)
            #expect(screenTime.isCheckingBlocks)
        }

        let monitor = SharedConstants.groupTimedUnblockActivityName(for: id)
        #expect(next.store.findTimedUnblock(activityName: monitor) == nil)
        #expect(next.activity.monitoredActivityNames.contains(monitor))
        try #require(refresh(next))
        #expect(next.blocked == next.apps(1))
        #expect(!next.activity.monitoredActivityNames.contains(monitor))
    }

    @Test func failedRecoveryKeepsTheExpiredBreakUntilItsBlockReturns() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (group, next) = try interruptedGroupEdit()
        let monitor = SharedConstants.groupTimedUnblockActivityName(for: group.id)
        next.passTime(to: h.at(9, 31))
        failEmergencyRecovery(next)
        #expect(next.store.findTimedUnblock(activityName: monitor) != nil)
        #expect(next.activity.monitoredActivityNames.contains(monitor))
    }

    @Test func recoveryStopsTheExpiredMonitorAfterTheEditedBreakWasSaved() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (group, next) = try interruptedGroupEdit()
        next.store.manualBlockState = h.store.manualBlockState
        next.store.timedUnblocks = h.store.timedUnblocks
        let monitor = SharedConstants.groupTimedUnblockActivityName(for: group.id)
        try #require(next.activity.monitoredActivityNames.contains(monitor))

        next.passTime(to: h.at(9, 31))
        next.blockGroup(next.group([2]))

        #expect(!next.activity.monitoredActivityNames.contains(monitor))
        #expect(next.blocked == next.apps(1, 2))
    }

    @Test func recoveringAnExpiredGroupEditKeepsTheNewBreakAndItsMonitor() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (group, next) = try interruptedGroupEdit()
        h.passTime(to: h.at(9, 9))
        h.blockGroup(group)
        h.passTime(to: h.at(9, 10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        try #require(h.blocked.isEmpty)
        next.store.manualBlockState = h.store.manualBlockState
        next.store.timedUnblocks = h.store.timedUnblocks

        next.passTime(to: h.at(9, 31))
        try #require(refresh(next))

        #expect(next.blocked.isEmpty)
        #expect(next.activity.monitoredActivityNames.contains(SharedConstants.groupTimedUnblockActivityName(for: group.id)))
        next.wake(at: h.at(9, 40))
        #expect(next.blocked == next.apps(1))
    }

    @Test(arguments: [false, true])
    func anInterruptedGroupDeletionCannotRestoreItsBlockAfterTheBreak(refreshFirst: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (id, next) = try interruptedGroupDeletion()

        if refreshFirst {
            next.passTime(to: h.at(9, 10))
            next.store.lockURL = nil
            next.timedUnblock.reconcile(screenTimeService: next.screenTime)
            next.store.lockURL = FakeSharedStore.testLockURL
            try #require(next.timedUnblock.isGroupUnblockActive(groupId: id))
            try #require(refresh(next))
            #expect(!next.timedUnblock.isGroupUnblockActive(groupId: id))
            next.wake(at: h.at(9, 31))
        } else {
            next.wake(at: h.at(9, 30))
            try reopen(next, at: h.at(9, 31))
        }

        let reader = ModelContext(container)
        #expect(try reader.fetchCount(FetchDescriptor<AppGroup>()) == 0)
        #expect(try reader.fetchCount(FetchDescriptor<Key>()) == 0)
        #expect(next.blocked.isEmpty)
    }

    @Test func recoveringAnEditDuringAGroupBreakKeepsTheOriginalWidgetItems() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = h.group([1, 2])
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 5))
        let next = relaunchSnapshot()
        try #require(h.updateMain(apps: [2]))

        next.store.saveWidgetGroupSelections([])
        try reopen(next, at: h.at(9, 10))
        #expect(next.blocked.isEmpty)
        next.wake(at: h.at(9, 30))

        #expect(next.blocked == next.apps(2))
        #expect(next.store.loadWidgetBlockStatuses()[group.id.uuidString] == .partial)
    }

    @Test(arguments: [false, true])
    func finishingAnInterruptedRemovalCancelsAnEmptyBreakAndReleasesAppDeletion(cleanupFails: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        let next = relaunchSnapshot()
        try #require(h.updateMain(apps: []))

        if cleanupFails {
            next.passTime(to: h.at(9, 10))
            let monitor = SharedConstants.mainTimedUnblockActivityName
            try #require(next.activity.monitoredActivityNames.contains(monitor))
            try verifyEmergencyUseSurvivesCleanupFailure(next)
            #expect(!next.activity.monitoredActivityNames.contains(monitor))
        }
        try reopen(next, at: h.at(9, 10))

        #expect(!next.timedUnblock.isMainUnblockActive)
        next.wake(at: h.at(9, 31))
        #expect(next.blocked.isEmpty)
        #expect(!next.appDeletionBlocked)
    }

    private func saveVerifiedReplacement() throws {
        h.settings.editProtectionMode = .requireKey
        var editor = h.editor
        editor.verifiedPickerAccess = { true }
        try #require(
            editor.save(h.main, selection: TokenFixtures.selection(apps: [2, 3]), domains: [], settings: h.settings, unblockOnSave: true)
        )
    }

    enum LostPreference: CaseIterable {
        case timer, manual, both, interruptedRetry
    }

    @Test(arguments: LostPreference.allCases)
    func aVerifiedSaveStillEndsTheOriginalBreakIfItsClockCorrectionIsLost(_ lost: LostPreference) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([2], from: (9, 0), minutes: 60, block: true)
        try persist(work)
        h.wake(at: h.at(9, 5))
        try h.unblockAllTimed(.thirtyMinutes)
        let original = h.store.timedUnblocks
        h.store.manualBlockState = nil
        h.wake(at: h.at(8, 55))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()
        next.store.manualBlockState = lost == .timer ? h.store.manualBlockState : nil
        if lost != .manual { next.store.timedUnblocks = original }
        if lost == .interruptedRetry {
            next.wake(at: h.at(8, 56))
            next.store.manualBlockState = nil
        }

        try reopen(next, at: h.at(8, 57))
        next.wake(at: h.at(9, 1))

        #expect(!next.timedUnblock.isMainUnblockActive)
        #expect(next.blocked == next.apps(2))
    }

    @Test func aVerifiedSaveReleasesOnlyKnownBlocksWhenTheManualHistoryIsMissing() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        h.passTime(to: h.at(9))
        let next = relaunchSnapshot()
        var shields = h.shields.currentShields()
        try saveVerifiedReplacement()
        shields.applications.formUnion(next.apps(3))
        next.shields.apply(shields)
        next.store.manualBlockState = nil

        try reopen(next, at: h.at(9, 5))

        #expect(next.blocked == next.apps(3))
        #expect(!next.appDeletionBlocked)
    }

    @Test func rebuildingHistoryDuringABreakKeepsTheNextScheduleStartAndALaterGroupBlock() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([2], from: (9, 0), minutes: 30, block: true)
        try persist(work)
        h.blockAll()
        h.wake(at: h.at(9, 1))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(9, 2))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()
        next.store.manualBlockState = nil
        next.wake(at: h.at(9, 3))
        next.passTime(to: h.at(8, 55))
        try #require(next.screenTime.block(groupID: UUID(), selection: TokenFixtures.selection(apps: [3])))

        try reopen(next, at: h.at(9, 5))

        #expect(!next.timedUnblock.isMainUnblockActive)
        #expect(next.blocked == next.apps(3))
        next.wake(at: h.at(9, 1, dayOffset: 1))
        #expect(next.blocked == next.apps(2, 3))
    }

    @Test func aRecoveredVerifiedSaveBeatsADelayedStartAfterUpgrade() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([2], from: (9, 0), minutes: 60, block: true)
        try persist(work)
        let started = try ScheduleDTO(
            id: work.id, name: work.name, selectionData: work.selection.toData(),
            startHour: 9, startMinute: 0, durationMinutes: 60, weekdays: work.weekdays,
            shouldBlock: true, isTimed: true, activatedAt: h.at(9)
        )
        h.store.scheduleOverrideActive = true
        h.store.manualBlockState = nil
        h.store.schedules = [started]
        h.passTime(to: h.at(9, 1))
        h.blockAll()
        try #require(h.blocked == h.apps(1, 2))
        let next = relaunchSnapshot()
        next.store.scheduleOverrideActive = true
        try saveVerifiedReplacement()
        try reopen(next, at: h.at(9, 2))

        next.store.schedules = [started]
        next.wake(at: h.at(9, 3))
        #expect(next.blocked.isEmpty)
        next.wake(at: h.at(9, 1, dayOffset: 1))
        #expect(next.blocked == next.apps(2))
    }

    @Test(arguments: [false, true])
    func anInterruptedVerifiedEditOnlyReleasesASavedChangeAtItsOriginalTime(committed: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([2], from: (9, 10), minutes: 30, block: true)
        try persist(work)
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(9, 5))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()
        if !committed {
            h.main.selection = TokenFixtures.selection(apps: [1, 2])
            try container.mainContext.save()
        }

        try reopen(next, at: h.at(9, 15))

        #expect(next.timedUnblock.isMainUnblockActive == !committed)
        #expect(next.blocked == (committed ? next.apps(2) : []))
        next.wake(at: h.at(9, 40))
        #expect(next.blocked == (committed ? [] : next.apps(1, 2)))
    }

    enum Activation {
        case timed, permanent, editedPermanent, migratedPermanent, migratedTimed
    }

    private func activateWork(_ activation: Activation) throws {
        h.passTime(to: h.at(9, 10))
        let startHour = activation == .editedPermanent ? 10 : 9
        let timed = activation == .timed || activation == .migratedTimed
        let work = try h.addSchedule([2], from: (startHour, 0), minutes: 120, block: true, timed: timed)
        if activation == .editedPermanent { try h.update(work) { $0.startHour = 9 } }
        try persist(work)
        if activation == .migratedPermanent || activation == .migratedTimed {
            let cutoff = timed ? h.clock.now : nil
            h.store.schedules = [try #require(work.toDTO(startsAfter: cutoff))]
            h.store.manualBlockState?.migratedAt = h.clock.now
        }
    }

    @Test(arguments: [Activation.timed, .permanent])
    func aVerifiedSaveWaitsForTheNextWindowWhenTheClockMovesBack(_ activation: Activation) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try activateWork(activation)
        h.passTime(to: h.at(9, 5))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()
        #expect(h.blocked.isEmpty)

        try reopen(next, at: h.at(9, 15))
        #expect(next.blocked.isEmpty)
        next.wake(at: h.at(9, dayOffset: 1))
        #expect(next.blocked == next.apps(2))
    }

    @Test(arguments: [Activation.permanent, .editedPermanent, .migratedPermanent, .migratedTimed])
    func aRollbackBeforeWorkKeepsTheNextStart(_ activation: Activation) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try activateWork(activation)
        h.passTime(to: h.at(8, 55))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9))
        #expect(h.blocked == h.apps(2))
        try reopen(next, at: h.at(9, 1))
        #expect(next.blocked == next.apps(2))
    }

    @Test(arguments: [Activation.editedPermanent, .migratedTimed])
    func aVerifiedSaveAtTheScheduledStartKeepsTheBlock(_ activation: Activation) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try activateWork(activation)
        h.passTime(to: h.at(9))
        try saveVerifiedReplacement()

        #expect(h.blocked == h.apps(2))
    }

    @Test func aRollbackCannotMakeAnOldUnblockOverrideANewerBlockAll() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.passTime(to: h.at(9, 10))
        let lunch = try h.addSchedule([2], from: (9, 0), minutes: 120, block: false, timed: false)
        try persist(lunch)
        h.passTime(to: h.at(9, 5))
        try saveVerifiedReplacement()
        h.passTime(to: h.at(9, 6))
        h.blockAll()

        h.wake(at: h.at(9, 10))
        #expect(h.blocked == h.apps(2, 3))
        h.wake(at: h.at(9, dayOffset: 1))
        #expect(h.blocked == h.apps(3))
    }

    @Test func anInterruptedVerifiedSaveReleasesBlocksFromBeforeAClockRollback() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.settings.blockAllPreventsAppDelete = true
        h.passTime(to: h.at(9))
        h.blockAll()
        h.passTime(to: h.at(8, 55))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()

        try reopen(next, at: h.at(9, 5))

        #expect(next.blocked.isEmpty)
        #expect(!next.appDeletionBlocked)
    }

    @Test func replayingAVerifiedEditKeepsALaterBlockAllAfterAClockRollback() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        h.passTime(to: h.at(9))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()
        next.passTime(to: h.at(8, 55))
        try #require(next.screenTime.blockAll(selection: h.main.selection, blockAllPreventsAppDelete: true))

        try reopen(next, at: h.at(9, 5))

        #expect(next.blocked == next.apps(2, 3))
        #expect(next.appDeletionBlocked)
    }

    @Test func aVerifiedEditClearsPreservedBlocksButKeepsAnActiveScheduleTie() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let running = try h.addSchedule([2], from: (9, 0), minutes: 30, block: true)
        let preserved = try h.addSchedule([2], from: (9, 5), minutes: 15, block: true, timed: false)
        try persist(running)
        try persist(preserved)
        h.wake(at: h.at(9, 6))
        try h.toggle(preserved)
        h.blockGroup(h.group([1]))
        h.passTime(to: h.at(9))
        let next = relaunchSnapshot()

        try saveVerifiedReplacement()
        #expect(h.blocked == h.apps(2))
        try reopen(next, at: h.at(9, 10))

        #expect(next.blocked == next.apps(2))
        next.wake(at: h.at(9, 30))
        #expect(next.blocked.isEmpty)
    }

    @Test func aReplacementMainBreakRestoresLinkedDeletionAfterHistoryLoss() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        h.passTime(to: h.at(9))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()
        h.passTime(to: h.at(9, 5))
        h.blockAll()
        h.passTime(to: h.at(9, 10))
        try h.unblockAllTimed(.thirtyMinutes)
        next.store.manualBlockState = nil
        next.store.timedUnblocks = h.store.timedUnblocks

        try reopen(next, at: h.at(9, 15))
        #expect(!next.appDeletionBlocked)
        next.wake(at: h.at(9, 40))
        #expect(next.blocked == next.apps(2, 3))
        #expect(next.appDeletionBlocked)
    }

    enum LaterGroupAction: CaseIterable {
        case block, replacementBreak, replacementThenHistoryLoss
    }

    @Test(arguments: LaterGroupAction.allCases)
    func replayingAVerifiedEditKeepsALaterGroupBlockAndOnlyStopsTheOldMonitor(_ action: LaterGroupAction) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = h.group([2])
        let replaced = action != .block
        if action == .replacementThenHistoryLoss {
            h.shields.apply(ShieldPlan(applications: h.apps(2)))
            h.wake(at: h.at(8))
        } else {
            h.blockGroup(group)
        }
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 5))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()
        h.blockGroup(group)
        if replaced {
            h.passTime(to: h.at(9, 15))
            try h.unblockGroupTimed(group, .fifteenMinutes)
        }
        next.store.manualBlockState = action == .replacementThenHistoryLoss ? nil : h.store.manualBlockState
        next.store.timedUnblocks = h.store.timedUnblocks
        next.passTime(to: h.at(9, 15))

        try #require(
            MainSelectionEditor.recoverPendingEdits(
                screenTime: next.screenTime, timers: next.timedUnblock, scheduleService: next.scheduleService
            ))

        let name = SharedConstants.groupTimedUnblockActivityName(for: group.id)
        #expect(next.activity.monitoredActivityNames.contains(name) == replaced)
        #expect(next.blocked == (replaced ? [] : next.apps(2)))
        next.wake(at: h.at(9, 40))
        #expect(next.blocked == next.apps(2))
    }

    @Test(arguments: [false, true])
    func anInterruptedReplacementCannotOverrideALaterUnblock(all: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        let next = relaunchSnapshot()
        try #require(h.updateMain(apps: [2, 3]))
        next.passTime(to: h.at(9, 15))
        if all {
            next.unblockAllPermanently()
        } else {
            next.unblockGroupPermanently(next.group([3]))
        }

        try reopen(next, at: h.at(9, 31))

        let expected = all ? next.apps() : next.apps(2)
        #expect(next.blocked == expected)
    }

    @Test func aSavedAppSelectionCannotUndoEmergencyUnblockAfterTheClockMovesBack() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        let next = relaunchSnapshot()
        try #require(h.updateMain(apps: [2, 3]))

        next.passTime(to: h.at(8, 45))
        try verifyEmergencyUseSurvivesCleanupFailure(next)
        try #require(next.emergencyUnblock())
        try reopen(next, at: h.at(9, 31))

        #expect(next.blocked.isEmpty)
    }

    @Test func anUncommittedReplacementLeavesTheOriginalBlockIntact() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        let next = relaunchSnapshot()
        try #require(h.updateMain(apps: [2, 3]))
        h.main.selection = TokenFixtures.selection(apps: [1, 2])
        try container.mainContext.save()

        try reopen(next, at: h.at(9, 31))

        #expect(next.blocked == next.apps(1, 2))
    }

    @Test func aClockChangeCannotUndoALiveSelectionEdit() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.passTime(to: h.at(8, 59))
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(8, 55))

        try #require(h.updateMain(apps: [2, 3]))
        h.wake(at: h.at(9, 30))

        #expect(h.blocked == h.apps(2, 3))
    }

    @Test func delayedRecoveryLeavesAScheduleForANewlySelectedAppEnabled() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = relaunchSnapshot()
        try #require(h.updateMain(apps: [2, 3]))
        next.main.selection = h.main.selection
        h.passTime(to: h.at(8, 15))
        let later = try h.addSchedule([3], from: (9, 0), minutes: 45, block: true)
        try persist(later)
        next.store.schedules = h.store.schedules

        try reopen(next, at: h.at(9, 5))

        #expect(next.blocked == next.apps(3))
    }

    @Test func removingAnAppDisablesWorkBeforeForegroundRegistration() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        try persist(work)
        let next = relaunchSnapshot()
        try #require(h.updateMain(apps: [2]))

        next.passTime(to: h.at(9, 5))

        #expect(next.editor.canOpenPicker())
        #expect(next.blocked.isEmpty)
    }

    @Test func aPendingBlockPreventsChangingAGroup() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try pendingWorkAfterFailedLaunch()
        let group = next.group([1])

        let saved = BlockActions.saveGroupSelection(
            next.mainConstraint, for: group, timedUnblockService: next.timedUnblock,
            screenTimeService: next.screenTime, hasEditAccess: { next.blocked.isEmpty }
        )

        #expect(!saved)
        #expect(next.blocked.isEmpty)
        try #require(refresh(next))
        #expect(group.selection.applicationTokens == next.apps(1))
        #expect(next.blocked == next.apps(1))
    }

    @Test func blockingAGroupKeepsAPendingBlockOnAnotherApp() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try pendingWorkAfterFailedLaunch()

        next.blockGroup(next.group([2]))

        #expect(next.blocked == next.apps(1, 2))
    }

    @Test func permanentlyUnblockingAGroupKeepsAPendingBlockOnAnotherApp() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.blockGroup(h.group([2]))
        let next = try pendingWorkAfterFailedLaunch()
        let group = next.group([2])
        let grant = try #require(UnblockGrant(.group(group), proof: KeyProof(keyGroupID: group.id)))

        try BlockActions.unblock(
            grant, for: .permanent, settings: h.settings, screenTimeService: next.screenTime, timedUnblockService: next.timedUnblock
        )

        #expect(next.blocked == next.apps(1))
    }

    @Test func blockAllCannotRestartAnOldScheduleForARemovedApp() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        h.main.selection = TokenFixtures.selection(apps: [2])
        try persist(work)
        let next = relaunchSnapshot()

        next.blockAll()
        next.wake(at: h.at(10))

        #expect(next.blocked == next.apps(2))
    }

    @Test func aPendingBlockPreventsLoweringEditProtection() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.settings.editProtectionMode = .requireKey
        let next = try pendingWorkAfterFailedLaunch()

        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = EditSessionService(defaults: defaults)
        service.grantEmergencyAccess()
        _ = service.requestModeChange(
            to: .unblockAll, settings: h.settings, keys: [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")],
            screenTime: next.screenTime, timers: next.timedUnblock
        )

        #expect(next.blocked.isEmpty)
        try #require(refresh(next))
        #expect(next.blocked == next.apps(1))
        #expect(try ModelContext(container).fetch(FetchDescriptor<Settings>()).first?.editProtectionMode == .requireKey)
    }

    enum CheckDuringScan {
        case succeeded, unavailable, recovered
    }

    @Test(arguments: [
        (CheckDuringScan.succeeded, EditProtectionMode.unblockAll),
        (.unavailable, .requireKey),
        (.recovered, .requireKey),
    ])
    func onlyAnUninterruptedKeyCheckCanChangeProtection(check: CheckDuringScan, expected: EditProtectionMode) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.settings.editProtectionMode = .requireKey
        try container.mainContext.save()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = EditSessionService(defaults: defaults)
        let request = try #require(
            service.requestModeChange(
                to: .unblockAll, settings: h.settings, keys: [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")],
                screenTime: h.screenTime, timers: h.timedUnblock
            ))

        if check != .succeeded { try failRefresh(h) }
        if check != .unavailable { try #require(refresh(h)) }
        request.run(with: KeyProof(keyGroupID: nil))

        #expect(try ModelContext(container).fetch(FetchDescriptor<Settings>()).first?.editProtectionMode == expected)
    }

    @Test func editingAnotherScheduleCannotRepublishAStaleBlock() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        let evening = try h.addSchedule([2], from: (18, 0), minutes: 60, block: true)
        try persist(work)
        h.main.selection = TokenFixtures.selection(apps: [2])
        try persist(evening)
        let next = relaunchSnapshot()
        try failRefresh(next)

        let original = evening.name
        #expect(throws: ScheduleRegistrationError.storageUnavailable) {
            try next.scheduleService.update(
                evening, allSchedules: [work, evening], screenTimeService: next.screenTime,
                hasEditAccess: { true }, edit: { $0.name = "Draft" }
            )
        }
        #expect(work.isEnabled)
        #expect(evening.name == original)
        evening.name = "Unsaved"
        try #require(refresh(next))
        let stored = try ModelContext(container).fetch(FetchDescriptor<BlockSchedule>())
        #expect(stored.first { $0.id == evening.id }?.name == original)
        #expect(evening.name == "Unsaved")
        try next.scheduleService.update(
            evening, allSchedules: [work, evening], screenTimeService: next.screenTime,
            hasEditAccess: { next.blocked.isEmpty }, edit: { $0.name = "Dinner" }
        )
        next.wake(at: h.at(10))

        #expect(next.blocked.isEmpty)
        let saved = try ModelContext(container).fetch(FetchDescriptor<BlockSchedule>())
        #expect(saved.first { $0.id == work.id }?.isEnabled == false)
        #expect(saved.first { $0.id == evening.id }?.name == "Dinner")
    }

    @Test func onlyTheFirstGlobalKeyCanBeAddedWhileRecoveryIsPending() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = try pendingWorkAfterFailedLaunch()
        let context = container.mainContext
        let edits = ModelEdits(
            context: context, screenTime: next.screenTime, timers: next.timedUnblock,
            editState: { .open }
        )

        try #require(edits.insert(Key(name: "Desk", type: .qr, rawValue: "FIRST")) == nil)
        try context.save()
        #expect(edits.insert(Key(name: "Home", type: .qr, rawValue: "SECOND")) == .unavailable)
        try context.save()
        #expect(next.blocked.isEmpty)
        try #require(refresh(next))

        #expect(next.blocked == next.apps(1))
        #expect(try ModelContext(container).fetch(FetchDescriptor<Key>()).map(\.name) == ["Desk"])
    }

    enum StaleEdit: CaseIterable {
        case addGroupKey, keyAfterDisable, deleteGroup, deleteSchedule, lowerProtection
    }

    @Test(arguments: StaleEdit.allCases)
    func aStaleUnblockCannotAuthorizeChangesBeforeRecovery(_ action: StaleEdit) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = h.group([2])
        let lunch = try h.addSchedule([1, 2], from: (9, 0), minutes: 120, block: false)
        h.blockGroup(group)
        let context = container.mainContext
        context.insert(group)
        let key = Key(name: "Home", type: .qr, rawValue: "HOME")
        context.insert(key)
        if action == .lowerProtection { h.settings.editProtectionMode = .requireKey }
        if action == .keyAfterDisable || action == .lowerProtection {
            h.wake(at: h.at(10))
            try h.update(lunch) { $0.isTimed = false }
            try h.toggle(lunch)
        }
        h.main.selection = TokenFixtures.selection(apps: [2])
        try persist(lunch)
        h.wake(at: h.at(10))
        try #require(h.blocked.isEmpty)

        switch action {
        case .addGroupKey, .keyAfterDisable:
            let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) {
                EditProtectionPolicy.state(mode: .unblockAll, session: .blocked, keys: [key], activeShieldCount: h.screenTime.activeShieldCount())
            }
            #expect(edits.insert(Key(name: "Desk", type: .qr, rawValue: "DESK", groupID: group.id)) == .unavailable)
        case .deleteGroup:
            #expect(
                !BlockActions.deleteGroup(
                    group, from: context, timedUnblockService: h.timedUnblock,
                    screenTimeService: h.screenTime, hasEditAccess: { h.blocked.isEmpty }
                ))
        case .lowerProtection:
            let suite = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let service = EditSessionService(defaults: defaults)
            service.grantEmergencyAccess()
            _ = service.requestModeChange(
                to: .unblockAll, settings: h.settings, keys: [key], screenTime: h.screenTime, timers: h.timedUnblock
            )
            #expect(try ModelContext(container).fetch(FetchDescriptor<Settings>()).first?.editProtectionMode == .requireKey)
        case .deleteSchedule:
            #expect(throws: ScheduleRegistrationError.storageUnavailable) {
                try h.scheduleService.remove(lunch, remaining: [], screenTimeService: h.screenTime, hasEditAccess: { h.blocked.isEmpty })
            }
        }
        try context.save()
        #expect(h.blocked.isEmpty)
        try #require(refresh(h))

        #expect(h.blocked == h.apps(2))
        let reader = ModelContext(container)
        #expect(try reader.fetch(FetchDescriptor<Key>()).map(\.name) == ["Home"])
        #expect(try reader.fetch(FetchDescriptor<AppGroup>()).map(\.id) == [group.id])
        #expect(try reader.fetch(FetchDescriptor<BlockSchedule>()).map(\.isEnabled) == [false])
    }

    @Test func aRejectedRenameCannotRestoreTheStaleUnblockThatJustTurnedOff() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (18, 0), minutes: 60, block: true)
        let lunch = try h.addSchedule([1, 2], from: (9, 0), minutes: 120, block: false)
        h.blockGroup(h.group([2]))
        try persist(work)
        h.main.selection = TokenFixtures.selection(apps: [2])
        try persist(lunch)
        h.wake(at: h.at(10))
        try #require(h.blocked.isEmpty)
        let oldName = lunch.name

        #expect(throws: ScheduleRegistrationError.storageUnavailable) {
            try h.scheduleService.update(
                lunch, allSchedules: [work, lunch], screenTimeService: h.screenTime, hasEditAccess: { true }, edit: { $0.name = "Draft" }
            )
        }
        #expect(!h.editor.canOpenPicker())
        #expect(h.blocked.isEmpty)
        try #require(refresh(h))
        #expect(throws: ScheduleRegistrationError.editingBlocked) {
            try h.scheduleService.update(
                lunch, allSchedules: [work, lunch], screenTimeService: h.screenTime,
                hasEditAccess: { h.blocked.isEmpty }, edit: { $0.name = "Changed" }
            )
        }

        #expect(h.blocked == h.apps(2))
        #expect(lunch.name == oldName)
        #expect(!lunch.isEnabled)
        #expect(!work.isEnabled)
    }

    private func persist(_ schedule: BlockSchedule) throws {
        container.mainContext.insert(schedule)
        try container.mainContext.save()
    }

    private func relaunchSnapshot(copyPublishedRule: Bool = false, folder: String = "relaunch") -> BlockingHarness {
        let snapshot = directory.appending(path: folder)
        let pending = PendingEdits(container: container, directory: snapshot)
        let next = BlockingHarness(mainApps: [], pendingEdits: pending)
        next.main.selection = h.main.selection
        next.store.schedules = h.store.schedules
        next.store.manualBlockState = h.store.manualBlockState
        next.store.timedUnblocks = h.store.timedUnblocks
        next.activity.monitoredActivityNames = h.activity.monitoredActivityNames
        let source = directory.appending(path: "active")
        let copyPendingEdits = { [weak h] in
            let files = FileManager.default
            guard files.fileExists(atPath: source.path), !files.fileExists(atPath: snapshot.path) else { return }
            do {
                try files.copyItem(at: source, to: snapshot)
                if copyPublishedRule, let h { next.store.schedules = h.store.schedules }
            } catch {
                Issue.record(error)
            }
        }
        h.store.didSaveSchedules = copyPendingEdits
        if !copyPublishedRule { h.store.didSaveManualBlockState = { _ in copyPendingEdits() } }
        return next
    }

    private func failRefresh(_ next: BlockingHarness) throws {
        next.store.lockURL = nil
        defer { next.store.lockURL = FakeSharedStore.testLockURL }
        try #require(!refresh(next))
    }

    private func refresh(_ next: BlockingHarness) -> Bool {
        next.scheduleService.refreshBlocks(in: container.mainContext, screenTime: next.screenTime, timers: next.timedUnblock)
    }

    private func reopen(_ next: BlockingHarness, at now: Date) throws {
        next.passTime(to: now)
        try #require(refresh(next))
    }
}
