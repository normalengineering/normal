import DeviceActivity
import FamilyControls
import Foundation
import OSLog
import Observation

@MainActor
@Observable
final class ScreenTimeService: ScreenTimeProviding {
    var authorizationState: AuthorizationState = .notAuthorized
    var lastUpdate: Date = .now

    private let shield: ShieldStoring
    private let sharedStore: any SharedStoreProviding
    private let activityCenter: any DeviceActivityProviding
    private let clock: () -> Date
    private let authCenter = AuthorizationCenter.shared
    private let defaults: UserDefaults
    private let logger = Logger(subsystem: "com.normalengineering.normal", category: "ScreenTime")

    private static let authorizedKey = "hasAuthorizedFamilyControls"
    private static let pendingStartFreshKey = "pendingStartFresh"

    init(
        defaults: UserDefaults = .standard,
        shield: ShieldStoring? = nil,
        sharedStore: any SharedStoreProviding = SharedStore(),
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        clock: @escaping () -> Date = { .now }
    ) {
        self.defaults = defaults
        self.shield =
            shield
            ?? (UITestSupport.isActive ? InMemoryShieldStore() : ManagedSettingsShieldStore())
        self.sharedStore = sharedStore
        self.activityCenter = activityCenter
        self.clock = clock
    }

    var isAuthorizedNow: Bool {
        UITestSupport.isActive || authCenter.authorizationStatus == .approved
    }

    var isAppDeleteDisabled: Bool {
        _ = lastUpdate
        return shield.denyAppRemoval
    }

    var isAdultContentBlocked: Bool {
        _ = lastUpdate
        return shield.currentShields().blocksAdultContent
    }

    var isHidingBlockedApps: Bool {
        _ = lastUpdate
        return sharedStore.isHideBlockedAppsEnabled()
    }

    func notifyUpdate() {
        lastUpdate = .now
    }

    func checkAuthorizationStatus() async {
        if UITestSupport.isActive {
            authorizationState = .authorized
            return
        }
        if authCenter.authorizationStatus == .approved {
            authorizationState = .authorized
        } else if defaults.bool(forKey: Self.authorizedKey) {
            await requestAuthorization()
        } else {
            authorizationState = .notAuthorized
        }
    }

