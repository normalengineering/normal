import FamilyControls
import Foundation
import SwiftData

@MainActor
struct MainSelectionEditor {
    let screenTime: any ScreenTimeProviding
    let timers: TimedUnblockService

    func canOpenPicker() -> Bool {
        timers.withLock { canEdit(at: timers.now) } == true
    }

    private func canEdit(at date: Date) -> Bool {
        screenTime.activeShieldCount() == 0
            && screenTime.reconcile(at: date)
            && screenTime.activeShieldCount() == 0
    }

    func save(_ main: SelectedApps, selection: FamilyActivitySelection, domains: [String], settings: Settings) -> Bool {
        let old = main.effectiveConstraint(customDomainsEnabled: settings.enableCustomDomains)
        let new = SelectionConstraint(
            selection: selection,
            customDomains: domains,
            customDomainsEnabled: settings.enableCustomDomains
        )
        guard new != old else { return true }
        guard let data = try? selection.toData() else { return false }
        var stopped: [String] = []
        let saved = timers.withLock {
            let now = timers.now
            let timer = timers.activeStoredMainTimer(at: now)
            if timer == nil, timers.isMainUnblockActive {
                timers.clearStaleMainTimer()
            }
            guard new.onlyAddsWebsites(to: old) || canEdit(at: now) else { return false }

            let previousUpdate = main.lastUpdated
            main.selection = selection
            main.customDomains = domains
            main.lastUpdated = now
            do {
                try main.modelContext?.save()
            } catch {
                main.selection = old.selection
                main.customDomains = old.customDomains
                main.lastUpdated = previousUpdate
                return false
            }

            if let timer {
                if new.isEmpty {
                    if let name = timers.clearStoredMainTimer() { stopped.append(name) }
                } else {
                    timers.persistMainSelection(selectionData: data, customDomains: new.effectiveCustomDomains, matching: timer)
                }
            }

            return screenTime.updateMainList(from: old, to: new, mainUnblockStart: timer?.effectiveStartDate, at: now)
        }
        if !stopped.isEmpty { timers.stopMonitoring(activityNames: stopped) }
        return saved == true
    }
}
