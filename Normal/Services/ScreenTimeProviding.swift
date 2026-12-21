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
    @discardableResult
    func enablePreventAppDelete() -> Bool
    @discardableResult
    func disablePreventAppDelete(_ proof: KeyProof) -> Bool
    @discardableResult
    func blockAll(
        selection: FamilyActivitySelection,
        customDomains: [String],
        blockAllPreventsAppDelete: Bool
    ) -> Bool
    @discardableResult
    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool
    @discardableResult
    func block(selection: FamilyActivitySelection, customDomains: [String]) -> Bool
    @discardableResult
    func unblock(selection: FamilyActivitySelection, customDomains: [String]) -> Bool
    @discardableResult
    func updateMainList(
        from old: FamilyActivitySelection,
        customDomains oldDomains: [String],
        to new: FamilyActivitySelection,
        customDomains newDomains: [String],
        addedBlockedAsOf addedDate: Date
    ) -> Bool
    @discardableResult
    func removeAllRestrictions() -> Bool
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
