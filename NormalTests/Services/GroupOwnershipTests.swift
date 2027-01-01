import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct GroupOwnershipTests {
    @Test(arguments: [false, true])
    func editedGroupBlocksOnlyItsNewSelectionAtTheOriginalDeadline(unblockAll: Bool) throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        let group = h.group([1, 2])
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        if unblockAll {
            try h.unblockAllTimed(.thirtyMinutes)
        } else {
            try h.unblockGroupTimed(group, .thirtyMinutes)
        }

        h.passTime(to: h.at(9, 10))
        try h.edit(group, apps: [1, 3])
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1, 3))
    }

    @Test(arguments: [false, true])
    func aPermanentReleaseCannotLeaveAnEmptyBreakToBlockAnotherApp(releaseFirst: Bool) throws {
        let h = BlockingHarness()
        let group = h.group([1])
        let other = h.group([2])
        func releaseOther() throws {
            h.blockGroup(other)
            let grant = try #require(UnblockGrant(.group(other), proof: KeyProof(keyGroupID: other.id)))
            try BlockActions.unblock(
                grant, for: .permanent, settings: h.settings, screenTimeService: h.screenTime, timedUnblockService: h.timedUnblock)
        }

        h.blockGroup(group)
        h.passTime(to: h.at(8, 30))
        if releaseFirst { try releaseOther() }
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 5))
        try h.edit(group, apps: [2])
        if !releaseFirst { try releaseOther() }

        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        try h.edit(group, apps: [3])
        h.wake(at: h.at(9, 30))
        #expect(h.blocked.isEmpty)
    }

    @Test func replacingAnAppWithAWebsiteKeepsTheDeadlineAfterRemovingTheAppFromAppSelect() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["example.com"])
        let group = h.group([1])
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 5))
        try h.edit(group, apps: [], domains: ["www.example.com"])
        try #require(h.updateMain(apps: []))
        #expect(h.blockedDomains.isEmpty)
        #expect(h.store.loadWidgetBlockStatuses()[group.id.uuidString] == .unblocked)

        _ = try #require(
            ShieldReconciler.reconcile(
                sharedStore: h.store, shields: h.shields, monitoredActivities: h.activity.monitoredActivityNames, at: h.at(9, 30)))
        #expect(h.blockedDomains == ["example.com"])
        #expect(h.store.loadWidgetBlockStatuses()[group.id.uuidString] == .blocked)
    }

    @Test(arguments: [true, false])
    func aGroupBlockedAfterTheClockMovesBackStillFollowsItsEditedList(releasedAll: Bool) throws {
        let h = BlockingHarness(startingAt: 10)
        let group = h.group([1])
        if releasedAll {
            h.unblockAllPermanently()
        } else {
            h.unblockGroupPermanently(group)
        }
        h.passTime(to: h.at(9))
        h.blockGroup(group)
        h.passTime(to: h.at(9, 5))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 10))
        try h.edit(group, apps: [1, 2])

        h.wake(at: h.at(9, 35))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func aPermanentlyReleasedGroupCannotPassItsOldBlockToNewMembers() throws {
        let h = BlockingHarness()
        let group = h.group([1])
        h.blockGroup(group)
        try h.addSchedule([1], from: (8, 15), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(8, 45))
        try #require(h.blocked.isEmpty)
        h.blockGroup(h.group([3]))
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(9, 10))
        try h.edit(group, apps: [1, 2])

        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(3))
    }

    @Test(arguments: [false, true])
    func aSharedBreakDoesNotTransferOwnershipOfDroppedItems(alsoBlockedElsewhere: Bool) throws {
        let h = BlockingHarness()
        let first = h.group([1, 2])
        let second = h.group([1, 2, 3])
        if alsoBlockedElsewhere { h.blockGroup(first) }
        h.blockGroup(second)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(first, .oneHour)
        try h.unblockGroupTimed(second, .thirtyMinutes)
        h.passTime(to: h.at(9, 10))
        try h.edit(second, apps: [3])

        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(3))
        h.wake(at: h.at(10))
        #expect(h.blocked == (alsoBlockedElsewhere ? h.apps(1, 2, 3) : h.apps(3)))
    }

    @Test(arguments: [false, true])
    func aNewMemberFollowsTheGroupOnceTheScheduleThatReleasedItIsOutOfSync(switchedOffBeforeTheEdit: Bool) throws {
        let h = BlockingHarness()
        let group = h.group([1])
        h.passTime(to: h.at(8, 10))
        h.blockGroup(group)
        let schedule = try h.addSchedule([2, 3], from: (8, 30), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(8, 30))
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        if switchedOffBeforeTheEdit { try h.toggle(schedule) }
        h.passTime(to: h.at(9, 5))
        try h.edit(group, apps: [1, 2])
        h.passTime(to: h.at(9, 10))
        #expect(h.updateMain(apps: [1, 2]))
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func addingAnAppCannotCutShortABreakThatStartedBeforeTheGroupBlock() throws {
        let h = BlockingHarness()
        let group = h.group([1, 2])
        let other = h.group([3])
        h.blockGroup(other)
        h.passTime(to: h.at(8, 45))
        try h.unblockGroupTimed(other, .oneHour)
        h.passTime(to: h.at(8, 50))
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)

        h.passTime(to: h.at(9, 10))
        try h.edit(group, apps: [1, 3])
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1))
        h.wake(at: h.at(9, 45))
        #expect(h.blocked == h.apps(1, 3))
    }

    @Test func addingAnAppCannotExtendItsShorterBreak() throws {
        let h = BlockingHarness()
        let group = h.group([1, 2])
        let other = h.group([3])
        h.blockGroup(group)
        h.blockGroup(other)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .oneHour)
        try h.unblockGroupTimed(other, .thirtyMinutes)

        h.passTime(to: h.at(9, 10))
        try h.edit(group, apps: [1, 3])

        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(3))
        h.wake(at: h.at(10))
        #expect(h.blocked == h.apps(1, 3))
    }

    @Test(arguments: [true, false])
    func deletingTheOtherGroupLeavesOnlyTheEditedGroupsDeadline(otherEndsFirst: Bool) throws {
        let container = try InMemoryModelContainer.make()
        let context = container.mainContext
        let h = BlockingHarness()
        let group = h.group([1, 2])
        let other = h.group([3])
        context.insert(group)
        context.insert(other)
        try context.save()
        h.blockGroup(group)
        h.passTime(to: h.at(8, 55))
        h.blockGroup(other)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, otherEndsFirst ? .oneHour : .thirtyMinutes)
        try h.unblockGroupTimed(other, otherEndsFirst ? .thirtyMinutes : .oneHour)
        h.passTime(to: h.at(9, 10))
        try h.edit(group, apps: [1, 3])
        try context.save()

        h.passTime(to: h.at(9, 11))
        try #require(
            BlockActions.deleteGroup(
                other,
                from: context,
                timedUnblockService: h.timedUnblock,
                screenTimeService: h.screenTime,
                hasEditAccess: { h.screenTime.activeShieldCount() == 0 }
            )
        )
        try context.save()
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, 30))
        #expect(h.blocked == (otherEndsFirst ? [] : h.apps(1, 3)))
        if otherEndsFirst {
            h.wake(at: h.at(10))
            #expect(h.blocked == h.apps(1, 3))
        }
    }

    @Test func replacingEveryAppKeepsTheDeadlineWithoutPausingIndependentSchedules() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3, 4])
        let group = h.group([1, 2])
        try h.addSchedule([3], from: (9, 10), minutes: 15, block: true)
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)

        h.passTime(to: h.at(9, 5))
        try h.edit(group, apps: [3, 4])
        #expect(h.blocked.isEmpty)

        h.wake(at: h.at(9, 10))
        #expect(h.blocked == h.apps(3))
        h.wake(at: h.at(9, 25))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(3, 4))
    }
}

extension BlockingHarness {
    fileprivate func edit(_ group: AppGroup, apps: [UInt8], domains: [String] = []) throws {
        let items = SelectionConstraint(
            selection: TokenFixtures.selection(apps: apps), customDomains: domains, customDomainsEnabled: settings.enableCustomDomains)
        try #require(
            BlockActions.saveGroupSelection(
                items,
                for: group,
                timedUnblockService: timedUnblock,
                screenTimeService: screenTime,
                hasEditAccess: { self.screenTime.activeShieldCount() == 0 }
            )
        )
    }
}
