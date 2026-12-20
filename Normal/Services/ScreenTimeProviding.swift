import FamilyControls
import Foundation

@MainActor
protocol ScreenTimeProviding: AnyObject {
    var authorizationState: AuthorizationState { get set }
    var lastUpdate: Date { get set }
    var isAppDeleteDisabled: Bool { get }
    var isAuthorizedNow: Bool { get }

    func notifyUpdate()
    func checkAuthorizationStatus() async
    func requestAuthorization() async
    func ensureAuthorized() async -> Bool
    func enablePreventAppDelete()
    func disablePreventAppDelete(_ proof: KeyProof)
    func blockAll(
        selection: FamilyActivitySelection,
        customDomains: [String],
        blockAllPreventsAppDelete: Bool
    )
    @discardableResult
    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool
    func block(selection: FamilyActivitySelection, customDomains: [String])
    @discardableResult
    func unblock(selection: FamilyActivitySelection, customDomains: [String]) -> Bool
    @discardableResult
    func updateMainList(
        from old: FamilyActivitySelection,
        customDomains oldDomains: [String],
        to new: FamilyActivitySelection,
        customDomains newDomains: [String],
        addedBlockedAsOf addedDate: Date,
        unconfirmedRemovalBefore: Date?,
        preservingPermanentSchedules: [ScheduleDTO],
        at date: Date?
    ) -> Bool
    @discardableResult
    func unblockRemovedFromMain(
        from old: FamilyActivitySelection,
        customDomains oldDomains: [String],
        to new: FamilyActivitySelection,
        customDomains newDomains: [String],
        clearAppDeletion: Bool,
        appDeletionCutoff: Date?,
        preservingPermanentSchedules: [ScheduleDTO],
        at date: Date?
    ) -> Bool
    @discardableResult
    func clearCustomDomains(
        clearAppDeletion: Bool,
        appDeletionCutoff: Date?,
        preservingPermanentSchedules: [ScheduleDTO],
        at date: Date?
    ) -> Bool
    @discardableResult
    func preservePermanentSchedule(_ previous: ScheduleDTO, at date: Date) -> Bool
    func removeAllRestrictions()
    @discardableResult
    func reconcile(
        preservingPermanentSchedules: [ScheduleDTO],
        preservingCustomDomains: Bool?,
        at date: Date?
    ) -> Bool
    func activeShieldCount() -> Int
    func blockedCount(selection: FamilyActivitySelection?, customDomains: [String]?) -> Int
    func blockStatus(selection: FamilyActivitySelection?, customDomains: [String]?) -> BlockStatus
}

extension ScreenTimeProviding {
    @discardableResult
    func reconcile(
        preservingPermanentSchedules: [ScheduleDTO] = [],
        at date: Date? = nil
    ) -> Bool {
        reconcile(
            preservingPermanentSchedules: preservingPermanentSchedules,
            preservingCustomDomains: nil,
            at: date
        )
    }

    @discardableResult
    func updateMainList(
        from old: FamilyActivitySelection,
        customDomains oldDomains: [String],
        to new: FamilyActivitySelection,
        customDomains newDomains: [String],
        addedBlockedAsOf addedDate: Date,
        unconfirmedRemovalBefore: Date? = nil
    ) -> Bool {
        updateMainList(
            from: old,
            customDomains: oldDomains,
            to: new,
            customDomains: newDomains,
            addedBlockedAsOf: addedDate,
            unconfirmedRemovalBefore: unconfirmedRemovalBefore,
            preservingPermanentSchedules: [],
            at: nil
        )
    }

    @discardableResult
    func unblockRemovedFromMain(
        from old: FamilyActivitySelection,
        customDomains oldDomains: [String],
        to new: FamilyActivitySelection,
        customDomains newDomains: [String],
        clearAppDeletion: Bool,
        appDeletionCutoff: Date? = nil
    ) -> Bool {
        unblockRemovedFromMain(
            from: old,
            customDomains: oldDomains,
            to: new,
            customDomains: newDomains,
            clearAppDeletion: clearAppDeletion,
            appDeletionCutoff: appDeletionCutoff,
            preservingPermanentSchedules: [],
            at: nil
        )
    }

    @discardableResult
    func clearCustomDomains(clearAppDeletion: Bool, appDeletionCutoff: Date?) -> Bool {
        clearCustomDomains(
            clearAppDeletion: clearAppDeletion,
            appDeletionCutoff: appDeletionCutoff,
            preservingPermanentSchedules: [],
            at: nil
        )
    }

    func ifAuthorized(_ action: @MainActor @escaping () -> Void) {
        Task {
            if await ensureAuthorized() {
                action()
            }
        }
    }
}
