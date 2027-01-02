import DeviceActivity
import FamilyControls
import Foundation
import Observation

@MainActor
@Observable
final class TimedUnblockService {
    private let activityCenter: any DeviceActivityProviding
    let sharedStore: any SharedStoreProviding
    private let onExpiration: @MainActor @Sendable (Date) -> Bool
    private let clock: () -> Date
    private let expirationRetryDelay: Duration
    let pendingEdits: PendingEdits?
    private let prepareSchedules: (TimedUnblockService) -> Bool
    private let notificationCenter: NotificationCenter
    @ObservationIgnored private var clockObserver: (any NSObjectProtocol)?

    private(set) var activeUnblocks: [String: Date] = [:]
    private var expirationTasks: [String: Task<Void, Never>] = [:]

    static let mainID = "main"

    init(
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        sharedStore: any SharedStoreProviding = SharedStore(),
        clock: @escaping () -> Date = { .now },
        expirationRetryDelay: Duration = .seconds(5),
        pendingEdits: PendingEdits? = nil,
        notificationCenter: NotificationCenter = .default,
        prepareSchedules: @escaping (TimedUnblockService) -> Bool = { _ in true },
        onExpirationAt: @escaping @MainActor @Sendable (Date) -> Bool
    ) {
        self.activityCenter = activityCenter
        self.sharedStore = sharedStore
        self.clock = clock
        self.expirationRetryDelay = expirationRetryDelay
        self.pendingEdits = pendingEdits
        self.notificationCenter = notificationCenter
        self.prepareSchedules = prepareSchedules
        onExpiration = onExpirationAt
        restoreState()
        observeClockChanges()
    }

    convenience init(
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        sharedStore: any SharedStoreProviding = SharedStore(),
        clock: @escaping () -> Date = { .now },
        notificationCenter: NotificationCenter = .default,
        screenTime: ScreenTimeService,
        scheduleService: ScheduleService
    ) {
        self.init(
            activityCenter: activityCenter,
            sharedStore: sharedStore,
            clock: clock,
            pendingEdits: scheduleService.pendingEdits,
            notificationCenter: notificationCenter,
            prepareSchedules: { timers in
                MainSelectionEditor.recoverPendingEdits(screenTime: screenTime, timers: timers, scheduleService: scheduleService)
                    && scheduleService.repairStaleSchedules(screenTimeService: screenTime)
            },
            onExpirationAt: { screenTime.reconcile(at: $0) }
        )
    }

