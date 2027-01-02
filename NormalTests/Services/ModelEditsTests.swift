import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct ModelEditsTests {
    private func access(in h: BlockingHarness) -> EditProtectionState {
        EditProtectionPolicy.state(mode: .unblockAll, session: .blocked, keys: [], activeShieldCount: h.screenTime.activeShieldCount())
    }

    @Test func changesAreSavedWhileNothingIsBlocked() throws {
        let h = BlockingHarness(mainApps: [1])
        let group = h.group([1])
        let desk = Key(name: "Desk", type: .qr, rawValue: "DESK", groupID: group.id)
        let door = Key(name: "Door", type: .qr, rawValue: "DOOR", groupID: group.id)
        let work = try h.addSchedule([1], from: (18, 0), minutes: 60, block: true)
        let container = try InMemoryModelContainer.make(storing: group, desk, door, work)
        let context = container.mainContext
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { access(in: h) }

        #expect(edits.insert(Key(name: "Spare", type: .qr, rawValue: "SPARE", groupID: group.id)) == nil)
        #expect(edits.rename(desk, to: "Office") == nil)
        #expect(edits.delete([door]) == nil)
        let reader = ModelContext(container)
        #expect(Set(try reader.fetch(FetchDescriptor<Key>()).map(\.name)) == ["Office", "Spare"])

        #expect(edits.rename(group, to: "Friends") == nil)
        #expect(edits.duplicate(work, among: h.schedules) == nil)
        try context.save()
        #expect(try reader.fetch(FetchDescriptor<AppGroup>()).map(\.name) == ["Friends"])
        #expect(try reader.fetchCount(FetchDescriptor<BlockSchedule>()) == 2)
    }

    enum KeyChange: CaseIterable {
        case addFirstGlobal, addToGroup, rename, delete
    }

    @Test(.timeLimit(.minutes(5)), arguments: KeyChange.allCases)
    func aKeyChangeTheDatabaseRejectsIsReportedAndNotSavedLater(_ change: KeyChange) async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try RejectingModelContainer(in: directory)
        let context = database.container.mainContext
        let groupID = UUID()
        let desk = Key(name: "Desk", type: .qr, rawValue: "DESK", groupID: groupID)
        context.insert(desk)
        try context.save()
        let h = BlockingHarness()
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { .open }

        let failure: EditFailure?
        switch change {
        case .addFirstGlobal:
            try database.reject(.insert, on: "ZKEY")
            failure = edits.insert(Key(name: "Door", type: .qr, rawValue: "DOOR"))
        case .addToGroup:
            try database.reject(.insert, on: "ZKEY")
            failure = edits.insert(Key(name: "Door", type: .qr, rawValue: "DOOR", groupID: groupID))
        case .rename:
            try database.reject(.update, on: "ZKEY")
            failure = edits.rename(desk, to: "Office")
        case .delete:
            try database.reject(.delete, on: "ZKEY")
            failure = edits.delete([desk])
        }
        #expect(failure == .unavailable)
        #expect(try context.fetch(FetchDescriptor<Key>()).map(\.name) == ["Desk"])

        try database.stopRejecting()
        try context.save()
        try await database.waitForAutosave()
        #expect(try ModelContext(database.container).fetch(FetchDescriptor<Key>()).map(\.name) == ["Desk"])
    }

    @Test func deletingAKeyThatIsAlreadyGoneLeavesTheOthers() throws {
        let h = BlockingHarness()
        let desk = Key(name: "Desk", type: .qr, rawValue: "DESK")
        let door = Key(name: "Door", type: .qr, rawValue: "DOOR")
        let container = try InMemoryModelContainer.make(storing: desk, door)
        let edits = ModelEdits(context: container.mainContext, screenTime: h.screenTime, timers: h.timedUnblock) { .open }

        for _ in 1...2 {
            #expect(edits.delete([door]) == nil)
            #expect(try ModelContext(container).fetch(FetchDescriptor<Key>()).map(\.name) == ["Desk"])
        }
    }

    @Test func aNewGroupsKeysStayOutOfTheDatabase() throws {
        let h = BlockingHarness()
        let container = try InMemoryModelContainer.make()
        let draft = DraftKeys()
        let edits = ModelEdits(context: container.mainContext, draft: draft, screenTime: h.screenTime, timers: h.timedUnblock) { .open }
        let desk = Key(name: "Desk", type: .qr, rawValue: "DESK", groupID: UUID())
        let door = Key(name: "Door", type: .qr, rawValue: "DOOR", groupID: desk.groupID)

        #expect(edits.insert(desk) == nil)
        #expect(edits.insert(door) == nil)
        #expect(edits.delete([desk]) == nil)

        #expect(draft.keys.map(\.name) == ["Door"])
        #expect(!container.mainContext.hasChanges)
    }

    @Test(arguments: [false, true])
    func expiredEditSessionUsesTheCurrentBlockState(blockStarts: Bool) throws {
        let h = BlockingHarness()
        let key = Key(name: "Home", type: .qr, rawValue: "HOME")
        let container = try InMemoryModelContainer.make(storing: key)
        let end = h.at(9)
        if blockStarts {
            try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        }
        let edits = ModelEdits(context: container.mainContext, screenTime: h.screenTime, timers: h.timedUnblock) {
            EditProtectionPolicy.state(
                mode: .requireKey, session: .timed(endDate: end), keys: [key],
                activeShieldCount: h.screenTime.activeShieldCount(), now: h.clock.now
            )
        }

        h.passTime(to: end)
        let failure = edits.rename(key, to: "Office")

        #expect(failure == (blockStarts ? .unblockAll : .verifyKey))
        #expect(key.name == "Home")
    }

    @Test func deletingTheLastGroupKeyAsABreakEndsKeepsIt() throws {
        let h = BlockingHarness(mainApps: [1])
        let group = h.group([1])
        let key = Key(name: "Desk", type: .qr, rawValue: "CODE", groupID: group.id)
        let container = try InMemoryModelContainer.make(storing: group, key)
        let context = container.mainContext
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { access(in: h) }
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 30))

        #expect(edits.delete([key]) == .unblockAll)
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
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { access(in: h) }
        try h.addSchedule([2], from: (9, 0), minutes: 60, block: true)
        h.passTime(to: h.at(9))

        #expect(edits.rename(group, to: "Friends") == .unblockAll)
        try context.save()

        #expect(h.blocked == h.apps(2))
        #expect(group.name == original)
    }

    @Test func copyingAScheduleAsItStartsLeavesTheListAlone() throws {
        let h = BlockingHarness()
        let work = try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        let container = try InMemoryModelContainer.make(storing: work)
        let context = container.mainContext
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { access(in: h) }
        h.passTime(to: h.at(9))

        #expect(edits.duplicate(work, among: h.schedules) == .unblockAll)
        try context.save()

        #expect(h.blocked == h.apps(1))
        #expect(try context.fetch(FetchDescriptor<BlockSchedule>()).map(\.id) == [work.id])
    }
}
