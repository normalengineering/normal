import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct ModelEditsTests {
    @Test func changesAreSavedWhileNothingIsBlocked() throws {
        let h = BlockingHarness(mainApps: [1])
        let group = h.group([1])
        let desk = Key(name: "Desk", type: .qr, rawValue: "DESK", groupID: group.id)
        let door = Key(name: "Door", type: .qr, rawValue: "DOOR", groupID: group.id)
        let work = try h.addSchedule([1], from: (18, 0), minutes: 60, block: true)
        let container = try InMemoryModelContainer.make(storing: group, desk, door, work)
        let context = container.mainContext
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { h.screenTime.activeShieldCount() == 0 }

        #expect(edits.insert(Key(name: "Spare", type: .qr, rawValue: "SPARE", groupID: group.id)))
        #expect(edits.rename(desk, to: "Office"))
        #expect(edits.delete([door]))
        #expect(edits.rename(group, to: "Friends"))
        #expect(edits.duplicate(work, among: h.schedules))
        try context.save()

        let reader = ModelContext(container)
        #expect(Set(try reader.fetch(FetchDescriptor<Key>()).map(\.name)) == ["Office", "Spare"])
        #expect(try reader.fetch(FetchDescriptor<AppGroup>()).map(\.name) == ["Friends"])
        #expect(try reader.fetchCount(FetchDescriptor<BlockSchedule>()) == 2)
    }

    @Test func aNewGroupsKeysStayOutOfTheDatabase() throws {
        let h = BlockingHarness()
        let container = try InMemoryModelContainer.make()
        let draft = DraftKeys()
        let edits = ModelEdits(context: container.mainContext, draft: draft, screenTime: h.screenTime, timers: h.timedUnblock) { true }
        let desk = Key(name: "Desk", type: .qr, rawValue: "DESK", groupID: UUID())
        let door = Key(name: "Door", type: .qr, rawValue: "DOOR", groupID: desk.groupID)

        #expect(edits.insert(desk))
        #expect(edits.insert(door))
        #expect(edits.delete([desk]))

        #expect(draft.keys.map(\.name) == ["Door"])
        #expect(!container.mainContext.hasChanges)
    }

    @Test func deletingTheLastGroupKeyAsABreakEndsKeepsIt() throws {
        let h = BlockingHarness(mainApps: [1])
        let group = h.group([1])
        let key = Key(name: "Desk", type: .qr, rawValue: "CODE", groupID: group.id)
        let container = try InMemoryModelContainer.make(storing: group, key)
        let context = container.mainContext
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { h.screenTime.activeShieldCount() == 0 }
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 30))

        #expect(!edits.delete([key]))
        try context.save()

        #expect(h.blocked == h.apps(1))
        #expect(try context.fetch(FetchDescriptor<Key>()).map(\.id) == [key.id])
    }

    @Test func renamingAGroupAsAScheduleStartsKeepsItsName() throws {
        let h = BlockingHarness()
        let group = h.group([1])
        let original = group.name
        let container = try InMemoryModelContainer.make(storing: group)
        let context = container.mainContext
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { h.screenTime.activeShieldCount() == 0 }
        try h.addSchedule([2], from: (9, 0), minutes: 60, block: true)
        h.passTime(to: h.at(9))

        #expect(!edits.rename(group, to: "Friends"))
        try context.save()

        #expect(h.blocked == h.apps(2))
        #expect(group.name == original)
    }

    @Test func copyingAScheduleAsItStartsLeavesTheListAlone() throws {
        let h = BlockingHarness()
        let work = try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        let container = try InMemoryModelContainer.make(storing: work)
        let context = container.mainContext
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { h.screenTime.activeShieldCount() == 0 }
        h.passTime(to: h.at(9))

        #expect(!edits.duplicate(work, among: h.schedules))
        try context.save()

        #expect(h.blocked == h.apps(1))
        #expect(try context.fetch(FetchDescriptor<BlockSchedule>()).map(\.id) == [work.id])
    }
}
