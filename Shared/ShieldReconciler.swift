import FamilyControls
import Foundation
import ManagedSettings
import notify

nonisolated protocol ShieldApplying: AnyObject {
    func currentShields() -> ShieldPlan
    func apply(_ plan: ShieldPlan)
    func applyAppRestrictions(_ plan: ShieldPlan)
}

nonisolated enum ShieldReconciler {
    static let monitorDidReconcile = SharedConstants.appGroupID + ".monitorDidReconcile"

    @discardableResult
    static func reconcile(
        notifyApp: Bool = false,
        sharedStore: some SharedStoreProviding,
        shields: some ShieldApplying,
        monitoredActivities: Set<String>,
        startingActivity: String? = nil,
        refreshHiding: Bool = false,
        at now: @autoclosure () -> Date = .now,
        update: (inout ManualBlockState) -> Void = { _ in }
    ) -> ShieldPlan? {
        let result = try? SharedFileLock.withLock(at: sharedStore.lockURL) {
            let storedTimers = sharedStore.loadStoredTimedUnblocks()
            let current = shields.currentShields()
            let date = now()
            let saved = sharedStore.loadManualBlockState()
            var stored = sharedStore.loadSchedules()
            let needsRecovery = saved == nil || stored.contains { $0.isEnabled == nil }
            let overrideActive = needsRecovery && sharedStore.isScheduleOverrideActive()
            let overrideSince = overrideActive ? sharedStore.loadScheduleOverrideSince() : nil
            var confirmedStarts: [UUID: ScheduleDTO] = [:]
            if overrideActive, overrideSince == nil {
                let start = startingActivity.flatMap { monitoredActivities.contains($0) ? $0 : nil }
                var changed = false
                for index in stored.indices where stored[index].isEnabled == nil {
                    let id = stored[index].id
                    if stored[index].recoverUndatedOverride(
                        at: saved?.migratedAt ?? date, startingActivity: start,
                        confirmed: saved?.confirmedScheduleStarts?[id], now: date
                    ) {
                        changed = true
                    }
                    if stored[index].activatedAt != nil {
                        confirmedStarts[id] = stored[index]
                    }
                }
                if changed { sharedStore.saveSchedules(stored) }
            }
            let schedules = stored.filter { $0.isEffectivelyEnabled(monitoredActivities: monitoredActivities) }
            let corrections = TimerCorrection.active(for: storedTimers, saved: saved, at: date)
            let timedUnblocks = TimerCorrection.applying(corrections, to: storedTimers)
            if timedUnblocks != storedTimers { sharedStore.saveTimedUnblocks(timedUnblocks) }
            var manual =
                saved
                ?? ShieldResolver.migratedManualState(
                    shielded: current,
                    enabledSchedules: schedules,
                    timedUnblocks: timedUnblocks,
                    scheduleOverrideActive: overrideActive,
                    scheduleOverrideSince: overrideSince,
                    at: date
                )
            manual.confirmedScheduleStarts = confirmedStarts.isEmpty ? nil : confirmedStarts
            if overrideActive, overrideSince == nil, let migration = manual.migratedAt,
                !schedules.isEmpty, schedules.allSatisfy({ $0.isEnabled == nil })
            {
                manual.applications.clearMigrationBaseline(at: migration)
                manual.webDomains.clearMigrationBaseline(at: migration)
                manual.categories.clearMigrationBaseline(at: migration)
                manual.customDomains.clearMigrationBaseline(at: migration)
            }
            manual.correctedTimers = corrections
            for schedule in schedules where schedule.isTimed && !schedule.shouldBlock {
                let start = try PendingUnblockStart.observe(schedule, at: date, in: sharedStore)
                if start == .started || schedule.hasStartedTimedUnblock(at: date) {
                    manual.clearScheduleUnblocks(for: schedule.id)
                }
            }
            update(&manual)
            if manual != saved {
                sharedStore.saveManualBlockState(manual)
            }

            let customDomainsEnabled = sharedStore.isCustomDomainsEnabled()
            let plan = ShieldResolver.plan(
                manual: manual,
                enabledSchedules: schedules,
                timedUnblocks: timedUnblocks,
                customDomainsEnabled: customDomainsEnabled,
                adultContentEnabled: sharedStore.isAdultContentEnabled(),
                hideBlockedAppsEnabled: sharedStore.isHideBlockedAppsEnabled(),
                at: date
            )
            let applied = apply(plan, to: shields, current: current, refreshHiding: refreshHiding)
            updateWidgetBlockStatuses(
                in: sharedStore,
                for: timedUnblocks,
                appliedShields: applied ?? shields.currentShields(),
                customDomainsEnabled: customDomainsEnabled
            )
            let expired = timedUnblocks.filter { $0.endDate <= date }
            if !expired.isEmpty {
                sharedStore.removeTimedUnblocks(matching: expired)
            }
            return plan
        }
        if notifyApp, result != nil { notify_post(monitorDidReconcile) }
        return result
    }

    private static func apply(
        _ plan: ShieldPlan, to shields: some ShieldApplying, current: ShieldPlan, refreshHiding: Bool
    ) -> ShieldPlan? {
        let requested = plan.hiddenApplications
        let changed = plan.differs(from: current)
        if changed {
            shields.apply(plan)
            guard !requested.isEmpty || !current.hiddenApplications.isEmpty else { return nil }
        } else if refreshHiding && !requested.isEmpty {
            shields.applyAppRestrictions(plan)
        } else {
            return current
        }

        var applied = shields.currentShields()
        let retry = applied.hiddenApplications != requested && requested.isSubset(of: applied.applications)
        if retry {
            shields.applyAppRestrictions(plan)
            applied = shields.currentShields()
        }
        CallbackLog.record(
            "app hiding: refresh \(!changed), requested \(requested.count), blocked \(applied.applications.count), "
                + "stored \(applied.hiddenApplications.count), retried \(retry)"
        )
        return applied
    }

    private static func updateWidgetBlockStatuses(
        in sharedStore: some SharedStoreProviding,
        for timedUnblocks: [TimedUnblockDTO],
        appliedShields: @autoclosure () -> ShieldPlan,
        customDomainsEnabled: Bool
    ) {
        let groups = sharedStore.recoverWidgetGroupSelections(from: timedUnblocks)
        guard !groups.isEmpty else { return }

        let plan = appliedShields()
        var statuses = sharedStore.loadWidgetBlockStatuses()
        var changed = false
        for target in groups {
            let id = target.id.uuidString
            guard let selection = try? FamilyActivitySelection.fromData(target.selectionData) else { continue }
            let domains = customDomainsEnabled ? target.customDomains : []
            let nextStatus = plan.widgetBlockStatus(for: selection, customDomains: domains)
            if statuses[id] != nextStatus {
                statuses[id] = nextStatus
                changed = true
            }
        }
        if changed {
            sharedStore.saveWidgetBlockStatuses(statuses)
        }
    }
}

