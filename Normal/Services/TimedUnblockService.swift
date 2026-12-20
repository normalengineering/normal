import DeviceActivity
import FamilyControls
import Foundation
import Observation

@MainActor
@Observable
final class TimedUnblockService {
    private let activityCenter: any DeviceActivityProviding
    private let sharedStore: any SharedStoreProviding
    private let onExpiration: @MainActor @Sendable (Date) -> Bool
    private let clock: () -> Date

    private(set) var activeUnblocks: [String: Date] = [:]
    private var expirationTasks: [String: Task<Void, Never>] = [:]

    static let mainID = "main"

    init(
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        sharedStore: any SharedStoreProviding = SharedStore(),
        clock: @escaping () -> Date = { .now },
        onExpirationAt: @escaping @MainActor @Sendable (Date) -> Bool
    ) {
        self.activityCenter = activityCenter
        self.sharedStore = sharedStore
        self.clock = clock
        onExpiration = onExpirationAt
        restoreState()
    }

    convenience init(
        activityCenter: any DeviceActivityProviding = DeviceActivityCenter(),
        sharedStore: any SharedStoreProviding = SharedStore(),
        clock: @escaping () -> Date = { .now },
        onExpiration: @escaping @MainActor @Sendable () -> Bool
    ) {
        self.init(
            activityCenter: activityCenter,
            sharedStore: sharedStore,
            clock: clock,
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

    func groupUnblockEndDate(groupId: UUID) -> Date? {
        activeUnblocks[groupId.uuidString]
    }

    @discardableResult
    func startMain(
        duration: TimedUnblockDuration,
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        screenTimeService: any ScreenTimeProviding,
        blockAllPreventsAppDelete: Bool = false
    ) throws -> UnblockTiming {
        let activityName = SharedConstants.mainTimedUnblockActivityName
        cancelMonitoring(activityName: activityName)

        let start = clock()
        let endDate = Self.endDate(of: duration, from: start)
        let timing = try scheduleActivity(name: activityName, start: start, endDate: endDate)

        try persist(
            id: Self.mainID,
            selection: selection,
            customDomains: customDomains,
            startDate: start,
            endDate: endDate,
            activityName: activityName,
            isGroupUnblock: false,
            blockAllPreventsAppDelete: blockAllPreventsAppDelete
        )

        cancelAllGroupUnblocks()
        syncHeartbeat()
        screenTimeService.reconcile()
        return timing
    }

    @discardableResult
    func startGroup(
        duration: TimedUnblockDuration,
        groupId: UUID,
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        screenTimeService: any ScreenTimeProviding
    ) throws -> UnblockTiming {
        let id = groupId.uuidString
        let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupId)
        cancelMonitoring(activityName: activityName)

        let start = clock()
        let endDate = Self.endDate(of: duration, from: start)
        let timing = try scheduleActivity(name: activityName, start: start, endDate: endDate)

        try persist(
            id: id,
            selection: selection,
            customDomains: customDomains,
            startDate: start,
            endDate: endDate,
            activityName: activityName,
            isGroupUnblock: true
        )

        syncHeartbeat()
        screenTimeService.reconcile()
        return timing
    }

    func cancelGroup(
        groupId: UUID,
        screenTimeService: (any ScreenTimeProviding)? = nil
    ) {
        let id = groupId.uuidString
        let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupId)
        guard let screenTimeService else {
            cancelMonitoring(activityName: activityName)
            forget(id: id)
            syncHeartbeat()
            return
        }
        if let existing = sharedStore.findTimedUnblock(activityName: activityName) {
            let now = clock()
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
            cancelExpiration(id: id)
            activeUnblocks.removeValue(forKey: id)
            if screenTimeService.reconcile(at: now) {
                sharedStore.removeTimedUnblocks(matching: [expired])
                cancelMonitoring(activityName: activityName)
            }
        } else {
            forget(id: id)
            if screenTimeService.reconcile() {
                cancelMonitoring(activityName: activityName)
            }
        }
        syncHeartbeat()
    }