    func requestAuthorization() async {
        if UITestSupport.isActive {
            authorizationState = .authorized
            return
        }
        do {
            try await authCenter.requestAuthorization(for: .individual)
            authorizationState = .authorized
            defaults.set(true, forKey: Self.authorizedKey)
        } catch {
            logger.error("Authorization failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func ensureAuthorized() async -> Bool {
        if authorizationState == .authorized {
            return true
        }
        await requestAuthorization()
        return authorizationState == .authorized
    }

    func enablePreventAppDelete() -> Bool {
        reconcile { $0.setAppDeletionBlocked(true, at: clock()) }
    }

    func disablePreventAppDelete(_ proof: KeyProof) -> Bool {
        guard proof.coversAllApps else { return false }
        return reconcile { $0.setAppDeletionBlocked(false, at: clock()) }
    }

    func blockAll(
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        blockAllPreventsAppDelete: Bool
    ) -> Bool {
        reconcile { state in
            let now = clock()
            state.blockAll(selection, customDomains: customDomains, at: now)
            if blockAllPreventsAppDelete {
                state.setAppDeletionBlocked(true, ownedByBlockAll: true, at: now)
            }
        }
    }

    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool {
        reconcile { state in
            let now = clock()
            state.unblockAll(at: now)
            if blockAllPreventsAppDelete {
                state.setAppDeletionBlocked(false, at: now)
            }
        }
    }

    func block(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        reconcile { $0.block(selection, customDomains: customDomains, at: clock()) }
    }

    func unblock(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        reconcile { $0.unblock(selection, customDomains: customDomains, at: clock()) }
    }

    func updateMainList(
        from old: SelectionConstraint,
        to new: SelectionConstraint,
        mainUnblockStart: Date?,
        liftsAppDeletion: Bool,
        preservingSchedules preservedSchedules: [ScheduleDTO] = [],
        at date: Date? = nil
    ) -> Bool {
        let oldSelection = old.selection
        let newSelection = new.selection
        let oldNormalized = Set(old.effectiveCustomDomains.compactMap(DomainNormalizer.normalize))
        let newNormalized = Set(new.effectiveCustomDomains.compactMap(DomainNormalizer.normalize))
        let confirmed = oldSelection.confirmedRemovals(movingTo: newSelection)
        let unconfirmed = oldSelection.subtracting(newSelection).subtracting(confirmed)
        let removedDomains = Array(oldNormalized.subtracting(newNormalized))
        let addedSelection = newSelection.subtracting(oldSelection)
        let addedDomains = Array(newNormalized.subtracting(oldNormalized))
        let emptied = oldSelection != newSelection && newSelection.isEmpty && newNormalized.isEmpty
        let clearAllApps = newSelection.applicationTokens.isEmpty && (!oldSelection.applicationTokens.isEmpty || emptied)
        let clearAllWebDomains =
            newSelection.webDomainTokens.isEmpty && (!oldSelection.webDomainTokens.isEmpty || emptied)
        let clearAllCategories =
            newSelection.categoryTokens.isEmpty && (!oldSelection.categoryTokens.isEmpty || emptied)
        let hasMainTimerWork =
            mainUnblockStart != nil && (!unconfirmed.isEmpty || !addedSelection.isEmpty || !addedDomains.isEmpty)
        guard
            !confirmed.isEmpty
                || !removedDomains.isEmpty
                || clearAllApps
                || clearAllWebDomains
                || clearAllCategories
                || liftsAppDeletion
                || !preservedSchedules.isEmpty
                || hasMainTimerWork
        else { return true }
        let effectiveDate = date ?? clock()
        let customDomainsEnabled = sharedStore.isCustomDomainsEnabled()
        return reconcile(at: effectiveDate) { state in
            for previous in preservedSchedules {
                ShieldResolver.materializeSchedule(
                    previous,
                    into: &state,
                    customDomainsEnabled: customDomainsEnabled,
                    at: effectiveDate
                )
            }
            if clearAllApps {
                state.applications.clearBlocked()
            } else {
                state.applications.clearBlocked(confirmed.applicationTokens)
            }
            if clearAllWebDomains {
                state.webDomains.clearBlocked()
            } else {
                state.webDomains.clearBlocked(confirmed.webDomainTokens)
            }
            if clearAllCategories {
                state.categories.clearBlocked()
            } else {
                state.categories.clearBlocked(confirmed.categoryTokens)
            }
            state.customDomains.clearBlocked(removedDomains)
            if let mainUnblockStart {
                if !unconfirmed.isEmpty {
                    state.applications.clearBlocked(unconfirmed.applicationTokens, before: mainUnblockStart)
                    state.webDomains.clearBlocked(unconfirmed.webDomainTokens, before: mainUnblockStart)
                    state.categories.clearBlocked(unconfirmed.categoryTokens, before: mainUnblockStart)
                }
                if !addedSelection.isEmpty || !addedDomains.isEmpty {
                    state.block(
                        addedSelection,
                        customDomains: addedDomains,
                        at: mainUnblockStart.addingTimeInterval(-1)
                    )
                }
            }
            if liftsAppDeletion {
                state.clearBlockAllOwnedAppDeletion(at: effectiveDate)
            }
        }
    }

    @discardableResult
    func preserveSchedule(
        _ previous: ScheduleDTO?,
        clearingUnblocksFor selection: FamilyActivitySelection,
        customDomains: [String],
        at date: Date
    ) -> Bool {
        let customDomainsEnabled = sharedStore.isCustomDomainsEnabled()
        return reconcile(at: date) { state in
            if let previous {
                ShieldResolver.materializeSchedule(
                    previous,
                    into: &state,
                    customDomainsEnabled: customDomainsEnabled,
                    at: date
                )
            }
            if !selection.isEmpty || !customDomains.isEmpty {
                state.clearScheduleUnblocks(selection, customDomains: customDomains)
            }
        }
    }

    func removeAllRestrictions() -> Bool {
        let cleared =
            SharedFileLock.withLock(at: sharedStore.lockURL) {
                sharedStore.setAdultContentEnabled(false)
                _ = reconcile { state in
                    let now = clock()
                    state.unblockAll(at: now)
                    state.setAppDeletionBlocked(false, at: now)
                }
                shield.clearAllSettings()
                notifyUpdate()
                return true
            } ?? false
        if !cleared {
            notifyUpdate()
        }
        return cleared
    }

    func blockAdultContent() -> Bool {
        applySharedFlag { sharedStore.setAdultContentEnabled(true) }
    }

    func allowAdultContent(_ proof: KeyProof) -> Bool {
        guard proof.coversAllApps else { return false }
        return applySharedFlag { sharedStore.setAdultContentEnabled(false) }
    }

    func setHidingBlockedApps(_ hidden: Bool) -> Bool {
        applySharedFlag { sharedStore.setHideBlockedAppsEnabled(hidden) }
    }

    private func applySharedFlag(_ write: () -> Void) -> Bool {
        let applied =
            SharedFileLock.withLock(at: sharedStore.lockURL) {
                write()
                return reconcile()
            } ?? false
        if !applied {
            notifyUpdate()
        }
        return applied
    }

    func startFresh() -> Bool {
        defaults.set(true, forKey: Self.pendingStartFreshKey)
        return reconcile()
    }

    @discardableResult
    func reconcile(at date: Date? = nil) -> Bool {
        reconcile(at: date) { _ in }
    }

    @discardableResult
    private func reconcile(at date: Date? = nil, _ update: (inout ManualBlockState) -> Void) -> Bool {
        let needsFreshStart = defaults.bool(forKey: Self.pendingStartFreshKey)
        let plan = ShieldReconciler.reconcile(
            sharedStore: sharedStore,
            shields: shield,
            monitoredActivities: activityCenter.monitoredActivityNames,
            at: date ?? clock()
        ) { state in
            if needsFreshStart {
                state = ManualBlockState()
                state.setAppDeletionBlocked(false, at: clock())
            }
            update(&state)
        }
        if plan != nil, needsFreshStart {
            defaults.set(false, forKey: Self.pendingStartFreshKey)
        }
        CallbackLog.record(
            "app reconcile: \(plan.map { "\($0.applications.count) apps" } ?? "skipped, shields.lock unavailable")"
        )
        notifyUpdate()
        return plan != nil
    }

    func activeShieldCount() -> Int {
        _ = lastUpdate
        return shield.shieldedCount()
    }

    func blockStatus(selection: FamilyActivitySelection?, customDomains: [String]? = nil) -> BlockStatus {
        _ = lastUpdate
        return shield.status(for: selection, customDomains: customDomains)
    }

    func isShielded(_ token: SelectedTokenKind) -> Bool {
        _ = lastUpdate
        return shield.isShielded(token)
    }
}
