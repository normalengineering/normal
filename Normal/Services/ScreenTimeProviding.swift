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
    func updateMainList(
        from old: FamilyActivitySelection,
        customDomains oldDomains: [String],
        to new: FamilyActivitySelection,
        customDomains newDomains: [String],
        addedBlockedAsOf addedDate: Date
    )
    func removeAllRestrictions()
    @discardableResult
    func reconcile(at date: Date?) -> Bool
    func activeShieldCount() -> Int
    func blockStatus(selection: FamilyActivitySelection?, customDomains: [String]?) -> BlockStatus
    func hasActiveCustomDomainFilter() -> Bool
}

extension ScreenTimeProviding {
    @discardableResult
    func reconcile() -> Bool {
        reconcile(at: nil)
    }

    func ifAuthorized(_ action: @MainActor @escaping () -> Void) {
        Task {
            if await ensureAuthorized() {
                action()
            }
        }
    }
}
