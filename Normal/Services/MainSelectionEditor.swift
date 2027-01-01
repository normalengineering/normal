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
    var verifiedPickerAccess: () -> Bool = { false }

    func canOpenPicker(unblockOnSave: Bool = false) -> Bool {
        guard !screenTime.isCheckingBlocks, recoverIfNeeded() else { return false }
        return timers.withLock { canEdit(at: timers.now, unblockOnSave: unblockOnSave) } == true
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
            try pending.recover(screenTime: screenTime, timers: timers, scheduleService: scheduleService, stopped: &stopped)
            return true
        }
        if !stopped.isEmpty { timers.stopMonitoring(activityNames: stopped) }
        return recovered == true
    }

    private func canEdit(at date: Date, unblockOnSave: Bool) -> Bool {
        if unblockOnSave { return screenTime.reconcile(at: date) && verifiedPickerAccess() }
        return screenTime.reconcileForEditing(at: date) && hasEditAccess()
    }

    func save(
        _ main: SelectedApps, selection: FamilyActivitySelection, domains: [String], settings: Settings, unblockOnSave: Bool = false
    ) -> Bool {
        let new = SelectionConstraint(
            selection: selection,
            customDomains: domains,
            customDomainsEnabled: settings.enableCustomDomains
        )
        return apply(new, main: main, settings: settings, unblockOnSave: unblockOnSave)
    }

    func setCustomDomainsEnabled(_ enabled: Bool, main: SelectedApps?, settings: Settings) -> Bool {
        let new = SelectionConstraint(main: main, customDomainsEnabled: enabled)
        return apply(new, main: main, settings: settings, unblockOnSave: false)
    }

    private func apply(_ new: SelectionConstraint, main: SelectedApps?, settings: Settings, unblockOnSave: Bool) -> Bool {
        let old = SelectionConstraint(main: main, customDomainsEnabled: settings.enableCustomDomains)
        guard !screenTime.isCheckingBlocks else { return false }
        guard new != old else { return true }
        var stopped: [String] = []
        var disabled: [BlockSchedule] = []
        let saved = try? timers.withLock {
            _ = try scheduleService.selectionForEdit(in: scheduleService.pendingEdits?.container, screenTime: screenTime)
            let now = timers.now
            let timer = timers.activeStoredMainTimer(at: now)
            if timer == nil, timers.isMainUnblockActive {
                timers.clearStaleMainTimer()
            }
            let inherited: ShieldPlan
            let release: SelectionEdit.Release?
            if unblockOnSave {
                guard settings.editProtectionMode == .requireKey, new.customDomains == old.customDomains,
                    !new.selection.hasSameTokens(as: old.selection),
                    canEdit(at: now, unblockOnSave: true),
                    let manual = timers.sharedStore.loadManualBlockState()
                else { return false }
                inherited = ShieldPlan()
                release = SelectionEdit.Release(
                    manual: manual,
                    timers: timers.sharedStore.loadTimedUnblocks(),
                    clearLinkedDeletion: manual.appDeletionOwnedByBlockAll == true && (settings.blockAllPreventsAppDelete || new.isEmpty),
                    activations: ScheduleActivationCorrection.forUnblock(timers.sharedStore.loadSchedules(), migratedAt: manual.migratedAt, at: now)
                )
            } else {
                if new.onlyAddsWebsites(to: old) {
                    guard screenTime.reconcile(at: now) else { return false }
                } else {
                    guard canEdit(at: now, unblockOnSave: false) else { return false }
                }
                inherited = inheritedBlockAll(from: old, to: new, duringMainBreak: timer != nil, at: now)
                release = nil
            }
            let edit = SelectionEdit(
                original: old, target: new, date: now, inherited: inherited.selection, domains: inherited.customDomains, release: release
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
                    screenTimeService: screenTime, at: now, correcting: edit.release?.activations ?? [:]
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

            guard edit.finish(screenTime: screenTime, timers: timers, stopped: &stopped, at: now) else {
                screenTime.isCheckingBlocks = true
                return false
            }
            if recovery?.clear() == false { screenTime.isCheckingBlocks = true }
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

struct SelectionEdit: Codable {
    struct Release: Codable {
        let manual: ManualBlockState
        let timers: [TimedUnblockDTO]
        let clearLinkedDeletion: Bool
        let activations: [UUID: ScheduleActivationCorrection]

        func removeReconstructedBlocks(in state: inout ManualBlockState, original: SelectionConstraint, store: any SharedStoreProviding) {
            let baseline = state.applications.baseline
            guard let migration = state.migratedAt, migration != manual.migratedAt,
                baseline.date == .distantPast || baseline.inferredFromLegacyUnblock == true
            else { return }

            var known = GroupItems(original.selection, customDomains: original.effectiveCustomDomains)
            known.selection.applicationTokens.formUnion(manual.applications.blockedTokens)
            known.selection.webDomainTokens.formUnion(manual.webDomains.blockedTokens)
            known.selection.categoryTokens.formUnion(manual.categories.blockedTokens)
            known.domains.formUnion(manual.customDomains.blockedTokens)
            for timer in timers { known.formUnion(timer.items) }
            for timer in store.loadStoredTimedUnblocks() where !timers.contains(where: { timer.isSameBreak(as: $0) }) {
                known.subtract(timer.items)
            }

            state.applications.restoreBaseline(from: manual.applications, removingRebuiltBlocksFor: known.selection.applicationTokens)
            state.webDomains.restoreBaseline(from: manual.webDomains, removingRebuiltBlocksFor: known.selection.webDomainTokens)
            state.categories.restoreBaseline(from: manual.categories, removingRebuiltBlocksFor: known.selection.categoryTokens)
            state.customDomains.restoreBaseline(from: manual.customDomains, removingRebuiltBlocksFor: known.domains)
            if clearLinkedDeletion, let deletion = state.appDeletionBlocked, deletion.isBlocked,
                deletion.date == migration || deletion.date == .distantPast
            {
                state.appDeletionBlocked = manual.appDeletionBlocked
                state.appDeletionOwnedByBlockAll = manual.appDeletionOwnedByBlockAll
            }
            state.migratedAt = manual.migratedAt
        }
    }

    let original: SelectionConstraint
    let target: SelectionConstraint
    let date: Date
    let inherited: FamilyActivitySelection
    let domains: Set<String>
    let release: Release?

    func finish(
        screenTime: any ScreenTimeProviding, timers: TimedUnblockService, stopped: inout [String], at now: Date,
        through cutoff: Date = .distantFuture
    ) -> Bool {
        if let release {
            guard var manual = timers.sharedStore.loadManualBlockState() else { return false }
            release.removeReconstructedBlocks(in: &manual, original: original, store: timers.sharedStore)
            manual.unblockAll(at: date, matching: release.manual)
            if release.clearLinkedDeletion, manual.appDeletionBlocked == release.manual.appDeletionBlocked {
                manual.clearBlockAllOwnedAppDeletion(at: date)
            }
            timers.sharedStore.saveManualBlockState(manual)
            stopped += cutoff == .distantFuture ? timers.clearStoredTimers() : timers.clearStoredTimers(matching: release.timers)
            return screenTime.reconcile(at: now)
        }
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
