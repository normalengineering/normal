import FamilyControls
import Foundation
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

    @Test func aDisabledPermanentUnblockKeepsItsEffectAfterRelaunch() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lunch = try h.addSchedule([1], from: (9, 0), minutes: 15, block: false, timed: false)
        try persist(lunch)
        h.blockGroup(h.group([1]))
        h.wake(at: h.at(10))
        try #require(h.blocked.isEmpty)
        let next = relaunchSnapshot()
        try h.toggle(lunch)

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
        next.store.lockURL = nil
        next.scheduleService.recoverPendingEdits(screenTimeService: next.screenTime)
        next.store.lockURL = FakeSharedStore.testLockURL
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

    @Test func recoveryCannotRestoreABreakAfterEmergencyUnblock() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = try groupOnBreak()
        let next = relaunchSnapshot()
        try h.editGroup(group, apps: [1])

        next.passTime(to: h.at(9, 8))
        next.emergencyUnblock()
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

    @Test(arguments: [false, true])
    func recoveryFreesTheMonitorWhenTheStoredTimerWasAlreadyRemoved(scheduleFirst: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (id, next) = try interruptedGroupDeletion()
        let name = SharedConstants.groupTimedUnblockActivityName(for: id)
        next.store.manualBlockState = h.store.manualBlockState
        next.store.timedUnblocks = h.store.timedUnblocks
        try #require(next.activity.monitoredActivityNames.contains(name))
        next.passTime(to: h.at(9, 10))

        if scheduleFirst {
            try #require(next.scheduleService.registerAll([], selection: next.mainConstraint, screenTimeService: next.screenTime))
        } else {
            next.blockGroup(next.group([1]))
        }
        #expect(!next.activity.monitoredActivityNames.contains(name))
    }

    @Test func recoveringAnExpiredGroupEditKeepsTheNewBreakAndItsMonitor() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = try groupOnBreak()
        let next = relaunchSnapshot()
        try h.editGroup(group, apps: [1])
        h.passTime(to: h.at(9, 9))
        h.blockGroup(group)
        h.passTime(to: h.at(9, 10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        try #require(h.blocked.isEmpty)
        next.store.manualBlockState = h.store.manualBlockState
        next.store.timedUnblocks = h.store.timedUnblocks

        next.passTime(to: h.at(9, 31))
        try #require(next.scheduleService.registerAll([], selection: next.mainConstraint, screenTimeService: next.screenTime))

        #expect(next.blocked.isEmpty)
        #expect(next.activity.monitoredActivityNames.contains(SharedConstants.groupTimedUnblockActivityName(for: group.id)))
        next.wake(at: h.at(9, 40))
        #expect(next.blocked == next.apps(1))
    }

    @Test(arguments: [false, true])
    func anInterruptedGroupDeletionCannotRestoreItsBlockAfterTheBreak(scheduleFirst: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (id, next) = try interruptedGroupDeletion()

        if scheduleFirst {
            next.passTime(to: h.at(9, 10))
            next.store.lockURL = nil
            next.timedUnblock.reconcile(screenTimeService: next.screenTime)
            next.store.lockURL = FakeSharedStore.testLockURL
            try #require(next.timedUnblock.isGroupUnblockActive(groupId: id))
            try #require(next.scheduleService.registerAll([], selection: next.mainConstraint, screenTimeService: next.screenTime))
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

    @Test func finishingAnInterruptedRemovalCancelsAnEmptyBreakAndReleasesAppDeletion() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        let next = relaunchSnapshot()
        try #require(h.updateMain(apps: []))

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

    enum Activation: CaseIterable {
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

    @Test(arguments: Activation.allCases)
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

    @Test(arguments: [Activation.permanent, .editedPermanent, .migratedTimed])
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

    @Test(arguments: [false, true])
    func replayingAVerifiedEditKeepsALaterGroupBlockAndOnlyStopsTheOldMonitor(replaced: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = h.group([2])
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 5))
        let next = relaunchSnapshot()
        try saveVerifiedReplacement()
        h.blockGroup(group)
        if replaced {
            h.passTime(to: h.at(9, 10))
            try h.unblockGroupTimed(group, .thirtyMinutes)
        }
        next.store.manualBlockState = h.store.manualBlockState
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
        next.passTime(to: h.at(8, 15))
        let later = try next.addSchedule([3], from: (9, 0), minutes: 45, block: true)
        try persist(later)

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

        #expect(next.blocked == next.apps(1))
        #expect(try ModelContext(container).fetch(FetchDescriptor<Settings>()).first?.editProtectionMode == .requireKey)
    }

    @Test func editingAnotherScheduleCannotRepublishAStaleBlock() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        let evening = try h.addSchedule([2], from: (18, 0), minutes: 60, block: true)
        try persist(work)
        h.main.selection = TokenFixtures.selection(apps: [2])
        try persist(evening)
        let next = relaunchSnapshot()
        next.store.lockURL = nil
        next.timedUnblock.reconcile(screenTimeService: next.screenTime)
        next.store.lockURL = FakeSharedStore.testLockURL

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

    private func relaunchSnapshot() -> BlockingHarness {
        let snapshot = directory.appending(path: "relaunch")
        let pending = PendingEdits(container: container, directory: snapshot)
        let next = BlockingHarness(mainApps: [], pendingEdits: pending)
        next.main.selection = h.main.selection
        next.store.schedules = h.store.schedules
        next.store.manualBlockState = h.store.manualBlockState
        next.store.timedUnblocks = h.store.timedUnblocks
        next.activity.monitoredActivityNames = h.activity.monitoredActivityNames
        let source = directory.appending(path: "active")
        let copyPendingEdits = {
            let files = FileManager.default
            guard files.fileExists(atPath: source.path), !files.fileExists(atPath: snapshot.path) else { return }
            do {
                try files.copyItem(at: source, to: snapshot)
            } catch {
                Issue.record(error)
            }
        }
        h.store.didSaveSchedules = copyPendingEdits
        h.store.didSaveManualBlockState = { _ in copyPendingEdits() }
        return next
    }

    private func reopen(_ next: BlockingHarness, at now: Date) throws {
        let reader = ModelContext(container)
        let selection = try SelectionConstraint(in: reader, customDomainsEnabled: false)
        let schedules = try reader.fetch(FetchDescriptor<BlockSchedule>())
        next.passTime(to: now)
        try #require(
            MainSelectionEditor.recoverPendingEdits(
                screenTime: next.screenTime, timers: next.timedUnblock, scheduleService: next.scheduleService
            ))
        next.timedUnblock.reconcile(screenTimeService: next.screenTime)
        try #require(next.scheduleService.registerAll(schedules, selection: selection, screenTimeService: next.screenTime))
    }
}
