import FamilyControls
import Foundation
import ManagedSettings
import Testing

@testable import Normal

@MainActor
struct HiddenAppRefreshTests {
    private nonisolated final class Store: ShieldStoring {
        var plan = ShieldPlan()
        var rejectedWrites = 0
        var rejectShields = false
        var fullWrites = 0
        var hidingWrites: [Set<ApplicationToken>] = []

        func currentShields() -> ShieldPlan { plan }

        func apply(_ next: ShieldPlan) {
            fullWrites += 1
            let saved = plan
            plan = next
            if rejectedWrites > 0 {
                rejectedWrites -= 1
                plan.hiddenApplications = saved.hiddenApplications
            }
            if rejectShields { plan.applications = saved.applications }
        }

        func replaceHiddenApplications(_ tokens: Set<ApplicationToken>) {
            hidingWrites.append(tokens)
            if rejectedWrites > 0 {
                rejectedWrites -= 1
            } else {
                plan.hiddenApplications = tokens
            }
        }

        func clearAllSettings() {
            plan = ShieldPlan()
        }
    }

    private let store = Store()
    private let shared = FakeSharedStore()
    private let selection = TokenFixtures.selection(apps: [1])
    private let service: ScreenTimeService

    init() {
        shared.hideBlockedAppsEnabled = true
        service = ScreenTimeService(
            defaults: UserDefaults(suiteName: "hiding-\(UUID().uuidString)")!,
            shield: store,
            sharedStore: shared,
            activityCenter: FakeDeviceActivityCenter()
        )
    }

    private func block() -> Bool {
        service.blockAll(selection: selection, blockAllPreventsAppDelete: false)
    }

    @Test func repeatBlockAllRefreshesOnlyHidingAndDoesNotUnblock() {
        #expect(block())
        #expect(service.reconcile())
        #expect(store.hidingWrites.isEmpty)
        #expect(block())
        #expect(store.fullWrites == 1)
        #expect(store.hidingWrites == [selection.applicationTokens])
        #expect(store.plan.applications == selection.applicationTokens)
        #expect(service.unblockAll(blockAllPreventsAppDelete: false))
        #expect(service.reconcile())
        #expect(store.plan.hiddenApplications.isEmpty)
        #expect(store.plan.applications.isEmpty)
        #expect(store.hidingWrites.count == 1)
    }

    @Test func aDroppedWriteIsRepairedInBothDirections() {
        store.rejectedWrites = 1
        #expect(block())
        #expect(store.plan.hiddenApplications == selection.applicationTokens)
        store.rejectedWrites = 1
        #expect(service.unblockAll(blockAllPreventsAppDelete: false))
        #expect(store.plan.hiddenApplications.isEmpty)
        #expect(store.plan.applications.isEmpty)
        #expect(store.fullWrites == 2)
        #expect(store.hidingWrites == [selection.applicationTokens, []])
    }

    @Test func lockFailureNeverRefreshesAnOldSelection() {
        #expect(block())
        shared.lockURL = nil
        #expect(!block())
        #expect(store.fullWrites == 1)
        #expect(store.hidingWrites.isEmpty)
    }

    @Test func rejectedHidingGetsOneRetryWithTheShieldStillInPlace() {
        store.rejectedWrites = 2
        #expect(block())
        #expect(store.fullWrites == 1)
        #expect(store.hidingWrites == [selection.applicationTokens])
        #expect(store.plan.hiddenApplications.isEmpty)
        #expect(store.plan.applications == selection.applicationTokens)
        #expect(block())
        #expect(store.plan.hiddenApplications == selection.applicationTokens)
    }

    @Test func rejectedBlockDoesNotRetryHidingAnUnshieldedApp() {
        store.rejectedWrites = 2
        store.rejectShields = true
        #expect(block())
        #expect(store.hidingWrites.isEmpty)
    }

    @Test func noRefreshForCategoriesOrWhenHidingIsOff() {
        let category = TokenFixtures.selection(apps: [], categories: [1])
        for _ in 0..<2 {
            #expect(service.blockAll(selection: category, blockAllPreventsAppDelete: false))
        }
        shared.hideBlockedAppsEnabled = false
        #expect(block())
        #expect(block())
        #expect(store.hidingWrites.isEmpty)
        #expect(store.plan.hiddenApplications.isEmpty)
    }
}
