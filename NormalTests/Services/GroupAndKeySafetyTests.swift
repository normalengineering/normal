import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct GroupAndKeySafetyTests {
    @Test func editingGroupDuringTimedUnblockNeverExpandsUnblockToAddedBlockedApps() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        let group = h.group([1, 2])
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked == h.apps(3))

        h.passTime(to: h.at(10, 5))
        h.timedUnblock.updateGroupSelection(
            groupId: group.id,
            selection: TokenFixtures.selection(apps: [1, 3]),
            screenTimeService: h.screenTime
        )

        #expect(h.blocked == h.apps(2, 3))
    }

    @Test func deletingGroupDuringTimedUnblockCancelsItsTimerAndReconciles() throws {
        let container = try InMemoryModelContainer.make()
        let context = container.mainContext
        let h = BlockingHarness(mainApps: [1, 2])
        let group = h.group([1])
        let groupKey = Key(name: "Social", type: .qr, rawValue: "G", groupID: group.id)
        context.insert(group)
        context.insert(groupKey)
        try context.save()

        h.blockAll()
        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked == h.apps(2))
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))

        h.passTime(to: h.at(10, 5))
        BlockActions.deleteGroup(
            group,
            keys: [groupKey],
            from: context,
            timedUnblockService: h.timedUnblock,
            screenTimeService: h.screenTime
        )
        try context.save()

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.store.timedUnblocks.isEmpty)
        #expect(h.blocked == h.apps(1, 2))
        #expect(try context.fetch(FetchDescriptor<AppGroup>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<Key>()).isEmpty)
    }

    @Test func permanentUnblockAllCancelsActiveGroupTimedUnblocksSoLaterSchedulesRun() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let group = h.group([1])
        try h.addSchedule([1], from: (10, 10), minutes: 60, block: true)
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))

        h.passTime(to: h.at(10, 5))
        let grant = try #require(UnblockGrant(.all(h.main), proof: KeyProof(keyGroupID: nil)))
        try BlockActions.unblock(
            grant,
            for: .permanent,
            settings: h.settings,
            screenTimeService: h.screenTime,
            timedUnblockService: h.timedUnblock
        )

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.store.timedUnblocks.isEmpty)

        h.wake(at: h.at(10, 15))
        #expect(h.blocked == h.apps(1))
    }

    @Test func editingGroupToDisjointAppsCancelsItsTimedUnblock() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        let group = h.group([1])
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked == h.apps(2, 3))

        h.passTime(to: h.at(10, 5))
        h.timedUnblock.updateGroupSelection(
            groupId: group.id,
            selection: TokenFixtures.selection(apps: [2]),
            screenTimeService: h.screenTime
        )

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.store.timedUnblocks.isEmpty)
        #expect(h.blocked == h.apps(1, 2, 3))
    }

    @Test func unblockingOrphanedShieldsRequiresGlobalProofAndClearsAllState() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"])
        h.settings.enableCustomDomains = true
        h.settings.blockAllPreventsAppDelete = true
        h.store.customDomainsEnabled = true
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
    }

    @Test func permanentGroupUnblockCancelsActiveGroupTimedUnblock() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let group = h.group([1])
        try h.addSchedule([1], from: (10, 10), minutes: 60, block: true)
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))

        h.passTime(to: h.at(10, 5))
        let grant = try #require(UnblockGrant(.group(group), proof: KeyProof(keyGroupID: group.id)))
        try BlockActions.unblock(
            grant,
            for: .permanent,
            settings: h.settings,
            screenTimeService: h.screenTime,
            timedUnblockService: h.timedUnblock
        )

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.store.timedUnblocks.isEmpty)

        h.wake(at: h.at(10, 15))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func updateGroupSelectionFailsClosedWhenStoredDTOIsMissingOrCorrupt() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["reddit.com"])
        h.settings.enableCustomDomains = true
        h.store.customDomainsEnabled = true
        let group = h.group([1, 2], domains: ["reddit.com"])
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)

        let existing = try #require(h.store.timedUnblocks.first)
        h.store.timedUnblocks = [
            TimedUnblockDTO(
                id: existing.id,
                selectionData: Data([0xFF]),
                endDate: existing.endDate,
                activityName: existing.activityName,
                isGroupUnblock: existing.isGroupUnblock,
                customDomains: existing.customDomains,
                startDate: existing.startDate
            )
        ]

        h.timedUnblock.updateGroupSelection(
            groupId: group.id,
            selection: TokenFixtures.selection(apps: [1, 2]),
            customDomains: ["reddit.com"],
            screenTimeService: h.screenTime
        )
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["reddit.com"])

        h.passTime(to: h.at(10, 5))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.store.timedUnblocks.removeAll()

        h.timedUnblock.updateGroupSelection(
            groupId: group.id,
            selection: TokenFixtures.selection(apps: [1, 2]),
            customDomains: ["reddit.com"],
            screenTimeService: h.screenTime
        )
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func cancelGroupPreservesLegacyMigrationAndPermanentUnblockFailureKeepsTimer() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let store = FakeSharedStore()
        let shields = InMemoryShieldStore()
        let activity = FakeDeviceActivityCenter()
        let screenTime = ScreenTimeService(
            defaults: UserDefaults(suiteName: "legacy-cancel-\(UUID().uuidString)") ?? .standard,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base }
        )
        let groupID = UUID()
        let groupTimer = try TimedUnblockDTO(
            id: groupID.uuidString,
            selectionData: TokenFixtures.selection(apps: [1]).toData(),
            endDate: base.addingTimeInterval(900),
            activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
            isGroupUnblock: true,
            startDate: base.addingTimeInterval(-60)
        )
        store.timedUnblocks = [groupTimer]
        let timed = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { base },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )
        #expect(timed.isGroupUnblockActive(groupId: groupID))

        timed.cancelGroup(groupId: groupID, screenTimeService: screenTime)

        #expect(!timed.isGroupUnblockActive(groupId: groupID))
        #expect(store.timedUnblocks.isEmpty)
        #expect(shields.currentShields().applications == TokenFixtures.selection(apps: [1]).applicationTokens)

        let fakeScreenTime = FakeScreenTimeService()
        let fakeStore = FakeSharedStore()
        let fakeActivity = FakeDeviceActivityCenter()
        let fakeTimed = TimedUnblockService(
            activityCenter: fakeActivity,
            sharedStore: fakeStore,
            clock: { base },
            onExpiration: { fakeScreenTime.reconcile() }
        )
        try fakeTimed.startMain(
            duration: .fifteenMinutes,
            selection: TokenFixtures.selection(apps: [1]),
            screenTimeService: fakeScreenTime
        )
        fakeScreenTime.reconcileResult = false
        let settings = Settings()
        let grant = try #require(
            UnblockGrant(
                .all(SelectedApps(selection: TokenFixtures.selection(apps: [1]))),
                proof: KeyProof(keyGroupID: nil)
            )
        )
        #expect(throws: TimedUnblockStorageError.unavailable) {
            try BlockActions.unblock(
                grant,
                for: .permanent,
                settings: settings,
                screenTimeService: fakeScreenTime,
                timedUnblockService: fakeTimed
            )
        }
        #expect(fakeTimed.isMainUnblockActive)
        #expect(fakeStore.timedUnblocks.count == 1)

        fakeScreenTime.reconcileResult = true
        try BlockActions.unblock(
            grant,
            for: .permanent,
            settings: settings,
            screenTimeService: fakeScreenTime,
            timedUnblockService: fakeTimed
        )
        #expect(!fakeTimed.isMainUnblockActive)
        #expect(fakeStore.timedUnblocks.isEmpty)
    }
}
