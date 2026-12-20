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

    func enablePreventAppDelete() {
        reconcile { $0.setAppDeletionBlocked(true, at: clock()) }
    }

    func disablePreventAppDelete(_ proof: KeyProof) {
        guard proof.coversAllApps else { return }
        reconcile { $0.setAppDeletionBlocked(false, at: clock()) }
    }

    func blockAll(
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        blockAllPreventsAppDelete: Bool
    ) {
        reconcile { state in
            let now = clock()
            state.blockAll(selection, customDomains: customDomains, at: now)
            if blockAllPreventsAppDelete {
                state.setAppDeletionBlocked(true, ownedByBlockAll: true, at: now)
            }
        }
    }

    @discardableResult
    func unblockAll(blockAllPreventsAppDelete: Bool) -> Bool {
        reconcile { state in
            let now = clock()
            state.unblockAll(at: now)
            if blockAllPreventsAppDelete {
                state.setAppDeletionBlocked(false, at: now)
            }
        }
    }

    func block(selection: FamilyActivitySelection, customDomains: [String] = []) {
        reconcile { $0.block(selection, customDomains: customDomains, at: clock()) }
    }

    @discardableResult
    func unblock(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        reconcile { $0.unblock(selection, customDomains: customDomains, at: clock()) }
    }

    @discardableResult
    func updateMainList(
        from old: FamilyActivitySelection,
        customDomains oldDomains: [String],
        to new: FamilyActivitySelection,
        customDomains newDomains: [String],
        addedBlockedAsOf addedDate: Date,
        unconfirmedRemovalBefore: Date? = nil,
        preservingPermanentSchedules preservedSchedules: [ScheduleDTO] = [],
        at date: Date? = nil
    ) -> Bool {
        let oldNormalized = Set(oldDomains.compactMap(DomainNormalizer.normalize))
        let newNormalized = Set(newDomains.compactMap(DomainNormalizer.normalize))
        let confirmed = old.confirmedRemovals(movingTo: new)
        let unconfirmed = old.subtracting(new).subtracting(confirmed)
        let clearAllApps = new.applicationTokens.isEmpty && !old.applicationTokens.isEmpty
        let clearAllWebDomains = new.webDomainTokens.isEmpty && !old.webDomainTokens.isEmpty
        let clearAllCategories = new.categoryTokens.isEmpty && !old.categoryTokens.isEmpty
        let effectiveDate = date ?? clock()
        let customDomainsEnabled = sharedStore.isCustomDomainsEnabled()
        return reconcile(at: effectiveDate) { state in
            for previous in preservedSchedules {
                ShieldResolver.materializePermanentSchedule(
                    previous,
                    into: &state,
                    customDomainsEnabled: customDomainsEnabled,
                    at: effectiveDate
                )
            }
            clearTokens(
                in: &state,
                confirmed: confirmed,
                clearAllApps: clearAllApps,
                clearAllWebDomains: clearAllWebDomains,
                clearAllCategories: clearAllCategories
            )
            if !unconfirmed.isEmpty {
                state.applications.clearBlocked(unconfirmed.applicationTokens, before: unconfirmedRemovalBefore)
                state.webDomains.clearBlocked(unconfirmed.webDomainTokens, before: unconfirmedRemovalBefore)
                state.categories.clearBlocked(unconfirmed.categoryTokens, before: unconfirmedRemovalBefore)
            }
            state.customDomains.clearBlocked(Array(oldNormalized.subtracting(newNormalized)))
            state.block(
                new.subtracting(old),
                customDomains: Array(newNormalized.subtracting(oldNormalized)),
                at: addedDate
            )
        }
    }

    @discardableResult
    func unblockRemovedFromMain(
        from old: FamilyActivitySelection,
        customDomains oldDomains: [String],
        to new: FamilyActivitySelection,
        customDomains newDomains: [String],
        clearAppDeletion: Bool,
        appDeletionCutoff: Date? = nil,
        preservingPermanentSchedules preservedSchedules: [ScheduleDTO] = [],
        at date: Date? = nil
    ) -> Bool {
        let oldNormalized = Set(oldDomains.compactMap(DomainNormalizer.normalize))
        let newNormalized = Set(newDomains.compactMap(DomainNormalizer.normalize))
        let removedSelection = old.confirmedRemovals(movingTo: new)
        let removedDomains = Array(oldNormalized.subtracting(newNormalized))
        let clearAllApps = new.applicationTokens.isEmpty && (!old.applicationTokens.isEmpty || clearAppDeletion)
        let clearAllWebDomains = new.webDomainTokens.isEmpty && (!old.webDomainTokens.isEmpty || clearAppDeletion)
        let clearAllCategories = new.categoryTokens.isEmpty && (!old.categoryTokens.isEmpty || clearAppDeletion)
        guard
            !removedSelection.isEmpty
                || !removedDomains.isEmpty
                || clearAllApps
                || clearAllWebDomains
                || clearAllCategories
                || clearAppDeletion
                || !preservedSchedules.isEmpty
        else { return true }
        let effectiveDate = date ?? clock()
        let customDomainsEnabled = sharedStore.isCustomDomainsEnabled()
        return reconcile(at: effectiveDate) { state in
            for previous in preservedSchedules {
                ShieldResolver.materializePermanentSchedule(
                    previous,
                    into: &state,
                    customDomainsEnabled: customDomainsEnabled,
                    at: effectiveDate
                )
            }
            clearTokens(
                in: &state,
                confirmed: removedSelection,
                clearAllApps: clearAllApps,
                clearAllWebDomains: clearAllWebDomains,
                clearAllCategories: clearAllCategories
            )
            state.customDomains.clearBlocked(removedDomains)
            if clearAppDeletion {
                state.clearBlockAllOwnedAppDeletion(at: effectiveDate, ifNotNewerThan: appDeletionCutoff)
            }
        }
    }

    private func clearTokens(
        in state: inout ManualBlockState,
        confirmed: FamilyActivitySelection,
        clearAllApps: Bool,
        clearAllWebDomains: Bool,
        clearAllCategories: Bool
    ) {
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
    }

    @discardableResult
    func clearCustomDomains(
        clearAppDeletion: Bool,
        appDeletionCutoff: Date?,
        preservingPermanentSchedules preservedSchedules: [ScheduleDTO] = [],
        at date: Date? = nil
    ) -> Bool {
        let effectiveDate = date ?? clock()
        return reconcile(at: effectiveDate) { state in
            for previous in preservedSchedules {
                ShieldResolver.materializePermanentSchedule(
                    previous,
                    into: &state,
                    customDomainsEnabled: false,
                    at: effectiveDate
                )
            }
            state.customDomains.clearBlocked()
            if clearAppDeletion {
                state.clearBlockAllOwnedAppDeletion(at: effectiveDate, ifNotNewerThan: appDeletionCutoff)
            }
        }
    }

    @discardableResult
    func preservePermanentSchedule(_ previous: ScheduleDTO, at date: Date) -> Bool {
        let customDomainsEnabled = sharedStore.isCustomDomainsEnabled()
        return reconcile(at: date) { state in
            ShieldResolver.materializePermanentSchedule(
                previous,
                into: &state,
                customDomainsEnabled: customDomainsEnabled,
                at: date
            )
        }
    }

    func removeAllRestrictions() {
        reconcile { state in
            let now = clock()
            state.unblockAll(at: now)
            state.setAppDeletionBlocked(false, at: now)
        }
        sharedStore.setAdultContentEnabled(false)
        shield.clearAllSettings()
        notifyUpdate()
    }

    func blockAdultContent() {
        setAdultContentEnabled(true)
    }

    func allowAdultContent(_ proof: KeyProof) {
        guard proof.coversAllApps else { return }
        setAdultContentEnabled(false)
    }

    private func setAdultContentEnabled(_ enabled: Bool) {
        sharedStore.setAdultContentEnabled(enabled)
        reconcile()
    }

    func setHidingBlockedApps(_ hidden: Bool) {
        sharedStore.setHideBlockedAppsEnabled(hidden)
        reconcile()
    }

    func startFresh() {
        reconcile { state in
            state = ManualBlockState()
            state.setAppDeletionBlocked(false, at: clock())
        }
    }

    @discardableResult
    func reconcile(
        preservingPermanentSchedules preservedSchedules: [ScheduleDTO] = [],
        preservingCustomDomains: Bool? = nil,
        at date: Date? = nil
    ) -> Bool {
        guard !preservedSchedules.isEmpty else {
            return reconcile(at: date) { _ in }
        }
        let effectiveDate = date ?? clock()
        let customDomainsEnabled = preservingCustomDomains ?? sharedStore.isCustomDomainsEnabled()
        return reconcile(at: effectiveDate) { state in
            for previous in preservedSchedules {
                ShieldResolver.materializePermanentSchedule(
                    previous,
                    into: &state,
                    customDomainsEnabled: customDomainsEnabled,
                    at: effectiveDate
                )
            }
        }
    }

    @discardableResult
    private func reconcile(at date: Date? = nil, _ update: (inout ManualBlockState) -> Void) -> Bool {
        let plan = ShieldReconciler.reconcile(
            sharedStore: sharedStore,
            shields: shield,
            monitoredActivities: activityCenter.monitoredActivityNames,
            at: date ?? clock(),
            update: update
        )
        CallbackLog.record("app reconcile: \(plan.map { "\($0.applications.count) apps" } ?? "skipped, data protected")")
        notifyUpdate()
        return plan != nil
    }

    func activeShieldCount() -> Int {
        _ = lastUpdate
        return shield.shieldedCount()
    }

    func blockedCount(selection: FamilyActivitySelection?, customDomains: [String]? = nil) -> Int {
        _ = lastUpdate
        return shield.shieldedCount(for: selection, customDomains: customDomains)
    }

    func blockStatus(selection: FamilyActivitySelection?, customDomains: [String]? = nil) -> BlockStatus {
        _ = lastUpdate
        return shield.status(for: selection, customDomains: customDomains)
    }

    func isShielded(_ token: SelectedTokenKind) -> Bool {
        _ = lastUpdate
        return shield.isShielded(token)
    }

    func isCustomDomainShielded(_ domain: String) -> Bool {
        _ = lastUpdate
        return shield.isCustomDomainShielded(domain)
    }
}
