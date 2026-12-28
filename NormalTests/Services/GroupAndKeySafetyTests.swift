import DeviceActivity
import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct GroupAndKeySafetyTests {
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

    @Test func editingGroupDuringTimedUnblockNeverExpandsUnblockToAddedBlockedApps() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        let group = h.group([1, 2])
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked == h.apps(3))

        h.passTime(to: h.at(10, 5))
        #expect(
            h.timedUnblock.updateGroupSelection(
                groupId: group.id,
                selection: TokenFixtures.selection(apps: [1, 3]),
                screenTimeService: h.screenTime
            )
        )

        #expect(h.blocked == h.apps(2, 3))
    }

    @Test func editingGroupToDisjointAppsCancelsTimerWithoutHoldingLockDuringStop() throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "disjoint-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let h = BlockingHarness(mainApps: [1, 2, 3])
        h.store.lockURL = lockURL
        let group = h.group([1])
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked == h.apps(2, 3))

        var stopLockStates: [Bool] = []
        h.activity.stopCalls.removeAll()
        h.activity.didStop = { _ in stopLockStates.append(self.canAcquireNonBlockingLock(at: lockURL)) }

        h.passTime(to: h.at(10, 5))
        #expect(
            h.timedUnblock.updateGroupSelection(
                groupId: group.id,
                selection: TokenFixtures.selection(apps: [2]),
                screenTimeService: h.screenTime
            )
        )

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.store.timedUnblocks.isEmpty)
        #expect(h.blocked == h.apps(1, 2, 3))
        #expect(!stopLockStates.isEmpty)
        #expect(stopLockStates.allSatisfy { $0 })
        #expect(
            h.activity.stopCalls.flatMap { $0 }.map(\.rawValue)
                .contains(SharedConstants.groupTimedUnblockActivityName(for: group.id))
        )
    }

    @Test func updateGroupSelectionCancelsWhenStoredDTOIsCorrupt() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["reddit.com"])
        let group = h.group([1, 2], domains: ["reddit.com"])
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)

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

        #expect(
            h.timedUnblock.updateGroupSelection(
                groupId: group.id,
                selection: TokenFixtures.selection(apps: [1, 2]),
                customDomains: ["reddit.com"],
                screenTimeService: h.screenTime
            )
        )
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func updateGroupSelectionReblocksReadableCustomDomainsOnCorruptLegacyDTOWithoutManualState() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["reddit.com"])
        let group = h.group([1], domains: ["reddit.com"])

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        let existing = try #require(h.store.timedUnblocks.first)
        h.store.manualBlockState = nil
        h.store.timedUnblocks = [
            TimedUnblockDTO(
                id: existing.id,
                selectionData: Data([0xFF]),
                endDate: existing.endDate,
                activityName: existing.activityName,
                isGroupUnblock: existing.isGroupUnblock,
                customDomains: ["reddit.com"],
                startDate: existing.startDate
            )
        ]

        #expect(
            h.timedUnblock.updateGroupSelection(
                groupId: group.id,
                selection: TokenFixtures.selection(apps: [1]),
                customDomains: ["reddit.com"],
                screenTimeService: h.screenTime
            )
        )
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.store.timedUnblocks.isEmpty)
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func updateGroupSelectionCancelsWhenStoredDTOIsMissing() throws {
        let h = BlockingHarness(mainApps: [1, 2], customDomains: ["reddit.com"])
        let group = h.group([1, 2], domains: ["reddit.com"])
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.store.timedUnblocks.removeAll()

        #expect(
            h.timedUnblock.updateGroupSelection(
                groupId: group.id,
                selection: TokenFixtures.selection(apps: [1, 2]),
                customDomains: ["reddit.com"],
                screenTimeService: h.screenTime
            )
        )
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.blocked == h.apps(1, 2))
        #expect(h.blockedDomains == ["reddit.com"])
    }

    @Test func deletingGroupDuringTimedUnblockCancelsItsTimerAndReconciles() throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "delete-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let container = try InMemoryModelContainer.make()
        let context = container.mainContext
        let h = BlockingHarness(mainApps: [1, 2])
        h.store.lockURL = lockURL
        let group = h.group([1])
        let groupKey = Key(name: "Social", type: .qr, rawValue: "G", groupID: group.id)
        context.insert(group)
        context.insert(groupKey)
        try context.save()

        h.blockAll()
        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        #expect(h.blocked == h.apps(2))

        var stopLockStates: [Bool] = []
        h.activity.stopCalls.removeAll()
        h.activity.didStop = { _ in stopLockStates.append(self.canAcquireNonBlockingLock(at: lockURL)) }

        h.passTime(to: h.at(10, 5))
        #expect(
            BlockActions.deleteGroup(
                group,
                keys: [groupKey],
                from: context,
                timedUnblockService: h.timedUnblock,
                screenTimeService: h.screenTime
            )
        )
        try context.save()

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.store.timedUnblocks.isEmpty)
        #expect(h.blocked == h.apps(1, 2))
        #expect(!stopLockStates.isEmpty)
        #expect(stopLockStates.allSatisfy { $0 })
        #expect(
            h.activity.stopCalls.flatMap { $0 }.map(\.rawValue)
                .contains(SharedConstants.groupTimedUnblockActivityName(for: group.id))
        )
        #expect(try context.fetch(FetchDescriptor<AppGroup>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<Key>()).isEmpty)
    }

    @Test func deletingGroupWithActiveTimerFailsClosedWhenLockUnavailable() throws {
        let container = try InMemoryModelContainer.make()
        let context = container.mainContext
        let h = BlockingHarness(mainApps: [1, 2])
        let group = h.group([1])
        context.insert(group)
        try context.save()

        h.blockAll()
        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.store.lockURL = makeMissingLockURL()

        #expect(
            !BlockActions.deleteGroup(
                group,
                keys: [],
                from: context,
                timedUnblockService: h.timedUnblock,
                screenTimeService: h.screenTime
            )
        )
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(try context.fetch(FetchDescriptor<AppGroup>()).count == 1)
    }

    @Test func permanentUnblockAllCancelsActiveGroupTimedUnblocksSoLaterSchedulesRun() throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "perm-all-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let h = BlockingHarness(mainApps: [1, 2])
        h.store.lockURL = lockURL
        let group = h.group([1])
        try h.addSchedule([1], from: (10, 10), minutes: 60, block: true)
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)

        var stopLockStates: [Bool] = []
        h.activity.stopCalls.removeAll()
        h.activity.didStop = { _ in stopLockStates.append(self.canAcquireNonBlockingLock(at: lockURL)) }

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
        #expect(!stopLockStates.isEmpty)
        #expect(stopLockStates.allSatisfy { $0 })
        #expect(
            h.activity.stopCalls.flatMap { $0 }.map(\.rawValue)
                .contains(SharedConstants.groupTimedUnblockActivityName(for: group.id))
        )

        h.wake(at: h.at(10, 15))
        #expect(h.blocked == h.apps(1))
    }

    @Test func permanentGroupUnblockCancelsActiveGroupTimedUnblock() throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "perm-grp-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let h = BlockingHarness(mainApps: [1, 2])
        h.store.lockURL = lockURL
        let group = h.group([1])
        try h.addSchedule([1], from: (10, 10), minutes: 60, block: true)
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)

        var stopLockStates: [Bool] = []
        h.activity.stopCalls.removeAll()
        h.activity.didStop = { _ in stopLockStates.append(self.canAcquireNonBlockingLock(at: lockURL)) }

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
        #expect(!stopLockStates.isEmpty)
        #expect(stopLockStates.allSatisfy { $0 })
        #expect(
            h.activity.stopCalls.flatMap { $0 }.map(\.rawValue)
                .contains(SharedConstants.groupTimedUnblockActivityName(for: group.id))
        )

        h.wake(at: h.at(10, 15))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func permanentUnblockFailureKeepsActiveTimer() throws {
        let h = BlockingHarness(mainApps: [1])
        h.blockAll()
        h.passTime(to: h.at(10))
        try h.unblockAllTimed(.fifteenMinutes)
        h.store.lockURL = makeMissingLockURL()

        let grant = try #require(UnblockGrant(.all(h.main), proof: KeyProof(keyGroupID: nil)))
        #expect(throws: BlockActionError.reconciliationFailed) {
            try BlockActions.unblock(
                grant,
                for: .permanent,
                settings: h.settings,
                screenTimeService: h.screenTime,
                timedUnblockService: h.timedUnblock
            )
        }
        #expect(h.timedUnblock.isMainUnblockActive)
        #expect(h.store.timedUnblocks.count == 1)
    }

    @Test func cancelGroupPreservesLegacyMigration() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let suiteName = "legacy-cancel-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = FakeSharedStore()
        let shields = InMemoryShieldStore(startBlocked: false)
        let activity = FakeDeviceActivityCenter()
        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base }
        )
        let groupID = UUID()
        store.timedUnblocks = try [
            TimedUnblockDTO(
                id: groupID.uuidString,
                selectionData: TokenFixtures.selection(apps: [1]).toData(),
                endDate: base.addingTimeInterval(900),
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
                isGroupUnblock: true,
                startDate: base.addingTimeInterval(-60)
            )
        ]
        let timed = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { base },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )
        #expect(timed.isGroupUnblockActive(groupId: groupID))

        #expect(timed.cancelGroup(groupId: groupID, screenTimeService: screenTime))

        #expect(!timed.isGroupUnblockActive(groupId: groupID))
        #expect(store.timedUnblocks.isEmpty)
        #expect(shields.currentShields().applications == TokenFixtures.selection(apps: [1]).applicationTokens)
    }

    @Test func narrowingAnOlderBreakKeepsTheOriginalStartAndWidgetItems() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let group = h.group([1, 2])
        let yesterday = h.at(10)
        let deadline = yesterday.addingTimeInterval(.hours(24))
        h.passTime(to: yesterday.addingTimeInterval(0.3))
        h.blockAll()
        h.store.timedUnblocks = [
            try TimedUnblockDTO(
                id: group.id.uuidString,
                selectionData: group.selection.toData(),
                endDate: deadline.addingTimeInterval(0.6),
                activityName: SharedConstants.groupTimedUnblockActivityName(for: group.id),
                isGroupUnblock: true
            )
        ]

        h.passTime(to: deadline.addingTimeInterval(-60))
        try #require(
            h.timedUnblock.updateGroupSelection(
                groupId: group.id,
                selection: TokenFixtures.selection(apps: [1]),
                screenTimeService: h.screenTime
            )
        )

        #expect(h.blocked == h.apps(2))
        #expect(h.store.loadWidgetBlockStatuses()[group.id.uuidString] == .partial)
        h.wake(at: deadline)
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func narrowingGroupTimerPreservesLegacyMigration() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let suiteName = "legacy-narrow-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = FakeSharedStore()
        let shields = InMemoryShieldStore(startBlocked: false)
        let activity = FakeDeviceActivityCenter()
        let screenTime = ScreenTimeService(
            defaults: defaults,
            shield: shields,
            sharedStore: store,
            activityCenter: activity,
            clock: { base }
        )
        let groupID = UUID()
        store.timedUnblocks = try [
            TimedUnblockDTO(
                id: groupID.uuidString,
                selectionData: TokenFixtures.selection(apps: [1, 2]).toData(),
                endDate: base.addingTimeInterval(900),
                activityName: SharedConstants.groupTimedUnblockActivityName(for: groupID),
                isGroupUnblock: true,
                startDate: base.addingTimeInterval(-60)
            )
        ]
        let timed = TimedUnblockService(
            activityCenter: activity,
            sharedStore: store,
            clock: { base },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )

        #expect(
            timed.updateGroupSelection(
                groupId: groupID,
                selection: TokenFixtures.selection(apps: [1]),
                screenTimeService: screenTime
            )
        )

        #expect(timed.isGroupUnblockActive(groupId: groupID))
        #expect(shields.currentShields().applications == TokenFixtures.selection(apps: [2]).applicationTokens)
    }
}
