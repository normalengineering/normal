import FamilyControls
import Foundation
import SwiftData

@MainActor
struct MainSelectionEditor {
    let screenTime: ScreenTimeService
    let timers: TimedUnblockService
    let scheduleService: ScheduleService
    let schedules: [BlockSchedule]

    func canOpenPicker() -> Bool {
        timers.withLock { canEdit(at: timers.now) } == true
    }

    private func canEdit(at date: Date) -> Bool {
        screenTime.activeShieldCount() == 0
            && screenTime.reconcile(at: date)
            && screenTime.activeShieldCount() == 0
    }

    func save(_ main: SelectedApps, selection: FamilyActivitySelection, domains: [String], settings: Settings) -> Bool {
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
            let now = timers.now
            let timer = timers.activeStoredMainTimer(at: now)
            if timer == nil, timers.isMainUnblockActive {
                timers.clearStaleMainTimer()
            }
            guard new.onlyAddsWebsites(to: old) || canEdit(at: now) else { return false }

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

            screenTime.updateMainList(from: old, to: new, mainUnblockStart: timer?.effectiveStartDate, at: now)
            return true
        }
        if !disabled.isEmpty { scheduleService.stopAllMonitoring(disabled) }
        if !stopped.isEmpty { timers.stopMonitoring(activityNames: stopped) }
        return saved == true
    }
}
