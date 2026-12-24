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
    var preserveScheduleResult = true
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

    func enablePreventAppDelete() -> Bool {
        guard reconcileResult else { return false }
        enablePreventAppDeleteCalled = true
        return true
    }

    func disablePreventAppDelete(_: KeyProof) -> Bool {
        guard reconcileResult else { return false }
        disablePreventAppDeleteCalled = true
        return true
    }

    func blockAll(
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        blockAllPreventsAppDelete: Bool
    ) -> Bool {
        guard reconcileResult else { return false }
        blockAllCalled = true
        blockAllSelection = selection
        blockAllCustomDomains = customDomains
        self.blockAllPreventsAppDelete = blockAllPreventsAppDelete
        if blockAllPreventsAppDelete {
            enablePreventAppDeleteCalled = true
        }
        return true
    }

    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool {
        guard reconcileResult else { return false }
        unblockAllCalled = true
        unblockAllPreventsAppDelete = blockAllPreventsAppDelete
        if blockAllPreventsAppDelete {
            disablePreventAppDeleteCalled = true
        }
        return true
    }

    func removeAllRestrictions() -> Bool {
        guard reconcileResult else { return false }
        removeAllRestrictionsCalled = true
        disablePreventAppDeleteCalled = true
        return true
    }

    func block(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        guard reconcileResult else { return false }
        blockCalled = true
        blockSelection = selection
        blockCustomDomains = customDomains
        return true
    }

    func unblock(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        guard reconcileResult else { return false }
        unblockCalled = true
        unblockSelection = selection
        unblockCustomDomains = customDomains
        return true
    }

    func updateMainList(
        from _: SelectionConstraint,
        to _: SelectionConstraint,
        mainUnblockStart _: Date?,
        liftsAppDeletion _: Bool,
        preservingSchedules: [ScheduleDTO],
        at _: Date?
    ) -> Bool {
        guard preservingSchedules.isEmpty || preserveScheduleResult else {
            return false
        }
        return reconcileResult
    }

    @discardableResult
    func preserveSchedule(
        _: ScheduleDTO?,
        clearingUnblocksFor _: FamilyActivitySelection,
        customDomains _: [String],
        at _: Date
    ) -> Bool {
        preserveScheduleResult
    }

    @discardableResult
    func reconcile(at _: Date?) -> Bool {
        reconcileCallCount += 1
        return reconcileResult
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
