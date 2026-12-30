import FamilyControls
import Foundation
import SwiftData

@MainActor
struct MainSelectionEditor {
    let screenTime: ScreenTimeService
    let timers: TimedUnblockService
    let scheduleService: ScheduleService
    let schedules: [BlockSchedule]
    let hasEditAccess: () -> Bool

    func canOpenPicker() -> Bool {
        timers.withLock {
            scheduleService.recoverPendingEdits(screenTimeService: screenTime) && canEdit(at: timers.now)
        } == true
    }

    private func canEdit(at date: Date) -> Bool {
        screenTime.reconcileForEditing(at: date) && hasEditAccess()
    }

    func save(
        _ main: SelectedApps, selection: FamilyActivitySelection, domains: [String], settings: Settings
    ) -> Bool {
        let new = SelectionConstraint(
            selection: selection,
            customDomains: domains,
            customDomainsEnabled: settings.enableCustomDomains
        )
        return apply(new, main: main, settings: settings)
    }

    func setCustomDomainsEnabled(_ enabled: Bool, main: SelectedApps?, settings: Settings) -> Bool {
        let new = SelectionConstraint(main: main, customDomainsEnabled: enabled)
        return apply(new, main: main, settings: settings)
    }

    private func apply(_ new: SelectionConstraint, main: SelectedApps?, settings: Settings) -> Bool {
        let old = SelectionConstraint(main: main, customDomainsEnabled: settings.enableCustomDomains)
        guard new != old else { return true }
        guard let data = try? new.selection.toData() else { return false }
        var stopped: [String] = []
        var disabled: [BlockSchedule] = []
        let saved = timers.withLock {
            guard scheduleService.recoverPendingEdits(screenTimeService: screenTime) else { return false }
            let now = timers.now
            let timer = timers.activeStoredMainTimer(at: now)
            if timer == nil, timers.isMainUnblockActive {
                timers.clearStaleMainTimer()
            }
            if new.onlyAddsWebsites(to: old) {
                guard screenTime.reconcile(at: now) else { return false }
            } else {
                guard canEdit(at: now) else { return false }
            }

            let inherited = inheritedBlockAll(from: old, to: new, duringMainBreak: timer != nil, at: now)
            let previousUpdate = main?.lastUpdated
            let listChanged = new.selection != old.selection || new.customDomains != old.customDomains
            if listChanged {
                main?.selection = new.selection
                main?.customDomains = new.customDomains
                main?.lastUpdated = now
            }
            settings.enableCustomDomains = new.customDomainsEnabled
            do {
                disabled = try scheduleService.saveSelection(
                    new, replacing: old, schedules: schedules, in: main?.modelContext ?? settings.modelContext,
                    screenTimeService: screenTime, at: now
                )
            } catch {
                if listChanged, let main, let previousUpdate {
                    main.selection = old.selection
                    main.customDomains = old.customDomains
                    main.lastUpdated = previousUpdate
                }
                settings.enableCustomDomains = old.customDomainsEnabled
                return false
            }

            if let timer {
                if new.isEmpty {
                    if let name = timers.clearStoredMainTimer() { stopped.append(name) }
                } else {
                    timers.persistMainSelection(selectionData: data, customDomains: new.effectiveCustomDomains, matching: timer)
                }
            }

            if !new.onlyAddsWebsites(to: old) {
                stopped += timers.pruneGroupTimers(from: old, to: new, at: now)
            }
            return screenTime.updateMainList(from: old, to: new, inherited: inherited, at: now)
        }
        if !disabled.isEmpty { scheduleService.stopAllMonitoring(disabled) }
        if !stopped.isEmpty { timers.stopMonitoring(activityNames: stopped) }
        return saved == true
    }

    private func inheritedBlockAll(
        from old: SelectionConstraint, to new: SelectionConstraint, duringMainBreak: Bool, at date: Date
    ) -> ShieldPlan {
        let added = new.selection.subtracting(old.selection)
        let domains = new.domains.subtracting(old.savedDomains)
        let removed = old.selection.subtracting(new.selection)
        guard !added.isEmpty || !domains.isEmpty, duringMainBreak || !removed.isEmpty else { return ShieldPlan() }

        let held = screenTime.blockAllItems(in: old, at: date)
        let includeAdditions = duringMainBreak && held.shieldedCount > 0
        func inherits<T>(_ removed: Set<T>, from blocked: Set<T>) -> Bool {
            removed.isEmpty ? includeAdditions : !removed.isDisjoint(with: blocked)
        }

        return ShieldPlan(
            applications: inherits(removed.applicationTokens, from: held.applications) ? added.applicationTokens : [],
            webDomains: inherits(removed.webDomainTokens, from: held.webDomains) ? added.webDomainTokens : [],
            categories: inherits(removed.categoryTokens, from: held.categories) ? added.categoryTokens : [],
            customDomains: includeAdditions ? domains : []
        )
    }
}
