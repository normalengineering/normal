import FamilyControls
import Foundation
import SwiftData
import Testing

@testable import Normal

@MainActor
struct OutOfSyncScheduleTests {
    @Test(arguments: [true, false])
    func losingAnItemDuringABreakDisablesTheEntireBlockUntilExplicitEnable(timed: Bool) throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: 480, block: true, timed: timed)
        h.wake(at: h.at(11))
        #expect(h.blocked == h.apps(1, 2))
        try h.unblockAllTimed(.thirtyMinutes)

        h.passTime(to: h.at(11, 5))
        #expect(h.updateMain(apps: [1]))
        #expect(!work.isEnabled)
        #expect(work.selection.applicationTokens == h.apps(1, 2))

        h.wake(at: h.at(11, 30))
        #expect(h.blocked.isEmpty)
        #expect(h.updateMain(apps: [1, 2]))
        try h.update(work) { $0.selection = TokenFixtures.selection(apps: [2]) }
        h.openApp(at: h.at(10, dayOffset: 1))
        #expect(h.blocked.isEmpty)
        try h.toggle(work)
        #expect(h.blocked == h.apps(2))
    }

    @Test(arguments: [true, false])
    func losingASiteInLunchImmediatelyRevealsWork(timed: Bool) throws {
        let h = BlockingHarness(mainApps: [1], customDomains: ["news.com"])
        let work = try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        let lunch = try h.addSchedule([1], domains: ["news.com"], from: (12, 0), minutes: 60, block: false, timed: timed)
        h.wake(at: h.at(12, 15))
        #expect(h.blocked.isEmpty)

        #expect(h.updateMain(domains: []))
        #expect(!lunch.isEnabled)
        #expect(work.isEnabled)
        #expect(h.blocked == h.apps(1))
    }

    @Test func losingAnEditedLunchRestoresAnEarlierDeletedBlock() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1], from: (9, 0), minutes: 15, block: true, timed: false)
        let lunch = try h.addSchedule([1, 2], from: (12, 0), minutes: 15, block: false, timed: false)
        h.wake(at: h.at(9, 5))
        try h.unblockAllTimed(.fifteenMinutes)
        h.passTime(to: h.at(9, 10))
        try h.delete(work)
        h.wake(at: h.at(9, 20))
        #expect(h.blocked == h.apps(1))

        h.wake(at: h.at(12, 5))
        try h.update(lunch) { $0.startHour = 13 }
        #expect(h.blocked.isEmpty)
        #expect(h.updateMain(apps: [1]))
        #expect(!lunch.isEnabled)
        #expect(h.blocked == h.apps(1))
    }

    @Test func removingAnItemAfterSwitchingLunchOffEndsItsPreservedUnblock() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let lunch = try h.addSchedule([1, 2], from: (12, 0), minutes: 15, block: false, timed: false)
        h.blockGroup(h.group([1]))
        h.wake(at: h.at(12, 5))
        try h.toggle(lunch)
        #expect(h.blocked.isEmpty)

        #expect(h.updateMain(apps: [1]))
        #expect(h.blocked == h.apps(1))
    }

    @Test func disablingAnOutOfSyncConvertedUnblockRestoresTheManualBlock() throws {
        let h = BlockingHarness(mainApps: [1, 2, 3])
        let lunch = try h.addSchedule([1, 2, 3], from: (9, 0), minutes: 120, block: false)
        let later = try h.addSchedule([3], from: (9, 15), minutes: 15, block: false, timed: false)
        h.blockAll()
        h.wake(at: h.at(9, 10))
        try h.update(lunch) { $0.isTimed = false }
        h.wake(at: h.at(9, 20))
        try h.delete(later)
        #expect(h.blocked.isEmpty)

        #expect(h.updateMain(apps: [1, 3]))
        #expect(!lunch.isEnabled)
        #expect(h.blocked == h.apps(1))
    }

    enum RecoveryAction: CaseIterable {
        case foreground, rename, delete, reenable, editAnotherSchedule
    }

    @Test(arguments: RecoveryAction.allCases)
    func interruptedRepairRestoresTheManualBlockBeforeAnotherScheduleChange(action: RecoveryAction) throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let evening = try h.addSchedule([1], from: (18, 0), minutes: 60, block: true)
        let lunch = try h.addSchedule([1, 2], from: (9, 0), minutes: 120, block: false)
        h.blockGroup(h.group([1]))
        h.wake(at: h.at(9, 10))
        try h.update(lunch) { $0.isTimed = false }

        h.main.selection = TokenFixtures.selection(apps: [1])
        lunch.selection = h.main.selection
        lunch.isEnabled = false
        let container = try InMemoryModelContainer.make(storing: h.main, lunch, evening)
        defer { withExtendedLifetime(container) {} }

        let original = lunch.name
        func change() throws {
            switch action {
            case .foreground: break
            case .rename:
                try h.scheduleService.update(
                    lunch, allSchedules: h.schedules, screenTimeService: h.screenTime,
                    hasEditAccess: { h.screenTime.activeShieldCount() == 0 },
                    edit: { $0.name = "Midday" }
                )
            case .delete: try h.delete(lunch)
            case .reenable: try h.toggle(lunch)
            case .editAnotherSchedule: try h.update(evening) { $0.name = "Dinner" }
            }
        }

        if action != .foreground {
            #expect(throws: ScheduleRegistrationError.storageUnavailable) { try change() }
            #expect(h.blocked.isEmpty)
        }
        try #require(h.scheduleService.refreshBlocks(in: container.mainContext, screenTime: h.screenTime, timers: h.timedUnblock))
        if action == .rename {
            #expect(throws: ScheduleRegistrationError.editingBlocked) { try change() }
            #expect(lunch.name == original)
        } else {
            if action == .reenable { h.passTime(to: h.at(13)) }
            try change()
            if action == .reenable { #expect(lunch.isEnabled) }
        }

        #expect(h.blocked == h.apps(1))
    }

    @Test func deletionUsesTheSavedWebsiteSettingAfterAnInterruptedRepair() throws {
        let h = BlockingHarness(mainApps: [1])
        let lunch = try h.addSchedule([1], domains: ["news.com"], from: (9, 0), minutes: 60, block: false, timed: false)
        h.blockAll()
        h.wake(at: h.at(9, 10))
        #expect(h.blocked.isEmpty)

        h.settings.enableCustomDomains = true
        lunch.isEnabled = false
        let container = try InMemoryModelContainer.make(storing: h.main, h.settings, lunch)
        defer { withExtendedLifetime(container) {} }
        #expect(throws: ScheduleRegistrationError.storageUnavailable) { try h.delete(lunch) }
        #expect(h.blocked.isEmpty)
        try #require(h.scheduleService.refreshBlocks(in: container.mainContext, screenTime: h.screenTime, timers: h.timedUnblock))
        try h.delete(lunch)
        #expect(h.blocked == h.apps(1))
    }

    @Test func oneSaveDisablesBothDirectionsAndPersistsThemWithTheMainSelection() throws {
        let container = try InMemoryModelContainer.make()
        let context = container.mainContext
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: 480, block: true)
        let lunch = try h.addSchedule([1, 2], from: (12, 0), minutes: 60, block: false)
        context.insert(h.main)
        context.insert(work)
        context.insert(lunch)
        try context.save()
        h.wake(at: h.at(12, 15))

        #expect(h.updateMain(apps: [2]))
        let reader = ModelContext(container)
        let stored = try reader.fetch(FetchDescriptor<BlockSchedule>())
        #expect(stored.map(\.isEnabled) == [false, false])
        let selection = try #require(reader.fetch(FetchDescriptor<SelectedApps>()).first)
        #expect(selection.selection.applicationTokens == h.apps(2))
        h.wake(at: h.at(13))
        #expect(h.blocked.isEmpty)
    }

    @Test func foregroundRepairsAnOlderEnabledScheduleWithoutChangingAnIndependentBlock() throws {
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        h.blockGroup(h.group([2]))
        h.wake(at: h.at(11))
        #expect(h.blocked == h.apps(1, 2))

        h.main.selection = TokenFixtures.selection(apps: [2])
        h.openApp(at: h.at(11, 5))
        #expect(!work.isEnabled)
        #expect(h.blocked == h.apps(2))
        #expect(!h.activity.monitoredActivityNames.contains(SharedConstants.scheduleActivityName(for: work.id)))
    }

    @Test func restoringAnItemBeforeForegroundRepairStillLeavesTheSwitchOff() throws {
        let h = BlockingHarness(mainApps: [1])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: 480, block: true)

        #expect(h.updateMain(apps: [1, 2]))
        #expect(!work.isEnabled)
        h.wake(at: h.at(10))
        #expect(h.blocked.isEmpty)
    }

    @Test(arguments: [true, false])
    func repairingAStaleScheduleDoesNotCarryItsPermanentBlockForward(alreadyOff: Bool) throws {
        let container = try InMemoryModelContainer.make()
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: 480, block: true)
        h.wake(at: h.at(10))
        try h.unblockAllTimed(.thirtyMinutes)
        try h.update(work) { $0.isTimed = false }
        if alreadyOff { try h.toggle(work) }
        h.main.selection = TokenFixtures.selection(apps: [1])
        container.mainContext.insert(h.main)
        container.mainContext.insert(work)
        try container.mainContext.save()

        func repair() throws {
            try h.update(work) { $0.selection = TokenFixtures.selection(apps: [1]) }
        }

        #expect(throws: ScheduleRegistrationError.storageUnavailable) { try repair() }
        try #require(h.scheduleService.refreshBlocks(in: container.mainContext, screenTime: h.screenTime, timers: h.timedUnblock))
        try repair()

        let reader = ModelContext(container)
        let saved = try #require(reader.fetch(FetchDescriptor<BlockSchedule>()).first)
        #expect(!saved.isEnabled)
        #expect(saved.selection.applicationTokens == h.apps(1))
        h.wake(at: h.at(10, 30))
        #expect(h.blocked.isEmpty)
    }

    @Test(arguments: [true, false])
    func deletingAStalePermanentUnblockKeepsTheOtherBlock(alreadyOff: Bool) throws {
        let container = try InMemoryModelContainer.make()
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1], from: (9, 0), minutes: 480, block: true)
        let lunch = try h.addSchedule([1, 2], from: (12, 0), minutes: 60, block: false)
        h.wake(at: h.at(12, 15))
        try h.update(lunch) { $0.isTimed = false }
        if alreadyOff { try h.toggle(lunch) }
        h.main.selection = TokenFixtures.selection(apps: [1])
        container.mainContext.insert(h.main)
        container.mainContext.insert(lunch)
        container.mainContext.insert(work)
        try container.mainContext.save()
        #expect(h.blocked.isEmpty)

        #expect(throws: ScheduleRegistrationError.storageUnavailable) { try h.delete(lunch) }
        #expect(h.blocked.isEmpty)
        try #require(h.scheduleService.refreshBlocks(in: container.mainContext, screenTime: h.screenTime, timers: h.timedUnblock))
        try #require(h.blocked == h.apps(1))
        try h.unblockAllTimed(.thirtyMinutes)
        try h.delete(lunch)
        #expect(h.blocked.isEmpty)
        h.wake(at: h.at(12, 45))

        #expect(h.blocked == h.apps(1))
    }

    @Test func aStaleEnableRequestCannotRestoreAnOutOfSyncSchedule() throws {
        let container = try InMemoryModelContainer.make()
        let h = BlockingHarness(mainApps: [1, 2])
        let work = try h.addSchedule([1, 2], from: (9, 0), minutes: 480, block: true)
        container.mainContext.insert(h.main)
        container.mainContext.insert(work)
        try container.mainContext.save()
        #expect(h.updateMain(apps: [2]))

        #expect(throws: ScheduleRegistrationError.needsUpdate) {
            try h.toggle(work)
        }
        #expect(!work.isEnabled)
        h.wake(at: h.at(10))
        #expect(h.blocked.isEmpty)
    }
}
