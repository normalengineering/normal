import DeviceActivity
import FamilyControls
import Foundation
import Observation

@MainActor
@Observable
final class TimedUnblockService {
    private let activityCenter: any DeviceActivityProviding
    let sharedStore: any SharedStoreProviding
    private let onExpiration: @MainActor @Sendable (Date) -> Void
    private let clock: () -> Date
    private let expirationRetryDelay: Duration

    private(set) var activeUnblocks: [String: Date] = [:]
    private var expirationTasks: [String: Task<Void, Never>] = [:]

    static let mainID = "main"

    init(
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        sharedStore: any SharedStoreProviding = SharedStore(),
        clock: @escaping () -> Date = { .now },
        expirationRetryDelay: Duration = .seconds(5),
        onExpirationAt: @escaping @MainActor @Sendable (Date) -> Void
    ) {
        self.activityCenter = activityCenter
        self.sharedStore = sharedStore
        self.clock = clock
        self.expirationRetryDelay = expirationRetryDelay
        onExpiration = onExpirationAt
        restoreState()
    }

    var isMainUnblockActive: Bool {
        activeUnblocks[Self.mainID] != nil
    }

    var mainUnblockEndDate: Date? {
        activeUnblocks[Self.mainID]
    }

    func activeUnblockStartDates() -> [String: Date] {
        var starts: [String: Date] = [:]
        for unblock in sharedStore.loadTimedUnblocks() where activeUnblocks[unblock.id] != nil {
            starts[unblock.id] = unblock.startDate
        }
        return starts
    }

    func isGroupUnblockActive(groupId: UUID) -> Bool {
        activeUnblocks[groupId.uuidString] != nil
    }

    func groupUnblockEndDate(groupId: UUID) -> Date? {
        activeUnblocks[groupId.uuidString]
    }

    func withLock<T>(_ body: () throws -> T) rethrows -> T? {
        try SharedFileLock.withLock(at: sharedStore.lockURL, body)
    }

    @discardableResult
    func startMain(
        duration: TimedUnblockDuration,
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        screenTimeService: any ScreenTimeProviding,
        blockAllPreventsAppDelete: Bool = false
    ) throws -> UnblockTiming {
        try startTimedUnblock(
            id: Self.mainID,
            activityName: SharedConstants.mainTimedUnblockActivityName,
            isGroupUnblock: false,
            duration: duration,
            selection: selection,
            customDomains: customDomains,
            blockAllPreventsAppDelete: blockAllPreventsAppDelete,
            screenTimeService: screenTimeService
        )
    }

    @discardableResult
    func startGroup(
        duration: TimedUnblockDuration,
        groupId: UUID,
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        screenTimeService: any ScreenTimeProviding
    ) throws -> UnblockTiming {
        try startTimedUnblock(
            id: groupId.uuidString,
            activityName: SharedConstants.groupTimedUnblockActivityName(for: groupId),
            isGroupUnblock: true,
            duration: duration,
            selection: selection,
            customDomains: customDomains,
            blockAllPreventsAppDelete: nil,
            screenTimeService: screenTimeService
        )
    }

