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

        func applyAppRestrictions(_ next: ShieldPlan) {
            hidingWrites.append(next.hiddenApplications)
            if rejectedWrites > 0 {
                rejectedWrites -= 1
            } else {
                plan.hiddenApplications = next.hiddenApplications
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

    @Test func repeatedGroupAutomationRefreshesHidingOnlyForTheBlockedSelection() {
        let id = UUID()
        #expect(service.block(groupID: id, selection: selection))
        #expect(service.block(groupID: id, selection: selection))
        #expect(store.fullWrites == 1)
        #expect(store.hidingWrites == [selection.applicationTokens])
        #expect(store.plan.applications == selection.applicationTokens)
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

@MainActor
struct AppRestrictionsTests {
    private nonisolated final class Store: AppRestrictions {
        var shieldedTokens: Set<ApplicationToken> = [] {
            didSet { events.append("shield") }
        }
        var accepted: Set<ApplicationToken>?
        var events: [String] = []
        private var hidden: Set<ApplicationToken> = []
        var hiddenTokens: Set<ApplicationToken> {
            get { hidden }
            set {
                events.append("hide")
                hidden = accepted.map { newValue.intersection($0) } ?? newValue
            }
        }
    }

    private let selection = TokenFixtures.selection(apps: [1, 2])

    @Test func hiddenAppsStayCountedAndEligibleForUnblockWithoutAnAppShield() {
        let store = Store()
        let apps = selection.applicationTokens
        store.applyAppRestrictions(ShieldPlan(applications: apps, hiddenApplications: apps))
        #expect(store.events == ["hide"])
        #expect(store.shieldedTokens.isEmpty)
        var current = ShieldPlan()
        store.readAppRestrictions(into: &current)
        #expect(current.shieldedCount == 2)
        #expect(current.status(for: selection, customDomains: []) == .all)
        #expect(current.widgetBlockStatus(for: selection, customDomains: []) == .blocked)
        store.applyAppRestrictions(ShieldPlan())
        #expect(store.hiddenTokens.isEmpty)
        #expect(store.shieldedTokens.isEmpty)
    }

    @Test func shieldOnlyMissingAppsAndDropFallbackWhenHidingRecovers() {
        let store = Store()
        let apps = selection.applicationTokens
        let plan = ShieldPlan(applications: apps, hiddenApplications: apps)
        store.accepted = [TokenFixtures.app(1)]
        store.applyAppRestrictions(plan)
        #expect(store.shieldedTokens == [TokenFixtures.app(2)])
        var current = ShieldPlan()
        store.readAppRestrictions(into: &current)
        #expect(current.applications == apps)
        store.accepted = nil
        store.applyAppRestrictions(plan)
        #expect(store.hiddenTokens == apps)
        #expect(store.shieldedTokens.isEmpty)
    }

    @Test func turningHidingOffReplacesProtectionBeforeClearingIt() {
        let store = Store()
        let apps = selection.applicationTokens
        store.hiddenTokens = apps
        store.events = []
        store.applyAppRestrictions(ShieldPlan(applications: apps))
        #expect(store.events == ["shield", "hide"])
        #expect(store.shieldedTokens == apps)
        #expect(store.hiddenTokens.isEmpty)
    }

    @Test func anExistingDoubleBlockCountsOnceAndCanMoveToHideOnly() {
        let store = Store()
        let apps = selection.applicationTokens
        store.shieldedTokens = apps
        store.hiddenTokens = apps
        var current = ShieldPlan()
        store.readAppRestrictions(into: &current)
        #expect(current.shieldedCount == 2)
        store.applyAppRestrictions(current)
        #expect(store.hiddenTokens == apps)
        #expect(store.shieldedTokens.isEmpty)
    }
}
