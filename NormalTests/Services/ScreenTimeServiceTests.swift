import FamilyControls
import Foundation
import Testing

@testable import Normal

@MainActor
struct ScreenTimeServiceTests {
    private func makeService(sharedStore: FakeSharedStore = FakeSharedStore()) -> (ScreenTimeService, InMemoryShieldStore) {
        let shields = InMemoryShieldStore(startBlocked: false)
        let service = ScreenTimeService(
            defaults: UserDefaults(suiteName: "screen-time-\(UUID().uuidString)")!,
            shield: shields,
            sharedStore: sharedStore,
            activityCenter: FakeDeviceActivityCenter()
        )
        return (service, shields)
    }

    private func leftoverShields() -> ShieldPlan {
        var plan = ShieldPlan()
        plan.formUnion(TokenFixtures.selection(apps: [1, 2], categories: [1], webDomains: [1]), customDomains: ["example.com"])
        plan.hiddenApplications = [TokenFixtures.app(1), TokenFixtures.app(2)]
        plan.denyAppRemoval = true
        return plan
    }

    private func sharedStoreWithEveryFeatureOn() -> FakeSharedStore {
        let store = FakeSharedStore()
        store.setCustomDomainsEnabled(true)
        store.setHideBlockedAppsEnabled(true)
        return store
    }

    @Test func blockAllWithSettingOnPreventsAppDelete() {
        let (service, shields) = makeService()
        service.blockAll(selection: TokenFixtures.selection(apps: [1]), blockAllPreventsAppDelete: true)
        #expect(shields.currentShields().applications == [TokenFixtures.app(1)])
        #expect(service.isAppDeleteDisabled)
    }

    @Test func blockAllWithSettingOffLeavesAppDeleteUntouched() {
        let (service, shields) = makeService()
        service.enablePreventAppDelete()
        service.blockAll(selection: TokenFixtures.selection(apps: [1]), blockAllPreventsAppDelete: false)
        #expect(shields.currentShields().applications == [TokenFixtures.app(1)])
        #expect(service.isAppDeleteDisabled)
    }

    @Test func unblockAllWithSettingOnAllowsAppDelete() {
        let (service, shields) = makeService()
        service.blockAll(selection: TokenFixtures.selection(apps: [1]), blockAllPreventsAppDelete: true)
        service.unblockAll(blockAllPreventsAppDelete: true)
        #expect(shields.currentShields().applications.isEmpty)
        #expect(!service.isAppDeleteDisabled)
    }

    @Test func unblockAllWithSettingOffLeavesAppDeleteUntouched() {
        let (service, shields) = makeService()
        service.blockAll(selection: TokenFixtures.selection(apps: [1]), blockAllPreventsAppDelete: true)
        service.unblockAll(blockAllPreventsAppDelete: false)
        #expect(shields.currentShields().applications.isEmpty)
        #expect(service.isAppDeleteDisabled)
    }

    @Test func adultContentFilterFollowsTheSetting() {
        let (service, shields) = makeService()
        service.blockAdultContent()
        #expect(shields.currentShields().blocksAdultContent)
        #expect(service.isAdultContentBlocked)
        service.allowAdultContent(KeyProof(keyGroupID: nil))
        #expect(!shields.currentShields().blocksAdultContent)
        #expect(!service.isAdultContentBlocked)
    }

    @Test func groupKeyCannotTurnOffAppWideProtections() {
        let (service, shields) = makeService()
        service.enablePreventAppDelete()
        service.blockAdultContent()
        let groupProof = KeyProof(keyGroupID: UUID())

        service.disablePreventAppDelete(groupProof)
        service.allowAdultContent(groupProof)

        #expect(service.isAppDeleteDisabled)
        #expect(shields.currentShields().blocksAdultContent)

        service.disablePreventAppDelete(KeyProof(keyGroupID: nil))
        #expect(!service.isAppDeleteDisabled)
    }

    @Test func adultContentFilterIsIndependentOfBlockAll() {
        let (service, shields) = makeService()
        service.blockAdultContent()
        #expect(service.activeShieldCount() == 0)

        service.blockAll(selection: TokenFixtures.selection(apps: [1]), blockAllPreventsAppDelete: true)
        service.unblockAll(blockAllPreventsAppDelete: true)

        #expect(shields.currentShields().blocksAdultContent)
        #expect(service.activeShieldCount() == 0)
    }

    @Test func removeAllRestrictionsLiftsAdultContentFilter() {
        let (service, shields) = makeService()
        service.blockAdultContent()
        service.blockAll(selection: TokenFixtures.selection(apps: [1]), blockAllPreventsAppDelete: true)

        service.removeAllRestrictions()
        service.reconcile()

        #expect(shields.currentShields().applications.isEmpty)
        #expect(!service.isAppDeleteDisabled)
        #expect(!shields.currentShields().blocksAdultContent)
    }

