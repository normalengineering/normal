import Foundation

nonisolated protocol SharedStoreProviding: Sendable {
    var lockURL: URL? { get }
    func loadStoredTimedUnblocks() -> [TimedUnblockDTO]
    func saveTimedUnblocks(_ unblocks: [TimedUnblockDTO])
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
    func loadWidgetBlockStatuses() -> [String: WidgetBlockStatus]
    func saveWidgetBlockStatuses(_ statuses: [String: WidgetBlockStatus])
    func loadWidgetGroupSelections() -> [WidgetGroupSelectionDTO]
    func saveWidgetGroupSelections(_ selections: [WidgetGroupSelectionDTO])
}

nonisolated extension SharedStoreProviding {
    func loadTimedUnblocks() -> [TimedUnblockDTO] {
        let timers = loadStoredTimedUnblocks()
        guard !timers.isEmpty else { return [] }
        return TimerCorrection.applying(loadManualBlockState()?.correctedTimers, to: timers)
    }

    func findTimedUnblock(activityName: String) -> TimedUnblockDTO? {
        loadTimedUnblocks().first { $0.activityName == activityName }
    }

    var widgetTimelineState: (timers: [TimedUnblockDTO], statuses: [String: WidgetBlockStatus]) {
        (loadTimedUnblocks(), loadWidgetBlockStatuses())
    }

    @discardableResult
    func recoverWidgetGroupSelections(from timedUnblocks: [TimedUnblockDTO]) -> [WidgetGroupSelectionDTO] {
        var groups = loadWidgetGroupSelections()
        let savedCount = groups.count
        for timer in timedUnblocks where timer.isGroupUnblock {
            guard let id = UUID(uuidString: timer.id), !groups.contains(where: { $0.id == id }) else { continue }
            groups.append(WidgetGroupSelectionDTO(id: id, selectionData: timer.selectionData, customDomains: timer.customDomains))
        }
        if groups.count != savedCount { saveWidgetGroupSelections(groups) }
        return groups
    }

    func upsertTimedUnblock(_ unblock: TimedUnblockDTO) {
        mutateTimedUnblocks { current in
            current.removeAll { $0.id == unblock.id }
            current.append(unblock)
            return true
        }
    }

    func removeTimedUnblock(id: String) {
        mutateTimedUnblocks { current in
            recoverWidgetGroupSelections(from: current.filter { $0.id == id })
            current.removeAll { $0.id == id }
            return true
        }
    }

    func removeTimedUnblocks(matching expired: [TimedUnblockDTO]) {
        guard !expired.isEmpty else { return }
        let expiredByID = Dictionary(expired.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        mutateTimedUnblocks { current in
            let originalCount = current.count
            current.removeAll { stored in
                guard let candidate = expiredByID[stored.id] else { return false }
                return stored == candidate
            }
            return current.count != originalCount
        }
    }

    private func mutateTimedUnblocks(_ transform: (inout [TimedUnblockDTO]) -> Bool) {
        SharedFileLock.withLock(at: lockURL) {
            var current = loadTimedUnblocks()
            guard transform(&current) else { return }
            saveTimedUnblocks(current)
        }
    }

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

    private func mutateUsageDayState(_ transform: (UsageDayStateDTO) -> UsageDayStateDTO) {
        let current = loadUsageDayState()
        let updated = transform(current)
        guard updated != current else { return }
        saveUsageDayState(updated)
    }
}
