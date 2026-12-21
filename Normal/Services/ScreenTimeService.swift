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
    private let lockURL: URL?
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
        lockURL: URL? = nil,
        clock: @escaping () -> Date = { .now }
    ) {
        self.defaults = defaults
        self.shield =
            shield
            ?? (UITestSupport.isActive ? InMemoryShieldStore() : ManagedSettingsShieldStore())
        self.sharedStore = sharedStore
        self.activityCenter = activityCenter
        self.lockURL = lockURL
        self.clock = clock
    }

    private var effectiveLockURL: URL? {
        lockURL ?? sharedStore.lockURL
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

    @discardableResult
    func enablePreventAppDelete() -> Bool {
        reconcile { $0.setAppDeletionBlocked(true, at: clock()) }
    }

    @discardableResult
    func disablePreventAppDelete(_ proof: KeyProof) -> Bool {
        guard proof.coversAllApps else { return false }
        return reconcile { $0.setAppDeletionBlocked(false, at: clock()) }
    }

    @discardableResult
    func blockAll(
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        blockAllPreventsAppDelete: Bool
    ) -> Bool {
        reconcile { state in
            let now = clock()
            state.blockAll(selection, customDomains: customDomains, at: now)
            if blockAllPreventsAppDelete {
                state.setAppDeletionBlocked(true, at: now)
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

    @discardableResult
    func block(selection: FamilyActivitySelection, customDomains: [String] = []) -> Bool {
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
        addedBlockedAsOf addedDate: Date
    ) -> Bool {
        reconcile { state in
            state.unblock(
                old.subtracting(new),
                customDomains: oldDomains.filter { !newDomains.contains($0) },
                at: clock()
            )
            state.block(
                new.subtracting(old),
                customDomains: newDomains.filter { !oldDomains.contains($0) },
                at: addedDate
            )
        }
    }

    @discardableResult
    func removeAllRestrictions() -> Bool {
        let cleared =
            SharedFileLock.withLock(at: effectiveLockURL) {
                let previousAdultContent = sharedStore.isAdultContentEnabled()
                sharedStore.setAdultContentEnabled(false)
                let reset = reconcile { state in
                    let now = clock()
                    state.unblockAll(at: now)
                    state.setAppDeletionBlocked(false, at: now)
                }
                guard reset else {
                    sharedStore.setAdultContentEnabled(previousAdultContent)
                    return false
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

    @discardableResult
    func blockAdultContent() -> Bool {
        setAdultContentEnabled(true)
    }

    @discardableResult
    func allowAdultContent(_ proof: KeyProof) -> Bool {
        guard proof.coversAllApps else { return false }
        return setAdultContentEnabled(false)
    }

    @discardableResult
    private func setAdultContentEnabled(_ enabled: Bool) -> Bool {
        let applied =
            SharedFileLock.withLock(at: effectiveLockURL) {
                let previous = sharedStore.isAdultContentEnabled()
                sharedStore.setAdultContentEnabled(enabled)
                guard reconcile() else {
                    sharedStore.setAdultContentEnabled(previous)
                    return false
                }
                return true
            } ?? false
        if !applied {
            notifyUpdate()
        }
        return applied
    }

    @discardableResult
    func setHidingBlockedApps(_ hidden: Bool) -> Bool {
        let applied =
            SharedFileLock.withLock(at: effectiveLockURL) {
                let previous = sharedStore.isHideBlockedAppsEnabled()
                sharedStore.setHideBlockedAppsEnabled(hidden)
                guard reconcile() else {
                    sharedStore.setHideBlockedAppsEnabled(previous)
                    return false
                }
                return true
            } ?? false
        if !applied {
            notifyUpdate()
        }
        return applied
    }

    @discardableResult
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
            at: date ?? clock(),
            lockURL: effectiveLockURL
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
        CallbackLog.record("app reconcile: \(plan.map { "\($0.applications.count) apps" } ?? "skipped, data protected")")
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

    func hasActiveCustomDomainFilter() -> Bool {
        _ = lastUpdate
        return shield.hasActiveCustomDomainFilter()
    }
}