nonisolated extension ShieldPlan {
    func differs(from current: ShieldPlan) -> Bool {
        applications != current.applications
            || webDomains != current.webDomains
            || categories != current.categories
            || customDomains != current.customDomains
            || blocksAdultContent != current.blocksAdultContent
            || hiddenApplications != current.hiddenApplications
            || (denyAppRemoval != nil && denyAppRemoval != current.denyAppRemoval)
    }
}

nonisolated protocol AppRestrictions: AnyObject {
    var shieldedTokens: Set<ApplicationToken> { get set }
    var hiddenTokens: Set<ApplicationToken> { get set }
}

nonisolated extension AppRestrictions {
    func readAppRestrictions(into plan: inout ShieldPlan) {
        plan.hiddenApplications = hiddenTokens
        plan.applications = shieldedTokens.union(plan.hiddenApplications)
    }

    func applyAppRestrictions(_ plan: ShieldPlan) {
        if plan.hiddenApplications.isEmpty {
            if shieldedTokens != plan.applications {
                shieldedTokens = plan.applications
            }
            let old = hiddenTokens
            guard !old.isEmpty else { return }
            let stillNeeded = old.intersection(plan.applications).subtracting(shieldedTokens)
            if old != stillNeeded { hiddenTokens = stillNeeded }
        } else {
            hiddenTokens = plan.hiddenApplications
            let fallback = plan.applications.subtracting(hiddenTokens)
            if shieldedTokens != fallback {
                shieldedTokens = fallback
            }
        }
    }
}

extension ManagedSettingsStore: ShieldApplying, AppRestrictions {
    var shieldedTokens: Set<ApplicationToken> {
        get { shield.applications ?? [] }
        set { shield.applications = newValue.isEmpty ? nil : newValue }
    }

    var hiddenTokens: Set<ApplicationToken> {
        get { Set(application.blockedApplications?.compactMap(\.token) ?? []) }
        set {
            application.blockedApplications = newValue.isEmpty ? nil : Set(newValue.map { Application(token: $0) })
        }
    }

    func currentShields() -> ShieldPlan {
        var plan = ShieldPlan()
        readAppRestrictions(into: &plan)
        plan.webDomains = shield.webDomains ?? []
        plan.categories = shield.applicationCategories.tokenSet
        plan.customDomains = Set(filterDomains().compactMap(\.domain))
        plan.blocksAdultContent = blocksAdultContent
        plan.denyAppRemoval = application.denyAppRemoval ?? false
        return plan
    }

    func apply(_ plan: ShieldPlan) {
        applyAppRestrictions(plan)
        shield.webDomains = plan.webDomains
        shield.applicationCategories = .from(tokens: plan.categories)
        replaceFilter(domains: Array(plan.customDomains), blockingAdultContent: plan.blocksAdultContent)
        if let deny = plan.denyAppRemoval {
            application.denyAppRemoval = deny
        }
    }
}
