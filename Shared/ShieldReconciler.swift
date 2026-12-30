import FamilyControls
import Foundation
import ManagedSettings
import notify

nonisolated protocol ShieldApplying: AnyObject {
    func currentShields() -> ShieldPlan
    func apply(_ plan: ShieldPlan)
}

nonisolated enum ShieldReconciler {
    static let monitorDidReconcile = SharedConstants.appGroupID + ".monitorDidReconcile"

    static func reconcileFromMonitor(
        sharedStore: some SharedStoreProviding,
        shields: some ShieldApplying,
        monitoredActivities: Set<String>,
        at now: @autoclosure () -> Date = .now
    ) -> ShieldPlan? {
        let plan = reconcile(sharedStore: sharedStore, shields: shields, monitoredActivities: monitoredActivities, at: now())
        if plan != nil { notify_post(monitorDidReconcile) }
        return plan
    }

    @discardableResult
    static func reconcile(
        sharedStore: some SharedStoreProviding,
        shields: some ShieldApplying,
        monitoredActivities: Set<String>,
        at now: @autoclosure () -> Date = .now,
        update: (inout ManualBlockState) -> Void = { _ in }
    ) -> ShieldPlan? {
        SharedFileLock.withLock(at: sharedStore.lockURL) {
            let schedules = sharedStore.loadSchedules()
                .filter { $0.isEffectivelyEnabled(monitoredActivities: monitoredActivities) }
            var timedUnblocks = sharedStore.loadTimedUnblocks()
            let current = shields.currentShields()
            let date = now()

            let saved = sharedStore.loadManualBlockState()
            if saved == nil {
                let futureStarts = timedUnblocks.indices.filter { timedUnblocks[$0].effectiveStartDate >= date }
                if !futureStarts.isEmpty {
                    let beforeMigration = ShieldResolver.lastLegacyInstant(before: date)
                    for index in futureStarts { timedUnblocks[index].startDate = beforeMigration }
                    sharedStore.saveTimedUnblocks(timedUnblocks)
                }
            }
            var manual =
                saved
                ?? ShieldResolver.migratedManualState(
                    shielded: current,
                    enabledSchedules: schedules,
                    timedUnblocks: timedUnblocks,
                    scheduleOverrideActive: sharedStore.isScheduleOverrideActive(),
                    scheduleOverrideSince: sharedStore.loadScheduleOverrideSince(),
                    at: date
                )
            for schedule in schedules where schedule.hasStartedTimedUnblock(at: date) {
                manual.clearScheduleUnblocks(for: schedule.id)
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
            let needsUpdate = plan.differs(from: current)
            if needsUpdate {
                shields.apply(plan)
            }
            updateWidgetBlockStatuses(
                in: sharedStore,
                for: timedUnblocks,
                appliedShields: needsUpdate ? shields.currentShields() : current,
                customDomainsEnabled: customDomainsEnabled
            )
            let expired = timedUnblocks.filter { $0.endDate <= date }
            if !expired.isEmpty {
                sharedStore.removeTimedUnblocks(matching: expired)
            }
            return plan
        }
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

extension ManagedSettingsStore: ShieldApplying {
    func currentShields() -> ShieldPlan {
        var plan = ShieldPlan()
        plan.applications = shield.applications ?? []
        plan.webDomains = shield.webDomains ?? []
        plan.categories = shield.applicationCategories.tokenSet
        plan.customDomains = Set(filterDomains().compactMap(\.domain))
        plan.blocksAdultContent = blocksAdultContent
        plan.hiddenApplications = Set(application.blockedApplications?.compactMap(\.token) ?? [])
        plan.denyAppRemoval = application.denyAppRemoval ?? false
        return plan
    }

    func apply(_ plan: ShieldPlan) {
        replaceShields(with: plan.selection)
        replaceFilter(domains: Array(plan.customDomains), blockingAdultContent: plan.blocksAdultContent)
        application.blockedApplications =
            plan.hiddenApplications.isEmpty
            ? nil
            : Set(plan.hiddenApplications.map { Application(token: $0) })
        if let deny = plan.denyAppRemoval {
            application.denyAppRemoval = deny
        }
    }
}
