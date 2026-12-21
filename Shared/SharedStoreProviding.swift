import Foundation

nonisolated enum SharedFileLock {
    private static let threadKey = "com.normalengineering.normal.SharedFileLock.depths"

    private static var defaultURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: SharedConstants.appGroupID)?
            .appending(path: "shields.lock")
    }

    static func withLock<T>(at url: URL? = nil, _ body: () throws -> T) rethrows -> T? {
        guard let path = (url ?? defaultURL)?.standardizedFileURL.path(percentEncoded: false) else {
            return try body()
        }
        if currentDepth(for: path) > 0 {
            adjustDepth(for: path, by: 1)
            defer { adjustDepth(for: path, by: -1) }
            return try body()
        }

        let descriptor = open(path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { return nil }
        }
        defer { flock(descriptor, LOCK_UN) }

        adjustDepth(for: path, by: 1)
        defer { adjustDepth(for: path, by: -1) }
        return try body()
    }

    private static func currentDepth(for path: String) -> Int {
        let depths = Thread.current.threadDictionary[threadKey] as? [String: Int]
        return depths?[path] ?? 0
    }

    private static func adjustDepth(for path: String, by delta: Int) {
        var depths = (Thread.current.threadDictionary[threadKey] as? [String: Int]) ?? [:]
        let next = (depths[path] ?? 0) + delta
        if next > 0 {
            depths[path] = next
        } else {
            depths.removeValue(forKey: path)
        }
        Thread.current.threadDictionary[threadKey] = depths
    }
}

nonisolated protocol SharedStoreProviding: Sendable {
    var lockURL: URL? { get }
    func loadTimedUnblocks() -> [TimedUnblockDTO]
    func saveTimedUnblocks(_ unblocks: [TimedUnblockDTO])
    @discardableResult
    func upsertTimedUnblock(_ unblock: TimedUnblockDTO) -> Bool
    @discardableResult
    func removeTimedUnblock(id: String) -> Bool
    func findTimedUnblock(activityName: String) -> TimedUnblockDTO?
    func saveSchedules(_ dtos: [ScheduleDTO])
    func loadSchedules() -> [ScheduleDTO]
    func isScheduleOverrideActive() -> Bool
    func loadScheduleOverrideSince() -> Date?
    func isCustomDomainsEnabled() -> Bool
    func setCustomDomainsEnabled(_ enabled: Bool)
    func isAdultContentEnabled() -> Bool
    func setAdultContentEnabled(_ enabled: Bool)
    func isHideBlockedAppsEnabled() -> Bool
    func setHideBlockedAppsEnabled(_ enabled: Bool)
    func saveUsageLimits(_ limits: [UsageLimitDTO])
    func loadUsageLimits() -> [UsageLimitDTO]
    func saveUsageDayState(_ state: UsageDayStateDTO)
    func loadUsageDayState() -> UsageDayStateDTO
    func saveUsageRegistration(_ fingerprint: String?)
    func loadUsageRegistration() -> String?
    func saveUsageLimitsIntervalStart(_ date: Date)
    func loadUsageLimitsIntervalStart() -> Date?
    func saveUsageLimitsRegisteredAt(_ date: Date)
    func loadUsageLimitsRegisteredAt() -> Date?
    func saveUsageLimitConfig(_ config: UsageLimitConfig)
    func loadUsageLimitConfig() -> UsageLimitConfig
    func saveManualBlockState(_ state: ManualBlockState)
    func loadManualBlockState() -> ManualBlockState?
    func loadWidgetBlockStatuses() -> [String: String]
    func saveWidgetBlockStatuses(_ statuses: [String: String])
    func loadWidgetGroupSelections() -> [WidgetGroupSelectionDTO]
    func saveWidgetGroupSelections(_ selections: [WidgetGroupSelectionDTO])
}

extension SharedStoreProviding {
    var lockURL: URL? { nil }

    var usagePeriod: UsagePeriod {
        loadUsageLimitConfig().period
    }

    func usageState(for id: UUID, on date: Date = .now) -> UsageLimitState {
        loadUsageDayState().state(for: id, on: date, period: usagePeriod)
    }

    func usageStates(for ids: [UUID], on date: Date = .now) -> [UUID: UsageLimitState] {
        let dayState = loadUsageDayState()
        let period = usagePeriod
        return Dictionary(
            ids.map { ($0, dayState.state(for: $0, on: date, period: period)) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func recordUsageState(_ state: UsageLimitState, for id: UUID, on date: Date = .now) {
        let period = usagePeriod
        mutateUsageDayState { $0.recording(state, for: id, on: date, period: period) }
    }

    func clearUsageState(for id: UUID, on date: Date = .now) {
        let period = usagePeriod
        mutateUsageDayState { $0.clearing(id, on: date, period: period) }
    }

    func resetUsageDayIfStale(on date: Date = .now) {
        let period = usagePeriod
        guard loadUsageDayState().isStale(on: date, period: period) else { return }
        saveUsageDayState(.fresh(on: date, period: period))
    }

    func moveUsageDay(from old: UsagePeriod, to new: UsagePeriod, on date: Date = .now) {
        mutateUsageDayState { $0.moving(from: old, to: new, on: date) }
    }

    func overrideUsageDay(on date: Date = .now) {
        saveUsageDayState(loadUsageDayState().overriding(on: date, period: usagePeriod))
    }

    func isUsageDayOverridden(on date: Date = .now) -> Bool {
        let current = loadUsageDayState()
        return !current.isStale(on: date, period: usagePeriod) && current.isOverridden
    }

    func reachedUsageLimits(on date: Date = .now) -> [UsageLimitDTO] {
        guard !isUsageDayOverridden(on: date) else { return [] }
        let limits = loadUsageLimits()
        let states = usageStates(for: limits.map(\.id), on: date)
        return limits.filter { states[$0.id] == .reached }
    }

    @discardableResult
    func removeTimedUnblocks(matching expired: [TimedUnblockDTO], lockURL: URL? = nil) -> Bool {
        guard !expired.isEmpty else { return false }
        return SharedFileLock.withLock(at: lockURL ?? self.lockURL) {
            let expiredByID = Dictionary(expired.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            let current = loadTimedUnblocks()
            let kept = current.filter { stored in
                guard let candidate = expiredByID[stored.id] else { return true }
                return stored != candidate
            }
            guard kept.count != current.count else { return false }
            saveTimedUnblocks(kept)
            return true
        } ?? false
    }

    private func mutateUsageDayState(_ transform: (UsageDayStateDTO) -> UsageDayStateDTO) {
        let current = loadUsageDayState()
        let updated = transform(current)
        guard updated != current else { return }
        saveUsageDayState(updated)
    }
}
