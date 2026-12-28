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

    @Test func aNewGroupCannotBeSavedAsABlockStartsDuringAnEditSession() throws {
        let container = try InMemoryModelContainer.make()
        let context = container.mainContext
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = EditSessionService(defaults: defaults, notificationCenter: NotificationCenter())
        session.unblock(for: .permanent, grant: try #require(EditUnblockGrant(proof: KeyProof(keyGroupID: nil))))
        let keys = [Key(name: "Desk", type: .qr, rawValue: "GLOBAL")]
        let h = BlockingHarness(mainApps: [1])
        try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        h.passTime(to: h.at(9))

        let saved = BlockActions.saveGroupSelection(
            SelectionConstraint(main: h.main, customDomainsEnabled: true),
            for: h.group([1]), insertingInto: context,
            timedUnblockService: h.timedUnblock, screenTimeService: h.screenTime,
            hasEditAccess: {
                !session.access(mode: .requireKey, keys: keys, activeShieldCount: h.screenTime.activeShieldCount()).isBlocked
            }
        )
        try context.save()

        #expect(!saved)
        #expect(try context.fetchCount(FetchDescriptor<AppGroup>()) == 0)
        #expect(h.blocked == h.apps(1))
    }

    @Test func editingAGroupAtTheStartOfABlockCannotAddTheBlockedApp() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let group = h.group([1])
        try h.addSchedule([2], from: (9, 0), minutes: 60, block: true)
        h.passTime(to: h.at(9))

        let saved = BlockActions.saveGroupSelection(
            h.mainConstraint,
            for: group,
            timedUnblockService: h.timedUnblock,
            screenTimeService: h.screenTime,
            hasEditAccess: { h.screenTime.activeShieldCount() == 0 }
        )

        #expect(!saved)
        #expect(group.selection.applicationTokens == h.apps(1))
        #expect(h.blocked == h.apps(2))
    }

    @Test func deletingAGroupAsItsBreakExpiresKeepsItsKey() throws {
        let container = try InMemoryModelContainer.make()
        let context = container.mainContext
        let h = BlockingHarness(mainApps: [1])
        let group = h.group([1])
        let key = Key(name: "Social", type: .qr, rawValue: "G", groupID: group.id)
        context.insert(group)
        context.insert(key)
        try context.save()
        h.blockAll()
        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(10, 30))

        let deleted = BlockActions.deleteGroup(
            group,
            keys: [key],
            from: context,
            timedUnblockService: h.timedUnblock,
            screenTimeService: h.screenTime,
            hasEditAccess: { h.screenTime.activeShieldCount() == 0 }
        )
        try context.save()

        #expect(!deleted)
        #expect(h.blocked == h.apps(1))
        #expect(try context.fetchCount(FetchDescriptor<AppGroup>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<Key>()) == 1)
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
                screenTimeService: h.screenTime, hasEditAccess: { true }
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
                screenTimeService: h.screenTime, hasEditAccess: { true }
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
                screenTimeService: h.screenTime, hasEditAccess: { true }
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
                screenTimeService: h.screenTime, hasEditAccess: { true }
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
                screenTimeService: h.screenTime, hasEditAccess: { true }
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
                screenTimeService: h.screenTime, hasEditAccess: { true }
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
                screenTimeService: h.screenTime, hasEditAccess: { true }
            )
        )
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(try context.fetch(FetchDescriptor<AppGroup>()).count == 1)
    }

    @Test(arguments: [true, false])
    func permanentUnblockCancelsOnlyTimersInScope(unblockAll: Bool) throws {
        let lockURL = FileManager.default.temporaryDirectory.appending(path: "permanent-\(UUID().uuidString).lock")
        defer { try? FileManager.default.removeItem(at: lockURL) }
        let h = BlockingHarness(mainApps: [1, 2, 3])
        h.store.lockURL = lockURL
        let group = h.group([1])
        let other = h.group([3])
        try h.addSchedule([1], from: (10, 10), minutes: 60, block: true)
        h.blockAll()

        h.passTime(to: h.at(10))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        try h.unblockGroupTimed(other, .thirtyMinutes)

        let groupMonitor = SharedConstants.groupTimedUnblockActivityName(for: group.id)
        let otherMonitor = SharedConstants.groupTimedUnblockActivityName(for: other.id)
        try #require(h.activity.monitoredActivityNames.contains(groupMonitor))
        h.activity.didStop = { _ in #expect(self.canAcquireNonBlockingLock(at: lockURL)) }

        h.passTime(to: h.at(10, 5))
        let target: UnblockTarget = unblockAll ? .all(h.main) : .group(group)
        let grant = try #require(UnblockGrant(target, proof: KeyProof(keyGroupID: target.group?.id)))
        try BlockActions.unblock(
            grant,
            for: .permanent,
            settings: h.settings,
            screenTimeService: h.screenTime,
            timedUnblockService: h.timedUnblock
        )

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: other.id) == !unblockAll)
        #expect(h.store.timedUnblocks.map(\.id) == (unblockAll ? [] : [other.id.uuidString]))
        #expect(!h.activity.monitoredActivityNames.contains(groupMonitor))
        #expect(h.activity.monitoredActivityNames.contains(otherMonitor) == !unblockAll)

        h.wake(at: h.at(10, 15))
        #expect(h.blocked == (unblockAll ? h.apps(1) : h.apps(1, 2)))
        h.wake(at: h.at(10, 30))
        #expect(h.blocked == (unblockAll ? h.apps(1) : h.apps(1, 2, 3)))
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

        #expect(timed.cancelGroup(groupId: groupID, screenTimeService: screenTime, hasEditAccess: { screenTime.activeShieldCount() == 0 }))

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
                screenTimeService: h.screenTime,
                hasEditAccess: { h.screenTime.activeShieldCount() == 0 }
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
                screenTimeService: screenTime, hasEditAccess: { screenTime.activeShieldCount() == 0 }
            )
        )

        #expect(timed.isGroupUnblockActive(groupId: groupID))
        #expect(shields.currentShields().applications == TokenFixtures.selection(apps: [2]).applicationTokens)
    }
}
