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

    private(set) var activeUnblocks: [String: Date] = [:]
    private var expirationTasks: [String: Task<Void, Never>] = [:]

    static let mainID = "main"

    init(
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        sharedStore: any SharedStoreProviding = SharedStore(),
        clock: @escaping () -> Date = { .now },
        expirationRetryDelay: Duration = .seconds(5),
        onExpirationAt: @escaping @MainActor @Sendable (Date) -> Bool
    ) {
        self.activityCenter = activityCenter
        self.sharedStore = sharedStore
        self.clock = clock
        self.expirationRetryDelay = expirationRetryDelay
        onExpiration = onExpirationAt
        restoreState()
    }

    convenience init(
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        sharedStore: any SharedStoreProviding = SharedStore(),
        clock: @escaping () -> Date = { .now },
        expirationRetryDelay: Duration = .seconds(5),
        onExpiration: @escaping @MainActor @Sendable () -> Bool
    ) {
        self.init(
            activityCenter: activityCenter,
            sharedStore: sharedStore,
            clock: clock,
            expirationRetryDelay: expirationRetryDelay,
            onExpirationAt: { _ in onExpiration() }
        )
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

    func hasGroupUnblock(groupId: UUID) -> Bool {
        activeUnblocks[groupId.uuidString] != nil
            || sharedStore.findTimedUnblock(activityName: SharedConstants.groupTimedUnblockActivityName(for: groupId))
                != nil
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
        let selectionData = try selection.toData()
        let timing = try withLock {
            let activityName = SharedConstants.mainTimedUnblockActivityName
            let start = clock()
            if let existing = sharedStore.findTimedUnblock(activityName: activityName), existing.endDate <= start {
                guard screenTimeService.reconcile(at: start) else {
                    throw BlockActionError.reconciliationFailed
                }
                sharedStore.removeTimedUnblocks(matching: [existing])
                cancelExpiration(id: Self.mainID)
                activeUnblocks.removeValue(forKey: Self.mainID)
                syncHeartbeat()
            }

            let previousStored = sharedStore.loadTimedUnblocks()
            let previousMain = previousStored.first(where: { $0.id == Self.mainID && $0.endDate > start })
            let endDate = Self.endDate(of: duration, from: start)
            let timing = try scheduleActivityReplacing(
                name: activityName,
                start: start,
                endDate: endDate,
                previous: previousMain
            )

            let dto = TimedUnblockDTO(
                id: Self.mainID,
                selectionData: selectionData,
                endDate: endDate,
                activityName: activityName,
                isGroupUnblock: false,
                blockAllPreventsAppDelete: blockAllPreventsAppDelete,
                customDomains: customDomains,
                startDate: start
            )
            let nextStored = previousStored.filter { $0.id != Self.mainID && !$0.isGroupUnblock } + [dto]
            sharedStore.saveTimedUnblocks(nextStored)

            guard screenTimeService.reconcile() else {
                sharedStore.saveTimedUnblocks(previousStored)
                cancelMonitoring(activityName: activityName)
                if let previousMain {
                    _ = try? scheduleActivity(
                        name: activityName,
                        start: previousMain.startDate ?? start,
                        endDate: previousMain.endDate
                    )
                }
                syncHeartbeat()
                throw BlockActionError.reconciliationFailed
            }

            cancelAllGroupUnblocks(including: previousStored.filter(\.isGroupUnblock))
            activeUnblocks[Self.mainID] = endDate
            scheduleExpiration(id: Self.mainID, at: endDate)
            syncHeartbeat()
            return timing
        }
        guard let timing else {
            throw BlockActionError.reconciliationFailed
        }
        return timing
    }

    @discardableResult
    func startGroup(
        duration: TimedUnblockDuration,
        groupId: UUID,
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        storedCustomDomains: [String]? = nil,
        screenTimeService: any ScreenTimeProviding
    ) throws -> UnblockTiming {
        let selectionData = try selection.toData()
        let timing = try withLock {
            let id = groupId.uuidString
            let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupId)
            let start = clock()
            if let existing = sharedStore.findTimedUnblock(activityName: activityName), existing.endDate <= start {
                guard screenTimeService.reconcile(at: start) else {
                    throw BlockActionError.reconciliationFailed
                }
                sharedStore.removeTimedUnblocks(matching: [existing])
                cancelExpiration(id: id)
                activeUnblocks.removeValue(forKey: id)
                syncHeartbeat()
            }

            let previousStored = sharedStore.loadTimedUnblocks()
            let previousGroup = previousStored.first(where: { $0.id == id && $0.endDate > start })
            let endDate = Self.endDate(of: duration, from: start)
            let timing = try scheduleActivityReplacing(
                name: activityName,
                start: start,
                endDate: endDate,
                previous: previousGroup
            )

            let dto = TimedUnblockDTO(
                id: id,
                selectionData: selectionData,
                endDate: endDate,
                activityName: activityName,
                isGroupUnblock: true,
                customDomains: customDomains,
                startDate: start
            )
            let nextStored = previousStored.filter { $0.id != id } + [dto]
            sharedStore.saveTimedUnblocks(nextStored)

            guard screenTimeService.reconcile() else {
                sharedStore.saveTimedUnblocks(previousStored)
                cancelMonitoring(activityName: activityName)
                if let previousGroup {
                    _ = try? scheduleActivity(
                        name: activityName,
                        start: previousGroup.startDate ?? start,
                        endDate: previousGroup.endDate
                    )
                }
                syncHeartbeat()
                throw BlockActionError.reconciliationFailed
            }

            activeUnblocks[id] = endDate
            scheduleExpiration(id: id, at: endDate)
            upsertWidgetGroupSelection(
                groupId: groupId,
                selectionData: selectionData,
                customDomains: storedCustomDomains ?? customDomains
            )
            syncHeartbeat()
            return timing
        }
        guard let timing else {
            throw BlockActionError.reconciliationFailed
        }
        return timing
    }

    @discardableResult
    func cancelGroup(groupId: UUID) -> Bool {
        withLock {
            cancelMonitoring(activityName: SharedConstants.groupTimedUnblockActivityName(for: groupId))
            forget(id: groupId.uuidString)
            syncHeartbeat()
            return true
        } ?? false
    }

    @discardableResult
    func clearAll() -> Bool {
        withLock {
            let stored = sharedStore.loadTimedUnblocks()
            let keys = Set(activeUnblocks.keys).union(stored.map(\.id))
            let hadActive = !keys.isEmpty
            let activityNames = Set(
                stored.map(\.activityName)
                    + keys.map { key in
                        UUID(uuidString: key).map(SharedConstants.groupTimedUnblockActivityName(for:))
                            ?? SharedConstants.mainTimedUnblockActivityName
                    }
            )
            if !activityNames.isEmpty {
                activityCenter.stopMonitoring(activityNames.map { DeviceActivityName($0) })
            }
            for key in keys {
                forget(id: key)
            }
            syncHeartbeat()
            return hadActive
        } ?? false
    }

    @discardableResult
    func discardAll() -> Bool {
        withLock {
            let activityNames = Set(
                sharedStore.loadTimedUnblocks().map(\.activityName)
                    + activeUnblocks.keys.map { key in
                        UUID(uuidString: key).map(SharedConstants.groupTimedUnblockActivityName(for:))
                            ?? SharedConstants.mainTimedUnblockActivityName
                    }
            )
            sharedStore.saveTimedUnblocks([])
            for (_, task) in expirationTasks {
                task.cancel()
            }
            expirationTasks.removeAll()
            activeUnblocks.removeAll()
            if !activityNames.isEmpty {
                activityCenter.stopMonitoring(activityNames.map { DeviceActivityName($0) })
            }
            syncHeartbeat()
            return true
        } ?? false
    }

    @discardableResult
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
        return withLock {
            let now = clock()
            guard let existing = sharedStore.findTimedUnblock(activityName: activityName) else {
                activeUnblocks.removeValue(forKey: Self.mainID)
                cancelExpiration(id: Self.mainID)
                return screenTimeService.activeShieldCount() == 0
            }
            if existing.endDate <= now {
                guard screenTimeService.reconcile(at: now) else { return false }
                sharedStore.removeTimedUnblocks(matching: [existing])
                activeUnblocks.removeValue(forKey: Self.mainID)
                cancelExpiration(id: Self.mainID)
                syncHeartbeat()
                return screenTimeService.activeShieldCount() == 0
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
            else { return false }
            persist(
                id: Self.mainID,
                selectionData: selectionData,
                customDomains: customDomains,
                startDate: existing.startDate,
                endDate: existing.endDate,
                activityName: activityName,
                isGroupUnblock: false,
                scheduleTask: false,
                blockAllPreventsAppDelete: existing.blockAllPreventsAppDelete
            )
            return true
        } ?? false
    }

    @discardableResult
    func updateGroupSelection(
        groupId: UUID,
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        storedCustomDomains: [String]? = nil
    ) -> Bool {
        let id = groupId.uuidString
        let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupId)
        let mainActivityName = SharedConstants.mainTimedUnblockActivityName
        let hasGroupTimer =
            activeUnblocks[id] != nil || sharedStore.findTimedUnblock(activityName: activityName) != nil
        let hasMainTimer =
            activeUnblocks[Self.mainID] != nil
            || sharedStore.findTimedUnblock(activityName: mainActivityName) != nil
        guard hasGroupTimer || hasMainTimer else { return true }
        guard let selectionData = try? selection.toData() else { return !hasGroupTimer }
        let updated =
            withLock {
                if let existing = sharedStore.findTimedUnblock(activityName: activityName) {
                    guard existing.endDate > clock() else { return false }
                    persist(
                        id: id,
                        selectionData: selectionData,
                        customDomains: customDomains,
                        startDate: existing.startDate,
                        endDate: existing.endDate,
                        activityName: activityName,
                        isGroupUnblock: true,
                        scheduleTask: false
                    )
                } else if hasGroupTimer {
                    return false
                }
                upsertWidgetGroupSelection(
                    groupId: groupId,
                    selectionData: selectionData,
                    customDomains: storedCustomDomains ?? customDomains
                )
                return true
            } ?? false
        return hasGroupTimer ? updated : true
    }

    private func upsertWidgetGroupSelection(
        groupId: UUID,
        selectionData: Data,
        customDomains: [String]
    ) {
        var selections = sharedStore.loadWidgetGroupSelections()
        let updated = WidgetGroupSelectionDTO(
            id: groupId,
            selectionData: selectionData,
            customDomains: customDomains
        )
        if let index = selections.firstIndex(where: { $0.id == groupId }) {
            selections[index] = updated
        } else {
            selections.append(updated)
        }
        sharedStore.saveWidgetGroupSelections(selections)
    }

    private func persist(
        id: String,
        selectionData: Data,
        customDomains: [String],
        startDate: Date?,
        endDate: Date,
        activityName: String,
        isGroupUnblock: Bool,
        scheduleTask: Bool = true,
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

        if scheduleTask {
            activeUnblocks[id] = endDate
            scheduleExpiration(id: id, at: endDate)
        }
    }

    private func forget(id: String) {
        sharedStore.removeTimedUnblock(id: id)
        cancelExpiration(id: id)
        activeUnblocks.removeValue(forKey: id)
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
        let ran =
            withLock {
                let now = clock()
                let matching = sharedStore.loadTimedUnblocks().filter { $0.id == id }
                if let active = matching.first(where: { $0.endDate > now }) {
                    activeUnblocks[id] = active.endDate
                    scheduleExpiration(id: id, at: active.endDate)
                    return true
                }
                let expired = matching.filter { $0.endDate <= now }
                activeUnblocks.removeValue(forKey: id)
                expirationTasks.removeValue(forKey: id)
                if onExpiration(now) {
                    sharedStore.removeTimedUnblocks(matching: expired)
                } else if !expired.isEmpty {
                    scheduleExpirationRetry(id: id)
                }
                syncHeartbeat()
                return true
            } ?? false
        if !ran {
            activeUnblocks.removeValue(forKey: id)
            scheduleExpirationRetry(id: id)
        }
    }

    private func cancelExpiration(id: String) {
        expirationTasks[id]?.cancel()
        expirationTasks.removeValue(forKey: id)
    }

    private func cancelMonitoring(activityName: String) {
        activityCenter.stopMonitoring([DeviceActivityName(activityName)])
    }

    private func cancelAllGroupUnblocks(including storedGroups: [TimedUnblockDTO] = []) {
        let groupKeys = Set(activeUnblocks.keys.filter { $0 != Self.mainID })
            .union(storedGroups.map(\.id))
            .union(sharedStore.loadTimedUnblocks().filter(\.isGroupUnblock).map(\.id))
        for key in groupKeys {
            if let uuid = UUID(uuidString: key) {
                cancelMonitoring(activityName: SharedConstants.groupTimedUnblockActivityName(for: uuid))
            }
            forget(id: key)
        }
    }

    private static func endDate(of duration: TimedUnblockDuration, from start: Date) -> Date {
        let end = start.addingTimeInterval(duration.timeInterval).timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: end.rounded(.down))
    }

    private func scheduleActivityReplacing(
        name: String,
        start: Date,
        endDate: Date,
        previous: TimedUnblockDTO?
    ) throws -> UnblockTiming {
        cancelMonitoring(activityName: name)
        do {
            return try scheduleActivity(name: name, start: start, endDate: endDate)
        } catch {
            if let previous, previous.endDate > start {
                _ = try? scheduleActivity(
                    name: name,
                    start: previous.startDate ?? start,
                    endDate: previous.endDate
                )
            }
            throw error
        }
    }

    private func scheduleActivity(name: String, start: Date, endDate: Date) throws -> UnblockTiming {
        let schedule = DeviceActivityScheduleFactory.window(from: start, to: endDate)
        do {
            try activityCenter.startMonitoring(
                DeviceActivityName(name),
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
        let ran =
            withLock {
                let now = clock()
                var expiredDTOs: [TimedUnblockDTO] = []
                let stored = sharedStore.loadTimedUnblocks()
                let storedIDs = Set(stored.map(\.id))
                for staleID in Array(activeUnblocks.keys) where !storedIDs.contains(staleID) {
                    cancelExpiration(id: staleID)
                    activeUnblocks.removeValue(forKey: staleID)
                }
                for unblock in stored {
                    if unblock.endDate > now {
                        activeUnblocks[unblock.id] = unblock.endDate
                        scheduleExpiration(id: unblock.id, at: unblock.endDate)
                    } else {
                        cancelExpiration(id: unblock.id)
                        activeUnblocks.removeValue(forKey: unblock.id)
                        expiredDTOs.append(unblock)
                    }
                }
                if !expiredDTOs.isEmpty {
                    let planTime = max(now, clock())
                    if screenTimeService.reconcile(at: planTime) {
                        sharedStore.removeTimedUnblocks(matching: expiredDTOs)
                    } else {
                        for unblock in expiredDTOs {
                            scheduleExpirationRetry(id: unblock.id)
                        }
                    }
                } else {
                    screenTimeService.reconcile()
                }
                syncHeartbeat()
                return true
            } ?? false
        if !ran {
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
