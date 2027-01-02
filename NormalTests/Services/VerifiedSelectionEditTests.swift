import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct VerifiedSelectionEditTests {
    private func editor(_ h: BlockingHarness, until deadline: Date = .distantFuture) -> MainSelectionEditor {
        var editor = h.editor
        editor.verifiedPickerAccess = { h.clock.now < deadline }
        return editor
    }

    @Test func openingAndSavingAnUnchangedSelectionKeepTheBlock() {
        let h = BlockingHarness(mainApps: [1])
        h.settings.editProtectionMode = .requireKey
        h.blockAll()
        let picker = editor(h)

        #expect(!h.editor.canOpenPicker(unblockOnSave: true))
        #expect(picker.canOpenPicker(unblockOnSave: true))
        #expect(h.blocked == h.apps(1))
        #expect(picker.save(h.main, selection: h.main.selection, domains: [], settings: h.settings, unblockOnSave: true))
        #expect(h.blocked == h.apps(1))
    }

    enum InvalidSave: CaseIterable {
        case expired, changedMode, changedWebsites, websiteAddition
    }

    @Test(arguments: InvalidSave.allCases)
    func aPickerSaveCannotExceedItsPermission(_ reason: InvalidSave) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["news.com"])
        h.settings.editProtectionMode = .requireKey
        h.blockAll()
        h.passTime(to: h.at(8, 30))
        try h.unblockAllTimed(.oneHour)
        let picker = editor(h, until: h.at(9))
        try #require(picker.canOpenPicker(unblockOnSave: true))

        var next = TokenFixtures.selection(apps: [2])
        var domains = h.main.customDomains
        switch reason {
        case .expired: h.passTime(to: h.at(9))
        case .changedMode: h.settings.editProtectionMode = .unblockAll
        case .changedWebsites: domains.removeAll()
        case .websiteAddition:
            next = h.main.selection
            domains.append("other.com")
        }
        #expect(!picker.save(h.main, selection: next, domains: domains, settings: h.settings, unblockOnSave: true))
        #expect(h.main.selection.applicationTokens == h.apps(1))
        #expect(h.main.customDomains == ["news.com"])
        #expect(h.timedUnblock.mainUnblockEndDate == h.at(9, 30))
        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1))
        #expect(h.blockedDomains == ["news.com"])
    }

    @Test func aRejectedSelectionSaveKeepsTheBlockAndBreakIntact() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try ReadOnlyModelContainer.make(in: directory) { writer in
            writer.insert(SelectedApps(selection: TokenFixtures.selection(apps: [1, 2])))
        }
        let reader = ModelContext(database)
        let main = try #require(reader.fetch(FetchDescriptor<SelectedApps>()).first)
        let pending = PendingEdits(container: database, directory: directory.appending(path: "edits"))
        let h = BlockingHarness(mainApps: [1, 2], pendingEdits: pending)
        h.settings.editProtectionMode = .requireKey
        h.blockAll()
        h.passTime(to: h.at(9))
        let group = h.group([1])
        try h.unblockGroupTimed(group, .thirtyMinutes)

        #expect(!editor(h).save(main, selection: TokenFixtures.selection(apps: [2]), domains: [], settings: h.settings, unblockOnSave: true))
        #expect(main.selection.applicationTokens == h.apps(1, 2))
        #expect(h.blocked == h.apps(2))
        #expect(h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        h.wake(at: h.at(9, 30))
        #expect(h.blocked == h.apps(1, 2))
    }

    @Test func aVerifiedChangeEndsTheMainBreakWithoutTransferringBlockAll() throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["news.com"])
        h.settings.editProtectionMode = .requireKey
        h.settings.blockAllPreventsAppDelete = true
        h.blockAll()
        h.passTime(to: h.at(9))
        try h.unblockAllTimed(.thirtyMinutes)
        h.passTime(to: h.at(9, 5))

        let next = TokenFixtures.selection(apps: [2])
        try #require(editor(h).save(h.main, selection: next, domains: h.main.customDomains, settings: h.settings, unblockOnSave: true))

        #expect(h.main.selection == next)
        #expect(!h.timedUnblock.isMainUnblockActive)
        #expect(!h.activity.monitoredActivityNames.contains(SharedConstants.mainTimedUnblockActivityName))
        h.wake(at: h.at(9, 30))
        #expect(h.blocked.isEmpty)
        #expect(h.blockedDomains.isEmpty)
        #expect(!h.appDeletionBlocked)
    }

    @Test func aVerifiedChangeReleasesGroupsAndCurrentSchedulesUntilTheNextStart() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        h.settings.editProtectionMode = .requireKey
        let work = try h.addSchedule([1], from: (9, 0), minutes: 60, block: true)
        let stale = try h.addSchedule([3], from: (9, 0), minutes: 60, block: true)
        let group = h.group([2])
        h.blockGroup(group)
        h.passTime(to: h.at(9, 5))
        try h.unblockGroupTimed(group, .thirtyMinutes)
        h.passTime(to: h.at(9, 10))
        try #require(h.blocked == h.apps(1, 3))

        let next = TokenFixtures.selection(apps: [1, 2])
        try #require(editor(h).save(h.main, selection: next, domains: [], settings: h.settings, unblockOnSave: true))

        #expect(h.blocked.isEmpty)
        #expect(!h.timedUnblock.isGroupUnblockActive(groupId: group.id))
        #expect(!h.activity.monitoredActivityNames.contains(SharedConstants.groupTimedUnblockActivityName(for: group.id)))
        #expect(work.isEnabled)
        #expect(!stale.isEnabled)
        #expect(!h.activity.monitoredActivityNames.contains(SharedConstants.scheduleActivityName(for: stale.id)))
        h.wake(at: h.at(9, 35))
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(9, dayOffset: 1))
        #expect(h.blocked == h.apps(1))
    }

    @Test func aVerifiedChangePreservesIndependentRestrictions() throws {
        let h = BlockingHarness(mainApps: [1])
        h.settings.editProtectionMode = .requireKey
        h.settings.blockAllPreventsAppDelete = true
        try #require(h.screenTime.enablePreventAppDelete())
        try #require(h.screenTime.blockAdultContent())
        let limit = UsageLimitDTO(id: UUID(), selectionData: try h.main.selection.toData(), minutesPerDay: 30)
        h.store.saveUsageLimits([limit])
        h.store.recordUsageState(.reached, for: limit.id, on: h.clock.now)
        h.blockAll()
        h.passTime(to: h.at(9))

        try #require(editor(h).save(h.main, selection: FamilyActivitySelection(), domains: [], settings: h.settings, unblockOnSave: true))

        #expect(h.blocked.isEmpty)
        #expect(h.screenTime.isAdultContentBlocked)
        #expect(h.appDeletionBlocked)
        #expect(h.store.reachedUsageLimits(on: h.clock.now).map(\.id) == [limit.id])
    }
}
