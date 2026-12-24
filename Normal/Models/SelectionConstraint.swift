import FamilyControls
import Foundation

struct SelectionConstraint: Equatable {
    let selection: FamilyActivitySelection
    let customDomains: [String]
    let customDomainsEnabled: Bool

    var effectiveCustomDomains: [String] {
        customDomainsEnabled ? customDomains : []
    }

    func constrain(
        _ otherSelection: FamilyActivitySelection,
        previous: FamilyActivitySelection? = nil,
        confirmedRemovals: FamilyActivitySelection? = nil
    ) -> FamilyActivitySelection {
        var result = otherSelection
        result.applicationTokens = Self.constrain(
            otherSelection.applicationTokens,
            main: selection.applicationTokens,
            previous: previous?.applicationTokens,
            confirmedRemovals: confirmedRemovals?.applicationTokens
        )
        result.webDomainTokens = Self.constrain(
            otherSelection.webDomainTokens,
            main: selection.webDomainTokens,
            previous: previous?.webDomainTokens,
            confirmedRemovals: confirmedRemovals?.webDomainTokens
        )
        result.categoryTokens = Self.constrain(
            otherSelection.categoryTokens,
            main: selection.categoryTokens,
            previous: previous?.categoryTokens,
            confirmedRemovals: confirmedRemovals?.categoryTokens
        )
        return result
    }

    func intersect(_ otherDomains: [String]) -> [String] {
        CustomDomains.subset(otherDomains, of: effectiveCustomDomains)
    }

    func needsSync(selection otherSelection: FamilyActivitySelection, customDomains otherDomains: [String]) -> Bool {
        if !otherSelection.isSubset(of: selection) {
            return true
        }
        if customDomainsEnabled, CustomDomains.needsResync(otherDomains, main: customDomains) {
            return true
        }
        return false
    }

    private static func constrain<T: Hashable>(
        _ scheduleTokens: Set<T>,
        main: Set<T>,
        previous: Set<T>?,
        confirmedRemovals: Set<T>?
    ) -> Set<T> {
        guard !main.isEmpty else { return [] }
        let baseline = previous.map { $0.intersection(scheduleTokens) } ?? []
        let retained = confirmedRemovals.map { baseline.subtracting($0) } ?? baseline
        return retained.union(scheduleTokens.intersection(main))
    }
}

extension SelectedApps {
    func effectiveConstraint(customDomainsEnabled: Bool) -> SelectionConstraint {
        SelectionConstraint(
            selection: selection,
            customDomains: customDomains,
            customDomainsEnabled: customDomainsEnabled
        )
    }
}
