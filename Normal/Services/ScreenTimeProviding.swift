import FamilyControls
import Foundation

@MainActor
protocol ScreenTimeProviding: AnyObject {
    var authorizationState: AuthorizationState { get set }
    var lastUpdate: Date { get set }
    var blockCheckID: UUID? { get set }
    var isAppDeleteDisabled: Bool { get }
    var isAuthorizedNow: Bool { get }

    func notifyUpdate()
    func checkAuthorizationStatus() async
    func requestAuthorization() async
    func ensureAuthorized() async -> Bool
    func enablePreventAppDelete() -> Bool
    func disablePreventAppDelete(_ proof: KeyProof) -> Bool
    func blockAll(
        selection: FamilyActivitySelection,
        customDomains: [String],
        blockAllPreventsAppDelete: Bool
    ) -> Bool
    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool
    func block(groupID: UUID, selection: FamilyActivitySelection, customDomains: [String]) -> Bool
    func unblock(selection: FamilyActivitySelection, customDomains: [String]) -> Bool
    func updateMainList(_ edit: SelectionEdit, at date: Date, through cutoff: Date) -> Bool
    func removeAllRestrictions() -> Bool
    @discardableResult
    func reconcile(at date: Date?) -> Bool
    func activeShieldCount() -> Int
    func blockStatus(selection: FamilyActivitySelection?, customDomains: [String]?) -> BlockStatus
}

extension ScreenTimeProviding {
    var isCheckingBlocks: Bool {
        get { blockCheckID == nil }
        set {
            guard newValue != isCheckingBlocks else { return }
            blockCheckID = newValue ? nil : UUID()
        }
    }

    @discardableResult
    func reconcile() -> Bool {
        reconcile(at: nil)
    }

    func reconcileForEditing(at date: Date, onFailure: () -> Void = {}) -> Bool {
        guard reconcile(at: date) else {
            onFailure()
            return false
        }
        return activeShieldCount() == 0
    }

    func ifAuthorized(_ action: @MainActor @escaping () -> Void) {
        Task {
            if await ensureAuthorized() {
                action()
            }
        }
    }
}