    @Test func hidingBlockedAppsFollowsTheBlockedApps() {
        let (service, shields) = makeService()
        service.setHidingBlockedApps(true)
        #expect(service.isHidingBlockedApps)
        #expect(shields.currentShields().hiddenApplications.isEmpty)

        service.blockAll(selection: TokenFixtures.selection(apps: [1, 2]), blockAllPreventsAppDelete: false)
        #expect(shields.currentShields().hiddenApplications == [TokenFixtures.app(1), TokenFixtures.app(2)])

        service.unblock(selection: TokenFixtures.selection(apps: [2]))
        #expect(shields.currentShields().hiddenApplications == [TokenFixtures.app(1)])

        service.unblockAll(blockAllPreventsAppDelete: false)
        #expect(shields.currentShields().hiddenApplications.isEmpty)
    }

    @Test func turningOffHidingKeepsAppsBlocked() {
        let (service, shields) = makeService()
        service.setHidingBlockedApps(true)
        service.blockAll(selection: TokenFixtures.selection(apps: [1]), blockAllPreventsAppDelete: false)

        service.setHidingBlockedApps(false)

        #expect(!service.isHidingBlockedApps)
        #expect(shields.currentShields().hiddenApplications.isEmpty)
        #expect(shields.currentShields().applications == [TokenFixtures.app(1)])
    }

    @Test func blockStatusReflectsTheReconciledShield() {
        let (service, _) = makeService()
        service.blockAll(selection: TokenFixtures.selection(apps: [1, 2]), blockAllPreventsAppDelete: false)
        service.unblock(selection: TokenFixtures.selection(apps: [2]))

        #expect(service.blockStatus(selection: TokenFixtures.selection(apps: [1])) == .all)
        #expect(service.blockStatus(selection: TokenFixtures.selection(apps: [1, 2])) == .some)
        #expect(service.blockStatus(selection: TokenFixtures.selection(apps: [2])) == .none)
        #expect(service.activeShieldCount() == 1)
    }

    @Test func activeShieldCountScopesToSelectionAndCustomDomains() {
        let shared = FakeSharedStore()
        shared.setCustomDomainsEnabled(true)
        let (service, _) = makeService(sharedStore: shared)
        service.blockAll(
            selection: TokenFixtures.selection(apps: [1, 2], categories: [1, 2], webDomains: [1, 2]),
            customDomains: ["a.com", "b.com"],
            blockAllPreventsAppDelete: false
        )

        #expect(service.activeShieldCount() == 8)
        #expect(
            service.activeShieldCount(
                selection: TokenFixtures.selection(apps: [2, 3], categories: [2, 3], webDomains: [2, 3]),
                customDomains: ["b.com", "c.com"]
            ) == 4
        )
    }

    @Test func isCustomDomainShieldedMatchesNormalizedDomainsIndividually() {
        let shared = FakeSharedStore()
        shared.setCustomDomainsEnabled(true)
        let (service, _) = makeService(sharedStore: shared)
        service.blockAll(
            selection: FamilyActivitySelection(),
            customDomains: ["a.com"],
            blockAllPreventsAppDelete: false
        )

        #expect(service.isCustomDomainShielded("WWW.A.COM"))
        #expect(!service.isCustomDomainShielded("b.com"))
    }

    @Test func freshStartClearsWhatAPreviousInstallLeftBlocked() {
        let (service, shields) = makeService(sharedStore: sharedStoreWithEveryFeatureOn())
        shields.apply(leftoverShields())

        service.startFresh()

        #expect(shields.currentShields().shieldedCount == 0)
        #expect(shields.currentShields().hiddenApplications.isEmpty)
        #expect(!service.isAppDeleteDisabled)
    }

    @Test func freshStartClearsLeftoversThatComeBackLater() {
        let (service, shields) = makeService(sharedStore: sharedStoreWithEveryFeatureOn())
        service.startFresh()
        shields.apply(leftoverShields())

        service.reconcile()

        #expect(shields.currentShields().shieldedCount == 0)
        #expect(shields.currentShields().hiddenApplications.isEmpty)
        #expect(!service.isAppDeleteDisabled)
    }

    @Test func withoutAFreshStartExistingBlocksAreKept() {
        let (service, shields) = makeService(sharedStore: sharedStoreWithEveryFeatureOn())
        shields.apply(leftoverShields())

        service.reconcile()

        #expect(shields.currentShields() == leftoverShields())
        #expect(service.isAppDeleteDisabled)
    }

    @Test func notifyUpdateIncrementsCount() {
        let s = FakeScreenTimeService()
        s.notifyUpdate()
        s.notifyUpdate()
        #expect(s.notifyUpdateCallCount == 2)
    }

    @Test func ensureAuthorizedReturnsTrueIfAlready() async {
        let s = FakeScreenTimeService()
        s.authorizationState = .authorized
        #expect(await s.ensureAuthorized())
    }

    @Test func ensureAuthorizedRequestsAndAuthorizes() async {
        let s = FakeScreenTimeService()
        s.authorizationState = .notAuthorized
        #expect(await s.ensureAuthorized())
        #expect(s.authorizationState == .authorized)
    }
}
