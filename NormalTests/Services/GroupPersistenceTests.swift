import CoreLocation
import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct GroupPersistenceTests {
    enum Change: CaseIterable {
        case create, edit, delete
    }

    @Test func changingAGroupSavesItsNameAndItemsTogether() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let group = h.group([1])
        let database = try InMemoryModelContainer.make(storing: group)

        let saved = BlockActions.saveGroupSelection(
            h.mainConstraint, for: group, name: "Work", timedUnblockService: h.timedUnblock,
            screenTimeService: h.screenTime, hasEditAccess: { h.blocked.isEmpty })

        try #require(saved)
        let reader = ModelContext(database)
        let stored = try #require(reader.fetch(FetchDescriptor<AppGroup>()).first)
        #expect(stored.name == "Work")
        #expect(stored.selection.applicationTokens == h.apps(1, 2))
    }

    @Test(arguments: Change.allCases)
    func rejectedChangeLeavesTheGroupKeyAndBreakIntact(_ change: Change) throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = TokenFixtures.selection(apps: [1, 2])
        let database = try ReadOnlyModelContainer.make(in: directory) { writer in
            let group = AppGroup(name: "Social", selection: original)
            writer.insert(group)
            writer.insert(Key(name: "Desk", type: .qr, rawValue: "CODE", groupID: group.id))
            writer.insert(SelectedApps(selection: TokenFixtures.selection(apps: [1, 2, 3])))
            writer.insert(Settings())
        }
        let reader = ModelContext(database)
        let group = try #require(reader.fetch(FetchDescriptor<AppGroup>()).first)
        let h = BlockingHarness(pendingEdits: PendingEdits(container: database, directory: directory.appending(path: "edits")))
        h.blockGroup(group)
        h.passTime(to: h.at(9))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 5))
        let accepted: Bool
        switch change {
        case .delete:
            accepted = BlockActions.deleteGroup(
                group, from: reader, timedUnblockService: h.timedUnblock, screenTimeService: h.screenTime,
                hasEditAccess: { h.blocked.isEmpty })
        case .edit:
            let items = SelectionConstraint(selection: TokenFixtures.selection(apps: [1, 3]), customDomains: [], customDomainsEnabled: false)
            accepted = BlockActions.saveGroupSelection(
                items, for: group, name: "Work", timedUnblockService: h.timedUnblock, screenTimeService: h.screenTime,
                hasEditAccess: { h.blocked.isEmpty })
        case .create:
            accepted = h.createGroup("Work", in: database, hasEditAccess: { h.blocked.isEmpty })
        }
        #expect(!accepted)
        #expect(try reader.fetch(FetchDescriptor<AppGroup>()).map(\.id) == [group.id])
        #expect(group.name == "Social")
        #expect(group.selection == original)
        #expect(try reader.fetchCount(FetchDescriptor<Key>()) == 1)
        h.openApp(at: h.at(9, 10))
        #expect(h.blocked.isEmpty)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func rejectedNewGroupLeavesNoKeyBehindAndSavesWithItsKeysOnTheNextTry() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try RejectingModelContainer(in: directory)
        let container = database.container
        let h = BlockingHarness()
        let groupID = UUID()
        let office = CLLocation(latitude: 41.88, longitude: -87.63)
        let draft = ModelContext(container, isAutosaveEnabled: false)
        let keys = [
            Key(name: "Desk", type: .qr, rawValue: "CODE", scanKind: .barcode, groupID: groupID),
            Key(
                name: "Office", latitude: office.coordinate.latitude, longitude: office.coordinate.longitude, radiusMeters: 50,
                radiusKind: .block, sortIndex: 1, groupID: groupID),
        ]
        for key in keys { draft.insert(key) }

        try database.reject(.insert, on: "ZAPPGROUP")
        #expect(!h.createGroup("Work", id: groupID, keys: keys, in: container))
        let reader = ModelContext(container)
        #expect(try reader.fetchCount(FetchDescriptor<AppGroup>()) == 0)
        #expect(try reader.fetchCount(FetchDescriptor<Key>()) == 0)

        try database.stopRejecting()
        #expect(h.createGroup("Focus", id: groupID, keys: keys, in: container))
        #expect(try reader.fetch(FetchDescriptor<AppGroup>()).map(\.name) == ["Focus"])
        let saved = try reader.fetch(FetchDescriptor<Key>(sortBy: [SortDescriptor(\.sortIndex)]))
        #expect(saved.map(\.name) == ["Desk", "Office"])
        #expect(saved.map(\.displayTypeLabel) == keys.map(\.displayTypeLabel))
        #expect(saved.allSatisfy { $0.groupID == groupID })
        #expect(saved.first?.matches(unhashedId: "CODE") == true)
        #expect(saved.last?.matches(location: office) == true)
    }

    @Test(.timeLimit(.minutes(5)), arguments: [Change.create, .delete])
    func rejectedChangeIsNotSavedLater(_ change: Change) async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try RejectingModelContainer(in: directory)
        let context = ModelContext(database.container)
        let group = AppGroup(name: "Social", selection: TokenFixtures.selection(apps: [1]))
        context.insert(group)
        context.insert(Key(name: "Desk", type: .qr, rawValue: "CODE", groupID: group.id))
        try context.save()
        let h = BlockingHarness()

        try database.reject(change == .create ? .insert : .delete, on: "ZAPPGROUP")
        if change == .create {
            #expect(!h.createGroup("Work", in: database.container))
        } else {
            #expect(
                !BlockActions.deleteGroup(
                    group, from: context, timedUnblockService: h.timedUnblock, screenTimeService: h.screenTime, hasEditAccess: { true }))
        }
        try database.stopRejecting()
        try await database.waitForAutosave()

        let reader = ModelContext(database.container)
        #expect(try reader.fetch(FetchDescriptor<AppGroup>()).map(\.id) == [group.id])
        #expect(try reader.fetchCount(FetchDescriptor<Key>()) == 1)
    }

    @Test func newGroupStaysSavedWithItsKeyWhenOnlyTheBlockRefreshFails() throws {
        let container = try InMemoryModelContainer.make()
        let h = BlockingHarness()
        let groupID = UUID()

        let saved = h.createGroup(
            "Work", id: groupID, keys: [Key(name: "Desk", type: .qr, rawValue: "CODE", groupID: groupID)], in: container,
            hasEditAccess: {
                h.store.lockURL = nil
                return true
            })

        #expect(saved)
        let reader = ModelContext(container)
        #expect(try reader.fetch(FetchDescriptor<AppGroup>()).map(\.id) == [groupID])
        #expect(try reader.fetch(FetchDescriptor<Key>()).map(\.groupID) == [groupID])
    }
}

extension BlockingHarness {
    fileprivate func createGroup(
        _ name: String, id: UUID = UUID(), keys: [Key] = [], in container: ModelContainer, hasEditAccess: () -> Bool = { true }
    ) -> Bool {
        BlockActions.createGroup(
            AppGroup(id: id, name: name, selection: TokenFixtures.selection(apps: [1, 3])), keys: keys, in: container,
            customDomainsEnabled: false, timedUnblockService: timedUnblock, screenTimeService: screenTime, hasEditAccess: hasEditAccess)
    }
}
