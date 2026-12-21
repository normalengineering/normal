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

    private func nextReconcileResult() -> Bool {
        reconcileResults.isEmpty ? reconcileResult : reconcileResults.removeFirst()
    }

    @discardableResult
    func enablePreventAppDelete() -> Bool {
        guard nextReconcileResult() else { return false }
        enablePreventAppDeleteCalled = true
        return true
    }

    @discardableResult
    func disablePreventAppDelete(_: KeyProof) -> Bool {
        guard nextReconcileResult() else { return false }
        disablePreventAppDeleteCalled = true
        return true
    }

    @discardableResult
    func blockAll(
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        blockAllPreventsAppDelete: Bool
    ) -> Bool {
        guard nextReconcileResult() else { return false }
        blockAllCalled = true
        blockAllSelection = selection
        blockAllCustomDomains = customDomains
        self.blockAllPreventsAppDelete = blockAllPreventsAppDelete
        if blockAllPreventsAppDelete {
            enablePreventAppDeleteCalled = true
        }
        return true
    }

    @discardableResult
    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool {
        guard nextReconcileResult() else { return false }
        unblockAllCalled = true
        unblockAllPreventsAppDelete = blockAllPreventsAppDelete
        if blockAllPreventsAppDelete {
            disablePreventAppDeleteCalled = true
        }
        return true
    }

    @discardableResult
    func removeAllRestrictions() -> Bool {
        guard nextReconcileResult() else { return false }
        removeAllRestrictionsCalled = true
        disablePreventAppDeleteCalled = true
        return true
    }

    @discardableResult
    func block(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        guard nextReconcileResult() else { return false }
        blockCalled = true
        blockSelection = selection
        blockCustomDomains = customDomains
        return true
    }

    @discardableResult
    func unblock(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        guard nextReconcileResult() else { return false }
        unblockCalled = true
        unblockSelection = selection
        unblockCustomDomains = customDomains
        return true
    }

    @discardableResult
    func updateMainList(
        from _: FamilyActivitySelection,
        customDomains _: [String],
        to _: FamilyActivitySelection,
        customDomains _: [String],
        addedBlockedAsOf _: Date
    ) -> Bool {
        nextReconcileResult()
    }

    @discardableResult
    func reconcile(at date: Date?) -> Bool {
        reconcileCallCount += 1
        reconcileDates.append(date)
        return nextReconcileResult()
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
