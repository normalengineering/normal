import FamilyControls
import Foundation
import ManagedSettings

nonisolated protocol ShieldApplying: AnyObject {
    func currentShields() -> ShieldPlan
    func apply(_ plan: ShieldPlan)
}

nonisolated enum ShieldReconciler {
    @discardableResult
    static func reconcile(
        sharedStore: some SharedStoreProviding,
        shields: some ShieldApplying,
        monitoredActivities: Set<String>,
        at date: Date = .now,
        lockURL: URL? = nil,
        pruneExpiredTimedUnblocks: Bool = false,
        update: (inout ManualBlockState) -> Void = { _ in }
    ) -> ShieldPlan? {
        let effectiveLockURL = lockURL ?? sharedStore.lockURL
        return SharedFileLock.withLock(at: effectiveLockURL) {
            let schedules = sharedStore.loadSchedules()
                .filter { $0.isEffectivelyEnabled(monitoredActivities: monitoredActivities) }
            let timedUnblocks = sharedStore.loadTimedUnblocks()
            let current = shields.currentShields()

            let saved = sharedStore.loadManualBlockState()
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
            if plan.differs(from: current) {
                shields.apply(plan)
            }
            if pruneExpiredTimedUnblocks {
                let expired = timedUnblocks.filter { $0.endDate <= date }
                let expiredByID = Dictionary(
                    expired.map { ($0.id, $0) },
                    uniquingKeysWith: { _, latest in latest }
                )
                let matchingExpired: [TimedUnblockDTO] =
                    if expired.isEmpty {
                        []
                    } else {
                        sharedStore.loadTimedUnblocks().filter { stored in
                            guard let candidate = expiredByID[stored.id] else { return false }
                            return stored == candidate
                        }
                    }
                updateWidgetBlockStatuses(
                    in: sharedStore,
                    for: matchingExpired,
                    plan: plan,
                    customDomainsEnabled: customDomainsEnabled
                )
                if !matchingExpired.isEmpty {
                    sharedStore.removeTimedUnblocks(matching: matchingExpired, lockURL: effectiveLockURL)
                }
            }
            return plan
        }
    }

    private static func updateWidgetBlockStatuses(
        in sharedStore: some SharedStoreProviding,
        for expired: [TimedUnblockDTO],
        plan: ShieldPlan,
        customDomainsEnabled: Bool
    ) {
        let groupSelections = sharedStore.loadWidgetGroupSelections()
        guard !groupSelections.isEmpty || expired.contains(where: \.isGroupUnblock) else { return }

        var statuses = sharedStore.loadWidgetBlockStatuses()
        var changed = false
        var computedGroupIDs = Set<String>()

        for group in groupSelections {
            guard let selection = try? FamilyActivitySelection.fromData(group.selectionData) else { continue }
            let domains = customDomainsEnabled ? group.customDomains : []
            let id = group.id.uuidString
            let nextStatus = plan.widgetBlockStatusRawValue(for: selection, customDomains: domains)
            computedGroupIDs.insert(id)
            if statuses[id] != nextStatus {
                statuses[id] = nextStatus
                changed = true
            }
        }

        for unblock in expired where unblock.isGroupUnblock && !computedGroupIDs.contains(unblock.id) {
            let selection = try? FamilyActivitySelection.fromData(unblock.selectionData)
            let domains = customDomainsEnabled ? unblock.customDomains : []
            let nextStatus: String =
                if let selection {
                    plan.widgetBlockStatusRawValue(for: selection, customDomains: domains)
                } else {
                    plan.hasActiveShields ? "blocked" : "unblocked"
                }
            if statuses[unblock.id] != nextStatus {
                statuses[unblock.id] = nextStatus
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