    func clearAll() {
        for key in Array(activeUnblocks.keys) {
            if key == Self.mainID {
                cancelMonitoring(activityName: SharedConstants.mainTimedUnblockActivityName)
            } else if let uuid = UUID(uuidString: key) {
                cancelMonitoring(activityName: SharedConstants.groupTimedUnblockActivityName(for: uuid))
            }
            forget(id: key)
        }
        syncHeartbeat()
    }

    func discardAll() {
        let activityNames = Set(
            sharedStore.loadTimedUnblocks().map(\.activityName)
                + activeUnblocks.keys.map { key in
                    UUID(uuidString: key).map(SharedConstants.groupTimedUnblockActivityName(for:))
                        ?? SharedConstants.mainTimedUnblockActivityName
                }
        )
        sharedStore.saveTimedUnblocks([])
        for key in Array(activeUnblocks.keys) {
            cancelExpiration(id: key)
        }
        activeUnblocks.removeAll()
        if !activityNames.isEmpty {
            activityCenter.stopMonitoring(activityNames.map { DeviceActivityName($0) })
        }
        syncHeartbeat()
    }

    @discardableResult
    func updateMainSelection(
        _ selection: FamilyActivitySelection,
        customDomains: [String] = [],
        from previousSelection: FamilyActivitySelection? = nil,
        previousCustomDomains: [String]? = nil,
        screenTimeService: any ScreenTimeProviding,
        preservingPermanentSchedules: [ScheduleDTO] = [],
        at date: Date? = nil,
        beforeRetiringOnEmpty: () -> Void = {}
    ) -> Bool {
        guard let endDate = activeUnblocks[Self.mainID] else { return true }
        let activityName = SharedConstants.mainTimedUnblockActivityName
        let existing = sharedStore.findTimedUnblock(activityName: activityName)
        let dtoSelection =
            existing.flatMap { try? FamilyActivitySelection.fromData($0.selectionData) }
            ?? FamilyActivitySelection()
        let dtoDomains = existing?.customDomains ?? []
        let previous = previousSelection ?? dtoSelection
        let previousDomains = previousCustomDomains ?? dtoDomains
        let hadItems = !previous.isEmpty || !previousDomains.isEmpty || !dtoSelection.isEmpty || !dtoDomains.isEmpty

        if hadItems, selection.isEmpty, customDomains.isEmpty {
            guard
                screenTimeService.unblockRemovedFromMain(
                    from: previous,
                    customDomains: previousDomains,
                    to: selection,
                    customDomains: customDomains,
                    clearAppDeletion: true,
                    appDeletionCutoff: existing.map(ShieldResolver.startDate(of:)),
                    preservingPermanentSchedules: preservingPermanentSchedules,
                    at: date
                )
            else { return false }
            beforeRetiringOnEmpty()
            clearAll()
            screenTimeService.reconcile()
            return true
        }

        let mainStartDate = existing.map { ShieldResolver.startDate(of: $0) } ?? clock()
        let addedDate = mainStartDate.addingTimeInterval(-1)
        guard
            screenTimeService.updateMainList(
                from: previous,
                customDomains: previousDomains,
                to: selection,
                customDomains: customDomains,
                addedBlockedAsOf: addedDate,
                unconfirmedRemovalBefore: mainStartDate,
                preservingPermanentSchedules: preservingPermanentSchedules,
                at: date
            )
        else { return false }
        try? persist(
            id: Self.mainID,
            selection: selection,
            customDomains: customDomains,
            startDate: existing?.startDate,
            endDate: endDate,
            activityName: activityName,
            isGroupUnblock: false,
            scheduleTask: false,
            blockAllPreventsAppDelete: existing?.blockAllPreventsAppDelete
        )
        return true
    }

    func updateGroupSelection(
        groupId: UUID,
        selection: FamilyActivitySelection,
        customDomains: [String] = [],
        screenTimeService: (any ScreenTimeProviding)? = nil
    ) {
        narrowGroupUnblock(groupId: groupId, screenTimeService: screenTimeService) { existing, existingSelection in
            (
                selection.intersection(existingSelection),
                CustomDomains.subset(customDomains, of: existing.customDomains)
            )
        }
    }

