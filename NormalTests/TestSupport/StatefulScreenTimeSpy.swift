import FamilyControls
import Foundation

@testable import Normal

@MainActor
final class StatefulScreenTimeSpy: ScreenTimeProviding {
    var authorizationState: AuthorizationState = .authorized
    var lastUpdate: Date = .now

    private(set) var shieldActive = false
    private(set) var appDeleteDisabled = false

    private(set) var invariantViolated = false

    var isAppDeleteDisabled: Bool {
        appDeleteDisabled
    }

    var isAuthorizedNow: Bool {
        authorizationState == .authorized
    }

    private func checkInvariant() {
        if appDeleteDisabled, !shieldActive {
            invariantViolated = true
        }
    }

    func notifyUpdate() {
        lastUpdate = .now
    }

    func checkAuthorizationStatus() async {}
    func requestAuthorization() async {
        authorizationState = .authorized
    }

    func ensureAuthorized() async -> Bool {
        true
    }

    func enablePreventAppDelete() -> Bool {
        appDeleteDisabled = true
        checkInvariant()
        return true
    }

    func disablePreventAppDelete(_: KeyProof) -> Bool {
        appDeleteDisabled = false
        checkInvariant()
        return true
    }

    func blockAll(
        selection _: FamilyActivitySelection,
        customDomains _: [String] = [],
        blockAllPreventsAppDelete: Bool
    ) -> Bool {
        shieldActive = true
        if blockAllPreventsAppDelete {
            appDeleteDisabled = true
        }
        checkInvariant()
        return true
    }

    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool {
        shieldActive = false
        if blockAllPreventsAppDelete {
            appDeleteDisabled = false
        }
        checkInvariant()
        return true
    }

    func removeAllRestrictions() -> Bool {
        shieldActive = false
        appDeleteDisabled = false
        checkInvariant()
        return true
    }

    func block(selection _: FamilyActivitySelection, customDomains _: [String] = []) -> Bool {
        shieldActive = true
        checkInvariant()
        return true
    }

    func unblock(selection _: FamilyActivitySelection, customDomains _: [String] = []) -> Bool {
        checkInvariant()
        return true
    }

    func updateMainList(
        from _: SelectionConstraint,
        to _: SelectionConstraint,
        mainUnblockStart _: Date?,
        liftsAppDeletion _: Bool,
        preservingSchedules _: [ScheduleDTO],
        at _: Date?
    ) -> Bool {
        true
    }

    @discardableResult
    func preserveSchedule(
        _: ScheduleDTO?,
        clearingUnblocksFor _: FamilyActivitySelection,
        customDomains _: [String],
        at _: Date
    ) -> Bool {
        true
    }

    @discardableResult
    func reconcile(at _: Date?) -> Bool {
        checkInvariant()
        return true
    }

    func activeShieldCount() -> Int {
        shieldActive ? 1 : 0
    }

    func hasActiveCustomDomainFilter() -> Bool {
        false
    }

    func blockStatus(selection _: FamilyActivitySelection?, customDomains _: [String]? = nil) -> BlockStatus {
        shieldActive ? .all : .none
    }
}
