import DeviceActivity
import FamilyControls
import Foundation
import OSLog
import Observation
import notify

@MainActor
@Observable
final class ScreenTimeService: ScreenTimeProviding {
    var authorizationState: AuthorizationState = .notAuthorized
    var lastUpdate: Date = .now
    var blockCheckID: UUID? = UUID()

    @ObservationIgnored private var monitorToken = Int32(NOTIFY_TOKEN_INVALID)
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
        let status = notify_register_dispatch(ShieldReconciler.monitorDidReconcile, &monitorToken, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.notifyUpdate() }
        }
        if status != NOTIFY_STATUS_OK {
            logger.error("Could not observe monitor updates: \(status)")
        }
    }

    deinit {
        if monitorToken != NOTIFY_TOKEN_INVALID { notify_cancel(monitorToken) }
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

    func block(groupID: UUID, selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        let items = GroupItems(selection, customDomains: customDomains)
        return reconcile { $0.blockGroup(groupID, items: items, at: clock()) }
    }

    func unblock(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
        reconcile { $0.unblock(selection, customDomains: customDomains, at: clock()) }
    }

    func blockAllItems(in old: SelectionConstraint, at date: Date) -> ShieldPlan {
        guard var state = sharedStore.loadManualBlockState() else { return ShieldPlan() }
        state.groupBlocks = nil
        let baseline = state.applications.baseline.date
        guard baseline > .distantPast else { return ShieldPlan() }
        if sharedStore.isScheduleOverrideActive(),
            state.applications.hasLegacyBaseline(at: sharedStore.loadScheduleOverrideSince() ?? state.migratedAt)
        {
            return ShieldPlan()
        }
        let unblocks = sharedStore.permanentUnblocks(monitoredActivities: activityCenter.monitoredActivityNames)
        let underlying = ShieldResolver.plan(
            manual: state,
            enabledSchedules: unblocks,
            timedUnblocks: [],
            customDomainsEnabled: old.customDomainsEnabled,
            at: date
        )
        let entry = ManualEntry(isBlocked: true, date: baseline)
        func held<T>(_ selected: Set<T>, in layer: ManualLayer<T>, blocked: Set<T>) -> Set<T> {
            selected.intersection(blocked).filter { layer.entries[$0] == entry }
        }

        return ShieldPlan(
            applications: held(old.selection.applicationTokens, in: state.applications, blocked: underlying.applications),
            webDomains: held(old.selection.webDomainTokens, in: state.webDomains, blocked: underlying.webDomains),
            categories: held(old.selection.categoryTokens, in: state.categories, blocked: underlying.categories),
            customDomains: held(old.domains, in: state.customDomains, blocked: underlying.customDomains)
        )
    }

    func updateMainList(_ edit: SelectionEdit, at date: Date, through cutoff: Date) -> Bool {
        let old = edit.original
        let new = edit.target
        return reconcile(at: date) { state in
            let apps = old.selection != new.selection ? new.selection : nil
            let sites = new.onlyAddsWebsites(to: old) ? nil : (old.customDomainsEnabled ? new.domains : [])
            state.updateGroupItems(through: cutoff) { $0.retain(selection: apps, domains: sites) }
            if old.selection != new.selection {
                state.applications.retain(new.selection.applicationTokens, through: cutoff)
                state.webDomains.retain(new.selection.webDomainTokens, through: cutoff)
                state.categories.retain(new.selection.categoryTokens, through: cutoff)
            }
            if !new.onlyAddsWebsites(to: old) {
                state.customDomains.retain(
                    new.savedDomains,
                    through: cutoff, keepManualBlocks: old.customDomainsEnabled && new.customDomainsEnabled
                )
            }
            state.applications.inheritBlockAll(edit.inherited.applicationTokens, through: cutoff)
            state.webDomains.inheritBlockAll(edit.inherited.webDomainTokens, through: cutoff)
            state.categories.inheritBlockAll(edit.inherited.categoryTokens, through: cutoff)
            state.customDomains.inheritBlockAll(edit.domains, through: cutoff)
            if new.isEmpty, let restriction = state.appDeletionBlocked, restriction.date <= cutoff {
                state.clearBlockAllOwnedAppDeletion(at: edit.date)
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

extension SharedStoreProviding {
    func permanentUnblocks(monitoredActivities: Set<String>) -> [ScheduleDTO] {
        loadSchedules().filter {
            !$0.shouldBlock && !$0.isTimed && $0.isEffectivelyEnabled(monitoredActivities: monitoredActivities)
        }
    }
}
