import FamilyControls
import ManagedSettings

protocol ShieldStoring: ShieldApplying {
    func clearAllSettings()
}

extension ShieldStoring {
    var denyAppRemoval: Bool {
        currentShields().denyAppRemoval ?? false
    }

    func shieldedCount() -> Int {
        currentShields().shieldedCount
    }

    func status(for selection: FamilyActivitySelection?, customDomains: [String]?) -> BlockStatus {
        currentShields().status(for: selection, customDomains: customDomains)
    }

    func isShielded(_ token: SelectedTokenKind) -> Bool {
        currentShields().isShielded(token)
    }

}

extension ShieldPlan {
    var shieldedCount: Int {
        applications.count + webDomains.count + categories.count + customDomains.count
    }

    func status(for selection: FamilyActivitySelection?, customDomains domains: [String]?) -> BlockStatus {
        guard let selection else { return .none }
        return switch widgetBlockStatus(for: selection, customDomains: domains ?? []) {
        case .blocked: .all
        case .partial: .some
        case .unblocked: .none
        }
    }

    func isShielded(_ token: SelectedTokenKind) -> Bool {
        switch token {
        case .application(let t): applications.contains(t)
        case .webDomain(let t): webDomains.contains(t)
        case .category(let t): categories.contains(t)
        }
    }
}

final class ManagedSettingsShieldStore: ShieldStoring {
    private let store = ManagedSettingsStore()

    func currentShields() -> ShieldPlan {
        store.currentShields()
    }

    func apply(_ plan: ShieldPlan) {
        store.apply(plan)
    }

    func replaceHiddenApplications(_ tokens: Set<ApplicationToken>) {
        store.replaceHiddenApplications(tokens)
    }

    func clearAllSettings() {
        store.clearAllSettings()
    }
}

final class InMemoryShieldStore: ShieldStoring {
    private var plan = ShieldPlan()

    init(startBlocked: Bool = UITestSupport.startBlocked) {
        guard startBlocked else { return }
        plan.formUnion(UITestSupport.mainSelection, customDomains: UITestSupport.mainCustomDomains)
        plan.denyAppRemoval = true
    }

    func currentShields() -> ShieldPlan {
        plan
    }

    func apply(_ plan: ShieldPlan) {
        let denyAppRemoval = plan.denyAppRemoval ?? self.plan.denyAppRemoval
        self.plan = plan
        self.plan.denyAppRemoval = denyAppRemoval
    }

    func replaceHiddenApplications(_ tokens: Set<ApplicationToken>) {
        plan.hiddenApplications = tokens
    }

    func clearAllSettings() {
        plan = ShieldPlan()
    }
}
