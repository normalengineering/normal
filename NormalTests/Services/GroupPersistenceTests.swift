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

    @Test(arguments: Change.allCases)
    func rejectedChangeLeavesTheGroupKeyAndBreakIntact(_ change: Change) throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "normal.store")
        func open(allowsSave: Bool) throws -> ModelContainer {
            let schema = Schema(NormalApp.models)
            return try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: url, allowsSave: allowsSave))
        }
        let original = TokenFixtures.selection(apps: [1, 2])
        do {
            let writer = try ModelContext(open(allowsSave: true))
            let group = AppGroup(name: "Social", selection: original)
            writer.insert(group)
            writer.insert(Key(name: "Desk", type: .qr, rawValue: "CODE", groupID: group.id))
            writer.insert(SelectedApps(selection: TokenFixtures.selection(apps: [1, 2, 3])))
            writer.insert(Settings())
            try writer.save()
        }
        let database = try open(allowsSave: false)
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
        case .edit, .create:
            let items = SelectionConstraint(selection: TokenFixtures.selection(apps: [1, 3]), customDomains: [], customDomainsEnabled: false)
            let target = change == .create ? AppGroup(name: "Work", selection: items.selection) : group
            accepted = BlockActions.saveGroupSelection(
                items, for: target, insertingInto: change == .create ? reader : nil,
                timedUnblockService: h.timedUnblock, screenTimeService: h.screenTime, hasEditAccess: { h.blocked.isEmpty })
        }
        #expect(!accepted)
        #expect(try reader.fetch(FetchDescriptor<AppGroup>()).map(\.id) == [group.id])
        #expect(group.selection == original)
        #expect(try reader.fetchCount(FetchDescriptor<Key>()) == 1)
        h.openApp(at: h.at(9, 10))
        #expect(h.blocked.isEmpty)
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1, 2))
    }
}
