import FamilyControls
import Foundation

struct SelectionConstraint: Equatable {
    let selection: FamilyActivitySelection
    let customDomains: [String]
    let customDomainsEnabled: Bool

    var effectiveCustomDomains: [String] {
        customDomainsEnabled ? customDomains : []
    }

    var domains: Set<String> {
        Set(effectiveCustomDomains.compactMap(DomainNormalizer.normalize))
    }

    var isEmpty: Bool { selection.isEmpty && domains.isEmpty }

    func onlyAddsWebsites(to old: Self) -> Bool {
        customDomainsEnabled && old.customDomainsEnabled && selection == old.selection
            && domains.isStrictSuperset(of: old.domains)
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
