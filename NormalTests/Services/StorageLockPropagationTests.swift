import DeviceActivity
import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct StorageLockPropagationTests {
    private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func makeMissingLockURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")
    }

    private func canAcquireNonBlockingLock(at url: URL) -> Bool {
        let fd = open(url.path(percentEncoded: false), O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        flock(fd, LOCK_UN)
        return true
    }

    private func makeStack(
        now: @escaping () -> Date,
        lockURL: URL = FakeSharedStore.testLockURL
    ) throws -> (
        suiteName: String,
        defaults: UserDefaults,
        store: FakeSharedStore,
        activity: FakeDeviceActivityCenter,
        shields: InMemoryShieldStore,
        screenTime: ScreenTimeService,
        timedUnblock: TimedUnblockService
    ) {
        let suiteName = "lock-prop-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let store = FakeSharedStore()
        store.lockURL = lockURL
        let activity = FakeDeviceActivityCenter()
        let shields = InMemoryShieldStore(startBlocked: false)
        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: now
        )
        let timedUnblock = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: now,
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )
        return (suiteName, defaults, store, activity, shields, screenTime, timedUnblock)
    }

    @Test func unavailableStorageCannotConfirmAKeyEditEvenWithVisibleBlocks() throws {
        let h = BlockingHarness()
        let key = Key(name: "Home", type: .qr, rawValue: "HOME")
        let container = try InMemoryModelContainer.make(storing: key)
        h.blockAll()
        try #require(!h.blocked.isEmpty)
        h.store.lockURL = makeMissingLockURL()
        let edits = ModelEdits(context: container.mainContext, screenTime: h.screenTime, timers: h.timedUnblock) {
            EditProtectionPolicy.state(mode: .unblockAll, session: .blocked, keys: [key], activeShieldCount: h.screenTime.activeShieldCount())
        }

        #expect(edits.rename(key, to: "Office") == .unavailable)
        #expect(key.name == "Home")
    }

    @Test func blockActionsNeverHoldFileLockDuringDeviceActivityStopCalls() throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "ba-nolock-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        var now = base
        let s = try makeStack(now: { now }, lockURL: lockURL)
        defer { s.defaults.removePersistentDomain(forName: s.suiteName) }

        var stopLockStates: [Bool] = []
        s.activity.didStop = { _ in stopLockStates.append(self.canAcquireNonBlockingLock(at: lockURL)) }

        let selection = TokenFixtures.selection(apps: [1])
        let group = AppGroup(name: "Social", selection: selection)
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
        let scheduleService = ScheduleService(activityCenter: s.activity, sharedStore: s.store, clock: { now })
        let usageLimitService = UsageLimitService(
            activityCenter: s.activity,
            sharedStore: s.store,
            ledger: InMemoryUsageLimitLedger(),
            limitShield: InMemoryDailyLimitShield()
        )

        try s.timedUnblock.startGroup(
            duration: .fifteenMinutes,
            groupId: group.id,
            selection: selection,
            screenTimeService: s.screenTime
        )
        stopLockStates.removeAll()
        s.activity.stopCalls.removeAll()
        try BlockActions.blockGroup(
            group,
            in: SelectionConstraint(selection: selection, customDomains: [], customDomainsEnabled: false),
            screenTimeService: s.screenTime,
            timedUnblockService: s.timedUnblock
        )
        #expect(
            s.activity.stopCalls.flatMap { $0 }.map(\.rawValue)
                .contains(SharedConstants.groupTimedUnblockActivityName(for: group.id))
        )
        #expect(!stopLockStates.isEmpty)
        #expect(stopLockStates.allSatisfy { $0 })

        now = base.addingTimeInterval(60)
        try s.timedUnblock.startMain(
            duration: .fifteenMinutes,
            selection: selection,
            screenTimeService: s.screenTime
        )
        stopLockStates.removeAll()
        s.activity.stopCalls.removeAll()
        #expect(
            BlockActions.blockAll(
                mainSelection: SelectedApps(selection: selection),
                settings: Settings(),
                screenTimeService: s.screenTime,
                timedUnblockService: s.timedUnblock
            )
        )
        #expect(
            s.activity.stopCalls.flatMap { $0 }.map(\.rawValue)
                .contains(SharedConstants.mainTimedUnblockActivityName)
        )

        now = base.addingTimeInterval(120)
        try s.timedUnblock.startMain(
            duration: .fifteenMinutes,
            selection: selection,
            screenTimeService: s.screenTime
        )
        s.activity.stopCalls.removeAll()
        #expect(
            BlockActions.emergencyUnblock(
                schedules: [schedule],
                screenTimeService: s.screenTime,
                timedUnblockService: s.timedUnblock,
                scheduleService: scheduleService,
                usageLimitService: usageLimitService,
                recordUse: {}
            )
        )
        #expect(
            s.activity.stopCalls.flatMap { $0 }.map(\.rawValue)
                .contains(SharedConstants.mainTimedUnblockActivityName)
        )

        now = base.addingTimeInterval(180)
        try s.timedUnblock.startMain(
            duration: .fifteenMinutes,
            selection: selection,
            screenTimeService: s.screenTime
        )
        s.activity.stopCalls.removeAll()
        try BlockActions.unblockOrphanedShields(
            proof: KeyProof(keyGroupID: nil),
            settings: Settings(),
            screenTimeService: s.screenTime,
            timedUnblockService: s.timedUnblock
        )
        #expect(
            s.activity.stopCalls.flatMap { $0 }.map(\.rawValue)
                .contains(SharedConstants.mainTimedUnblockActivityName)
        )

        #expect(!stopLockStates.isEmpty)
        #expect(stopLockStates.allSatisfy { $0 })
    }

    @Test func removeAllRestrictionsFailsClosedWhenLockCannotOpen() throws {
        let s = try makeStack(now: { self.base })
        defer { s.defaults.removePersistentDomain(forName: s.suiteName) }
        let selection = TokenFixtures.selection(apps: [1])

        #expect(s.screenTime.blockAll(selection: selection, customDomains: [], blockAllPreventsAppDelete: true))
        #expect(s.screenTime.blockAdultContent())

        s.store.lockURL = makeMissingLockURL()
        #expect(!s.screenTime.removeAllRestrictions())
        #expect(s.shields.currentShields().applications == selection.applicationTokens)
        #expect(s.shields.currentShields().blocksAdultContent)
        #expect(s.store.adultContentEnabled)
        #expect(s.store.manualBlockState != nil)
    }

    @Test func emergencyUnblockFailsClosedWithoutSpendingUseWhenLockCannotOpen() throws {
        let s = try makeStack(now: { self.base })
        defer { s.defaults.removePersistentDomain(forName: s.suiteName) }
        let selection = TokenFixtures.selection(apps: [1])
        #expect(s.screenTime.blockAll(selection: selection, customDomains: [], blockAllPreventsAppDelete: true))

        let activeTimer = try TimedUnblockDTO(
            id: TimedUnblockService.mainID,
            selectionData: selection.toData(),
            endDate: base.addingTimeInterval(900),
            activityName: SharedConstants.mainTimedUnblockActivityName,
            isGroupUnblock: false,
            startDate: base
        )
        s.store.timedUnblocks = [activeTimer]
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
        let scheduleService = ScheduleService(activityCenter: s.activity, sharedStore: s.store, clock: { self.base })
        let usageLimitService = UsageLimitService(
            activityCenter: s.activity,
            sharedStore: s.store,
            ledger: InMemoryUsageLimitLedger(),
            limitShield: InMemoryDailyLimitShield()
        )

        s.store.lockURL = makeMissingLockURL()
        var recordedUse = false
        #expect(
            !BlockActions.emergencyUnblock(
                schedules: [schedule],
                screenTimeService: s.screenTime,
                timedUnblockService: s.timedUnblock,
                scheduleService: scheduleService,
                usageLimitService: usageLimitService,
                recordUse: { recordedUse = true }
            )
        )
        #expect(!recordedUse)
        #expect(schedule.isEnabled)
        #expect(s.store.timedUnblocks == [activeTimer])
        #expect(s.shields.currentShields().applications == selection.applicationTokens)

        s.store.lockURL = FakeSharedStore.testLockURL
        #expect(
            BlockActions.emergencyUnblock(
                schedules: [schedule],
                screenTimeService: s.screenTime,
                timedUnblockService: s.timedUnblock,
                scheduleService: scheduleService,
                usageLimitService: usageLimitService,
                recordUse: { recordedUse = true }
            )
        )
        #expect(recordedUse)
        #expect(!schedule.isEnabled)
        #expect(s.store.timedUnblocks.isEmpty)
        #expect(s.shields.currentShields().applications.isEmpty)
    }

    @Test func permanentUnblockThrowsWhenReconciliationCannotRun() throws {
        let s = try makeStack(now: { self.base }, lockURL: makeMissingLockURL())
        defer { s.defaults.removePersistentDomain(forName: s.suiteName) }
        let main = SelectedApps(selection: TokenFixtures.selection(apps: [1]))
        let mainGrant = try #require(UnblockGrant(.all(main), proof: KeyProof(keyGroupID: nil)))

        #expect(throws: BlockActionError.reconciliationFailed) {
            try BlockActions.unblock(
                mainGrant,
                for: .permanent,
                settings: Settings(),
                screenTimeService: s.screenTime,
                timedUnblockService: s.timedUnblock
            )
        }
    }

    @Test func adultContentAndHideBlockedAppsLeaveFlagsUnchangedOnLockFailure() throws {
        let s = try makeStack(now: { self.base }, lockURL: makeMissingLockURL())
        defer { s.defaults.removePersistentDomain(forName: s.suiteName) }

        #expect(!s.screenTime.blockAdultContent())
        #expect(!s.store.isAdultContentEnabled())
        #expect(!s.screenTime.setHidingBlockedApps(true))
        #expect(!s.store.isHideBlockedAppsEnabled())

        s.store.lockURL = FakeSharedStore.testLockURL
        #expect(s.screenTime.blockAdultContent())
        #expect(s.store.isAdultContentEnabled())
        #expect(s.screenTime.setHidingBlockedApps(true))
        #expect(s.store.isHideBlockedAppsEnabled())
    }

    @Test func startFreshRetriesOnNextReconcileAfterLockFailure() throws {
        var now = base
        let s = try makeStack(now: { now })
        defer { s.defaults.removePersistentDomain(forName: s.suiteName) }
        let selection = TokenFixtures.selection(apps: [1])

        var staleManual = ManualBlockState()
        staleManual.blockAll(selection, customDomains: [], at: base.addingTimeInterval(-3600))
        staleManual.setAppDeletionBlocked(true, at: base.addingTimeInterval(-3600))
        s.store.saveManualBlockState(staleManual)

        s.store.lockURL = makeMissingLockURL()
        #expect(!s.screenTime.startFresh())
        #expect(s.store.loadManualBlockState() == staleManual)

        s.store.lockURL = FakeSharedStore.testLockURL
        now = base.addingTimeInterval(60)
        let relaunched = ScreenTimeService(
            defaults: s.defaults, shield: s.shields, sharedStore: s.store, activityCenter: s.activity, clock: { now }
        )
        #expect(relaunched.reconcile())
        #expect(s.shields.currentShields().applications.isEmpty)
        #expect(!s.shields.denyAppRemoval)
        #expect(s.store.loadManualBlockState()?.applications.blockedTokens.isEmpty == true)

        #expect(relaunched.blockAll(selection: selection, customDomains: [], blockAllPreventsAppDelete: true))
        #expect(relaunched.reconcile())
        #expect(s.shields.currentShields().applications == selection.applicationTokens)
        #expect(s.shields.denyAppRemoval)
    }

    @Test func unavailableStorageRejectsMainEditsAndExpiryDoesNotReopenThePicker() throws {
        var now = base
        let s = try makeStack(now: { now })
        defer { s.defaults.removePersistentDomain(forName: s.suiteName) }
        let originalSelection = TokenFixtures.selection(apps: [1])
        let updatedSelection = TokenFixtures.selection(apps: [1, 2])

        let main = SelectedApps(selection: originalSelection, customDomains: ["a.com"])
        let settings = Settings()
        settings.enableCustomDomains = true
        let editor = MainSelectionEditor(
            screenTime: s.screenTime, timers: s.timedUnblock, scheduleService: ScheduleService(activityCenter: s.activity, sharedStore: s.store),
            schedules: [], hasEditAccess: { true })
        #expect(s.screenTime.blockAll(selection: originalSelection, customDomains: [], blockAllPreventsAppDelete: false))
        now = base.addingTimeInterval(60)
        try s.timedUnblock.startMain(
            duration: .fifteenMinutes,
            selection: originalSelection,
            customDomains: ["a.com"],
            screenTimeService: s.screenTime
        )
        let originalManual = s.store.loadManualBlockState()
        let originalMainDTO = try #require(s.store.timedUnblocks.first { $0.id == TimedUnblockService.mainID })

        s.store.lockURL = makeMissingLockURL()
        #expect(!editor.save(main, selection: updatedSelection, domains: ["b.com"], settings: settings))
        #expect(main.selection == originalSelection)
        #expect(main.customDomains == ["a.com"])
        #expect(s.store.loadManualBlockState() == originalManual)
        #expect(s.store.timedUnblocks.first { $0.id == TimedUnblockService.mainID } == originalMainDTO)

        s.store.lockURL = FakeSharedStore.testLockURL
        now = originalMainDTO.endDate.addingTimeInterval(1)
        #expect(!editor.canOpenPicker())
        #expect(s.screenTime.activeShieldCount() > 0)
    }

    @Test func updateGroupSelectionFailsClosedWhenLockUnavailableAndSucceedsOnceExpired() throws {
        var now = base
        let s = try makeStack(now: { now })
        defer { s.defaults.removePersistentDomain(forName: s.suiteName) }
        let originalSelection = TokenFixtures.selection(apps: [1])
        let updatedSelection = TokenFixtures.selection(apps: [1, 2])
        let groupID = UUID()

        #expect(
            s.timedUnblock.updateGroupSelection(
                groupId: groupID,
                selection: updatedSelection,
                screenTimeService: s.screenTime, hasEditAccess: { true }
            )
        )
        try s.timedUnblock.startGroup(
            duration: .fifteenMinutes,
            groupId: groupID,
            selection: originalSelection,
            customDomains: ["a.com"],
            screenTimeService: s.screenTime
        )
        let originalGroupDTO = try #require(s.store.timedUnblocks.first { $0.id == groupID.uuidString })

        s.store.lockURL = makeMissingLockURL()
        #expect(
            !s.timedUnblock.updateGroupSelection(
                groupId: groupID,
                selection: updatedSelection,
                customDomains: ["b.com"],
                screenTimeService: s.screenTime, hasEditAccess: { true }
            )
        )
        #expect(s.store.timedUnblocks.first { $0.id == groupID.uuidString } == originalGroupDTO)

        s.store.lockURL = FakeSharedStore.testLockURL
        now = originalGroupDTO.endDate.addingTimeInterval(1)
        #expect(
            s.timedUnblock.updateGroupSelection(
                groupId: groupID,
                selection: updatedSelection,
                customDomains: ["b.com"],
                screenTimeService: s.screenTime, hasEditAccess: { true }
            )
        )
    }

    @Test func blockAllFailsClosedWhenLockUnavailableAndClearsStoredTimersOnceAvailable() throws {
        let s = try makeStack(now: { self.base })
        defer { s.defaults.removePersistentDomain(forName: s.suiteName) }
        let selection = TokenFixtures.selection(apps: [1])
        let groupID = UUID()
        s.store.timedUnblocks = try [
            TimedUnblockDTO(
                id: TimedUnblockService.mainID,
                selectionData: selection.toData(),
                endDate: base.addingTimeInterval(900),
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                startDate: base
            ),
            TimedUnblockDTO(
                id: groupID.uuidString,
                selectionData: TokenFixtures.selection(apps: [2]).toData(),
                endDate: base.addingTimeInterval(900),
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
                isGroupUnblock: true,
                startDate: base
            ),
        ]

        s.store.lockURL = makeMissingLockURL()
        #expect(
            !BlockActions.blockAll(
                mainSelection: SelectedApps(selection: selection),
                settings: Settings(),
                screenTimeService: s.screenTime,
                timedUnblockService: s.timedUnblock
            )
        )
        #expect(s.store.timedUnblocks.count == 2)

        s.store.lockURL = FakeSharedStore.testLockURL
        #expect(
            BlockActions.blockAll(
                mainSelection: SelectedApps(selection: selection),
                settings: Settings(),
                screenTimeService: s.screenTime,
                timedUnblockService: s.timedUnblock
            )
        )
        #expect(s.store.timedUnblocks.isEmpty)
        #expect(s.shields.currentShields().applications == selection.applicationTokens)
    }
}
