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
        guard recoverIfNeeded() else { return false }
        return timers.withLock { canEdit(at: timers.now) } == true
    }

    private func recoverIfNeeded() -> Bool {
        Self.recoverPendingEdits(screenTime: screenTime, timers: timers, scheduleService: scheduleService)
    }

    @discardableResult
    static func recoverPendingEdits(
        screenTime: ScreenTimeService, timers: TimedUnblockService, scheduleService: ScheduleService
    ) -> Bool {
        guard let pending = scheduleService.pendingEdits else { return true }
        var stopped: [String] = []
        let recovered = try? timers.withLock {
            try pending.recoverGroup(in: timers.sharedStore, screenTime: screenTime, at: timers.now) { id in
                let name = timers.clearStoredGroupTimer(groupId: id) ?? SharedConstants.groupTimedUnblockActivityName(for: id)
                stopped.append(name)
            }
            guard scheduleService.recoverPendingEdits(screenTimeService: screenTime) else { return false }
            guard let edit = try pending.selection.read() else { return true }
            let reader = ModelContext(pending.container)
            let current = try SelectionConstraint(in: reader)
            guard current == edit.target else {
                pending.selection.clear()
                return true
            }
            let now = timers.now
            let schedules = try reader.fetch(FetchDescriptor<BlockSchedule>())
            try scheduleService.saveSelection(
                current, schedules: schedules, in: reader,
                screenTimeService: screenTime, at: now
            )
            guard edit.finish(screenTime: screenTime, timers: timers, stopped: &stopped, at: now, through: edit.date) else { return false }
            pending.selection.clear()
            return true
        }
        if !stopped.isEmpty { timers.stopMonitoring(activityNames: stopped) }
        return recovered == true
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
        guard recoverIfNeeded() else { return false }
        guard new != old else { return true }
        var stopped: [String] = []
        var disabled: [BlockSchedule] = []
        let saved = timers.withLock {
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
            let edit = SelectionEdit(
                original: old, target: new, date: now, inherited: inherited.selection, domains: inherited.customDomains
            )
            let recovery = scheduleService.pendingEdits?.selection
            do {
                try recovery?.stage(edit)
            } catch {
                return false
            }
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
                recovery?.clear()
                settings.enableCustomDomains = old.customDomainsEnabled
                return false
            }

            guard edit.finish(screenTime: screenTime, timers: timers, stopped: &stopped, at: now) else { return false }
            recovery?.clear()
            return true
        }
        if !disabled.isEmpty { scheduleService.stopAllMonitoring(disabled) }
        if !stopped.isEmpty { timers.stopMonitoring(activityNames: stopped) }
        return saved == true
    }

    private func inheritedBlockAll(
        from old: SelectionConstraint, to new: SelectionConstraint, duringMainBreak: Bool, at date: Date
    ) -> ShieldPlan {
        let added = new.selection.subtracting(old.selection)
        let domains = new.domains.subtracting(old.domains)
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

struct SelectionEdit: Codable {
    let original: SelectionConstraint
    let target: SelectionConstraint
    let date: Date
    let inherited: FamilyActivitySelection
    let domains: Set<String>

    func finish(
        screenTime: ScreenTimeService, timers: TimedUnblockService, stopped: inout [String], at now: Date,
        through cutoff: Date = .distantFuture
    ) -> Bool {
        if let timer = timers.activeStoredMainTimer(at: now), timer.effectiveStartDate <= cutoff {
            if target.isEmpty {
                if let name = timers.clearStoredMainTimer() { stopped.append(name) }
            } else {
                guard let data = try? target.selection.toData() else { return false }
                timers.persistMainSelection(selectionData: data, customDomains: target.effectiveCustomDomains, matching: timer)
            }
        }
        if !target.onlyAddsWebsites(to: original) {
            stopped += timers.pruneGroupTimers(from: original, to: target, at: now, startedBy: cutoff)
        }
        return screenTime.updateMainList(self, at: now, through: cutoff)
    }
}
