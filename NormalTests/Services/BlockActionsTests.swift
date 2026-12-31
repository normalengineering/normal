import DeviceActivity
import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct BlockActionsTests {
    private let screenTime = FakeScreenTimeService()
    private let activity = FakeDeviceActivityCenter()
    private let store = FakeSharedStore()

    private func grant(_ target: UnblockTarget) throws -> UnblockGrant {
        try #require(UnblockGrant(target, proof: KeyProof(keyGroupID: nil)))
    }

    private func makeTimedUnblock() -> TimedUnblockService {
        TimedUnblockService(activityCenter: activity, sharedStore: store, onExpirationAt: { _ in true })
    }

    private func makeSchedule() -> ScheduleService {
        ScheduleService(activityCenter: activity, sharedStore: store)
    }

    private func makeSettings(customDomains: Bool = false, preventsAppDelete: Bool = true) -> Settings {
        let settings = Settings()
        settings.enableCustomDomains = customDomains
        settings.blockAllPreventsAppDelete = preventsAppDelete
        return settings
    }

    // MARK: - blockAll

    @Test func blockAllAppliesShieldWithGatedDomains() {
        let main = SelectedApps(selection: FamilyActivitySelection(), customDomains: ["example.com"])

        _ = BlockActions.blockAll(
            mainSelection: main,
            settings: makeSettings(customDomains: false, preventsAppDelete: false),
            screenTimeService: screenTime,
            timedUnblockService: makeTimedUnblock()
        )

        #expect(screenTime.blockAllCalled)
        #expect(screenTime.blockAllCustomDomains == [])
        #expect(screenTime.blockAllPreventsAppDelete == false)
    }

    @Test func blockAllIncludesDomainsAndPreventsDeleteWhenEnabled() {
        let main = SelectedApps(selection: FamilyActivitySelection(), customDomains: ["example.com"])

        _ = BlockActions.blockAll(
            mainSelection: main,
            settings: makeSettings(customDomains: true, preventsAppDelete: true),
            screenTimeService: screenTime,
            timedUnblockService: makeTimedUnblock()
        )

        #expect(screenTime.blockAllCustomDomains == ["example.com"])
        #expect(screenTime.blockAllPreventsAppDelete == true)
    }

    @Test func blockAllEndsTimedUnblocks() throws {
        let timedUnblock = makeTimedUnblock()
        let groupID = UUID()
        try timedUnblock.startGroup(
            duration: .fifteenMinutes,
            groupId: groupID,
            selection: FamilyActivitySelection(),
            screenTimeService: screenTime
        )
        _ = BlockActions.blockAll(
            mainSelection: SelectedApps(selection: FamilyActivitySelection()),
            settings: makeSettings(),
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock
        )

        #expect(timedUnblock.activeUnblocks.isEmpty)
        #expect(store.timedUnblocks.isEmpty)
    }

    // MARK: - blockGroup

    @Test func blockGroupAddsToShieldsWhenNoTimedUnblock() throws {
        let group = AppGroup(name: "Social", selection: FamilyActivitySelection(), customDomains: ["x.com"])

        try BlockActions.blockGroup(
            group,
            in: SelectionConstraint(selection: FamilyActivitySelection(), customDomains: ["x.com"], customDomainsEnabled: true),
            screenTimeService: screenTime,
            timedUnblockService: makeTimedUnblock()
        )

        #expect(screenTime.blockCalled)
        #expect(screenTime.blockCustomDomains == ["x.com"])
        #expect(activity.stopCalls.isEmpty)
    }

    @Test func blockGroupCancelsActiveTimedUnblock() throws {
        let timedUnblock = makeTimedUnblock()
        let group = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]))
        try timedUnblock.startGroup(
            duration: .fifteenMinutes,
            groupId: group.id,
            selection: group.selection,
            screenTimeService: screenTime
        )
        activity.stopCalls.removeAll()

        try BlockActions.blockGroup(
            group,
            in: SelectionConstraint(selection: group.selection, customDomains: [], customDomainsEnabled: false),
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock
        )

        #expect(!timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(screenTime.blockCalled)
        let stopped = activity.stopCalls.flatMap { $0 }.map(\.rawValue)
        #expect(stopped.contains(SharedConstants.groupTimedUnblockActivityName(for: group.id)))
    }

    @Test func timedUnblockStartsATimer() throws {
        let timedUnblock = makeTimedUnblock()
        let group = AppGroup(name: "Social", selection: FamilyActivitySelection())

        try BlockActions.unblock(
            grant(.group(group)),
            for: .timed(.oneHour),
            settings: makeSettings(),
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock
        )

        #expect(timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(!screenTime.unblockCalled)
    }

    @Test func permanentUnblockLiftsTheShieldWithoutATimer() throws {
        let timedUnblock = makeTimedUnblock()
        let group = AppGroup(name: "Social", selection: FamilyActivitySelection())

        try BlockActions.unblock(
            grant(.group(group)),
            for: .permanent,
            settings: makeSettings(),
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock
        )

        #expect(screenTime.unblockCalled)
        #expect(!timedUnblock.isGroupUnblockActive(groupId: group.id))
    }

    private func timedUnblockRecord(id: String, activityName: String, endingIn interval: TimeInterval) throws -> TimedUnblockDTO {
        try TimedUnblockDTO(
            id: id,
            selectionData: FamilyActivitySelection().toData(),
            endDate: .now.addingTimeInterval(interval),
            activityName: activityName,
            isGroupUnblock: id != TimedUnblockService.mainID
        )
    }

    private func emergencyUnblock(
        schedules: [BlockSchedule] = [],
        timedUnblock: TimedUnblockService? = nil,
        usageLimit: UsageLimitService? = nil
    ) {
        _ = BlockActions.emergencyUnblock(
            schedules: schedules,
            screenTimeService: screenTime,
            timedUnblockService: timedUnblock ?? makeTimedUnblock(),
            scheduleService: makeSchedule(),
            usageLimitService: usageLimit
                ?? UsageLimitService(
                    activityCenter: activity, sharedStore: store, ledger: InMemoryUsageLimitLedger(), limitShield: InMemoryDailyLimitShield()),
            recordUse: {}
        )
    }

    @Test func emergencyUnblockClearsEveryRestrictionOutright() {
        emergencyUnblock()

        #expect(screenTime.removeAllRestrictionsCalled)
        #expect(screenTime.disablePreventAppDeleteCalled)
    }

    @Test func emergencyUnblockDiscardsEveryTimedUnblockIncludingUnloadedOnes() throws {
        let groupID = UUID()
        let timedUnblock = makeTimedUnblock()
        store.timedUnblocks = try [
            timedUnblockRecord(id: TimedUnblockService.mainID, activityName: SharedConstants.mainTimedUnblockActivityName, endingIn: -60),
            timedUnblockRecord(
                id: groupID.uuidString,
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
                endingIn: 600
            ),
        ]

        emergencyUnblock(timedUnblock: timedUnblock)

        #expect(store.timedUnblocks.isEmpty)
        let stopped = Set(activity.stopCalls.flatMap { $0 }.map(\.rawValue))
        #expect(stopped.contains(SharedConstants.mainTimedUnblockActivityName))
        #expect(stopped.contains(SharedConstants.groupTimedUnblockActivityName(for: groupID)))

        let foreground = FakeScreenTimeService()
        timedUnblock.reconcile(screenTimeService: foreground)
        #expect(foreground.blockAllCalled == false)
        #expect(foreground.blockCalled == false)
    }

    @Test func emergencyUnblockDisablesSchedules() throws {
        let schedule = BlockSchedule(
            name: "Work",
            selection: FamilyActivitySelection(),
            startHour: 9, startMinute: 0,
            durationMinutes: 60,
            weekdays: [2, 3, 4, 5, 6],
            shouldBlock: true,
            isTimed: true,
            isEnabled: true
        )
        let container = try InMemoryModelContainer.make(storing: schedule)
        emergencyUnblock(schedules: [schedule])

        let reader = ModelContext(container)
        let saved = try #require(reader.fetch(FetchDescriptor<BlockSchedule>()).first)
        #expect(!saved.isEnabled)
        #expect(schedule.isEnabled == false)
        #expect(store.schedules.first?.isEnabled == false)
    }

    @Test func emergencyUnblockLiftsSpentMaxDailyLimits() {
        let shield = InMemoryDailyLimitShield()
        let usageLimit = UsageLimitService(
            activityCenter: activity,
            sharedStore: store,
            ledger: InMemoryUsageLimitLedger(),
            limitShield: shield
        )
        let limit = UsageLimit(selection: TokenFixtures.selection(apps: [1]), minutesPerDay: 5)
        usageLimit.registerAll([limit], config: UsageLimitConfig())
        store.recordUsageState(.reached, for: limit.id)
        usageLimit.registerAll([limit], config: UsageLimitConfig())
        #expect(shield.shieldedLimitIDs == [limit.id])

        let monitor = SharedConstants.usageLimitsActivityName
        #expect(activity.monitoredActivityNames.contains(monitor))
        emergencyUnblock(usageLimit: usageLimit)

        #expect(shield.shieldedLimitIDs.isEmpty)
        #expect(usageLimit.isDayOverridden())
        #expect(activity.monitoredActivityNames.contains(monitor))
    }

    // MARK: - unblockOrphanedShields

    @Test func unblockOrphanedShieldsRequiresGlobalProof() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"])
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()

        h.passTime(to: h.at(10))
        try BlockActions.unblockOrphanedShields(
            proof: KeyProof(keyGroupID: UUID()),
            settings: h.settings,
            screenTimeService: h.screenTime,
            timedUnblockService: h.timedUnblock
        )

        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["reddit.com"])
        #expect(h.appDeletionBlocked)
    }

    @Test func unblockOrphanedShieldsClearsShieldsTimersAndAppDeletion() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["reddit.com"])
        let group = h.group([1])
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .fifteenMinutes)
        #expect(h.blocked == h.apps(2))
        #expect(h.blockedDomains == ["reddit.com"])
        #expect(h.appDeletionBlocked)
        h.activity.stopCalls.removeAll()

        try BlockActions.unblockOrphanedShields(
            proof: KeyProof(keyGroupID: nil),
            settings: h.settings,
            screenTimeService: h.screenTime,
            timedUnblockService: h.timedUnblock
        )

        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)
        #expect(!h.appDeletionBlocked)
        #expect(h.store.timedUnblocks.isEmpty)
        #expect(
            h.activity.stopCalls.flatMap { $0 }.map(\.rawValue)
                .contains(SharedConstants.groupTimedUnblockActivityName(for: group.id))
        )
    }

    @Test func unblockOrphanedShieldsThrowsAndKeepsTimersWhenLockUnavailable() throws {
        let h = BlockingHarness(mainApps: [1])
        h.blockAll()
        h.passTime(to: h.at(10))
        try h.unblockAllTimed(.fifteenMinutes)

        h.store.lockURL = FileManager.default.temporaryDirectory
            .appending(path: "missing-\(UUID().uuidString)")
            .appending(path: "shields.lock")

        #expect(throws: BlockActionError.reconciliationFailed) {
            try BlockActions.unblockOrphanedShields(
                proof: KeyProof(keyGroupID: nil),
                settings: h.settings,
                screenTimeService: h.screenTime,
                timedUnblockService: h.timedUnblock
            )
        }
        #expect(h.timedUnblock.isMainUnblockActive)
        #expect(h.store.timedUnblocks.count == 1)
    }

    // MARK: - validate

    @Test func validatePassesWithGlobalKey() throws {
        try BlockActions.validate(
            isAuthorized: true,
            hasCompletedOnboarding: true,
            keys: [Key(name: "global", type: .qr, rawValue: "g")]
        )
    }

    @Test func validateRequiresCompletedSetupFirst() {
        #expect(throws: BlockIntentError.setupIncomplete) {
            try BlockActions.validate(isAuthorized: false, hasCompletedOnboarding: false, keys: [])
        }
    }

    @Test func validateRequiresScreenTimeAuthorization() {
        #expect(throws: BlockIntentError.screenTimeNotAuthorized) {
            try BlockActions.validate(
                isAuthorized: false,
                hasCompletedOnboarding: true,
                keys: [Key(name: "global", type: .qr, rawValue: "g")]
            )
        }
    }

    @Test func validateRejectsGroupOnlyKeys() {
        #expect(throws: BlockIntentError.noGlobalKey) {
            try BlockActions.validate(
                isAuthorized: true,
                hasCompletedOnboarding: true,
                keys: [Key(name: "group", type: .qr, rawValue: "a", groupID: UUID())]
            )
        }
    }

    @Test func validateRejectsUnsupportedGlobalKeyOnDevice() {
        #expect(throws: BlockIntentError.noGlobalKey) {
            try BlockActions.validate(
                isAuthorized: true,
                hasCompletedOnboarding: true,
                keys: [
                    Key(name: "global-nfc", type: .nfc, rawValue: "g"),
                    Key(name: "group-qr", type: .qr, rawValue: "a", groupID: UUID()),
                ],
                availableKeyTypes: [.qr]
            )
        }
    }
}
