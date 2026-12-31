import FamilyControls
import Foundation
import SwiftData

struct SelectionConstraint: Codable, Equatable {
    let selection: FamilyActivitySelection
    let customDomains: [String]
    let customDomainsEnabled: Bool

    var effectiveCustomDomains: [String] {
        customDomainsEnabled ? customDomains : []
    }

    var savedDomains: Set<String> {
        Set(customDomains.compactMap(DomainNormalizer.normalize))
    }

    var domains: Set<String> {
        customDomainsEnabled ? savedDomains : []
    }

    var isEmpty: Bool { selection.isEmpty && domains.isEmpty }

    func onlyAddsWebsites(to old: Self) -> Bool {
        customDomainsEnabled && old.customDomainsEnabled && selection == old.selection
            && domains.isStrictSuperset(of: old.domains)
    }

    func blockingError(for group: AppGroup) -> BlockIntentError? {
        if needsSync(selection: group.selection, customDomains: group.customDomains) {
            return .groupNeedsUpdate
        }
        if group.selection.isEmpty {
            guard !group.customDomains.isEmpty else { return .groupNeedsUpdate }
            if !customDomainsEnabled { return .websitesDisabled }
        }
        return nil
    }

    func needsSync(_ schedule: BlockSchedule) -> Bool {
        needsSync(selection: schedule.selection, customDomains: schedule.customDomains)
    }

    func needsSync(_ schedule: ScheduleDTO) -> Bool {
        guard let items = try? FamilyActivitySelection.fromData(schedule.selectionData) else { return false }
        return needsSync(selection: items, customDomains: schedule.customDomains)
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

extension SelectionConstraint {
    init(in context: ModelContext) throws {
        let enabled = try context.fetch(FetchDescriptor<Settings>()).first?.enableCustomDomains ?? false
        try self.init(in: context, customDomainsEnabled: enabled)
    }

    init(in context: ModelContext, customDomainsEnabled: Bool) throws {
        let main = try context.fetch(FetchDescriptor<SelectedApps>()).first
        self.init(main: main, customDomainsEnabled: customDomainsEnabled)
    }

    init(main: SelectedApps?, customDomainsEnabled: Bool) {
        self.init(
            selection: main?.selection ?? FamilyActivitySelection(),
            customDomains: main?.customDomains ?? [],
            customDomainsEnabled: customDomainsEnabled
        )
    }
}
