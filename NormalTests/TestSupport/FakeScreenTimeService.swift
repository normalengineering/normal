import FamilyControls
import Foundation
import Observation

@testable import Normal

@MainActor
@Observable
final class FakeScreenTimeService: ScreenTimeProviding {
    var authorizationState: AuthorizationState = .notAuthorized
    var lastUpdate: Date = .now

    var blockAllCalled = false
    var blockAllSelection: FamilyActivitySelection?
    var blockAllCustomDomains: [String]?
    var blockAllPreventsAppDelete: Bool?
    var unblockAllCalled = false
    var unblockAllPreventsAppDelete: Bool?
    var removeAllRestrictionsCalled = false
    var blockCalled = false
    var blockSelection: FamilyActivitySelection?
    var blockCustomDomains: [String]?
    var unblockCalled = false
    var unblockSelection: FamilyActivitySelection?
    var unblockCustomDomains: [String]?
    var reconcileCallCount = 0
    var reconcileResult = true
    var reconcileResults: [Bool] = []
    var reconcileDates: [Date?] = []
    var enablePreventAppDeleteCalled = false
    var disablePreventAppDeleteCalled = false
    var notifyUpdateCallCount = 0

    var stubBlockStatus: BlockStatus = .none
    var stubActiveShieldCount: Int = 0
    var stubIsAppDeleteDisabled: Bool = false
    var stubIsAuthorizedNow: Bool = true

    var isAppDeleteDisabled: Bool {
        stubIsAppDeleteDisabled
    }

    var isAuthorizedNow: Bool {
        stubIsAuthorizedNow
    }

    func notifyUpdate() {
        notifyUpdateCallCount += 1
        lastUpdate = .now
    }

    func checkAuthorizationStatus() async {}

    func requestAuthorization() async {
        authorizationState = .authorized
    }

    func ensureAuthorized() async -> Bool {
        if authorizationState == .authorized {
            return true
        }
        await requestAuthorization()
        return authorizationState == .authorized
    }

    func enablePreventAppDelete() {
        enablePreventAppDeleteCalled = true
    }

    func disablePreventAppDelete(_: KeyProof) {
        disablePreventAppDeleteCalled = true
    }

    func blockAll(
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        blockAllPreventsAppDelete: Bool
    ) {
        blockAllCalled = true
        blockAllSelection = selection
        blockAllCustomDomains = customDomains
        self.blockAllPreventsAppDelete = blockAllPreventsAppDelete
        if blockAllPreventsAppDelete {
            enablePreventAppDelete()
        }
    }

    @discardableResult
    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool {
        unblockAllCalled = true
        unblockAllPreventsAppDelete = blockAllPreventsAppDelete
        guard reconcileResult else { return false }
        if blockAllPreventsAppDelete {
            disablePreventAppDeleteCalled = true
        }
        return true
    }

    func removeAllRestrictions() {
        removeAllRestrictionsCalled = true
        disablePreventAppDeleteCalled = true
    }

    func block(selection: FamilyActivitySelection, customDomains: [String] = []) {
        blockCalled = true
        blockSelection = selection
        blockCustomDomains = customDomains
    }

    @discardableResult
    func unblock(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        unblockCalled = true
        unblockSelection = selection
        unblockCustomDomains = customDomains
        return reconcileResult
    }

    func updateMainList(
        from _: FamilyActivitySelection,
        customDomains _: [String],
        to _: FamilyActivitySelection,
        customDomains _: [String],
        addedBlockedAsOf _: Date
    ) {}

    @discardableResult
    func reconcile(at date: Date?) -> Bool {
        reconcileCallCount += 1
        reconcileDates.append(date)
        return reconcileResults.isEmpty ? reconcileResult : reconcileResults.removeFirst()
    }

    func activeShieldCount() -> Int {
        stubActiveShieldCount
    }

    func hasActiveCustomDomainFilter() -> Bool {
        false
    }

    func blockStatus(selection _: FamilyActivitySelection?, customDomains _: [String]? = nil) -> BlockStatus {
        stubBlockStatus
    }
}
