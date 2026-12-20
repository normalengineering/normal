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

    func enablePreventAppDelete() {
        appDeleteDisabled = true
        checkInvariant()
    }

    func disablePreventAppDelete(_: KeyProof) {
        appDeleteDisabled = false
        checkInvariant()
    }

    func blockAll(
        selection _: FamilyActivitySelection,
        customDomains _: [String] = [],
        blockAllPreventsAppDelete: Bool
    ) {
        shieldActive = true
        if blockAllPreventsAppDelete {
            appDeleteDisabled = true
        }
        checkInvariant()
    }

    @discardableResult
    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool {
        shieldActive = false
        if blockAllPreventsAppDelete {
            appDeleteDisabled = false
        }
        checkInvariant()
        return true
    }

    func removeAllRestrictions() {
        shieldActive = false
        appDeleteDisabled = false
        checkInvariant()
    }

    func block(selection _: FamilyActivitySelection, customDomains _: [String] = []) {
        shieldActive = true
        checkInvariant()
    }

    @discardableResult
    func unblock(selection _: FamilyActivitySelection, customDomains _: [String] = []) -> Bool {
        checkInvariant()
        return true
    }

    @discardableResult
    func updateMainList(
        from _: FamilyActivitySelection,
        customDomains _: [String],
        to _: FamilyActivitySelection,
        customDomains _: [String],
        addedBlockedAsOf _: Date,
        unconfirmedRemovalBefore _: Date?,
        preservingPermanentSchedules _: [ScheduleDTO],
        at _: Date?
    ) -> Bool {
        true
    }

    @discardableResult
    func unblockRemovedFromMain(
        from _: FamilyActivitySelection,
        customDomains _: [String],
        to _: FamilyActivitySelection,
        customDomains _: [String],
        clearAppDeletion: Bool,
        appDeletionCutoff _: Date?,
        preservingPermanentSchedules _: [ScheduleDTO],
        at _: Date?
    ) -> Bool {
        if clearAppDeletion {
            appDeleteDisabled = false
        }
        return true
    }

    @discardableResult
    func clearCustomDomains(
        clearAppDeletion: Bool,
        appDeletionCutoff _: Date?,
        preservingPermanentSchedules _: [ScheduleDTO],
        at _: Date?
    ) -> Bool {
        if clearAppDeletion {
            appDeleteDisabled = false
        }
        return true
    }

    @discardableResult
    func preservePermanentSchedule(_: ScheduleDTO, at _: Date) -> Bool {
        true
    }

    @discardableResult
    func reconcile(
        preservingPermanentSchedules _: [ScheduleDTO],
        preservingCustomDomains _: Bool?,
        at _: Date?
    ) -> Bool {
        checkInvariant()
        return true
    }

    func activeShieldCount() -> Int {
        shieldActive ? 1 : 0
    }

    func blockedCount(selection _: FamilyActivitySelection?, customDomains _: [String]? = nil) -> Int {
        shieldActive ? 1 : 0
    }

    func blockStatus(selection _: FamilyActivitySelection?, customDomains _: [String]? = nil) -> BlockStatus {
        shieldActive ? .all : .none
    }
}