    private var activeGroupIDs: [UUID] {
        activeUnblocks.keys.compactMap(UUID.init(uuidString:))
    }

    @discardableResult
    func pruneGroupUnblocks(
        removing removedSelection: FamilyActivitySelection,
        keeping selection: FamilyActivitySelection,
        customDomains: [String]
    ) -> Bool {
        var changed = false
        for groupID in activeGroupIDs {
            if narrowGroupUnblock(groupId: groupID, screenTimeService: nil) { existing, existingSelection in
                var effectiveSelection = existingSelection.subtracting(removedSelection)
                if selection.applicationTokens.isEmpty {
                    effectiveSelection.applicationTokens.removeAll()
                }
                if selection.webDomainTokens.isEmpty {
                    effectiveSelection.webDomainTokens.removeAll()
                }
                if selection.categoryTokens.isEmpty {
                    effectiveSelection.categoryTokens.removeAll()
                }
                return (
                    effectiveSelection,
                    CustomDomains.subset(existing.customDomains, of: customDomains)
                )
            } {
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    private func narrowGroupUnblock(
        groupId: UUID,
        screenTimeService: (any ScreenTimeProviding)?,
        transform: (TimedUnblockDTO, FamilyActivitySelection) -> (FamilyActivitySelection, [String])
    ) -> Bool {
        let id = groupId.uuidString
        guard let endDate = activeUnblocks[id] else { return false }
        let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupId)
        guard let existing = sharedStore.findTimedUnblock(activityName: activityName),
            let existingSelection = try? FamilyActivitySelection.fromData(existing.selectionData)
        else {
            cancelGroup(groupId: groupId, screenTimeService: screenTimeService)
            return true
        }
        let hadItems = !existingSelection.isEmpty || !existing.customDomains.isEmpty
        let (effectiveSelection, effectiveDomains) = transform(existing, existingSelection)
        if hadItems, effectiveSelection.isEmpty, effectiveDomains.isEmpty {
            cancelGroup(groupId: groupId, screenTimeService: screenTimeService)
            return true
        }
        guard effectiveSelection != existingSelection || effectiveDomains != existing.customDomains else {
            return false
        }
        try? persist(
            id: id,
            selection: effectiveSelection,
            customDomains: effectiveDomains,
            startDate: existing.startDate,
            endDate: endDate,
            activityName: activityName,
            isGroupUnblock: true,
            scheduleTask: false
        )
        screenTimeService?.reconcile()
        return true
    }

    @discardableResult
    func handleCustomDomainsDisabled(
        clearAppDeletionWhenNoMainTimer: Bool = false,
        screenTimeService: any ScreenTimeProviding,
        preservingPermanentSchedules: [ScheduleDTO] = [],
        at date: Date? = nil,
        beforeRetiringMainTimer: () -> Void = {}
    ) -> Bool {
        var clearAppDeletion = activeUnblocks[Self.mainID] == nil && clearAppDeletionWhenNoMainTimer
        var appDeletionCutoff: Date?
        var mainTimerToRetire = false
        var mainTimerToStrip: (TimedUnblockDTO, FamilyActivitySelection, Date)?
        if let endDate = activeUnblocks[Self.mainID] {
            let activityName = SharedConstants.mainTimedUnblockActivityName
            if let existing = sharedStore.findTimedUnblock(activityName: activityName),
                !existing.customDomains.isEmpty
            {
                let selection =
                    (try? FamilyActivitySelection.fromData(existing.selectionData)) ?? FamilyActivitySelection()
                if selection.isEmpty {
                    mainTimerToRetire = true
                    clearAppDeletion = true
                    appDeletionCutoff = ShieldResolver.startDate(of: existing)
                } else {
                    mainTimerToStrip = (existing, selection, endDate)
                }
            }
        }

        guard
            screenTimeService.clearCustomDomains(
                clearAppDeletion: clearAppDeletion,
                appDeletionCutoff: appDeletionCutoff,
                preservingPermanentSchedules: preservingPermanentSchedules,
                at: date
            )
        else { return false }

        beforeRetiringMainTimer()

        if mainTimerToRetire {
            cancelMonitoring(activityName: SharedConstants.mainTimedUnblockActivityName)
            forget(id: Self.mainID)
            syncHeartbeat()
        } else if let (existing, selection, endDate) = mainTimerToStrip {
            try? persist(
                id: Self.mainID,
                selection: selection,
                customDomains: [],
                startDate: existing.startDate,
                endDate: endDate,
                activityName: SharedConstants.mainTimedUnblockActivityName,
                isGroupUnblock: false,
                scheduleTask: false,
                blockAllPreventsAppDelete: existing.blockAllPreventsAppDelete
            )
        }

        var changedGroupTimers = false
        for groupID in activeGroupIDs {
            let activityName = SharedConstants.groupTimedUnblockActivityName(for: groupID)
            guard let existing = sharedStore.findTimedUnblock(activityName: activityName),
                !existing.customDomains.isEmpty
            else { continue }
            let selection =
                (try? FamilyActivitySelection.fromData(existing.selectionData)) ?? FamilyActivitySelection()
            if narrowGroupUnblock(groupId: groupID, screenTimeService: nil) { _, existingSelection in
                (selection.intersection(existingSelection), [])
            } {
                changedGroupTimers = true
            }
        }

        if mainTimerToRetire || changedGroupTimers {
            screenTimeService.reconcile()
        }
        return true
    }

    private func persist(
        id: String,
        selection: FamilyActivitySelection,
        customDomains: [String],
        startDate: Date?,
        endDate: Date,
        activityName: String,
        isGroupUnblock: Bool,
        scheduleTask: Bool = true,
        blockAllPreventsAppDelete: Bool? = nil
    ) throws {
        let dto = try TimedUnblockDTO(
            id: id,
            selectionData: selection.toData(),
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
        expirationTasks[id] = Task {
            while !Task.isCancelled {
                let interval = date.timeIntervalSince(clock())
                guard interval > 0 else { break }
                try? await Task.sleep(for: .seconds(interval))
            }
            guard !Task.isCancelled else { return }
            expire(id: id)
        }
    }

    private func expire(id: String) {
        let now = clock()
        let matching = sharedStore.loadTimedUnblocks().filter { $0.id == id }
        if let active = matching.first(where: { $0.endDate > now }) {
            activeUnblocks[id] = active.endDate
            scheduleExpiration(id: id, at: active.endDate)
            return
        }
        let expired = matching.filter { $0.endDate <= now }
        activeUnblocks.removeValue(forKey: id)
        expirationTasks.removeValue(forKey: id)
        if onExpiration(now) {
            sharedStore.removeTimedUnblocks(matching: expired)
        }
        syncHeartbeat()
    }

    private func cancelExpiration(id: String) {
        expirationTasks[id]?.cancel()
        expirationTasks.removeValue(forKey: id)
    }

    private func cancelMonitoring(activityName: String) {
        activityCenter.stopMonitoring([DeviceActivityName(activityName)])
    }

    private func cancelAllGroupUnblocks() {
        let groupKeys = activeUnblocks.keys.filter { $0 != Self.mainID }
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
        for (_, task) in expirationTasks {
            task.cancel()
        }
        expirationTasks.removeAll()
        activeUnblocks.removeAll()
        reconcile(screenTimeService: screenTimeService)
    }

    private func restoreState() {
        for unblock in sharedStore.loadTimedUnblocks() where unblock.endDate > clock() {
            activeUnblocks[unblock.id] = unblock.endDate
            scheduleExpiration(id: unblock.id, at: unblock.endDate)
        }
    }

    func reconcile(screenTimeService: any ScreenTimeProviding) {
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
            }
        } else {
            screenTimeService.reconcile()
        }
        syncHeartbeat()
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

enum TimedUnblockStorageError: LocalizedError, Equatable {
    case unavailable

    var errorDescription: String? {
        String(localized: "Couldn't update blocking state right now. Please try again.")
    }
}