    isolated deinit {
        if let clockObserver {
            notificationCenter.removeObserver(clockObserver)
        }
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

    func checkSavedSelection(screenTime: any ScreenTimeProviding) throws {
        _ = try sharedStore.selectionForEdit(in: pendingEdits?.container, pendingEdits: pendingEdits, screenTime: screenTime)
    }

    func canEdit(screenTime: any ScreenTimeProviding, at date: Date, hasEditAccess: () -> Bool) -> Bool {
        do {
            try checkSavedSelection(screenTime: screenTime)
            return screenTime.reconcile(at: date) && hasEditAccess()
        } catch {
            return false
        }
    }

    func withRecoveredState<T>(_ body: () throws -> T) rethrows -> T? {
        guard prepareSchedules(self) else { return nil }
        return try withLock(body)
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

    func clearStoredTimers(matching originals: [TimedUnblockDTO]) -> [String] {
        let stored = sharedStore.loadStoredTimedUnblocks()
        return originals.compactMap { original in
            if let current = stored.first(where: { $0.id == original.id }), !current.isSameBreak(as: original) { return nil }
            return clearStoredTimer(id: original.id, activityName: original.activityName) ?? original.activityName
        }
    }

    func clearStoredMainTimer() -> String? {
        clearStoredTimer(id: Self.mainID, activityName: SharedConstants.mainTimedUnblockActivityName)
    }

    func clearStoredGroupTimer(groupId: UUID) -> String? {
        clearStoredTimer(id: groupId.uuidString, activityName: SharedConstants.groupTimedUnblockActivityName(for: groupId))
    }

    private func clearStoredTimer(id: String, activityName: String) -> String? {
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

    var now: Date { clock() }

    var permanentUnblocks: [ScheduleDTO] {
        sharedStore.permanentUnblocks(monitoredActivities: activityCenter.monitoredActivityNames)
    }

    func activeStoredMainTimer(at date: Date) -> TimedUnblockDTO? {
        guard let existing = sharedStore.findTimedUnblock(activityName: SharedConstants.mainTimedUnblockActivityName),
            existing.endDate > date
        else { return nil }
        return existing
    }

    func clearStaleMainTimer() {
        cancelExpiration(id: Self.mainID)
        activeUnblocks.removeValue(forKey: Self.mainID)
    }

    func persistMainSelection(
        selectionData: Data,
        customDomains: [String],
        matching existing: TimedUnblockDTO
    ) {
        sharedStore.upsertTimedUnblock(existing.replacingSelection(selectionData, domains: customDomains))
    }

    func pruneGroupTimers(from old: SelectionConstraint, to new: SelectionConstraint, at date: Date, startedBy: Date) -> [String] {
        let apps = new.selection == old.selection ? nil : new.selection
        var stopped: [String] = []
        let blocks = sharedStore.loadManualBlockState()?.groupBlocks
        for timer in sharedStore.loadTimedUnblocks() where timer.isGroupUnblock && timer.endDate > date && timer.effectiveStartDate <= startedBy {
            guard let groupID = UUID(uuidString: timer.id) else { continue }
            var added = blocks?[groupID]?.added
            added?.retain(selection: apps, domains: new.domains)
            if let kept = try? timer.narrowed(to: apps, domains: new.effectiveCustomDomains, keepDeadline: added?.isEmpty == false) {
                guard kept != timer else { continue }
                sharedStore.recoverWidgetGroupSelections(from: [timer])
                sharedStore.upsertTimedUnblock(kept)
            } else if let name = clearStoredGroupTimer(groupId: groupID) {
                stopped.append(name)
            }
        }
        return stopped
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
        guard prepareSchedules(self) else { throw BlockActionError.reconciliationFailed }
        let selectionData = try selection.toData()
        if sharedStore.loadManualBlockState() == nil, !screenTimeService.reconcile() {
            throw BlockActionError.reconciliationFailed
        }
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
            startDate: start,
            instanceID: UUID()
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

    private func observeClockChanges() {
        clockObserver = notificationCenter.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.restartExpirations()
            }
        }
    }

    private func restartExpirations() {
        for (id, endDate) in activeUnblocks {
            scheduleExpiration(id: id, at: endDate)
        }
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

    private enum ExpiryFailure: Error {
        case refresh, expiredBreak
    }

    private func withExpiryLock<T>(_ update: () throws -> T) -> T? {
        do {
            return try withLock(update)
        } catch {
            if case ExpiryFailure.expiredBreak = error {
                try? activityCenter.ensureHeartbeat()
            }
            return nil
        }
    }

    private func finishExpiry(_ expired: [TimedUnblockDTO], reconciled: Bool) throws {
        guard reconciled else { throw expired.isEmpty ? ExpiryFailure.refresh : ExpiryFailure.expiredBreak }
        sharedStore.removeTimedUnblocks(matching: expired)
    }

    private enum ExpiryOutcome {
        case replacement(Date)
        case applied(keeping: Set<String>)
    }

    private func expire(id: String) {
        _ = prepareSchedules(self)
        let outcome: ExpiryOutcome? = withExpiryLock {
            let now = clock()
            let matching = sharedStore.loadTimedUnblocks().filter { $0.id == id }
            if let active = matching.first(where: { $0.endDate > now }) {
                activeUnblocks[id] = active.endDate
                return .replacement(active.endDate)
            }
            activeUnblocks.removeValue(forKey: id)
            expirationTasks.removeValue(forKey: id)
            try finishExpiry(matching, reconciled: onExpiration(now))
            return .applied(keeping: Set(sharedStore.loadTimedUnblocks().map(\.activityName)))
        }
        switch outcome {
        case .replacement(let endDate):
            scheduleExpiration(id: id, at: endDate)
        case .applied(let names):
            stopOrphanedTimedUnblockActivities(keeping: names)
        case nil:
            activeUnblocks.removeValue(forKey: id)
            scheduleExpirationRetry(id: id)
            return
        }
        syncHeartbeat()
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

    @discardableResult
    func refresh(screenTimeService: any ScreenTimeProviding) -> Bool {
        reconcile(screenTimeService: screenTimeService)
    }

    private func restoreState() {
        for unblock in sharedStore.loadTimedUnblocks() where unblock.endDate > clock() {
            activeUnblocks[unblock.id] = unblock.endDate
            scheduleExpiration(id: unblock.id, at: unblock.endDate)
        }
    }

    @discardableResult
    func reconcile(screenTimeService: any ScreenTimeProviding) -> Bool {
        let prepared = prepareSchedules(self)
        let result: (active: [String: Date], activeActivityNames: Set<String>)? = withExpiryLock {
            let now = clock()
            let expired = sharedStore.loadTimedUnblocks().filter { $0.endDate <= now }
            try finishExpiry(expired, reconciled: screenTimeService.reconcile(at: now))
            let stored = sharedStore.loadTimedUnblocks()
            var active: [String: Date] = [:]
            for unblock in stored where unblock.endDate > now {
                active[unblock.id] = unblock.endDate
            }
            return (active, Set(stored.map(\.activityName)))
        }
        if let result {
            for id in Array(expirationTasks.keys) where result.active[id] == nil {
                cancelExpiration(id: id)
            }
            activeUnblocks = result.active
            for (id, endDate) in result.active {
                scheduleExpiration(id: id, at: endDate)
            }
            stopOrphanedTimedUnblockActivities(keeping: result.activeActivityNames)
            syncHeartbeat()
        } else {
            let now = clock()
            let stored = sharedStore.loadTimedUnblocks()
            var retryIDs = Set(activeUnblocks.keys).union(stored.map(\.id))
            for unblock in stored where unblock.endDate > now {
                retryIDs.remove(unblock.id)
                if activeUnblocks[unblock.id] != unblock.endDate || expirationTasks[unblock.id] == nil {
                    activeUnblocks[unblock.id] = unblock.endDate
                    scheduleExpiration(id: unblock.id, at: unblock.endDate)
                }
            }
            for id in retryIDs {
                let deadline = activeUnblocks.removeValue(forKey: id)
                if expirationTasks[id] != nil {
                    guard let deadline else { continue }
                    let remaining = deadline.timeIntervalSince(now)
                    if remaining > 0, Duration.seconds(remaining) <= expirationRetryDelay { continue }
                }
                scheduleExpirationRetry(id: id)
            }
        }
        return prepared && result != nil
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

extension TimedUnblockDTO {
    func isSameBreak(as other: Self) -> Bool {
        var copy = self
        copy.startDate = other.startDate
        return copy == other
    }

    var items: GroupItems {
        GroupItems((try? FamilyActivitySelection.fromData(selectionData)) ?? FamilyActivitySelection(), customDomains: customDomains)
    }

    func narrowed(to selection: FamilyActivitySelection?, domains: [String], keepDeadline: Bool) throws -> Self? {
        guard let current = try? FamilyActivitySelection.fromData(selectionData) else { return nil }
        let kept = selection.map { current.intersection($0) } ?? current
        let sites = CustomDomains.subset(customDomains, of: domains)
        if kept.isEmpty && sites.isEmpty && !keepDeadline { return nil }
        guard kept != current || sites != customDomains else { return self }
        return try replacingSelection(kept.toData(), domains: sites)
    }
}