    func cancelGroup(
        groupId: UUID,
        screenTimeService: any ScreenTimeProviding
    ) -> Bool {
        let id = groupId.uuidString
        let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupId)
        guard
            activeUnblocks[id] != nil
                || sharedStore.findTimedUnblock(activityName: activityName) != nil
        else { return true }
        let expiry = withLock {
            expireStoredGroupTimer(groupId: groupId, screenTimeService: screenTimeService)
        }
        switch expiry {
        case .noTimer:
            return true
        case .stopped(let stoppedActivity):
            stopMonitoring(activityNames: [stoppedActivity])
            return true
        case .failed, nil:
            return false
        }
    }

    private enum GroupTimerExpiry {
        case noTimer
        case stopped(String)
        case failed
    }

    private func expireStoredGroupTimer(
        groupId: UUID,
        screenTimeService: any ScreenTimeProviding
    ) -> GroupTimerExpiry {
        let id = groupId.uuidString
        let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupId)
        let existing = sharedStore.findTimedUnblock(activityName: activityName)
        guard activeUnblocks[id] != nil || existing != nil else { return .noTimer }
        let now = clock()
        if let existing {
            let expired = TimedUnblockDTO(
                id: existing.id,
                selectionData: existing.selectionData,
                endDate: min(existing.endDate, now),
                activityName: existing.activityName,
                isGroupUnblock: existing.isGroupUnblock,
                blockAllPreventsAppDelete: existing.blockAllPreventsAppDelete,
                customDomains: existing.customDomains,
                startDate: existing.startDate
            )
            sharedStore.upsertTimedUnblock(expired)
            guard screenTimeService.reconcile(at: now) else {
                sharedStore.upsertTimedUnblock(existing)
                return .failed
            }
            cancelExpiration(id: id)
            activeUnblocks.removeValue(forKey: id)
            sharedStore.removeTimedUnblocks(matching: [expired])
            return .stopped(activityName)
        }
        guard screenTimeService.reconcile(at: now) else { return .failed }
        cancelExpiration(id: id)
        activeUnblocks.removeValue(forKey: id)
        return .stopped(activityName)
    }

    func clearAll() {
        guard let activityNames = withLock({ clearStoredTimers() }) else { return }
        stopMonitoring(activityNames: activityNames)
    }

    func clearStoredTimers() -> [String] {
        let stored = sharedStore.loadTimedUnblocks()
        sharedStore.recoverWidgetGroupSelections(from: stored)
        sharedStore.saveTimedUnblocks([])
        let keys = Set(activeUnblocks.keys).union(stored.map(\.id))
        let activityNames = Array(activityNamesFor(stored: stored, keys: keys))
        for (_, task) in expirationTasks {
            task.cancel()
        }
        expirationTasks.removeAll()
        activeUnblocks.removeAll()
        return activityNames
    }

    func clearStoredGroupTimer(groupId: UUID) -> String? {
        let id = groupId.uuidString
        let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupId)
        let hadTimer = activeUnblocks[id] != nil || sharedStore.findTimedUnblock(activityName: activityName) != nil
        guard hadTimer else { return nil }
        sharedStore.removeTimedUnblock(id: id)
        cancelExpiration(id: id)
        activeUnblocks.removeValue(forKey: id)
        return activityName
    }

    func stopMonitoring(activityNames: [String]) {
        if !activityNames.isEmpty {
            activityCenter.stopMonitoring(activityNames.map { DeviceActivityName($0) })
        }
        syncHeartbeat()
    }

    private enum SelectionUpdateOutcome {
        case updated
        case failed
        case stale
    }

    func updateMainSelection(
        _ selection: FamilyActivitySelection,
        customDomains: [String] = [],
        screenTimeService: any ScreenTimeProviding
    ) -> Bool {
        let activityName = SharedConstants.mainTimedUnblockActivityName
        guard
            activeUnblocks[Self.mainID] != nil
                || sharedStore.findTimedUnblock(activityName: activityName) != nil
        else { return true }
        guard let selectionData = try? selection.toData() else { return false }
        let outcome: SelectionUpdateOutcome =
            withLock {
                let now = clock()
                guard let existing = sharedStore.findTimedUnblock(activityName: activityName),
                    existing.endDate > now
                else {
                    return .stale
                }
                let previous =
                    (try? FamilyActivitySelection.fromData(existing.selectionData))
                    ?? FamilyActivitySelection()
                guard
                    screenTimeService.updateMainList(
                        from: previous,
                        customDomains: existing.customDomains,
                        to: selection,
                        customDomains: customDomains,
                        addedBlockedAsOf: (existing.startDate ?? now).addingTimeInterval(-1)
                    )
                else { return .failed }
                persist(
                    id: Self.mainID,
                    selectionData: selectionData,
                    customDomains: customDomains,
                    startDate: existing.startDate,
                    endDate: existing.storedEndDate,
                    activityName: activityName,
                    isGroupUnblock: false,
                    blockAllPreventsAppDelete: existing.blockAllPreventsAppDelete
                )
                return .updated
            } ?? .failed
        switch outcome {
        case .updated:
            return true
        case .failed:
            return false
        case .stale:
            cancelExpiration(id: Self.mainID)
            activeUnblocks.removeValue(forKey: Self.mainID)
            reconcile(screenTimeService: screenTimeService)
            return true
        }
    }

    func updateGroupSelection(
        groupId: UUID,
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        screenTimeService: any ScreenTimeProviding
    ) -> Bool {
        narrowGroupUnblock(groupId: groupId, screenTimeService: screenTimeService) { existing, existingSelection in
            (
                selection.intersection(existingSelection),
                CustomDomains.subset(customDomains, of: existing.customDomains)
            )
        }
    }

    private func narrowGroupUnblock(
        groupId: UUID,
        screenTimeService: any ScreenTimeProviding,
        transform: (TimedUnblockDTO, FamilyActivitySelection) -> (FamilyActivitySelection, [String])
    ) -> Bool {
        let id = groupId.uuidString
        let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupId)
        guard
            activeUnblocks[id] != nil
                || sharedStore.findTimedUnblock(activityName: activityName) != nil
        else { return true }
        enum Outcome {
            case completed
            case canceled(activityName: String)
            case failed

            init(_ expiry: GroupTimerExpiry) {
                switch expiry {
                case .noTimer: self = .completed
                case .stopped(let name): self = .canceled(activityName: name)
                case .failed: self = .failed
                }
            }
        }

        let outcome: Outcome? = withLock {
            let now = clock()
            guard let existing = sharedStore.findTimedUnblock(activityName: activityName) else {
                guard activeUnblocks[id] != nil else { return .completed }
                return Outcome(expireStoredGroupTimer(groupId: groupId, screenTimeService: screenTimeService))
            }
            guard existing.endDate > now else {
                return Outcome(expireStoredGroupTimer(groupId: groupId, screenTimeService: screenTimeService))
            }
            guard let existingSelection = try? FamilyActivitySelection.fromData(existing.selectionData) else {
                return Outcome(expireStoredGroupTimer(groupId: groupId, screenTimeService: screenTimeService))
            }
            let hadItems = !existingSelection.isEmpty || !existing.customDomains.isEmpty
            let (effectiveSelection, effectiveDomains) = transform(existing, existingSelection)
            if hadItems, effectiveSelection.isEmpty, effectiveDomains.isEmpty {
                return Outcome(expireStoredGroupTimer(groupId: groupId, screenTimeService: screenTimeService))
            }
            guard effectiveSelection != existingSelection || effectiveDomains != existing.customDomains else {
                return .completed
            }
            guard let selectionData = try? effectiveSelection.toData() else { return .failed }
            if sharedStore.loadManualBlockState() == nil {
                guard screenTimeService.reconcile(at: now) else { return .failed }
            } else {
                sharedStore.recoverWidgetGroupSelections(from: [existing])
            }
            persist(
                id: id,
                selectionData: selectionData,
                customDomains: effectiveDomains,
                startDate: existing.startDate,
                endDate: existing.storedEndDate,
                activityName: activityName,
                isGroupUnblock: true
            )
            guard screenTimeService.reconcile(at: now) else {
                sharedStore.upsertTimedUnblock(existing)
                return .failed
            }
            return .completed
        }
        guard let outcome else { return false }
        switch outcome {
        case .completed:
            return true
        case .canceled(let stoppedActivity):
            stopMonitoring(activityNames: [stoppedActivity])
            return true
        case .failed:
            return false
        }
    }

    private func startTimedUnblock(
        id: String,
        activityName: String,
        isGroupUnblock: Bool,
        duration: TimedUnblockDuration,
        selection: FamilyActivitySelection,
        customDomains: [String],
        blockAllPreventsAppDelete: Bool?,
        screenTimeService: any ScreenTimeProviding
    ) throws -> UnblockTiming {
        let selectionData = try selection.toData()
        guard let stored = withLock({ sharedStore.loadTimedUnblocks() }) else {
            throw BlockActionError.reconciliationFailed
        }
        let start = clock()
        let name = DeviceActivityName(activityName)
        var previous: DeviceActivitySchedule?
        if let existing = stored.first(where: { $0.id == id }) {
            if existing.endDate > start {
                previous = activityCenter.registeredSchedule(for: name)
            } else if !screenTimeService.reconcile(at: start) {
                throw BlockActionError.reconciliationFailed
            }
        }
        if previous != nil {
            try activityCenter.ensureHeartbeat()
        }
        let endDate = Self.endDate(of: duration, from: start)
        let timing: UnblockTiming
        do {
            timing = try scheduleActivity(name: name, start: start, endDate: endDate)
        } catch {
            restoreActivity(previous, name: name)
            throw error
        }

        let dto = TimedUnblockDTO(
            id: id,
            selectionData: selectionData,
            endDate: endDate,
            activityName: activityName,
            isGroupUnblock: isGroupUnblock,
            blockAllPreventsAppDelete: blockAllPreventsAppDelete,
            customDomains: customDomains,
            startDate: start
        )
        let canceledGroups: [TimedUnblockDTO]? = withLock {
            let previousStored = sharedStore.loadTimedUnblocks()
            let nextStored =
                previousStored.filter { $0.id != id && (isGroupUnblock || !$0.isGroupUnblock) } + [dto]
            let canceled = isGroupUnblock ? [] : previousStored.filter(\.isGroupUnblock)
            if !canceled.isEmpty {
                sharedStore.recoverWidgetGroupSelections(from: canceled)
            }
            sharedStore.saveTimedUnblocks(nextStored)
            screenTimeService.reconcile()
            return canceled
        }
        guard let canceledGroups else {
            if previous != nil {
                restoreActivity(previous, name: name)
            } else if timing == .exact {
                activityCenter.stopMonitoring([name])
            }
            throw BlockActionError.reconciliationFailed
        }

        if !isGroupUnblock {
            stopInMemoryAndMonitoring(for: canceledGroups)
        }
        activeUnblocks[id] = endDate
        scheduleExpiration(id: id, at: endDate)
        syncHeartbeat()
        return timing
    }

    private func stopInMemoryAndMonitoring(for storedGroups: [TimedUnblockDTO]) {
        let groupKeys = Set(activeUnblocks.keys.filter { $0 != Self.mainID })
            .union(storedGroups.map(\.id))
        let activityNames = activityNamesFor(stored: storedGroups, keys: groupKeys)
        for key in groupKeys {
            cancelExpiration(id: key)
            activeUnblocks.removeValue(forKey: key)
        }
        if !activityNames.isEmpty {
            activityCenter.stopMonitoring(activityNames.map { DeviceActivityName($0) })
        }
    }

    private func activityNamesFor<C: Collection<String>>(stored: [TimedUnblockDTO], keys: C) -> Set<String> {
        Set(
            stored.map(\.activityName)
                + keys.map { key in
                    UUID(uuidString: key).map(SharedConstants.groupTimedUnblockActivityName(for:))
                        ?? SharedConstants.mainTimedUnblockActivityName
                }
        )
    }

    private func persist(
        id: String,
        selectionData: Data,
        customDomains: [String],
        startDate: Date?,
        endDate: Date,
        activityName: String,
        isGroupUnblock: Bool,
        blockAllPreventsAppDelete: Bool? = nil
    ) {
        let dto = TimedUnblockDTO(
            id: id,
            selectionData: selectionData,
            endDate: endDate,
            activityName: activityName,
            isGroupUnblock: isGroupUnblock,
            blockAllPreventsAppDelete: blockAllPreventsAppDelete,
            customDomains: customDomains,
            startDate: startDate
        )
        sharedStore.upsertTimedUnblock(dto)
    }

    private func scheduleExpiration(id: String, at date: Date) {
        cancelExpiration(id: id)
        guard date > clock() else {
            expire(id: id)
            return
        }
        expirationTasks[id] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval = date.timeIntervalSince(self.clock())
                guard interval > 0 else { break }
                try? await Task.sleep(for: .seconds(interval))
            }
            guard !Task.isCancelled, let self else { return }
            self.expire(id: id)
        }
    }

    private func scheduleExpirationRetry(id: String) {
        cancelExpiration(id: id)
        let delay = expirationRetryDelay
        expirationTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.expire(id: id)
        }
    }

    private func expire(id: String) {
        let outcome: (rescheduled: Date?, activeActivityNames: Set<String>)? = withLock {
            let now = clock()
            let matching = sharedStore.loadTimedUnblocks().filter { $0.id == id }
            if let active = matching.first(where: { $0.endDate > now }) {
                activeUnblocks[id] = active.endDate
                return (active.endDate, Set(sharedStore.loadTimedUnblocks().map(\.activityName)))
            }
            activeUnblocks.removeValue(forKey: id)
            expirationTasks.removeValue(forKey: id)
            onExpiration(now)
            sharedStore.removeTimedUnblocks(matching: matching.filter { $0.endDate <= now })
            return (nil, Set(sharedStore.loadTimedUnblocks().map(\.activityName)))
        }
        if let outcome {
            if let endDate = outcome.rescheduled {
                scheduleExpiration(id: id, at: endDate)
            }
            stopOrphanedTimedUnblockActivities(keeping: outcome.activeActivityNames)
            syncHeartbeat()
        } else {
            activeUnblocks.removeValue(forKey: id)
            scheduleExpirationRetry(id: id)
        }
    }

    private func stopOrphanedTimedUnblockActivities(keeping activeActivityNames: Set<String>) {
        let orphaned = activityCenter.monitoredActivityNames
            .filter { SharedConstants.isTimedUnblockActivity($0) && !activeActivityNames.contains($0) }
        if !orphaned.isEmpty {
            activityCenter.stopMonitoring(orphaned.map { DeviceActivityName($0) })
        }
    }

    private func cancelExpiration(id: String) {
        expirationTasks[id]?.cancel()
        expirationTasks.removeValue(forKey: id)
    }

    private static func endDate(of duration: TimedUnblockDuration, from start: Date) -> Date {
        SharedConstants.timedUnblockDeadline(for: start.addingTimeInterval(duration.timeInterval))
    }

    private func restoreActivity(_ previous: DeviceActivitySchedule?, name: DeviceActivityName) {
        guard let previous, activityCenter.registeredSchedule(for: name) != previous else { return }
        try? activityCenter.startMonitoring(name, during: previous, events: [:])
    }

    private func scheduleActivity(name: DeviceActivityName, start: Date, endDate: Date) throws -> UnblockTiming {
        let schedule = DeviceActivityScheduleFactory.window(from: start, to: endDate)
        do {
            try activityCenter.startMonitoring(
                name,
                during: schedule,
                events: [:]
            )
            return .exact
        } catch DeviceActivityCenter.MonitoringError.excessiveActivities
            where activityCenter.monitoredActivityNames.contains(SharedConstants.reblockHeartbeatActivityName)
        {
            return .mayEndLate
        }
    }

    private func syncHeartbeat() {
        activityCenter.syncHeartbeat(sharedStore: sharedStore, at: clock())
    }

    func refresh(screenTimeService: any ScreenTimeProviding) {
        reconcile(screenTimeService: screenTimeService)
    }

    private func restoreState() {
        for unblock in sharedStore.loadTimedUnblocks() where unblock.endDate > clock() {
            activeUnblocks[unblock.id] = unblock.endDate
            scheduleExpiration(id: unblock.id, at: unblock.endDate)
        }
    }

    func reconcile(screenTimeService: any ScreenTimeProviding) {
        let result: (activeToSchedule: [(String, Date)], activeActivityNames: Set<String>)? = withLock {
            let now = clock()
            let expired = sharedStore.loadTimedUnblocks().filter { $0.endDate <= now }
            screenTimeService.reconcile(at: now)
            sharedStore.removeTimedUnblocks(matching: expired)
            let stored = sharedStore.loadTimedUnblocks()
            let storedIDs = Set(stored.map(\.id))
            for staleID in Array(activeUnblocks.keys) where !storedIDs.contains(staleID) {
                cancelExpiration(id: staleID)
                activeUnblocks.removeValue(forKey: staleID)
            }
            var toSchedule: [(String, Date)] = []
            for unblock in stored where unblock.endDate > now {
                activeUnblocks[unblock.id] = unblock.endDate
                toSchedule.append((unblock.id, unblock.endDate))
            }
            return (toSchedule, Set(stored.map(\.activityName)))
        }
        if let result {
            for (id, endDate) in result.activeToSchedule {
                scheduleExpiration(id: id, at: endDate)
            }
            stopOrphanedTimedUnblockActivities(keeping: result.activeActivityNames)
            syncHeartbeat()
        } else {
            let now = clock()
            var expiredIDs = Set<String>()
            for (id, endDate) in Array(activeUnblocks) where endDate <= now {
                activeUnblocks.removeValue(forKey: id)
                expiredIDs.insert(id)
            }
            for unblock in sharedStore.loadTimedUnblocks() {
                if unblock.endDate > now {
                    if activeUnblocks[unblock.id] != unblock.endDate || expirationTasks[unblock.id] == nil {
                        activeUnblocks[unblock.id] = unblock.endDate
                        scheduleExpiration(id: unblock.id, at: unblock.endDate)
                    }
                } else {
                    expiredIDs.insert(unblock.id)
                }
            }
            for id in expiredIDs {
                scheduleExpirationRetry(id: id)
            }
        }
    }
}

extension TimedUnblockService {
    @discardableResult
    func startMain(
        duration: TimedUnblockDuration,
        mainSelection: SelectedApps,
        settings: Settings,
        screenTimeService: any ScreenTimeProviding
    ) throws -> UnblockTiming {
        try startMain(
            duration: duration,
            selection: mainSelection.selection,
            customDomains: settings.enableCustomDomains ? mainSelection.customDomains : [],
            screenTimeService: screenTimeService,
            blockAllPreventsAppDelete: settings.blockAllPreventsAppDelete
        )
    }
}

enum UnblockTiming: Equatable {
    case exact
    case mayEndLate
}
