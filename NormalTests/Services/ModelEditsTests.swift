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

        #expect(edits.save(group) { $0.name = "Friends" } == nil)
        #expect(try reader.fetch(FetchDescriptor<AppGroup>()).map(\.name) == ["Friends"])
        #expect(edits.duplicate(work, among: h.schedules) == nil)
        #expect(try reader.fetchCount(FetchDescriptor<BlockSchedule>()) == 2)
    }

    enum Change: CaseIterable {
        case addFirstGlobalKey, addGroupKey, renameKey, deleteKey, editGroup, copySchedule
    }

    @Test(.timeLimit(.minutes(5)), arguments: Change.allCases)
    func aChangeTheDatabaseRejectsIsReportedAndNotSavedLater(_ change: Change) async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try RejectingModelContainer(in: directory)
        let context = database.container.mainContext
        let h = BlockingHarness()
        let social = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]))
        let desk = Key(name: "Desk", type: .qr, rawValue: "DESK", groupID: social.id)
        let work = try h.addSchedule([1], from: (18, 0), minutes: 60, block: true)
        work.name = "Work"
        context.insert(social)
        context.insert(desk)
        context.insert(work)
        try context.save()
        let edits = ModelEdits(context: context, screenTime: h.screenTime, timers: h.timedUnblock) { .open }
        func items(in context: ModelContext) throws -> [String] {
            try context.fetch(FetchDescriptor<Key>()).map(\.name)
                + context.fetch(FetchDescriptor<AppGroup>()).flatMap { [$0.name, "\($0.durationOverride)", "\($0.keyOverride)"] }
                + context.fetch(FetchDescriptor<BlockSchedule>()).map(\.name)
        }
        let original = try items(in: context)

        let failure: EditFailure?
        switch change {
        case .addFirstGlobalKey:
            try database.reject(.insert, on: "ZKEY")
            failure = edits.insert(Key(name: "Door", type: .qr, rawValue: "DOOR"))
        case .addGroupKey:
            try database.reject(.insert, on: "ZKEY")
            failure = edits.insert(Key(name: "Door", type: .qr, rawValue: "DOOR", groupID: social.id))
        case .renameKey:
            try database.reject(.update, on: "ZKEY")
            failure = edits.rename(desk, to: "Office")
        case .deleteKey:
            try database.reject(.delete, on: "ZKEY")
            failure = edits.delete([desk])
        case .editGroup:
            try database.reject(.update, on: "ZAPPGROUP")
            failure = edits.save(social) {
                $0.name = "Friends"
                $0.durationOverride = .none
                $0.keyOverride = .none
            }
        case .copySchedule:
            try database.reject(.insert, on: "ZBLOCKSCHEDULE")
            failure = edits.duplicate(work, among: [work])
        }
        #expect(failure == .unavailable)
        #expect(try items(in: context) == original)

        try database.stopRejecting()
        try context.save()
        try await database.waitForAutosave()
        #expect(try items(in: ModelContext(database.container)) == original)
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

        #expect(edits.save(group) { $0.name = "Friends" } == .unblockAll)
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
